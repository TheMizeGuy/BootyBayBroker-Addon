-- Logistics.lua — the plan-side core of the four logistics families, the four
-- window sections they render into, and the local tick store.
--
-- WHAT THIS FILE IS. Spec 07 section 9.1 gives it three jobs and no fourth: it
-- reads the `move`, `mail`, `vendor` and `destroy` task kinds THROUGH the plan
-- choke point, it owns the four sections of the shell (the layouts of the
-- 2026-09-22 overhaul spec, sections 3.7–3.10, and the nine states), and it owns the
-- local tick store. It performs NO client action itself: `MoveAdapter.lua`,
-- `MailAdapter.lua`, `VendorAdapter.lua` and `DestroyAdapter.lua` each register their
-- own `BBB.ACTION_ADAPTERS` entry, and every press a section offers is bound through
-- that adapter's own click binder, so the file that acts is the file reachable from
-- the click that acted. A section whose adapter is absent renders its tasks, names
-- why they cannot start, and offers no press — invariant 9's fail-visible rule.
--
-- ── THE FOUR PROPERTIES THIS FILE EXISTS TO HOLD ────────────────────────────
--
--   1. NO PRICE, ANYWHERE. `Bridge.currentBucket`, `Scanner.openScanPrices`,
--      `HasPrices`, `GetMinBuyout` and `GetMarketValue` appear nowhere in this
--      file and no call here can reach one. The ONLY numbers a logistics surface
--      renders are the CURRENT plan task's own attributed leaves and the
--      player's own money — docs/workflow-plans-design.md section 4.2, spec 07
--      section 4 row 4's three tiers:
--        (i)   no task selected  ⇒ status, counts and item identity. NO money
--              region exists in the tree at all.
--        (ii)  a task selected   ⇒ that task's own `action` money leaves, each
--              beside the `srcs[]` legend entry its `source` index resolves to.
--        (iii) NO list-wide money aggregate, ever. The count line counts ROWS.
--      That is why the money cells live on ONE detail panel rather than in the
--      list's columns: a per-row money column over a sorted, searchable list is
--      an item-addressable price view whatever each cell's attribution says, and
--      it is the shape 4.2 forbids. `test_logistics.lua`'s attribution walk is
--      the enforcing artifact, and it walks MoneyFrame-shaped regions rather
--      than a hand-named list, because on Classic a money figure is a coin
--      texture escape and not a plain sentence.
--
--   2. ONE READ-TIME EXPIRY CHOKE. `planSnapshot` is the single function in this
--      file that asks the bridge for plan state, and every reader goes through
--      it. A plan whose window closed while the window was open answers `no-plan`
--      on the next paint, on every section at once, because there is exactly one
--      place that can decide it. `test_logistics.lua` greps this file for a
--      second `WorkflowPlanState` call site.
--
--   3. AN UNREADABLE ROW COSTS ITS OWN ROW. A task whose kind this build does not
--      route, whose `action` block the choke refuses, or whose logistics entry
--      fails per-entry validation is skipped or blocked BY ITSELF: the rows
--      around it still render. A plan is up to 200 tasks written by a server this
--      client cannot audit, and a walk that aborted on the first surprise would
--      turn one bad row into an empty section.
--
--   4. EVERY CLIENT AND SIBLING CALL IS FEATURE-DETECTED AND CONTAINED. This
--      file loads on every flavor, ahead of four adapters that may not be in
--      this build at all and beside a shell that may be a build older than the
--      seam. Every call out is `type(f) == "function"` then `pcall`.
--
-- ── WHY THE TICK STORE IS SESSION-LOCAL ─────────────────────────────────────
--
-- Spec 07 section 3 row 139 says the tick store is "swept by `moveUid` on plan
-- replacement", and section 9.1 calls it LOCAL. It is deliberately NOT in
-- SavedVariables: a tick is a statement about the plan on screen, a plan is
-- replaced on every sync, and 200 uids per plan against the account file's
-- constant-table budget (00-program.md section 2.7 — the honest subtotal is
-- already over the PUC 5.1 ceiling) would buy nothing a player would notice
-- surviving a reload. The store is keyed by the plan's own sequence, so a
-- replaced plan sweeps it by construction rather than by a sweep somebody has to
-- remember to run. The PERSISTENT half of the same idea — section 5.5's
-- "skip always" list — is `db.profile.logistics.ignored`, market-scoped and
-- bounded, and it lives in this file beside the ticks: all four families' adapters
-- read it through a feature-detected `BBB:LogisticsIgnored`, so landing it changed
-- no line in them. Mail honours it too and is its strictest reader, because a mail
-- is an irreversible transfer to another character: a mail carrying any skipped
-- item is refused whole. The "Skip this item always" press on each section's action
-- bar is its writer, and a skipped row says so in its own state cell; `/bbb
-- logistics ignored` is its read-out.
--
-- ── THE `logistics` BLOCK ───────────────────────────────────────────────────
--
-- Plan schema 3 carries a `logistics` block (Wave 3 section 7.1) beside the
-- tasks: per-location `coverage[]`, the solver's `moves[]` and the ruled
-- `blocked[]`. `Bridge.lua` admits that block ENVELOPE-ONLY at accept — dense
-- arrays of tables inside their own ceilings — and the 2026-09-05 16:25 ruling
-- assigns PER-ENTRY field validation to this file, at reach time, on the
-- move-sized budget. `admitCoverage`/`admitMove`/`admitBlocked` below are that
-- validation, and `BBB:LogisticsPlanSections()` is its one reader.
--
-- It reaches the block through `BBB:WorkflowLogistics`, which `Bridge.lua`
-- publishes (ES-WIRE-33). The call stays feature-detected, so a build whose
-- manifest ever dropped the accessor answers nil rather than guessing, and the
-- Warehouse section's note line renders the coverage the block reports for the
-- selected move's two ends.
--
-- ── LOAD ORDER ──────────────────────────────────────────────────────────────
--
-- AFTER the shell, the registries and the plan choke, and AHEAD of the five
-- adapters that register into them — `Logistics → Crafting → MoveAdapter →
-- MailAdapter → VendorAdapter → CraftAdapter → DestroyAdapter`, with the desktop's
-- `AppData.lua` last in every TOC. This file was the last of the addon's own
-- sources when it landed and is not any more; the position that matters is the one
-- stated next, and it is a statement of OWNERSHIP rather than a load-time
-- dependency: this file reads the shell's section registry
-- (`UI/Window.lua`), the adapter registry and the evidence table (`Actions.lua`)
-- and the plan choke (`Bridge.lua`), and sitting behind all three keeps one
-- obvious reading of who owns each. Being on the far side of `Locales\enUS.lua` is
-- safe for the reason `Probe.lua`, `Verify.lua` and `Recorder.lua` are: every
-- label here resolves at CALL time, never at module load.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as FUNCTIONS, never as resolved strings: Constants.lua's own header
-- states the rule, and this file loads before the locale table exists.
local label = BBB.LocaleLabel

-- ── The kill switch ─────────────────────────────────────────────────────────
--
-- Spec 07 section 9.8: this file's own master, under spec 08's
-- `BBB.ACTION_ADAPTERS_ENABLED`. Default ON and FAIL-VISIBLE — a switched-off
-- surface still lists its tasks and says why nothing can start, because hiding
-- the task is the silence invariant 9 forbids. Declared with the stored-number
-- idiom so `AppData.lua` — which the desktop writes and which loads last — can
-- turn it off without this file being edited.
if BBB.LOGISTICS_ENABLED == nil then BBB.LOGISTICS_ENABLED = true end

-- ── The four sections ───────────────────────────────────────────────────────
--
-- Section ids are the SHELL's (UI/Window.lua's nav rows), never new ones: the
-- window's registry refuses an id outside its own twelve, and "warehouse" is
-- what the sidebar calls the moves surface.
local SECTIONS = { "warehouse", "mail", "vendor", "destroy" }

-- One task kind per section, and the two vendor FAMILIES behind one of them.
-- `vendor` routes to `vendor_sell` or `vendor_buy` by the block's own
-- `direction` (C-11), which is a per-ROW answer — so a section names its kind
-- and each row names its family.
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
}

BBB.LOGISTICS_SECTIONS = SECTIONS
BBB.LOGISTICS_SECTION_OF_KIND = SECTION_OF_KIND

-- ── The nine states (spec 07 section 9.10) ──────────────────────────────────
--
-- Every section renders the same nine, each with its own copy, and none of them
-- is a blank well — the shipped tab's failure and the owner's standing rejection.
-- The ninth carries `tasks[].progress`: an in-flight row renders how far it got,
-- and an INTERRUPTED one renders the same figures with the sentence that says the
-- work stopped part-done. They are one state because they are one row condition
-- with two readings, which is how section 9.10 groups them.
local STATES = {
    "loading", "empty", "no-plan", "no-sync-lane", "adapter-off",
    "not-verified", "frame-not-open", "blocked", "in-flight",
}
BBB.LOGISTICS_STATES = STATES

-- Which of the shell's five state variants each of the nine pins the section to,
-- for the four that replace the list with a state view. The other five leave the
-- list on screen and speak through the section's own banner — a switched-off
-- family still lists its tasks (section 9.8), and a blocked row is a row, not an
-- empty section.
local STATE_VARIANT = {
    loading = "loading",
    empty = "empty",
    ["no-plan"] = "empty",
    ["no-sync-lane"] = "unsupported",
}

-- ── The refusal vocabulary ──────────────────────────────────────────────────
--
-- Every word this surface can render, derived at CALL time from the two shipped
-- tables rather than transcribed: `BBB.WORKFLOW_ACTION_BLOCK_REASONS` (the
-- choke's own eleven) and `BBB.WORKFLOW_RULE_BLOCK_REASONS` (the cross-cutting
-- rules'). Transcribing them would let a word land in Bridge.lua with no sentence
-- here and no test able to see it; `test_locales_logistics.lua` asserts set
-- equality in BOTH directions against this function's answer.
function BBB:LogisticsBlockedReasons()
    local out, seen = {}, {}
    local function take(list)
        if type(list) ~= "table" then return end
        for _, code in ipairs(list) do
            if type(code) == "string" and not seen[code] then
                seen[code] = true
                out[#out + 1] = code
            end
        end
    end
    take(BBB.WORKFLOW_ACTION_BLOCK_REASONS)
    take(BBB.WORKFLOW_RULE_BLOCK_REASONS)
    table.sort(out)
    return out
end

-- One sentence per code, each a one-line function so the literal key sits beside
-- its literal fallback at a resolver call — the only shape test_locales' scanner
-- reads, and the reason the widget catalog's vocabularies are written this way.
local BLOCKED_TEXT = {
    plan_stale = function()
        return label("LOGISTICS_BLOCKED_PLAN_STALE",
            "your task list is out of date; reload once the desktop app has fetched a new one.")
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
--- player, and one reading nothing is a typo caught in a test.
function BBB:LogisticsBlockedText(code)
    local entry = type(code) == "string" and BLOCKED_TEXT[code] or nil
    if not entry then return nil end
    return entry()
end

-- THE ONE MAPPING TABLE between the two refusal vocabularies (spec 07 section
-- 9.2's closing sentence). `task_blocked.reason` is what a RECEIPT carries;
-- `diff.reason` is spec 01's closed set, which is what the diff panel renders.
-- Two consumers, two vocabularies, one table — and the codes with no diff
-- meaning map to nothing rather than to a near-miss, because a diff panel that
-- said "the price changed" about a combat lockdown is worse than one that says
-- only what the row's own sentence already said.
local DIFF_OF_BLOCK = {
    plan_stale = "plan_stale",
    validation_failed = "revalidation_raised",
    wrong_realm = "realm_changed",
    wrong_character = "realm_changed",
    -- `house_closed` maps to nothing: a shut bank, mailbox or merchant is a window
    -- to open, and "that listing is no longer there" names an auction nobody had.
    client_refused = "revalidation_raised",
    action_forbidden = "revalidation_raised",
    action_blocked = "revalidation_raised",
}

--- The spec-01 diff reason a `task_blocked` code maps to, or nil where the code
--- names a fact the diff vocabulary has no word for.
function BBB:LogisticsDiffReason(code)
    return type(code) == "string" and DIFF_OF_BLOCK[code] or nil
end

-- ── The tick store ──────────────────────────────────────────────────────────
--
-- Session-local, keyed by the plan sequence it was made against, so a plan
-- replacement sweeps it BY CONSTRUCTION: the next read sees a different sequence
-- and starts empty. `moveUid` is the identity spec 07 D1 pins for a `move` task
-- and its `logistics.moves[]` twin, and a move row therefore ticks under its
-- moveUid where it has one and under its taskUid otherwise — one row, one tick,
-- however the two arrays are joined later.
local ticks = { sequence = nil, rows = {}, selected = {} }

local function tickRows(sequence)
    if ticks.sequence ~= sequence then
        ticks.sequence = sequence
        ticks.rows = {}
        ticks.selected = {}
    end
    return ticks.rows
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

--- How many keys are ticked under the resident plan.
function BBB:LogisticsTickCount(sequence)
    local count = 0
    for _ in pairs(tickRows(sequence)) do count = count + 1 end
    return count
end

--- The row a section has selected, or nil. Selection lives beside the ticks and
--- is swept with them, for the same reason: a uid selected under an older plan
--- names a row that is no longer on screen.
function BBB:LogisticsSelected(sectionId, sequence)
    tickRows(sequence)
    return ticks.selected[sectionId]
end

function BBB:SetLogisticsSelected(sectionId, key, sequence)
    tickRows(sequence)
    ticks.selected[sectionId] = type(key) == "string" and key or nil
    return ticks.selected[sectionId]
end

-- ── The persistent half: the player's own "skip always" list ────────────────
--
-- Spec 07 section 5.5. The tick store above says "not this session"; this says "not
-- ever, until I say otherwise", and the two are deliberately different stores. A
-- server-side protection is a COMPILE-TIME exclusion carried as the task's absence
-- (section 5.4), so the only in-game lever a player has over a row the site keeps
-- sending is this one — and before it existed the lever was a website edit, a
-- compile and a `/reload`, which is the honest gap section 3 records.
--
-- IT IS A PREFERENCE, NEVER AN ENTITLEMENT — the same class as `/bbb tooltip` and
-- `/bbb bags`. It grants nothing, unlocks nothing, and refusing a row is the only
-- thing it can do.
--
-- SCOPED BY MARKET, not by realm. A task's `scope` is `realm_faction` and
-- `BBB:GetMarketKey()` is `<Realm>-<Faction>` on every flavor, so a skip recorded
-- here refuses exactly the rows this client will be handed on this market. The data
-- key (`GetRealmKey`) drops the faction on a modern client, which would let one
-- side's skip silence the other's row.
--
-- IN `db.profile` rather than `db.global`, because it is the player's stored choice
-- and profiles are what a player switches between; and OUTSIDE `DB_DEFAULTS` on the
-- `db.profile.ui` precedent, because AceDB's logout sweep strips a field equal to
-- the running build's default and a default-seeded empty table would be deleted and
-- read back as "never chosen". Created on the FIRST PLAYER WRITE, never before: an
-- empty saved table spends the account file's constant-table budget on a setting
-- that does not exist.
--
-- BOUNDED TWICE, and a full list REFUSES with a sentence rather than evicting. The
-- store is saved data the account file carries for as long as the install lives, so
-- it has a cap per market and a cap in markets:
--   * `LOGISTICS_MAX_IGNORED` skips per market — the plan's own action-task ceiling
--     (`maxActionTasks`), so a full market already covers every row one plan could
--     send it;
--   * `LOGISTICS_MAX_IGNORED_MARKETS` markets. Sixteen at 200 is 3,200 keys, inside
--     the 5,000-slot literal bound the program's SavedVariables acceptance sets for
--     one table.
-- Every skip is one the player pressed, and what the player wrote is never evicted
-- (owner 2026-09-25, the local-first overhaul's "Still binding" rule): a press past
-- either cap is refused and the press says so (`BBB:LogisticsIgnoredRefusalText`).
-- This store used to let a full market's oldest skip go, and a new market take the
-- slot of the one written longest ago, and nothing announced it: an item the player
-- had skipped simply started rendering again. Each row stores the SEQUENCE it was
-- written at (`ignoredSeq` is the counter, beside the store), which orders nothing
-- now but marks a row as a skip.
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

-- Create-on-first-write, in ONE place and inside its own pcall: `db.profile` can
-- RAISE while it is being evaluated (Bridge.lua's `ProfileTable` argues why), and
-- this is reached from a click handler and from the slash ladder, neither of which
-- the client wraps. Answers the section and its store, or nil.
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

--- Whether the player asked this addon to skip `itemKey` on this market. The
--- accessor the four families read through a feature detect, so landing this store
--- changed no line in any of them.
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

--- Skip `itemKey` always, or stop skipping it. Returns true, or false plus a closed
--- word (`invalid_key`, `no_scope`, `store_unreadable`, `not_ignored`, `full`,
--- `markets_full`) — the shape `BBB:AllowMailRecipient` answers in, because the two
--- are the same kind of local list and a surface reading both should not need two
--- vocabularies. A full market, and a new market past the store's bound, are refused
--- and nothing already skipped is dropped (the block comment above says why).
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

--- Stop skipping what `/bbb logistics unskip` names, on this market: an item key as
--- the skip list prints it (`i:2589`, `i:2589:12` for a suffix variant), the same
--- without its `i:`, a shift-clicked item link (its base item), or `all` for the whole
--- list. The skip row's own undo reaches only an item the resident plan still sends,
--- so a skip for one no later plan carries could never be removed that way, and a
--- full list refused every new skip for good. Answers how many skips went (or false
--- and `SetLogisticsIgnored`'s closed word), then the key it read, so a sentence
--- names the item as the list prints it rather than as it was typed.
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
--
-- THE ONLY `WorkflowPlanState` CALL SITE IN THIS FILE. Expiry is decided at READ
-- time and in one place, so four sections and every accessor below inherit one
-- answer. Returns the snapshot for an active plan, or nil plus the status word
-- for every other state — `none`, `expired` and `clockless` are three different
-- facts and each gets its own sentence.
-- The accessor is READ ONCE into a local and then guarded, rather than named twice
-- as `type(self.X)` and `pcall(self.X, self)`: one occurrence of the symbol in the
-- whole file is a property `test_logistics.lua` can assert exactly, and two is a
-- count a reader has to reason about.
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
--
-- `Bridge.lua` admits the block ENVELOPE-ONLY at accept: dense arrays of tables
-- inside their own ceilings, nothing about the fields. That is deliberate — the
-- login path must not walk 2,000 moves — and it leaves the field checks to the
-- reader, which is here. Each validator is total: a bad entry is DROPPED and the
-- walk continues, because the alternative turns one malformed move into an empty
-- warehouse section.

-- The wire's closed location vocabulary, spelled as the helper spells it
-- (`WORKFLOW_PLAN_LOCATION_KINDS` in `protocol.rs` and `packages/protocol`).
--
-- ONE table for every location-typed field, because the wire has one: a move's
-- `from` and `to`, a refusal's `to`, a coverage entry's `location` and every
-- member of a `missing[]` list are all `z.enum(WORKFLOW_PLAN_LOCATION_KINDS)`.
-- This reader carried a narrower five-member endpoint table once and refused
-- four kinds the wire types — a retrieval `from="mail"`, a refusal about
-- `auctions`, `equipped`, `unknown` — into the drop counter, with no other
-- signal. The SOLVER is narrower than the wire on purpose (the 2026-09-05
-- ES-LOG-05 ruling: `SOLVER_MOVE_ENDPOINTS` is the wire tuple minus
-- `guild_bank`), but that is a property of the server, re-derivable only there:
-- a reader that re-asserts it turns a contract the helper widens into a silent
-- drop here, which is the failure this vocabulary exists to prevent.
local LOCATION_KINDS = {
    bags = true, equipped = true, bank = true, reagent_bank = true,
    warband_bank = true, mail = true, auctions = true, guild_bank = true,
    unknown = true,
}

-- The five coverage verdicts, and the reason the vocabulary is closed: a surface
-- that rendered an unknown verdict would be claiming something about the
-- player's bank that the server did not say.
--
-- Spelled as the WIRE spells them (`WORKFLOW_PLAN_COVERAGE_VERDICTS`). The addon
-- carried `stale`/`not_collected` here once — names no renderer can produce —
-- and `not_observed` and `disabled`, the two this whole channel exists to carry,
-- were the ones it refused.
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

-- A `missing[]` list: location names, `{}` where the solver named none. The
-- renderer writes it on every refusal and on every blocked move, always as a
-- LIST — never as the count this reader demanded once, which refused every
-- refusal a real plan carried. nil for a shape no renderer can write.
local function admitLocationList(raw)
    if type(raw) ~= "table" then return nil end
    local out = {}
    for index = 1, #raw do
        if not LOCATION_KINDS[raw[index]] then return nil end
        out[index] = raw[index]
    end
    return out
end

-- Field names are the RENDERER's, not the addon's: `savedvars.rs`'s
-- `render_workflow_logistics` writes `{coverage=…,location=…,observedAt=…}` and
-- no `character` key at all (the section's character lives in `scope`). Keying
-- on `verdict`/`at` dropped every coverage entry of every delivered plan.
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
    -- OPTIONAL, because the wire's is (`planText(64).nullable()`) and the
    -- renderer OMITS it for a shared endpoint — every character in the scope
    -- reaches a warband or guild bank, so one account-level move is written
    -- rather than the same move per alt. Requiring it dropped those.
    if raw.character ~= nil
        and not textOk(raw.character, MAX_CHARACTER_TEXT_BYTES) then return nil end
    if raw.moveUid ~= nil and not textOk(raw.moveUid, 26) then return nil end
    return {
        itemKey = raw.itemKey, qty = raw.qty, from = raw.from, to = raw.to,
        character = raw.character, moveUid = raw.moveUid,
    }
end

-- The ruled `blocked[]` shape (2026-09-05 16:25: itemKey / character / to /
-- reason / missing / because, and NO `ruleId` — the site names the rule from its
-- own `refusals[]`, and the in-game entry names item, character, destination and
-- reason).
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

-- The move-sized budget the ruling names: the whole reach-time walk is bounded by
-- the same ceiling the accept-time envelope check used, so a reader cannot be made
-- to walk more entries than the plan was allowed to carry however the arrays are
-- nested.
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

--- Validate a raw `logistics` block into fresh, per-entry-checked sections.
--- Exposed as a method so `test_logistics.lua` can drive the validators directly;
--- `LogisticsPlanSections` below hands it the block `Bridge.lua` accepted. Returns
--- the sections plus how many entries were dropped — the count is what tells a
--- reader a block was partly unreadable rather than empty.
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
            -- The section's character lives in `scope`, where the renderer puts
            -- it (`scope={character=…,gameVersion=…,resolvedFrom=…}`); the
            -- section itself carries no `character` key, so reading one named
            -- a field no delivered plan has.
            local scope = section.scope
            if type(scope) == "table" and scope.character ~= nil
                and textOk(scope.character, MAX_CHARACTER_TEXT_BYTES) then
                record.character = scope.character
            end
            -- The rest of the scope, for a reader that has to know whose section this
            -- is: the site solves each governed scope on its own and promises loop
            -- freedom only inside one, so MoveAdapter.lua's loop check reads the
            -- sections that take in THIS character and no other realm's or alt's.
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

--- The resident plan's validated logistics sections, or nil.
---
--- Read through `BBB:WorkflowLogistics`, which `Bridge.lua` publishes over the
--- accepted block. The call is feature-detected all the same: a build without the
--- accessor answers nil here, so nothing renders a coverage verdict it was never
--- handed.
function BBB:LogisticsPlanSections()
    if planSnapshot(self) == nil then return nil end
    if type(self.WorkflowLogistics) ~= "function" then return nil end
    local ok, raw = pcall(self.WorkflowLogistics, self)
    if not ok then return nil end
    return self:LogisticsAdmitSections(raw)
end

-- ── Reading the plan's rows ─────────────────────────────────────────────────

--- Whether this client has a character sync lane at all. Plain Era and Hardcore
--- have no character ingest endpoint, so no server-solved plan can be compiled FOR
--- them (spec 07 section 9.1, L3) — the adapters still load and still work, and the
--- section says so in one honest sentence rather than rendering an empty list.
---
--- Asked through the shipped predicate rather than through a flavor table, which
--- is section 9.9's rule: no file in this domain carries a flavor branch.
local function syncLaneAvailable(self)
    if type(self.IsCharacterUploadSupported) ~= "function" then return true end
    local ok, supported = pcall(self.IsCharacterUploadSupported, self)
    if not ok then return true end
    return supported and true or false
end

--- Whether every switch above `family` is on: spec 08's master, this file's own,
--- and the family's own registry vote. This file's switch is off only when it is
--- exactly `false`, which is the rule all four adapters read it by: a second
--- truthiness rule would paint "switched off" over families that still perform.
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
    }
    -- A row the choke refused is still a task about an item, a quantity and a
    -- recipient: with the mailbox or the merchant shut it read "Qty -" and an empty
    -- For cell. Its identity half comes from the plan's own validated block
    -- (`WorkflowTaskIdentity`), which carries no money and arms nothing — the row
    -- stays blocked, and the press stays the choke's to allow.
    if action == nil and type(self.WorkflowTaskIdentity) == "function" then
        local ok, identity = pcall(self.WorkflowTaskIdentity, self, task.taskUid)
        if ok and type(identity) == "table" then action = identity end
    end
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

--- The section's rows, in display order, plus the count this build could not read.
---
--- UNKNOWN KINDS ARE SKIPPED PER ROW: a task whose kind routes to another section
--- (or to no section at all) is passed over and the walk continues. A task whose
--- `action` the choke refuses still becomes a row — carrying its refusal word —
--- because section 9.8's failure surface says a refusal never hides the task.
-- ── The warehouse's own source: the player's rules (Warehouse.lua) ──────────
--
-- Since the owner's local-first decision (2026-09-25) the Warehouse section lists
-- the moves the player's OWN rules want — "keep 20 in bags, rest to bank" — as well
-- as the plan's, and works with no plan at all. The rows come from
-- `BBB:WarehouseLocalMoves()`, feature-detected like every sibling call here, and
-- carry `origin = "local"` and a `localKey` in place of a task uid. They are NOT
-- tasks: no receipt is written about them and the tick store never holds them (a
-- finished rule's move simply drops out of the next reading). An in-game rule BEATS
-- the plan for its item: the plan's rows for an item a rule governs are dropped, and
-- counted so the note line can say so.
-- One feature-detected, contained call into Warehouse.lua (property 4).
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

-- The items a rule governs, read ONCE per merge: every plan row is then a set lookup
-- (`WarehouseGoverns` with the set), not a fresh read of every rule — at the bank this
-- merge repaints on each BAG_UPDATE_DELAYED, and 200 plan rows against 100 rules was
-- 20,000 rule reads a paint.
local function governedItems(self)
    local set = warehouseAsk(self, "WarehouseGovernedItems")
    return type(set) == "table" and set or nil
end

local function coveredByRule(self, itemKey, governed)
    return warehouseAsk(self, "WarehouseGoverns", itemKey, governed) == true
end

-- How many plan move rows the last warehouse read dropped for a rule. Read by the
-- note line; one number, rewritten on every read.
local coveredPlanMoves = 0

-- A plan move whose bank leg cannot be read waits on the bank, exactly as a rule's
-- move does (`WarehouseLocalMoves`). The choke names no window for a move — a bank
-- leg is the move adapter's to state — so the leg is read the way the adapter reads
-- it at prepare and inside the click (`BBB:MoveEndpoint`): shut only on its own
-- `house_closed`, never on a frame a bag addon may hide. Without it a plan move read
-- "ready" away from the bank and the Move all click stopped on "that listing is no
-- longer there" (round-1 hunt LOGI-02). The row keeps everything the choke handed
-- it, so its key — the moveUid its tick is stored under — does not change with the
-- bank. `shut` memoizes one answer per endpoint for the read.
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

function BBB:LogisticsRows(sectionId)
    local wanted = KIND_OF_SECTION[sectionId]
    if wanted == nil then return nil, 0 end
    if sectionId == "warehouse" then
        local local_ = localWarehouseRows(self)
        local planRows, skipped = self:LogisticsPlanRows(sectionId)
        if planRows == nil then
            coveredPlanMoves = 0
            -- No plan: the rules alone are the list, and a player with rules and
            -- nothing to move has an EMPTY list, not a missing one.
            if #local_ == 0 and not hasLocalRules(self) then return nil, 0 end
            return local_, 0
        end
        local merged, covered, shut = {}, 0, {}
        for _, row in ipairs(local_) do merged[#merged + 1] = row end
        local governed = #planRows > 0 and governedItems(self) or nil
        for _, row in ipairs(planRows) do
            -- A move refused for another market or character is that one's task:
            -- this character's rule does nothing for it, so it is never "left to your
            -- own rule". It stays, blocked, saying whose it is (RV-LOGI-02).
            local elsewhere = row.blocked
                and (row.reason == "wrong_realm" or row.reason == "wrong_character")
            if row.itemKey ~= nil and governed ~= nil and not elsewhere
                and coveredByRule(self, row.itemKey, governed) then
                covered = covered + 1
            else
                row.origin = "plan"
                if not row.blocked and bankLegShut(self, row, shut) then
                    row.blocked, row.reason = true, "house_closed"
                end
                merged[#merged + 1] = row
            end
        end
        coveredPlanMoves = covered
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

--- The section's state, from the nine, plus the detail the sentence needs.
---
--- ORDER IS THE CONTRACT. A client with no sync lane is answered before a plan is
--- looked for, because "no plan could be compiled for this client" and "no plan
--- has arrived" are different sentences and only one of them is true on plain Era. A
--- switched-off family is answered before the rows are read, because a player who
--- switched it off is owed that sentence rather than a list they cannot act on.
---
--- `rows` is optional and exists so ONE paint costs ONE walk: reading a row calls
--- the plan choke, which is the expensive half, and a refresh that asked for the
--- state and then for the rows would run 200 of those twice on the login paint.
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

    -- In flight beats blocked: a row the player has already started is the one
    -- thing on screen they most need reported, and its progress is the v3 field
    -- the wire delivers for exactly this. INTERRUPTED counts even at zero done:
    -- a task the client stopped part-way through is interrupted whether or not it
    -- had banked a unit first, and W3 §6.4 delivers the flag precisely so a
    -- surface does not have to infer it from the quantities.
    local blocked, closed = 0, 0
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
        end
    end
    -- A section whose rows are all waiting on one window names the WINDOW, not
    -- the refusal: "open your mailbox" is a fix and "blocked" is not.
    if closed == #rows then return "frame-not-open" end
    if not anyVerified then return "not-verified" end
    -- A row waiting on a shut window is not a fault (it reads "Waiting" in the list),
    -- so it is not counted as one: the banner's count and the sidebar's warn badge
    -- are the rows something actually refused.
    local refused = blocked - closed
    if refused > 0 then return "blocked", refused, #rows end
    return "ready"
end

-- ── The rendered copy for each state ────────────────────────────────────────

-- The view's own helpers and word tables, held in ONE file-level table: the main
-- chunk sits near Lua 5.1's 200-local ceiling, and each of these as a local of its
-- own would cross it.
local S = {}

-- ONE WORDING PER SHUT WINDOW: "Open <the window> to …", a whole sentence with its
-- capital, in the banner and the state view alike. The bar names the same window in
-- its title (`S.closedTitle`), and a row waiting on it reads "Waiting" with the window
-- as its reason (`S.waitReason`): three places, one fact, never a fault.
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

-- Whether the client can say this install has never been written by the desktop app
-- (Bridge.lua `BBB:IsStandalone`): such an install waits on no delivery, so nothing
-- here asks it to sync an app it does not have. Feature-detected and contained, as
-- UI/ViewTasks.lua reads it.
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
    ["no-plan"] = function(self)
        -- An install the desktop app never wrote has no task list on its way: it is
        -- told where one comes from, and asked to sync nothing.
        if S.standalone(self) then
            return label("LOGISTICS_STATE_NO_PLAN_STANDALONE",
                "No task list on this install. Task lists come from the desktop app.")
        end
        return label("LOGISTICS_STATE_NO_PLAN",
            "No task list has arrived, or yours has expired. Sync the desktop app, then reload.")
    end,
    ["no-sync-lane"] = function()
        return label("LOGISTICS_NO_SYNC_LANE",
            "Task lists are not available on this version of WoW.")
    end,
    ["adapter-off"] = function()
        return label("LOGISTICS_ADAPTER_DISABLED", "This action is switched off in the addon.")
    end,
    -- A diagnostic, not a lock: on the shipped default the bar offers the guided row,
    -- and nothing is attempted until the player takes the try press themselves. It is
    -- said on the bar's own hover (`S.notVerifiedHover`), never as the section's
    -- headline: the shipped default is this state on every flavor, so a banner said it
    -- to every player over every list.
    ["not-verified"] = function()
        return label("LOGISTICS_NOT_VERIFIED_ON_THIS_CLIENT",
            "Nobody has confirmed this action on this version of WoW yet.")
    end,
    ready = function()
        return label("LOGISTICS_STATE_READY", "Ready.")
    end,
}

--- The sentence a section's banner shows for `state`. `detail` is the state's own
--- second value: the blocked count, the in-flight row, or the plan status.
function BBB:LogisticsStateText(sectionId, state, detail, total)
    if state == "frame-not-open" then
        local entry = FRAME_TEXT[sectionId]
        return entry and entry() or nil
    end
    if state == "blocked" then
        return BBB.FormatLabel("LOGISTICS_STATE_BLOCKED",
            "%d of %d rows cannot be started right now.",
            tonumber(detail) or 0, tonumber(total) or 0)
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

-- The Mail section's banner over its four replacing states. The section's working
-- half is the inbox pane under it, which needs no task list (A6-1), so the line it
-- leads with says what is missing (sends from a task list) and points at what works,
-- rather than heading a working mailbox with a task-list diagnostic.
function S.mailPlanNone()
    return label("LOGISTICS_MAIL_PLAN_NONE",
        "Nothing to send from a task list. Your mailbox below works on its own.")
end

-- The Destroy section's own title over a replacing state: what the section is for,
-- on every flavor ("Nothing here yet" on most and the section's name on Era said
-- neither).
function S.destroyNone()
    return label("LOGISTICS_DESTROY_NONE_TITLE", "Nothing to destroy")
end

-- ── The count line: counts, never copper (tier (iii)) ───────────────────────
--
-- Four counts, each with its singular and its plural, because "1 mail" and
-- "12 mails" are two strings and a translator needs both. They were footers once;
-- they now stand in each section's title row beside its name (the accessor keeps
-- its name, and the keys theirs). The `totalCopper` argument the first pass gave the
-- vendor count is DELETED: a list-wide money aggregate is the shape section 4.2
-- forbids however each cell is attributed.
--
-- Each arm is written out as its own `BBB.FormatLabel` call rather than looked up
-- from a table of key strings, and that is the locale guard's SHAPE rather than a
-- style preference: `test_locales.lua`'s scanner reads a literal key immediately
-- followed by its literal fallback at a resolver call, so a key parked in a table
-- field would ship orphaned with its fallback never checked against the value the
-- player actually sees.
local FOOTER = {
    warehouse = function(count)
        if count == 1 then
            return BBB.FormatLabel("LOGISTICS_MOVES_FOOTER_ONE", "%d move", count)
        end
        return BBB.FormatLabel("LOGISTICS_MOVES_FOOTER_MANY", "%d moves", count)
    end,
    mail = function(count)
        if count == 1 then
            return BBB.FormatLabel("LOGISTICS_MAIL_FOOTER_ONE", "%d mail", count)
        end
        return BBB.FormatLabel("LOGISTICS_MAIL_FOOTER_MANY", "%d mails", count)
    end,
    vendor = function(count)
        if count == 1 then
            return BBB.FormatLabel("LOGISTICS_VENDOR_FOOTER_ONE", "%d vendor row", count)
        end
        return BBB.FormatLabel("LOGISTICS_VENDOR_FOOTER_MANY", "%d vendor rows", count)
    end,
    destroy = function(count)
        if count == 1 then
            return BBB.FormatLabel("LOGISTICS_DESTROY_FOOTER_ONE", "%d stack", count)
        end
        return BBB.FormatLabel("LOGISTICS_DESTROY_FOOTER_MANY", "%d stacks", count)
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
--
-- Everything above reads the plan; everything below draws it and hands the player
-- the one press each row needs. The layout is spec 2026-09-22 section 3.7–3.10, on
-- `UI.Stack`: a title row, a one-line banner, the list (the ONE fill child), the
-- selected row's detail, and the action bar at the foot — the Mail section adds its
-- inbox pane between the detail and the bar, and that pane NEVER hides (A6-1).
--
-- ── EVERY PRESS IS THE ADAPTER'S, AND EVERY PRESS IS THE PLAYER'S ───────────
--
-- The four commit families, the sell checklist and the inbox collection reach the
-- client ONLY through the adapters' own click binders (`MoveBindCommit`,
-- `MailSendBindCommit`, `VendorBuyBindCommit`, `DestroyBindCommit`,
-- `VendorSellBindMark`, `MailCollectBindCommit`): the file that makes a call is the
-- file reachable from the click that made it, and this file never names a commit of
-- its own. The sell row's press is the plain mark the adapter binds (it records the
-- player's own sale and performs nothing), the inbox pane's confirm is the button the
-- adapter binds directly, and the primary press of every other bar is a
-- `UI.ConfirmButton` over that binder:
--
--   * the paint runs the family's PREPARE (reads only) and arms the button with the
--     record the player is looking at — or greys it with the adapter's own sentence;
--   * the click re-runs the prepare INSIDE the click, compares it with what was on
--     screen, and STOPS with the difference drawn in the bar's diff panel when
--     anything the player read has moved;
--   * only then does it bind the freshly revalidated record through the adapter's
--     binder — onto a hidden COMMIT SEAM, a button that is never shown and takes no
--     mouse — and `perform` presses that seam in the same click frame, so the
--     adapter's own commit runs under the player's hardware event and re-checks
--     everything once more;
--   * the outcome arrives by OBSERVATION: the bag diff, the merchant, the mail
--     events — read one frame after the client reports, settled once, and never
--     turned into a next action. No timer, event or OnUpdate reaches a commit.
--
-- On the shipped default every family is guided manual (`UI.ConfirmMechanism`): the
-- bar holds the guided row with its try-the-button press, the state line carries the
-- family's own instruction, and the move and destroy lists still check the bags and
-- move on when the player does the work by hand. A row finished this session is not
-- offered again: the plan counts it until the next sync, and a press over it would
-- repeat the work.
--
-- MONEY STAYS WITH THE SELECTED ROW. The detail pane carries that row's own
-- attributed leaves; the context line carries the item, the count and a words-only
-- note — except a destroy of the raised confirm class, whose note names the stack's
-- value and expected gain BEFORE the click, from the same row's leaves; the diff
-- panel carries the two sides of a stopped action's own numbers; the inbox pane
-- carries only the charge on the mail the player is about to confirm. The attribution
-- walk in `test_logistics.lua` is what holds that.

-- ── The Mail section's inbox collection lane (ES-LOG-20's rider) ────────────
--
-- `MailAdapter.lua` shipped the whole collection lane — enumerate, arm, prepare,
-- commit, the COD gate, the invoice ordering, the capture suppression — and this is
-- its surface half. It is here rather than in the adapter because the file that
-- empties a mailbox must be reachable from the press that emptied it and from
-- nowhere else: the confirm control is bound through `BBB:MailCollectBindCommit`,
-- which is the adapter setting its OWN OnClick on a button this file merely owns the
-- look of.
--
-- WHAT THIS PANE MAY RENDER. A mail's own carried copper is the PLAYER's money, not
-- market data — but a per-row money column over a sorted, searchable list is an
-- item-addressable money view whatever each cell is, which is the shape
-- docs/workflow-plans-design.md section 4.2 forbids. So the list carries NO money at
-- all, and the one figure this lane can put on screen is the charge on the mail the
-- player is about to confirm, beside the confirmation itself. `MailCollectCostText()`'s
-- sentence sits at the top of the pane, because the escalation that settled "one
-- press, one mail" asked for the cost of the granularity to be visible rather than
-- discovered on the fiftieth press.
--
-- NO TIMER ADVANCES ANYTHING. The pane repaints with its section, one frame after the
-- client's own mail events and only while it is on screen (A6-17), and on a player
-- action; every press performs exactly one thing.

local COLLECT_COLUMNS = {
    -- `WHAT` carries the subject: the shared catalog has no SUBJECT id and minting
    -- one belongs to the widget file, not to a section.
    { key = "from", titleId = "FROM", width = 120, cell = "text", sortable = true,
        priority = 2 },
    { key = "what", titleId = "WHAT", cell = "text", flex = true, min = 140,
        sortable = true },
    -- Wider than a plan list's state: a cash-on-delivery mail queued for collection
    -- says both, and the column is measured from those words in the language and text
    -- size on screen.
    { key = "state", titleId = "STATE", width = 120, cell = "badge", maxWidth = 220,
        sample = function()
            return label("LOGISTICS_COLLECT_ROW_TO_COLLECT_COD", "To collect, on delivery")
        end },
}

-- The same list beside the mailbox itself (`BBB:MailDockSurface`), in the dock's 356
-- units: what the mail is and its state always, and who sent it only where a language
-- leaves it the room. The mailbox the dock stands beside names every sender.
S.COLLECT_DOCK_COLUMNS = {
    { key = "from", titleId = "FROM", width = 96, cell = "text", sortable = true,
        priority = 3, dropOrder = 1 },
    { key = "what", titleId = "WHAT", cell = "text", flex = true, min = 120,
        sortable = true },
    { key = "state", titleId = "STATE", width = 96, cell = "badge", maxWidth = 200,
        sample = COLLECT_COLUMNS[3].sample },
}

-- The captions this pane's controls carry, published through `UI.LogisticsCaption`
-- AND passed to each button as a (key, fallback) pair at build. Both spellings are
-- needed and neither is redundant: the widget's own `Refresh` resolves the pair at
-- call time, and the resolver here is the shape `test_locales.lua`'s scanner reads —
-- a pair handed to a setter as arguments is not a resolver call, so a key with only
-- that spelling would ship as an orphan nothing is proved to read.
local COLLECT_CAPTION = {
    COLLECT_ALL = function()
        return label("LOGISTICS_COLLECT_ALL", "Queue all")
    end,
    COLLECT_THIS = function()
        return label("LOGISTICS_COLLECT_THIS", "Queue this one")
    end,
    COLLECT_STOP = function() return label("LOGISTICS_COLLECT_STOP", "Clear queue") end,
    COLLECT_NEXT = function()
        return label("LOGISTICS_COLLECT_NEXT", "Collect next")
    end,
    COLLECT_PICK_ROW = function()
        return label("LOGISTICS_COLLECT_PICK_ROW", "Pick a mail in the list first.")
    end,
    SKIP_ALWAYS = function()
        return label("LOGISTICS_SKIP_ALWAYS", "Skip this item always")
    end,
    SKIP_UNDO = function()
        return label("LOGISTICS_SKIP_UNDO", "Stop skipping this item")
    end,
}

--- The caption a control on a logistics surface carries, or nil for an id this
--- build does not ship. nil rather than the id, for the reason `UI.ColumnLabel`
--- gives: a caption reading "Collct next" is a typo shipped to a player.
function UI.LogisticsCaption(id)
    local entry = type(id) == "string" and COLLECT_CAPTION[id] or nil
    if not entry then return nil end
    return entry()
end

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
    unsupported = function()
        return label("LOGISTICS_COLLECT_UNSUPPORTED",
            "The game will not let an addon empty a mailbox. Use the mailbox itself.")
    end,
    armed = function(count)
        if count == 1 then
            return BBB.FormatLabel("LOGISTICS_COLLECT_ARMED_ONE",
                "%d mail queued.", count)
        end
        return BBB.FormatLabel("LOGISTICS_COLLECT_ARMED_MANY",
            "%d mails queued.", count)
    end,
    charge = function() return label("LOGISTICS_COLLECT_CHARGE", "You will pay") end,
    codRow = function() return label("LOGISTICS_COLLECT_ROW_COD", "On delivery") end,
    toCollectRow = function()
        return label("LOGISTICS_COLLECT_ROW_TO_COLLECT", "To collect")
    end,
    inMailboxRow = function()
        return label("LOGISTICS_COLLECT_ROW_IN_MAILBOX", "In mailbox")
    end,
    takingRow = function() return label("LOGISTICS_COLLECT_ROW_TAKING", "Collecting") end,
    toCollectCodRow = function()
        return label("LOGISTICS_COLLECT_ROW_TO_COLLECT_COD", "To collect, on delivery")
    end,
    nothingArmed = function()
        return label("LOGISTICS_COLLECT_NOTHING_ARMED",
            "Queue a mail first: nothing is waiting on a confirmation.")
    end,
}

-- An inbox row's state, as a glyph and one word (rule L2: the word is neutral in a
-- row, the glyph carries the hue). The badge takes a (key, fallback) pair; the
-- resolvers above are the scanner's spelling of the same five keys.
--
-- THE INBOX'S OWN WORDS, NOT THE SHARED STATUS VOCABULARY'S (final review design-2).
-- The kit gives each of its status words (UI.STATUS_IDS) one tone on every list, and
-- this list drew two of them in another: "Waiting" under the muted '-' where the kit's
-- waiting is the info 'i', and "Queued" under the ok '+' where the kit's queued is the
-- muted '-'. Neither meant what the kit's word means — a mail no press will take waits
-- on nothing, and the mail the next Collect press takes is not in line behind anything
-- — so the rows say what they mean in words of their own: a mail stays "In mailbox"
-- (muted) until the player queues it "To collect" (ok), and a cash-on-delivery mail
-- says so in warn either way. test_ui_list's vocabulary walk holds every section to the
-- kit's tones.
local COLLECT_ROW_STATE = {
    toCollect = { tone = "ok", key = "LOGISTICS_COLLECT_ROW_TO_COLLECT",
        fallback = "To collect", word = COLLECT_TEXT.toCollectRow },
    cod = { tone = "warn", key = "LOGISTICS_COLLECT_ROW_COD", fallback = "On delivery",
        word = COLLECT_TEXT.codRow },
    inMailbox = { tone = "muted", key = "LOGISTICS_COLLECT_ROW_IN_MAILBOX",
        fallback = "In mailbox", word = COLLECT_TEXT.inMailboxRow },
    taking = { tone = "info", key = "LOGISTICS_COLLECT_ROW_TAKING",
        fallback = "Collecting", word = COLLECT_TEXT.takingRow },
    toCollectCod = { tone = "warn", key = "LOGISTICS_COLLECT_ROW_TO_COLLECT_COD",
        fallback = "To collect, on delivery", word = COLLECT_TEXT.toCollectCodRow },
}

-- ── The words a section's rows and bar render ───────────────────────────────

-- A plan row's own state in the list. Precedence is the order a player needs it:
-- a row they asked to skip, one they finished this session, the stack a run is
-- moving now, one that cannot start, one waiting on a shut window, one that stopped
-- part-done, one under way, and a ready one.
--
-- THE SHARED STATUS VOCABULARY (UI.STATUS_IDS): ready, waiting, blocked, done and
-- skipped read the same tone and word here as on every other list, through
-- `Badge:SetStatus`. A row that only waits for a shut bank, mailbox or merchant is
-- WAITING (info), never the amber "blocked" a fault wears, and both carry their reason
-- after the word ("Waiting · bank closed", "Blocked · another character"), so a
-- blocked row says why without being selected. The two states the vocabulary has no
-- word for keep the free form, capitalised like the vocabulary's own words.
local ROW_WORD = {
    working = function() return label("LOGISTICS_ROW_WORKING", "In progress") end,
    stopped = function() return label("LOGISTICS_ROW_STOPPED", "Stopped") end,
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
}

-- The reason a waiting or blocked row carries after its word: a fragment after
-- " · ", so lower case. One resolver per reason, held here, so a row rebound to the
-- same reason hands the badge the same function and its latch holds (no allocation
-- on a scroll). A refusal with no short word here shows the word alone; the bar says
-- the whole sentence for the selected row.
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
    -- The Mail bar sits under the inbox pane, so its line names the list it is about
    -- (logistics-2): "the list" there read as the mailbox beside it.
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
}

-- The adapter's own session latch, lifted when the player takes the try press: the
-- affordance each adapter publishes for exactly that ("the try-again affordance, and
-- nothing else"). A try press that restored the mechanism over a latched family would
-- put a button on the bar whose every click the adapter refuses unattempted.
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
    -- NOT mechanic_unavailable: "the game offers no way to do that from a button" is
    -- refused at the prepare, so no hand-off is armed and nothing would see a destroy
    -- the player made by hand. Titled "Your move", it promised a list that follows;
    -- it stands down as a blocked row until the destroy adapter can observe one.
    -- A fight is its own state: every press greys, and the line says when it returns.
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
--
-- The four money fields this surface can render, one per family, plus the legend
-- line every one of them carries. A money leaf with no resolvable legend entry
-- renders NOTHING and blocks its task (spec 02 section 5.4's binding rule), which
-- is why `moneyLine` returns nil rather than a bare figure when the lookup fails.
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

--- The legend entry a money leaf's `source` index resolves to, or nil.
local function legendEntry(action, leaf)
    if type(leaf) ~= "table" or type(leaf.source) ~= "number" then return nil end
    local srcs = type(action) == "table" and action.srcs or nil
    if type(srcs) ~= "table" then return nil end
    local entry = srcs[leaf.source + 1]
    if type(entry) ~= "table" then return nil end
    if type(entry.name) ~= "string" or entry.name == "" then return nil end
    if type(entry.asOf) ~= "number" then return nil end
    return entry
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
    -- THE SHARED SOURCE MAP AND AGE FORMATTER (Constants.lua): a built-in source in the
    -- player's words ("market value", never the token "dbmarket") and its age in the
    -- one form every surface prints ("15 m ago"). A custom source is the player's own
    -- name and passes through, drawn sanitized by the region (`SetUntrusted`). The
    -- third answer says which, for a caller that draws it another way.
    --
    -- THE ONLY WAY A SOURCE IS PRINTED: this used to fall back to the legend's raw
    -- name beside an age of its own ("dbmarket · 15 m ago") where the shared map did
    -- not answer. A figure whose source cannot be named in the player's words is a
    -- figure with nothing behind it, so it renders nothing, as an unresolved legend
    -- entry does.
    if type(self.SourceAttributionText) ~= "function" then return nil end
    local ok, text, builtIn = pcall(self.SourceAttributionText, self, entry.name, entry.asOf)
    if not ok or type(text) ~= "string" or text == "" then return nil end
    return leaf.copper, text, builtIn
end

-- ── The sections' frames ────────────────────────────────────────────────────
--
-- One entry per section, each holding the frames it built and the bar's own state.
-- Handles are kept on the CONTAINER (non-underscore keys), which is what makes the
-- section tree visible to the derived frame walk every price fence in this program
-- runs — a section that kept its regions only in a closure would be invisible to the
-- fence that is meant to read it.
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

-- Write a sentence into a text block (sanitized, since several carry off-disk words),
-- or clear it, and show it only while it says something.
--
-- CLEARED THROUGH THE SAME SETTER, never through `Clear()`: the block's label latches
-- on the last value its setter was handed, and `Clear()` empties the text without
-- moving that latch — so the same sentence handed back after a clear was skipped and
-- the block stayed blank. A nil through the setter moves the latch with the text.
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
-- The Mail section's two lists share what is left: the plan rows never under two
-- rows and the inbox never under one, which is what fits the 720x440 minimum.
local MAIL_LIST_MIN = 22 + 2 * 20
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
local META_GAP = 8
local DETAIL_PAD = 4
local DETAIL_TITLE = 20
local DETAIL_ROW = 18
local DETAIL_VALUE_WIDTH = 120
local DETAIL_SOURCE_WIDTH = 150
local PRESS_WIDTH = { skip = 164, undo = 172, armAll = 96, armOne = 124, stop = 60 }

-- ── The two sections with a tab of their own (owner 2026-09-25) ─────────────
--
-- The Warehouse and Vendor sections work with no plan at all: the warehouse from
-- the player's own rules, the vendor from the history of what this character sold.
-- Each carries a TAB BAR under its title row: the plan's list — the Warehouse's
-- Moves tab, which merges the rules' moves in, and the Vendor's Task list tab, shown
-- only while a plan carries vendor tasks — and a local tab another file builds:
-- `Warehouse.lua`'s Rules tab and `VendorHistory.lua`'s History tab. Those two files
-- own the local tabs because they show prices and this file shows none (property 1):
-- it hosts their frames and never reads what they draw.
--
-- A tabbed section never pins the shell's state view over itself, for the reason the
-- Mail section never does: the state view would hide the tab bar, and the local tab
-- is exactly where a player with no plan has work to do. A replacing state is said
-- in the banner, and only the plan's list and bar step aside.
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
local function resolveTab(self, view, rows)
    local tabbed = TABBED[view.sectionId]
    if tabbed == nil then return nil end
    local offered = planTabOffered(view.sectionId, rows)
    if view.tab == nil then
        if view.sectionId == "warehouse" then
            local ruled = hasLocalRules(self)
            view.tab = (ruled or (type(rows) == "table" and #rows > 0)) and tabbed.plan
                or tabbed.localTab
        else
            view.tab = tabbed.localTab
        end
    end
    if view.tab == tabbed.plan and not offered then view.tab = tabbed.localTab end
    -- A LONE TAB IS NO TAB BAR (kit-4): the Vendor with no task list offered only its
    -- History tab, and a strip holding one tab read as a broken control. The bar steps
    -- aside, the row stays for the search box, and the local pane is told so it can
    -- put its own controls at the row's left (VendorHistory.lua's range chips).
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

-- Show the panes (and the search box) of the tab on screen, and mirror it onto the
-- bar without re-entering the selection handler. The plan's box only while its list
-- is on screen to filter (the final review's production-2): over the plan pane's
-- own state view it was a dead control.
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
    local lockdown = _G.InCombatLockdown
    if type(lockdown) ~= "function" then return false end
    local ok, fighting = pcall(lockdown)
    return ok and fighting and true or false
end

-- THE FIGHT'S OWN EDGE, for the Reload press a section's state view offers.
-- PLAYER_REGEN_DISABLED fires BEFORE InCombatLockdown answers true, so a press greyed
-- on the lockdown alone stayed live through the edge, and a press in the fight only
-- printed RequestSync's refusal to chat (the final review's safety-2). The observe
-- listener sets this on the event and clears it on PLAYER_REGEN_ENABLED, as the
-- shell's own edge does for its Reload (UI/Window.lua `combat.fighting`).
S.fighting = false

function S.fightingNow()
    return S.fighting or S.inCombat()
end

-- The Warehouse banner, where the rules say more than the plan's state can. A player
-- with rules is told what to do with THEIR list — how many moves are ready and the
-- press that makes them, or the window they wait on — rather than the plan era's
-- diagnostics: whether anybody has confirmed the move on this version of WoW is on
-- the Move all press's own hover. Nil leaves the state's own sentence; false says
-- nothing at all (a run is working, and the bar reports it). A state that replaces
-- the list (no rule yet, or nothing to move) is the plan pane's own state view's to
-- say (`S.planStateModel`), never this line's.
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
    if hasLocalRules(self) then
        if (state == "ready" or state == "not-verified") and runMode() then
            -- While a run works, the bar says how far it has got. The banner keeps its
            -- line rather than fold away under the press (the list jumped 16 units at
            -- the click, logistics-9), and says what Stop does instead of offering the
            -- press the run is already answering.
            local run = ask(self, "MoveRunState")
            if type(run) == "table" and (run.status == "running" or run.status == "stopping") then
                return label("LOGISTICS_WAREHOUSE_RUNNING",
                    "Move all is working through this list. Stop ends it after the stack in flight.")
            end
            -- A fight greys Move all, and the bar says "In combat" and when it comes
            -- back: "Press Move all" over the greyed press was an offer nothing could
            -- take. Quiet, as under a run, so the bar's line is the one statement.
            if S.inCombat() then return false end
            local steps = runSteps and runSteps() or ask(self, "WarehouseRunSteps")
            local count = type(steps) == "table" and #steps or 0
            if count == 1 then
                return label("LOGISTICS_WAREHOUSE_READY_ONE", "1 move ready. Press Move all.")
            elseif count > 1 then
                return BBB.FormatLabel("LOGISTICS_WAREHOUSE_READY",
                    "%d moves ready. Press Move all.", count)
            end
        end
    end
    return nil
end

-- THE PLAN PANE'S OWN STATE (the final review's production-2). A tabbed section's
-- plan tab hid its list and bar under a state that replaces them, and said the state
-- in one banner line over an empty well: the Warehouse's Moves tab, which opens for
-- every player with rules, was a blank tab whenever the rules were met. The state
-- now stands where the list stood, as the bank dock designs the same fact: what this
-- is, why, and on the Warehouse the press that goes to the rules. The banner says
-- nothing then, so the fact is said once.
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
        -- The bank dock's own sentence for the same fact, under the section's own
        -- title for it: "Nothing to move: your bags…" under "Nothing to move" said it
        -- twice.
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

-- The columns each section's list carries. Header ids come from the widget
-- catalog's shared vocabulary (`UI.ColumnLabel`), never from keys minted here: one
-- Qty column reads "Qty" in every section, in every language. NO money column
-- appears in any of the four. The title column flexes; the others keep their widths
-- and drop by priority when the window narrows (priority 3 first).
local COLUMNS = {
    -- The warehouse's words first and its count last, so no left-aligned word sits
    -- against a right-aligned amount ("20 bags" read as a count of bags, "20 + ready"
    -- as one cell), and its rows carry the item's icon and hover as the Rules tab
    -- beside them does.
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
    -- The other three the same way (round-1 hunt LOGI-13): a right-aligned count
    -- before a left-aligned word read "20 Bankalt-Atiesh" and "5 mill", and the
    -- headers "QtyFor" and "QtyKind".
    -- Every section's rows carry the item the task is about, with its icon and hover,
    -- as the Warehouse's do (logistics-10): the task list's own sentence ("Mail 20 Linen
    -- Cloth to Bankalt") said the verb and the count the columns beside it say again.
    -- The sentence stays the row's hover, the detail pane's heading and a search
    -- term; a row whose item the client cannot name (a mail of several items) shows
    -- the sentence instead.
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

-- The State column is as wide as its longest word and reason in the language on
-- screen, within a ceiling, rather than a typed 104 that cut every reason: the item
-- column, whose icon and hover name it, gives up the room. Measured again on a scale
-- change (UI/List.lua `column.sample`).
--
-- EVERY PAIR A ROW CAN SHOW, not one guessed to be the longest: "Blocked · another
-- character" was the sample, and German's "Wartet · Briefkasten geschlossen" (and
-- French's and Portuguese's longer still) was cut under it. A waiting row names the
-- shut window, a blocked one its refusal (`rowStateOf`).
S.stateReasons = {
    waiting = { "bank", "mailbox", "merchant" },
    blocked = { "wrong_realm", "wrong_character", "plan_stale", "adapter_disabled",
        "in_combat" },
}
S.STATE_ORDER = { "waiting", "blocked" }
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
    fn = _G.GetItemInfo
    if type(fn) == "function" then
        local ok, name = pcall(fn, id)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return nil
end

-- One memoized cell. Hoisted to file scope rather than written as a closure
-- inside the refill loop: a closure per row per refill is 200 allocations on the
-- one path this file re-runs whenever a plan lands.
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
    if type(cell.StateKey) == "function" and cell:StateKey() == entry.tone
        and text ~= nil and type(text.GetText) == "function"
        and text:GetText() == entry.word() then
        return
    end
    cell:SetState(entry.tone, entry.key, entry.fallback)
end

--- The provider a section's list is driven by. It OWNS the rows, memoizes every
--- display string into the row cache when the rows change, and its `bind` only
--- reads and writes — never formats, concatenates or constructs. That is what
--- makes a scroll tick cost nothing, which is the property `test_ui_perf.lua`
--- measures and the reason a 200-row plan scrolls the way TSM's lists do not.
---
--- ROWS ARE ADDRESSED BY ORDINAL, not by uid, and that is the row cache's own
--- contract rather than a preference: `UI.RowCache:Set` takes `tonumber(index)`,
--- so a 26-character ULID would memoize nothing and every cell would bind nil.
--- The ordinal is the row's position in the UNSORTED, UNFILTERED set, so it is
--- stable across both — which is what makes selection survive a sort.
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
        local ascending = dir ~= "desc"
        local cache = self.cache
        table.sort(self.index, function(a, b)
            local av, bv = cache:Get(a, key), cache:Get(b, key)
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
                -- The task list's words AND the item's name, lower-cased once in
                -- `Fill`: the row shows the item, and its sentence is still a search.
                local hay = self.cache:Get(i, "find")
                keep = type(hay) == "string" and hay:find(wanted, 1, true) ~= nil
            end
            if keep then
                write = write + 1
                self.index[write] = i
            end
        end
        for i = write + 1, #self.index do self.index[i] = nil end
        return true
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
            memo(cache, i, "find", find:lower())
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
                local progress = row.progress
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
--- rows `BBB:MailCollectRows()` hands back. NO MONEY CELL: see the pane's header.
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
        if cells.state then bindBadge(cells.state, COLLECT_ROW_STATE[cache:Get(id, "state")]) end
    end

    function provider:sort(key, dir)
        local ascending = dir ~= "desc"
        local cache = self.cache
        table.sort(self.index, function(a, b)
            local av, bv = cache:Get(a, key), cache:Get(b, key)
            if av == bv then return a < b end
            if av == nil then return false end
            if bv == nil then return true end
            if ascending then return av < bv end
            return av > bv
        end)
        return true
    end

    function provider:Fill(rows)
        self.rows = rows or {}
        local cache = self.cache
        cache:InvalidateAll()
        for i = 1, #self.rows do
            local row = self.rows[i]
            memo(cache, i, "from", row.sender)
            memo(cache, i, "what", row.subject)
            -- The STATE cell is a word, never a figure: `on delivery` is what a COD
            -- row says about itself, and the copper it will cost is beside the
            -- confirmation rather than in a column.
            -- A COD mail queued for collection keeps saying it costs gold (round-1
            -- hunt LOGI-08): queued, it read exactly like the free mails around it.
            local state = "inMailbox"
            if row.taking then
                state = "taking"
            elseif row.armed and row.cod then
                state = "toCollectCod"
            elseif row.armed then
                state = "toCollect"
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

-- The figure column: the measured worst case the table form holds
-- (UI.MoneyColumnWidth, spec 2026-09-22 section 2.3), never under the 120 it always
-- had. Read where it is used, because the legibility floor can raise the number face.
function S.detailValueWidth()
    local width = DETAIL_VALUE_WIDTH
    if type(UI.MoneyColumnWidth) == "function" then
        local ok, measured = pcall(UI.MoneyColumnWidth)
        if ok and type(measured) == "number" and measured > width then width = measured end
    end
    return width
end

-- The ONE place in this file that builds a money region for a plan row, and the
-- only place tier (ii) permits one. Every row it holds is cleared on deselection
-- rather than left standing, because a stale figure under a new selection is a lie
-- the player cannot see. Measured: its height is the title plus the rows it shows,
-- so the list above takes whatever it leaves.
local function buildDetail(parent)
    local panel = UI.Panel(parent, {})
    if panel == nil then return nil end
    -- The website's own title, single-line and truncated with its whole self in a
    -- tooltip (A8-16): a 480-byte title cannot run past the pane.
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
        -- TABLE money (the final review's production-5): the figures stack in a
        -- column, so they are spelled as a column spells them ("1g 00s 01c", never
        -- "1g 0s 1c") and their coins line up, as Crafting's pane beside this one
        -- does (spec 2026-09-22 section 9: a figure in a column takes the padded form).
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
        -- CLEARED, not merely hidden. The frame walk every price fence runs reads
        -- a region's text whether it is shown or not, and a hidden region still
        -- holding a figure is a figure this surface is still rendering. Hidden as
        -- well: a row this paint does not fill sits below the panel's measured
        -- height, and a shown region there would stand outside it.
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
        if copper ~= nil and slot < #panel.rows then
            slot = slot + 1
            local target = panel.rows[slot]
            local text = FIELD_TEXT[fields[i].label]
            if target.name and text then target.name:SetUntrusted(text()) end
            if target.value then target.value:SetCopper(copper) end
            if target.source then target.source:SetUntrusted(source) end
            for _, key in ipairs(DETAIL_PARTS) do call(target[key], "Show") end
        end
    end
    -- The source column as wide as its widest attribution in the language and text
    -- size on screen (never under its built width): "market value · 15 m ago" ran past
    -- 150 units at 1.4x text. The figures and the labels move left with it, so the
    -- three stay one grid.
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
            local row = panel.rows[i]
            local top = -(DETAIL_PAD + DETAIL_TITLE + (i - 1) * DETAIL_ROW)
            call(row.source, "SetWidth", sourceWidth)
            call(row.value, "SetWidth", valueWidth)
            call(row.value, "ClearAllPoints")
            call(row.value, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT", -(8 + sourceWidth + 8), top)
            call(row.name, "ClearAllPoints")
            call(row.name, "SetPoint", "TOPLEFT", panel, "TOPLEFT", 8, top)
            call(row.name, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT",
                -(8 + sourceWidth + 8 + valueWidth + 8), top)
        end
    end
    panel._shownRows = slot
    call(panel, "Show")
    return true
end

-- ── The inbox pane: building it, and repainting it ──────────────────────────
--
-- Built for the MAIL section only, because it is the only one with an inbox. Every
-- call out of it is feature-detected and contained: `MailAdapter.lua` may not be in
-- this build at all, and a pane that raised on its absence would take the whole Mail
-- section with it.

-- The measured money width (UI.MoneyColumnWidth), read where it is used: it moves
-- when the legibility floor raises the number face a step.
local function chargeWidth()
    return UI.MoneyColumnWidth and UI.MoneyColumnWidth() or 116
end

-- The pane's charge row: "You will pay", the figure (table money: the same
-- denominations in the width a table column has), and the sentence saying this
-- press IS the payment. Shown only while the mail the confirmation is about carries
-- a charge; while hidden it takes no room. The figure takes the measured width again
-- each time it paints a charge, and the sentence starts from the figure's own right
-- edge, so the two move together.
local function buildChargeRow(pane, parent)
    local row = UI.Frame(parent, { height = 18 })
    if row == nil then return nil end
    if pane.docked then
        -- THE DOCK'S CHARGE LINE reads as the last line of a receipt: who is paid on
        -- the left, the figure at the right edge, over the press that pays it. The
        -- dock's list has no room for the From column, so the payee is named here
        -- (`S.chargeWords`): a charge with no name beside it is how a scam mail gets
        -- paid. The sentence saying this press IS the payment takes two whole lines of
        -- its own under the figure, where one line beside it cut it.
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
    pane.pays = UI.TextBlock(row, {
        maxLines = 1, font = "small", color = "text.mid",
        point = { left, { "RIGHT", row, "RIGHT", 0, 0 } },
    })
    call(row, "Hide")
    return row
end

-- Clear every region the pane can leave a value in. CLEARED, not hidden: the frame
-- walk every price fence in this program runs reads a region's text whether it is
-- shown or not, so a hidden region still holding a figure is a figure this surface
-- is still rendering.
local function clearCollectCharge(pane)
    if pane.chargeLabel then pane.chargeLabel:SetUntrusted(nil) end
    if pane.charge then pane.charge:SetUntrusted(nil) end
    if pane.pays then
        pane.pays:Clear()
        -- The dock's sentence is a stack child of its own: hidden, it takes no room.
        if pane.docked then call(pane.pays, "Hide") end
    end
    if pane.chargeRow then call(pane.chargeRow, "Hide") end
end

-- The pane's result line: a state glyph and the sentence the last press earned
-- (A6-4). Its own line rather than the banner's, because the banner is repainted
-- from the lane's state on every inbox update and a refusal written there would be
-- gone before the player read it.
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
        pane.awaitingTake = true
        setCollectResult(pane, "info", ask(self, "MailCollectOutcomeText", "requested"))
        return true
    end
    local refusal = type(answer.refusal) == "table" and answer.refusal or {}
    local sentence = ask(self, "MailCollectRefusalText", refusal.reason) or refusal.sentence
    setCollectResult(pane, "danger", sentence)
    return true
end

-- The dock pane's collect foot, in the dock's 356 units, where the window's one row
-- needs about 430 at the default text size: the three queue presses flow left to
-- right in the order a player uses them, and Collect next stands at the right of the
-- line under them. MEASURED, in the language and text size on screen: a queue press
-- its line cannot hold starts the next line, and Collect next shares the last line
-- with what flowed onto it where the two fit, else takes a line of its own. Answers
-- whether the foot's height moved, for the pane's stack.
S.COLLECT_FOOT_GAP = 4
function S.layoutCollectFoot(pane)
    local row = pane.row
    if row == nil or not pane.docked then return false end
    local width = tonumber((call(row, "GetWidth"))) or 0
    if width <= 0 then width = UI.DOCK_COMPACT_CONTENT_WIDTH or 356 end
    local gap, step = S.COLLECT_FOOT_GAP, COLLECT_ROW + S.COLLECT_FOOT_GAP
    local line, x = 0, 0
    for _, press in ipairs({ pane.armAll, pane.armOne, pane.stop }) do
        local w = tonumber((call(press, "GetWidth"))) or 0
        if x > 0 and x + w > width then line, x = line + 1, 0 end
        call(press, "ClearAllPoints")
        call(press, "SetPoint", "TOPLEFT", row, "TOPLEFT", x, -line * step)
        x = x + w + gap
    end
    -- Never on the queue presses' first line: the press that takes a mail reads as
    -- the end of the foot, under the presses that only queue.
    local confirmWidth = tonumber((call(pane.confirm, "GetWidth"))) or 0
    if line == 0 or x + confirmWidth > width then line = line + 1 end
    call(pane.confirm, "ClearAllPoints")
    call(pane.confirm, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", 0, -line * step)
    local height = (line + 1) * COLLECT_ROW + line * gap
    local spec = pane.footSpec
    if spec == nil or spec.height == height then return false end
    spec.height = height
    call(row, "SetHeight", height)
    return true
end

-- `opts.dock`: the pane as the mailbox's own companion dock hosts it: no card and no
-- heading of its own (the dock's tab names it), the list in the dock's width, the
-- charge as a line of its own with its sentence under it, and the collect foot flowed
-- onto lines (`S.layoutCollectFoot`). The lane, the words and every press are the
-- window pane's own.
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
    end

    -- THE COST SENTENCE, always in the tree and never conditional: the granularity
    -- this lane ships (one press, one whole mail) is the fact a player has to know
    -- BEFORE the first press, not after the fiftieth. It is the adapter's own
    -- sentence, resolved at call time like every other label here.
    pane.cost = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    if pane.cost then
        pane.cost:SetResolver(function() return ask(self, "MailCollectCostText") end)
    end

    -- The lane's own state (shut, empty, queued, the refusal a prepare answered).
    pane.banner = UI.TextBlock(host, { maxLines = 2, font = "body", color = "text.mid" })

    -- The last press's own answer, glyph first: never hue alone.
    pane.result = UI.Frame(host, { height = 16 })
    if pane.result then
        pane.result.glyph = UI.Badge(pane.result, { width = 16, state = "muted",
            point = { "LEFT", pane.result, "LEFT", 0, 0 } })
        pane.result.text = UI.TextBlock(pane.result, {
            maxLines = 1, font = "small", color = "text.hi",
            point = { { "LEFT", pane.result, "LEFT", 18, 0 },
                { "RIGHT", pane.result, "RIGHT", 0, 0 } },
        })
        call(pane.result, "Hide")
    end

    -- The pane's stack fills with this list and hands it its size.
    pane.list = UI.List(host, {
        height = INBOX_LIST_MIN,
        -- A mailbox with nothing to list says why INSIDE the list, as a designed
        -- state centred in its body (logistics-2): shut, empty, still being read, or
        -- out of the addon's reach. The words follow the lane's state, read at paint time
        -- (`pane.inboxState`, set by `RefreshMailCollect`).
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

    -- The collect row: the three arming presses on the left and the confirm at the
    -- right, one row in the action bar's own register; two lines or more in the dock,
    -- which is too narrow for one (`S.layoutCollectFoot` places them and states the
    -- height).
    local footHeight = docked and (2 * COLLECT_ROW + S.COLLECT_FOOT_GAP) or COLLECT_ROW
    local row = UI.Frame(host, { height = footHeight })
    pane.row = row

    -- The three arming controls, each with its own OnClick and each performing
    -- exactly one bounded thing. None of them takes a mail: arming is bookkeeping,
    -- and the only control that empties anything is the confirm below. Their words say
    -- so (logistics-6): "Queue all" and "Clear queue", never "Collect all" over a press
    -- that collected nothing, each press as wide as its own caption in the language on
    -- screen.
    pane.armAll = UI.Button(row or pane, {
        kind = "secondary", width = PRESS_WIDTH.armAll, height = COLLECT_ROW - 2,
        fit = true, minWidth = PRESS_WIDTH.stop,
        key = "LOGISTICS_COLLECT_ALL", fallback = "Queue all",
        point = { "LEFT", row or pane, "LEFT", 0, 0 },
        onClick = function()
            ask(self, "MailCollectArmAll")
            setCollectResult(pane, nil, nil)
            repaint()
        end,
    })
    pane.armOne = UI.Button(row or pane, {
        kind = "secondary", width = PRESS_WIDTH.armOne, height = COLLECT_ROW - 2,
        fit = true, minWidth = PRESS_WIDTH.stop,
        key = "LOGISTICS_COLLECT_THIS", fallback = "Queue this one",
        point = { "LEFT", pane.armAll or row, pane.armAll and "RIGHT" or "LEFT", 4, 0 },
        onClick = function()
            if pane.focus ~= nil then ask(self, "MailCollectArm", pane.focus) end
            setCollectResult(pane, nil, nil)
            repaint()
        end,
    })
    pane.stop = UI.Button(row or pane, {
        kind = "ghost", width = PRESS_WIDTH.stop, height = COLLECT_ROW - 2,
        fit = true, minWidth = PRESS_WIDTH.stop,
        key = "LOGISTICS_COLLECT_STOP", fallback = "Clear queue",
        point = { "LEFT", pane.armOne or row, pane.armOne and "RIGHT" or "LEFT", 4, 0 },
        onClick = function()
            ask(self, "MailCollectStop")
            pane.focus = nil
            setCollectResult(pane, nil, nil)
            repaint()
        end,
    })

    -- THE CONFIRM. Built with NO OnClick of its own: `BBB:MailCollectBindCommit`
    -- sets the script, which is the adapter owning what the press DOES while this
    -- file owns only the button's look and when it is armed. Re-bound on every
    -- repaint against the record `MailCollectPrepare` froze, so a press can only
    -- ever act on the facts the player is looking at.
    pane.confirm = UI.Button(row or pane, {
        kind = "primary", width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        height = COLLECT_ROW - 2,
        key = "LOGISTICS_COLLECT_NEXT", fallback = "Collect next",
        point = { "RIGHT", row or pane, "RIGHT", 0, 0 },
    })

    if pane.stack then
        if pane.heading then pane.stack:Add(pane.heading, { height = 18 }) end
        pane.stack:Add(pane.cost, { measure = true })
        pane.stack:Add(pane.banner, { measure = true })
        pane.stack:Add(pane.result, { height = 16 })
        pane.stack:Add(pane.list, { fill = true,
            min = docked and (22 + 2 * 20) or INBOX_LIST_MIN })
        pane.stack:Add(pane.chargeRow, { height = 18 })
        if docked and pane.pays then pane.stack:Add(pane.pays, { measure = true }) end
        -- The foot's height is its own to state (`S.layoutCollectFoot`): the stack
        -- reads this table again on every reflow.
        pane.footSpec = { height = footHeight }
        pane.stack:Add(row, pane.footSpec)
    end
    if docked then
        S.layoutCollectFoot(pane)
        -- The presses are as wide as their words, so a new text size moves them.
        function pane:OnThemeChanged(kind)
            if kind ~= nil and kind ~= "scale" then return end
            if S.layoutCollectFoot(self) and self.stack then self.stack:Reflow() end
        end
        if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(pane) end
    end

    -- What the pane needs besides its list, for the section's split.
    function pane:FixedHeight()
        local h, parts = 2 * COLLECT_PAD, 0
        for _, part in ipairs({ self.heading, self.cost, self.banner, self.result,
            self.chargeRow, self.row }) do
            if part ~= nil and call(part, "IsShown") ~= false then
                local height = 0
                if part == self.heading then height = 18
                elseif part == self.result then height = 16
                elseif part == self.chargeRow then height = 18
                elseif part == self.row then height = COLLECT_ROW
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
--
-- The other half of the mail ladder, and without it that ladder only went down.
-- `MailAdapter.lua` persists `guided_manual` the first time a client refuses its
-- `SendMail` — per flavor, across every later reload — and nothing shipped could
-- undo it, so one refusal (another addon's taint can cause one, and a client patch
-- can fix one) took the addon's send away for good.
--
-- WHY NOT `UI.TryMechanismRow`. That row is the same affordance one level up, and
-- it reads `UI.MechanismCandidate(family)` — the REGISTRY's mechanism, which for
-- mail stays `insecure-call` through this degrade on purpose: attaching is a
-- different protection class from sending, so the family keeps arming and the
-- ladder step lives inside the adapter instead. The registry row therefore has
-- nothing to offer here, and the press belongs in the section that works mail — as
-- the send bar's SECONDARY press.
--
-- IT IS NOT A CONFIRMATION, and deliberately not a `UI.ConfirmButton`: nothing
-- economic happens when it is pressed. It records which call the NEXT send is
-- allowed to make, and that send is still its own player press after its own live
-- revalidation. No event and no timer reaches it.
--
-- OFF THE BAR rather than reasoned when there is nothing to retry, which is
-- `UI.TryMechanismRow`'s own rule for its own press: a control that stayed on
-- screen after the mode was restored would be a press that does nothing.
local function paintSendRetry(self)
    local view = views.mail
    local press = view and view.sendRetry or nil
    if press == nil then return false end
    -- The ADAPTER's single answer to "is there anything to retry", never a
    -- condition spelled again here: it is false on a fresh client and false on a
    -- latched one, where the addon cannot read the attachments at all.
    local offered = ask(self, "MailSendTryAgainOffered") == true
    local bar = view.bar
    if offered then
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

-- ONE reading of the collection lane, shared by every pane a repaint paints: the
-- window's pane and the mailbox dock's are two views of one lane, and each walk of
-- the inbox is up to a hundred header reads.
function S.collectReading(self)
    local rows = ask(self, "MailCollectRows")
    local capable = type(rows) == "table"
    return { rows = capable and rows or {}, state = ask(self, "MailCollectState"),
        capable = capable }
end

-- Paint ONE inbox pane from `reading`. The pane's own focus, result line and charge
-- are its own; the queue is the lane's, so two panes on screen show one queue.
function S.paintCollect(self, pane, reading)
    local rows, state, capable = reading.rows, reading.state, reading.capable

    -- The focus survives only while its row does: a mail that was taken, returned or
    -- renumbered away is not a row this pane can act on.
    if pane.focus ~= nil then
        local held = nil
        for _, row in ipairs(rows) do
            if row.id == pane.focus then held = row break end
        end
        if held == nil then pane.focus = nil end
    end

    local armed = 0
    for _, row in ipairs(rows) do
        if row.armed then armed = armed + 1 end
    end

    -- What the inbox list says when it lists nothing (its empty state, drawn in its
    -- own body): shut, empty, or out of the addon's reach. `idle` with no rows is the
    -- lane's own word for both "the mailbox is shut" and "it is open and empty", and
    -- the two read differently to a player; the client's own frame tells them apart.
    -- Set BEFORE the list is handed its rows, since that hand-over paints its state.
    local inboxState = nil
    if not capable then
        inboxState = "unsupported"
    elseif #rows == 0 then
        local frame = _G.MailFrame
        local open = false
        if type(frame) == "table" and type(frame.IsShown) == "function" then
            local ok, shown = pcall(frame.IsShown, frame)
            open = ok and shown and true or false
        end
        local idle = type(state) ~= "table" or state.state == "idle"
        if open and S.mailVisit == false then
            -- THE MAILBOX HAS NOT ANSWERED YET. A read between MAIL_SHOW and the first
            -- MAIL_INBOX_UPDATE reports no mail whether the mailbox is empty or only
            -- unanswered (the capability matrix's vouching signal), and the dock opens
            -- on exactly that edge: it said "Mailbox empty" over a full mailbox for the
            -- moment before the list arrived, on every visit. The list says it is
            -- reading instead: one line in its own body, as it says shut or empty.
            inboxState = "reading"
        else
            inboxState = (idle and not open) and "shut" or "empty"
        end
    end
    pane.inboxState = inboxState

    if pane.provider and pane.list then
        pane.provider:Fill(rows)
        pane.list:SetProvider(pane.provider)
        -- A mailbox listing nothing is a designed state, not a table: no From / What /
        -- State heads over an empty body, and the state centred in the card rather
        -- than in its top corner (the review of logistics-2). UI.List does both for
        -- every list now (its state view is centred, and it hides the heads while
        -- the view stands), so the pane asks nothing of its own; the heads come back
        -- with the first mail, and the pane itself stays (A6-1).
        -- The highlight follows the focus: a focus that went with its row takes the
        -- highlight with it rather than leaving it on whatever took that slot.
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
    -- sentence below it.
    local prepared, refusal = nil, nil
    if capable and armed > 0 then
        -- THE FOCUS CHOOSES AMONG THE ARMED ROWS; it does not decide whether there
        -- is a confirmation at all. Selection is a focus and never an arm, so a
        -- player who presses "Collect all" and then clicks the COD row to read it
        -- has queued N mails and un-queued nothing.
        local target = nil
        if pane.focus ~= nil then
            for _, row in ipairs(rows) do
                if row.id == pane.focus and row.armed then target = row.id break end
            end
        end
        if target == nil then
            for _, row in ipairs(rows) do
                if row.armed then target = row.id break end
            end
        end
        if target ~= nil then
            prepared, refusal = ask(self, "MailCollectPrepare", target)
        end
    end
    -- The lane's OWN sentence for its own word, never the word itself: a surface
    -- that rendered `take_stalled` is a surface nobody proof-read. A token outside
    -- the closed set resolves to nil and the banner falls back to its state line.
    local refusalText = nil
    if prepared == nil and refusal ~= nil then
        refusalText = ask(self, "MailCollectRefusalText", refusal)
    end

    if pane.banner then
        local text
        if refusalText ~= nil then
            text = refusalText
        elseif armed > 0 then
            text = COLLECT_TEXT.armed(armed)
        else
            -- A mailbox with nothing listed says so in its list, once.
            text = nil
        end
        say(pane.banner, text)
    end
    -- The collect row stands only over mail it can act on: away from the mailbox (or
    -- at an empty one) its four presses could only ever be grey, and they read as a
    -- broken tool (logistics-2). The pane itself never hides (A6-1).
    if pane.row ~= nil then call(pane.row, (capable and #rows > 0) and "Show" or "Hide") end
    -- The cost sentence is the adapter's, re-resolved on every paint; it is only ever
    -- missing where the lane itself is.
    if pane.cost then
        pane.cost:Refresh()
        showIfSaid(pane.cost)
    end

    -- The three arming controls follow the lane's own capability, and each says why
    -- when it is closed rather than greying in silence.
    if pane.armAll then
        if capable and #rows > 0 then
            pane.armAll:SetReason(nil)
        else
            pane.armAll:SetReason("LOGISTICS_COLLECT_EMPTY", "Your mailbox is empty.")
        end
    end
    if pane.armOne then
        if capable and pane.focus ~= nil then
            pane.armOne:SetReason(nil)
        else
            pane.armOne:SetReason("LOGISTICS_COLLECT_PICK_ROW",
                "Pick a mail in the list first.")
        end
    end
    if pane.stop then
        if armed > 0 then
            pane.stop:SetReason(nil)
        else
            pane.stop:SetReason("LOGISTICS_COLLECT_NOTHING_ARMED",
                "Queue a mail first: nothing is waiting on a confirmation.")
        end
    end

    -- The confirmation, and the one figure this lane renders. `MailCollectPrepare`
    -- froze the facts the press is about, above; `MailCollectBindCommit` is what
    -- makes the press reach the adapter, and this file never sets that script
    -- itself. The charge is CLEARED first, so a figure from the previous prepared
    -- mail can never stand under a new one.
    clearCollectCharge(pane)
    if pane.confirm then
        if type(prepared) == "table"
            and ask(self, "MailCollectBindCommit", pane.confirm, {
                prepared = prepared,
                onResult = function(answer)
                    renderCollectResult(self, pane, answer)
                    pane.repaint()
                end,
            }) == true then
            pane.confirm:SetReason(nil)
            local confirm = prepared.confirm
            local cod = type(confirm) == "table" and tonumber(confirm.codCopper) or nil
            if cod ~= nil and cod > 0 then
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
            end
        else
            -- The banner above already carries the lane's own refusal sentence where
            -- there was one; the control says only that there is nothing to confirm,
            -- which is a fact about the control rather than about the mailbox.
            pane.confirm:SetReason("LOGISTICS_COLLECT_NOTHING_ARMED",
                "Queue a mail first: nothing is waiting on a confirmation.")
        end
    end

    -- A take the last press put with the mailbox, settled now: the lane's own
    -- outcome sentence replaces "collecting" on the pane's result line.
    if pane.awaitingTake and type(state) == "table" and state.inFlight ~= true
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
    if pane.docked then S.layoutCollectFoot(pane) end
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
                -- The character's own count where the client holds fewer than it has
                -- (round-1 hunt LOGI-09): the rest arrive as mails are collected.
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
--
-- UI/AHDock.lua mounts this beside the mailbox (`UI.MailDock`, on MAIL_SHOW): the
-- inbox pane itself, so the player collects where the mail is without opening the
-- BootyBayBroker window. It is the window pane's own build and its own paint over the
-- same lane: every press is the same adapter binding, one press takes one whole mail,
-- and the one figure it can show is the charge on the mail the press is about. It
-- reads no price and names no task list.

-- Repaint after a press in the dock, or a mailbox event while it shows: the dock's
-- pane, and the window's with it only while a player can see that one too (off
-- screen it is marked, and repaints with its section when it shows).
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
        pane.focus, pane.awaitingTake = nil, nil
        clearCollectCharge(pane)
        setCollectResult(pane, nil, nil)
    end)
    S.refreshMailDock(self)
    return true
end

-- THE VISIT'S VOUCH: whether the mailbox has answered since it opened. nil where no
-- visit has been seen (and wherever this watch could not be armed), false between
-- MAIL_SHOW and the first MAIL_INBOX_UPDATE, true after it. Three events on a frame
-- of its own, armed when the dock surface is published, which is before the dock
-- wires its own MAIL_SHOW: the dock's first paint on a visit already reads `false`.
-- It sets one flag and paints nothing; the repaint is the observer's (`observeFn`).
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
        elseif event == "MAIL_CLOSED" then
            S.mailVisit = nil
        elseif S.mailVisit == false then
            -- Only inside a visit: the update also fires for mail arriving far from
            -- any mailbox, where the inbox answers nothing.
            S.mailVisit = true
        end
    end)
    for _, event in ipairs({ "MAIL_SHOW", "MAIL_INBOX_UPDATE", "MAIL_CLOSED" }) do
        pcall(frame.RegisterEvent, frame, event)
    end
    S.mailVisitFrame = frame
end

--- The mailbox dock's surface entry (UI/AHDock.lua's `Dock:AddSurface` contract), in
--- the shape `BBB:VendorDockSurface` and `BBB:WarehouseDockSurface` answer. nil under
--- this file's own kill switch, where the lane arms nothing and a dock of presses
--- that all refuse would be a broken tool beside the mailbox.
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

--- The inbox pane's frames, for a sibling surface and for the frame walk.
function BBB:MailCollectPaneFrame()
    local view = views.mail
    return view and view.collect or nil
end

-- ── Receipts ────────────────────────────────────────────────────────────────
--
-- `task_shown` is this surface's own obligation (00-program.md section 2.2: the
-- event is emitted by "each surface story"), deduped per plan so a re-paint of a
-- section the player is scrolling does not mint a receipt per frame.
--
-- The FAMILY-WIDE facts — `adapter_disabled` and `adapter_unsupported` — carry
-- `family` so the receipts collector's own dedupe folds them to one row per
-- generation (ES-WIRE-23 D-2). A per-TASK refusal deliberately omits it, because
-- the site keeps the task.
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

-- The row's state word for the list's state column, and the reason it carries (a
-- `S.rowReason` id, or nil). `view` is optional: where given, the stack a Move all run
-- is moving now reads "In progress" (`view.runKey`), and a selected row whose prepare
-- refused it with a word no press clears reads "Blocked" (`view.refused`), the
-- refusal the bar under it is saying. Only the one prepare the bar already ran is
-- read: no row is prepared for its badge (spec section 7).
local function rowStateOf(self, row, sequence, view)
    local item = soleItem(row)
    local skipped = false
    if type(row.itemKeys) == "table" then
        for i = 1, #row.itemKeys do
            if self:LogisticsIgnored(row.itemKeys[i]) then skipped = true break end
        end
    elseif item ~= nil then
        skipped = self:LogisticsIgnored(item)
    end
    if skipped then return "skipped" end
    if self:LogisticsTicked(row.key, sequence) then return "done" end
    if view ~= nil and view.runKey ~= nil and row.key == view.runKey then return "working" end
    if row.blocked then
        if S.waiting[row.reason] then
            return "waiting", view and S.waitReason[view.sectionId] or nil
        end
        return "blocked", S.rowReason[row.reason] and row.reason or nil
    end
    local refused = view and view.refused and view.refused[row.key] or nil
    if refused ~= nil then
        return "blocked", S.rowReason[refused] and refused or nil
    end
    local progress = row.progress
    if type(progress) == "table" then
        if progress.interrupted == true then return "stopped" end
        local done, want = tonumber(progress.qty) or 0, tonumber(progress.requestedQty) or 0
        if done > 0 and done < want then return "working" end
    end
    return "ready"
end

-- The rows the task list refused for a reason other than a shut window: the count the
-- "blocked" state's banner says (`LogisticsState`, refused = blocked less closed).
function S.refusedRows(rows)
    local refused = 0
    for i = 1, #(rows or {}) do
        local row = rows[i]
        if row.blocked and not S.waiting[row.reason] then refused = refused + 1 end
    end
    return refused
end

-- What a section's nav badge counts, from ONE walk of its rows: the state, how many
-- rows the list reads Blocked, how many a press can work now (ready, part-done or
-- stopped part-way: the rows `nextRow` moves on to), and how many there are. The
-- state is nil outside the four that leave a workable list on screen, where the
-- section's own banner or state view already says why there is nothing to count.
-- "not-verified" is one of the four: it is the shipped default on every flavor (no
-- evidence cell ships true), a diagnostic on the try press's hover and never a lock,
-- and a badge that skipped it was a badge no player's client ever drew.
--
-- EACH ROW AS THE LIST READS IT (`rowStateOf` with the section's own view): the task
-- list and the host windows, which need no frame and answer for a section never
-- opened, and the one refusal the bar read for the selected row (`view.refused`), so
-- "+ 1" never stands in the sidebar beside a list whose one row reads Blocked. That
-- refusal goes with the selection, and the badge is re-read when it does
-- (`S.noteRefusal`, and the section's own leaving edge).
function S.badgeReading(self, sectionId)
    local rows = self:LogisticsRows(sectionId)
    local state = self:LogisticsState(sectionId, rows)
    if state ~= "blocked" and state ~= "ready" and state ~= "in-flight"
        and state ~= "not-verified" then
        return nil
    end
    local sequence = self:LogisticsPlanSequence()
    local view = views[sectionId]
    local blocked, ready = 0, 0
    for i = 1, #rows do
        local word = rowStateOf(self, rows[i], sequence, view)
        if word == "blocked" then
            blocked = blocked + 1
        elseif word == "ready" or word == "working" or word == "stopped" then
            ready = ready + 1
        end
    end
    return state, blocked, ready, #rows
end

-- The adapter's own sentence for its own refusal word, never the word itself.
local REFUSAL_TEXT_METHOD = {
    move = "MoveRefusalText", mail = "MailSendRefusalText",
    vendor_buy = "VendorRefusalText", vendor_sell = "VendorRefusalText",
    destroy = "DestroyRefusalText",
}

local function refusalSentence(self, family, word)
    if type(word) ~= "string" then return nil end
    local text = ask(self, REFUSAL_TEXT_METHOD[family] or "", word)
    if type(text) == "string" and text ~= "" then return text end
    -- The registry's closed arm-refusal words (the mail arm answers in them).
    text = ask(self, "ActionArmRefusalText", word)
    if type(text) == "string" and text ~= "" then return text end
    return ask(self, "LogisticsBlockedText", word)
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

-- The bar's context line for a row: its item, its count and a words-only note. The
-- selected row's figures are the detail pane's, and the line carries none of them —
-- save the one the destroy family owes before the click: a raised confirm class
-- names the stack's value and expected gain, from that same row's own leaves.
--
-- A vendor PURCHASE counts the lot its press buys, which a merchant's per-purchase
-- ceiling can make smaller than the task, and its note says how many the task still
-- wants: a bar that kept the task's own quantity after the first lot read as if
-- nothing had been bought. It is also the one row that names money on the line: the
-- merchant's own live price for one and for the lot, read by the prepare this paint
-- armed the press with — the current response for the in-flight action (section
-- 4.2). A buy task need not carry an expected price, and with only the plan's cap on
-- screen the press paid a figure nobody was shown; the click revalidates against
-- exactly these two (`factsDiff`), and a refused row shows neither.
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

-- The mechanism this surface builds for a family: the shell's own answer, as it
-- stands. This surface builds NO secure forward (`test_source_guards_logistics` bars
-- one from a logistics file, and no adapter publishes the attributes one would need),
-- and the shell never hands it one: no family the registry declares names a forward
-- as its rung, and both the registry and the shell read a stored forward as no record
-- at all. So the answer is the adapter's own click or guided manual, and a refusal
-- degrades the click back to guided manual through the ladder every family uses.
local function effectiveMechanism(family)
    local mechanism = "player-executes"
    if type(UI.ConfirmMechanism) == "function" then
        local ok, answer = pcall(UI.ConfirmMechanism, family)
        if ok and type(answer) == "string" then mechanism = answer end
    end
    return mechanism
end

-- The guided families whose finish this surface OBSERVES: the player acts in the
-- game's own window, and the family's bag-diff reader against a baseline taken while
-- the row was selected says when it happened, with the settle that records it.
--
-- `arm` is the family's own guided hand-off (the vendor purchase's and the destroy's),
-- which decides what the player's action for THIS task could have caused: a purchase
-- counts only at a merchant offering the item with no other item source open, a
-- destroy only after the player's own cast of its spell. The surface arms it when it
-- hands the row over, renews it on every paint, drops a reading the adapter marks
-- `discard`, and observes nothing off screen. Before it, one reading per selected
-- row stood forever and every section read it on every event: Linen taken out of the
-- bank completed a purchase, and herbs moved to the bank completed a mill.
local GUIDED_OBSERVE = {
    move = { observe = "MoveObserve", settle = "MoveSettleOutcome" },
    destroy = { observe = "DestroyObserve", settle = "DestroySettleOutcome",
        arm = "DestroyGuidedArm" },
    vendor_buy = { observe = "VendorBuyObserve", settle = "VendorBuySettle",
        arm = "VendorBuyGuidedArm" },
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
        -- A guided row's "let the addon try the button" goes with it: beside a row
        -- that cannot be worked at all ("this version never sends gold", "the game
        -- offers no way to do that from a button") it offered a fix no button makes
        -- (round-1 hunt LOGI-15). The next row the press arms shows it again.
        call(primary.tryMechanism, "Hide")
    end
    if view.bar ~= nil then
        -- A fight says its own sentence ("this comes back when the fight ends"): the
        -- refusal's "not while you are in combat" under "In combat" said it twice.
        if kind == "combat" then sentenceFn = nil end
        view.bar:SetState(kind or "disarmed",
            { becauseResolver = sentenceFn, titleResolver = titleFn })
    end
end

-- The title a stand-down for `word` wears on `sectionId`'s bar: the shut window's own
-- name for a window to open; else the kind's own (nil).
function S.stoppedTitle(sectionId, word)
    if S.waiting[word] then return S.closedTitle[sectionId] end
    return nil
end

-- The kind a stand-down for `word` takes on the bar. A plain stand-down over a row
-- the list reads as blocked is the bar's own "blocked" kind: the row badge's amber
-- "!" and its word "Blocked", so the row and the bar under it say one state in one
-- glyph and one hue. Borrowing only the word over `disarmed`'s muted "-" put the
-- one state in two (the final review's production-3; the review of logistics-3 had
-- "! Blocked" over "Not done"). A window to open keeps its own kind.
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
        view.stop = { family = family, word = word }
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
        if stop == nil or stop.word == nil then return end
        local word = stop.word
        local sentence = refusalSentence(self, stop.family, word)
        if DIFF_WORDS[word] ~= nil then
            -- A difference: the review stands, under the adapter's own sentence.
            if view.bar ~= nil and sentence ~= nil then
                view.bar:SetState("review", { becauseResolver = function() return sentence end })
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
        elseif flight.family == "vendor_buy" then ask(self, "VendorBuySettle", flight.prepared)
        elseif flight.family == "destroy" then ask(self, "DestroySettleOutcome", flight.prepared)
        end
    end
end

-- WHERE "NOBODY HAS CONFIRMED THIS YET" IS SAID. The shipped default is the
-- not-verified state on every flavor and family, and the banner said it over every
-- list as the section's headline. It belongs with the press it is about: the guided
-- row's try press ("Enable Send next"), whose hover already says what a refusing game
-- answers. This hook runs after the row's own (the bar attaches that one when the
-- press is mounted) and draws the same caption and warning with the fact as its
-- reason line, only while the family's evidence is not in. Once per press.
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

-- The "skip always" press and its undo, on the bar's far left.
local function skipPresses(self, view, row)
    local item = soleItem(row)
    if item == nil then return {} end
    if self:LogisticsIgnored(item) then
        return { fitPress(view.unskip) }
    end
    return { fitPress(view.skip) }
end

-- What the bar's one prepare said about the selected row, kept for its badge
-- (logistics-3): a refusal no press clears ("this version never sends gold") reads
-- "Blocked" on the row the bar is saying it under, where the list's own reading still
-- said "Ready". `word` nil clears it (the row prepared cleanly). The row's cell
-- follows at once, through one cache write and a rebind of what is on screen: no
-- refill, and no prepare for any row the player did not select.
--
-- ONLY THE SELECTED ROW'S (the review of logistics-3): the badge shows the one
-- prepare the bar is showing. A refusal kept on a row the player moved off outlived
-- what caused it (bag space, funds, a stack moved) until that row was selected again,
-- so every other row's goes, and `row` nil (nothing selected) drops them all.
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

local function paintBar(self, view, row, sequence)
    local bar = view.bar
    if bar == nil then return end
    if view.sectionId == "warehouse" and standDownRun ~= nil then standDownRun(view) end
    -- A press with the game stays mounted, whatever row the player looks at now: a
    -- remount would disarm it inside its own observation window (the pending buy a
    -- click on a sell row would otherwise stand down).
    if inFlight(bar:Primary()) then return end
    local family = familyOf(view.sectionId, row)
    local primary = mountPrimary(self, view, family)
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
        -- No row, no press: the guided row's "try the button" over nothing would be
        -- an affordance with no subject. The next selection mounts it again.
        bar:SetPrimary(nil)
        return
    end
    local rowChanged = view.armedKey ~= row.key
    view.armedKey = row.key
    if rowChanged then
        -- A row the list moved on to after the player finished the last one keeps
        -- the sentence that said so ("this list moves on"); any other change of row
        -- starts clean.
        if view.carrySaid and view.said ~= nil then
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
            standDown(view, primary, "done", BAR_TEXT.doneRow)
        end
        return
    end

    if row.blocked then
        dropHandoff()
        bar:SetContext(contextFor(self, view, row, nil, family))
        local kind = S.stoppedKind(row.reason, REFUSAL_KIND[row.reason] or "disarmed")
        standDown(view, primary, kind, function()
            return self:LogisticsBlockedText(row.reason)
        end, S.stoppedTitle(view.sectionId, row.reason))
        return
    end

    -- A send still open — staged and waiting on the mailbox's own Send, behind the
    -- game's transfer confirmation, or with the server — leaves nothing to press until
    -- its window closes: the press that started it has settled, the send has not.
    if family == "mail" then
        local sending = ask(self, "MailSendState")
        if type(sending) == "table" and sending.inFlight then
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
    -- the bags the sale already emptied.
    local prepared, word
    if family == "vendor_sell" then
        local held = view.sellHeld
        if held == nil or held.taskUid ~= row.taskUid or held.recorded then
            view.sellHeld = nil
            prepared, word = prepareFor(self, family, row.taskUid)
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
            prepared, word = prepareFor(self, family, row.taskUid)
            view.destroyPrep = { taskUid = row.taskUid, prepared = prepared, word = word }
            view.destroyStale = nil
        else
            prepared, word = cached.prepared, cached.word
        end
    else
        prepared, word = prepareFor(self, family, row.taskUid, row.localKey)
    end
    bar:SetContext(contextFor(self, view, row, prepared, family))

    if prepared == nil then
        dropHandoff()
        local sentence = refusalSentence(self, family, word)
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
            end })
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
        end })
        -- The reading the player's own drag, cast or purchase is measured against,
        -- taken while the row is selected and held until the bags say it happened:
        -- a repaint after the player acted would read the bags they already moved.
        -- A family with a hand-off of its own arms it here, and every paint after
        -- renews it through the adapter, which carries the standing reading onto this
        -- paint's record, keeps one whose bags moved for the observation, and arms
        -- nothing out of its context.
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
        end })
        return
    end
    if view.said ~= nil and view.said.taskUid == rowIdent(row) then
        bar:SetState(view.said.kind, { becauseResolver = view.said.because })
    end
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

local function coveredNote()
    if coveredPlanMoves <= 0 then return nil end
    if coveredPlanMoves == 1 then
        return BBB.FormatLabel("LOGISTICS_NOTE_COVERED_ONE",
            "%d task-list move is left to your own rule for that item.", coveredPlanMoves)
    end
    return BBB.FormatLabel("LOGISTICS_NOTE_COVERED_MANY",
        "%d task-list moves are left to your own rules for those items.", coveredPlanMoves)
end

-- What the last sync saw of the selected move's two ends (or, with nothing selected,
-- how many moves it could not work out), from the plan's own coverage block.
local function coverageNote(self, row)
    local sections = self:LogisticsPlanSections()
    if type(sections) ~= "table" then return nil end
    -- Only the sections whose scope takes THIS character in. One device's plan
    -- carries a section for every realm, alt and game version the account plays, and
    -- an alt's refusals or bank coverage on another realm are not this character's.
    -- The predicate is the loop check's (MoveAdapter.lua's `MoveSectionTakesUs`); a
    -- section it cannot place is kept, as the loop check keeps one.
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

-- The note under the Warehouse list: the coverage the plan reports, and — whether or
-- not a plan carries a coverage block — the plan moves left to the player's own rules.
-- The covered count used to be said only where the plan carried no block, so a plan
-- with one never said which of its moves the rules had taken over.
local function noteFor(self, row)
    local own, covered = coverageNote(self, row), coveredNote()
    if own ~= nil and covered ~= nil then
        return BBB.FormatLabel("LOGISTICS_META_JOIN", "%s · %s", own, covered)
    end
    return own or covered
end

-- ── The Warehouse's one press ───────────────────────────────────────────────
--
-- While the move family is on its own click, the Warehouse bar's primary is the
-- press that works through the WHOLE list (Warehouse.lua's `WarehouseRunPress`, over
-- MoveAdapter.lua's run): one press, each next stack on the last one's settle, and a
-- stop on any change. The selected row keeps its skip press. The per-row press this
-- replaced is what a family the client refused falls back to, as guided rows.
local function paintRun(self, view, row, runSteps)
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
        { bannerSaysBank = true })
end

-- The run's own Stop steps aside when the family is guided again.
standDownRun = function(view)
    local press = view.runPress
    if press == nil or view.bar == nil then return end
    if view.bar:Secondary() == press.stop then view.bar:SetSecondary(nil) end
    call(press.stop, "Hide")
end

-- ── Painting a section ──────────────────────────────────────────────────────

-- The Mail section's split: the plan rows take what they need of what the title,
-- the banner, the send detail and the bar leave (logistics-2: one row in a
-- 45%-tall table was a well of nothing), never under two rows and never past 45%
-- while the inbox lists mail; the inbox pane takes the rest, its list never under
-- one row (three while it shows its own empty state), its own lines always whole.
S.INBOX_STATE_MIN = 22 + 3 * 20
-- The inset a list keeps around its state view (UI/List.lua `placeStateView`).
S.STATE_PAD = 8

local function mailSplit(view, height)
    local spec = view.planSpec
    if spec == nil or type(height) ~= "number" or height <= 0 then return end
    local used = TITLE_HEIGHT
    for _, child in ipairs({ view.banner, view.detail, view.bar }) do
        if child ~= nil and call(child, "IsShown") ~= false then
            local h = type(child.ContentHeight) == "function" and child:ContentHeight() or 0
            if h > 0 then used = used + h + SECTION_GAP end
        end
    end
    local pane = view.collect
    local paneFixed = pane ~= nil and type(pane.FixedHeight) == "function"
        and pane:FixedHeight() or 0
    -- The plan list and the pane, and the two gaps around them.
    local rest = height - used - 2 * SECTION_GAP
    local lists = rest - paneFixed
    local inboxEmpty = pane ~= nil and pane.inboxState ~= nil
    local inboxMin = inboxEmpty and S.INBOX_STATE_MIN or INBOX_LIST_MIN
    -- What the plan's rows need: the header, each row, and the card's edge.
    local list = view.list
    local rowHeight = list and tonumber(list._rowHeight) or 20
    local headerHeight = list and tonumber(list._headerHeight) or 22
    local count = view.provider and view.provider:count() or 0
    local need = headerHeight + math.max(2, count) * rowHeight + 2
    -- A plan list showing a state of its own (a search that matched nothing, with its
    -- Clear search press) needs that state's whole height: two rows' worth cut it.
    local said = list and list.stateView or nil
    if count == 0 and said ~= nil and call(said, "IsShown") ~= false
        and type(said.ContentHeight) == "function" then
        need = math.max(need, (tonumber(said:ContentHeight()) or 0) + 2 * S.STATE_PAD + 2)
    end
    local cap = inboxEmpty and (lists - inboxMin) or math.floor(lists * 0.45)
    local plan = math.min(need, cap)
    if plan < MAIL_LIST_MIN then plan = MAIL_LIST_MIN end
    if lists - plan < INBOX_LIST_MIN then plan = math.max(MAIL_LIST_MIN, lists - INBOX_LIST_MIN) end
    spec.height = plan
    if view.inboxSpec ~= nil then view.inboxSpec.min = paneFixed + INBOX_LIST_MIN end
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

-- THE MAIL SECTION'S SEARCH BOX GOES WITH ITS TASK LIST (the final review's
-- production-1). The box hangs off the title row, not off the list, so a state that
-- hid the plan half left it standing: "Search, or shift-click an item link" beside
-- "100 in your mailbox", over an inbox it never filters (the inbox list has no
-- search). Shown only while the task list is on screen and filterable; the count
-- line runs to the box while it stands and to the row's own end while it does not.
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

--- Repaint one section from the plan as it reads RIGHT NOW. Safe to call on any
--- build: a section the player has never opened has no view and answers false.
function BBB:RefreshLogisticsSection(sectionId)
    local view = views[sectionId]
    if view == nil or view.container == nil then return false end
    view.dirty = false

    -- The lazy families knock on their registry doors first, so a fresh session's
    -- rows read the adapters that ship rather than `adapter_unsupported` (A6-14).
    ask(self, "EnsureActionAdapters")

    -- ONE walk per paint: the rows are read once and handed to the state, to the
    -- provider, to the meta line and to the receipts. Reading a row calls the plan
    -- choke, so four readers would be four times the login paint's cost.
    local rows = self:LogisticsRows(sectionId) or {}
    local state, detail, total = self:LogisticsState(sectionId, rows)
    view.state = state
    local snapshot = planSnapshot(self)
    local sequence = snapshot and snapshot.planSequence or nil
    local tabbed = TABBED[sectionId]
    if tabbed then
        resolveTab(self, view, rows)
        applyTab(view)
    end

    -- A ready section says nothing, and its banner takes no room — except the
    -- Warehouse's own banner, which tells a player with rules what their list wants.
    -- The Warehouse's run steps, built from THIS paint's rows at most once and
    -- shared by the banner's count and the press: the same list both say, and one
    -- walk rather than two fresh reads of the whole merge.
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
        own = S.mailPlanNone()
    end
    -- A tabbed section says a state that replaces its list in the plan pane's own
    -- state view, where the list stood (`S.paintPlanState`), and nowhere else.
    if tabbed and STATE_VARIANT[state] ~= nil then own = false end
    -- The section's headline says what the player can act on. Two states have
    -- nothing to say there: a ready list, and the shipped default's "nobody has
    -- confirmed this yet", which is the bar's hover (`S.notVerifiedHover`) rather than
    -- a line over every list on every flavor.
    local quiet = state == "ready" or state == "not-verified"
    -- THE SHIPPED DEFAULT STILL HEADLINES ITS BLOCKED ROWS. Every evidence cell ships
    -- false, so a real client's section reads "not-verified" ahead of "blocked", and
    -- the count of rows that cannot start ("1 of 3 rows ...") was said only where a
    -- family was verified, which is the harness's pictures and no player's client. A
    -- view-only reading: the state, and the receipts it writes, stay as they are.
    if state == "not-verified" then
        local refused = S.refusedRows(rows)
        if refused > 0 then
            text = self:LogisticsStateText(sectionId, "blocked", refused, #rows)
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
    -- The stack a Move all run is moving now, marked on its row (logistics-9): read
    -- off the run's own snapshot, display only; each stack's settle repaints this.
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
        -- Counts, never copper (tier (iii)). The Mail section's inbox count joins it
        -- in `RefreshMailCollect`, from the one inbox walk that repaint makes. A state
        -- that replaces the list has no rows to count, and "0 mails" beside "no task
        -- list has arrived" would be a count of nothing.
        if tabbed and view.tab == tabbed.localTab and view.localPane ~= nil then
            view.metaBase = call(view.localPane, "MetaText")
        else
            view.metaBase = STATE_VARIANT[state] == nil
                and self:LogisticsFooterText(sectionId, #rows) or nil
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
            local model = { becauseResolver = function()
                return self:LogisticsStateText(sectionId, state, detail, total)
            end }
            if sectionId == "destroy" and state ~= "loading" then
                model.titleResolver = S.destroyNone
            end
            -- A list that has expired comes back with the desktop app's next sync and a
            -- reload, and the reload is a press here (the player's own click calls it),
            -- never a slash command to type. A standalone install has nothing to reload
            -- for, so it is offered none. In a fight the press is offered GREYED with the
            -- shared reason, and comes back when the fight ends (`S.syncReloadPins`):
            -- RequestSync refuses a reload in combat, into a chat line behind this window.
            if state == "no-plan" and not S.standalone(self) then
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
        self:SetLogisticsSelected(sectionId, nil, sequence)
    end
    if view.advanceFrom ~= nil then
        local from = view.advanceFrom
        view.advanceFrom = nil
        local nextOne = nextRow(self, view, from, sequence)
        if nextOne ~= nil then
            self:SetLogisticsSelected(sectionId, nextOne.key, sequence)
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
            -- Under Move all the bar speaks for the whole list, so a selected row the
            -- list cannot move says why here, under the list (logistics-4): its badge
            -- names the reason, this line the whole sentence.
            if row ~= nil and row.blocked and not S.waiting[row.reason] and runMode() then
                local why = self:LogisticsBlockedText(row.reason)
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
    -- nothing to say about it.
    if view.collect ~= nil then self:RefreshMailCollect() end
    reflow(view)
    return true
end

refreshSection = function(self, sectionId) return self:RefreshLogisticsSection(sectionId) end

--- Select (or deselect, with nil) a row in a section, and repaint. THIS is the
--- only path that puts a money region on screen, which is what makes tier (ii) a
--- property of the code's shape rather than of a reviewer's attention.
function BBB:SelectLogisticsRow(sectionId, key)
    if KIND_OF_SECTION[sectionId] == nil then return false end
    local sequence = self:LogisticsPlanSequence()
    self:SetLogisticsSelected(sectionId, key, sequence)
    self:RefreshLogisticsSection(sectionId)
    return true
end

--- The section's own frames, for a sibling surface and for the frame walk.
function BBB:LogisticsSectionFrame(sectionId)
    local view = views[sectionId]
    return view and view.container or nil
end

--- The state a section last painted, or nil where it has never been opened.
function BBB:LogisticsRenderedState(sectionId)
    local view = views[sectionId]
    return view and view.state or nil
end

--- The tab a tabbed section (Warehouse, Vendor) shows, or nil for any other section
--- or one never opened.
function BBB:LogisticsSectionTab(sectionId)
    local view = views[sectionId]
    return view and TABBED[sectionId] and view.tab or nil
end

--- Turn a tabbed section to one of its tabs ("moves"/"rules" on the Warehouse,
--- "history"/"plan" on the Vendor) and repaint it. The bank dock's "Edit rules" press
--- reaches the Rules tab through this. Answers whether the tab exists.
function BBB:SelectLogisticsTab(sectionId, tab)
    local tabbed = TABBED[sectionId]
    local view = views[sectionId]
    if tabbed == nil or view == nil then return false end
    local known = false
    for _, id in ipairs(tabbed.order) do if id == tab then known = true end end
    if not known then return false end
    view.tab = tab
    if view.container ~= nil then
        applyTab(view)
        self:RefreshLogisticsSection(sectionId)
    end
    return true
end

--- The Warehouse's own door onto its tabs (Warehouse.lua's dock calls it).
function BBB:SelectWarehouseTab(tab)
    return self:SelectLogisticsTab("warehouse", tab)
end

-- ── Observation: what the client did, one frame after it said so ────────────
--
-- The adapters' own listeners set their flags on the client's events; this reads
-- the outcome ONE FRAME LATER, when those flags are set, settles the confirm press
-- from it exactly once, and repaints. It performs nothing: every settle below is a
-- READ plus the adapter's own bookkeeping, and nothing here arms, presses or
-- queues.
--
-- ONE LOOK PER FRAME, AND ONLY AT WHAT IS ON SCREEN (A6-17, D11). A burst of client
-- events — Blizzard's Open All fires one inbox update per take — coalesces into one
-- deferred look, and a section off screen is marked dirty and repaints when it shows
-- rather than reading the mailbox for a pane nobody can see. The Mail section's inbox
-- pane repaints with its section: it never hides while the section shows (A6-1), so
-- "the section is on screen" and "the pane is on screen" are one question.
--
-- THERE IS NO PATH FROM AN EVENT TO A COMMIT. A repaint reads the client and writes
-- frames; the only calls that act are on the controls' own scripts, which the
-- adapters set and which only a player's click reaches.

local OBSERVED_EVENTS = {
    "BAG_UPDATE_DELAYED", "MERCHANT_SHOW", "MERCHANT_CLOSED", "MERCHANT_UPDATE",
    "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "MAIL_SHOW", "MAIL_CLOSED",
    "MAIL_INBOX_UPDATE", "MAIL_SEND_SUCCESS", "MAIL_SUCCESS", "MAIL_FAILED",
    "SECURE_TRANSFER_CONFIRM_SEND_MAIL", "SECURE_TRANSFER_CANCEL",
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
    SECURE_TRANSFER_CONFIRM_SEND_MAIL = "mail", SECURE_TRANSFER_CANCEL = "mail",
    CURRENT_SPELL_CAST_CHANGED = "destroy",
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
            -- The press's own part ends at the hand-off: the attachments are staged
            -- and waiting on Blizzard's Send, or the game is asking the player to
            -- confirm a transfer. The widget's fixed wait would read either as
            -- "never answered", so the press settles here and the send's own outcome
            -- is drawn when the adapter's window closes.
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

-- The guided rows the player works by hand: the move's, the destroy's and the vendor
-- purchase's own bag diff says when the stack landed, went or arrived, and the list
-- moves on. Only a CONFIRMED observation is recorded — a player who has not acted yet
-- is not a failure.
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
    end
    remember(view, baseline.ident or baseline.taskUid, "done", sentence)
    -- A rule's route stays on the list until the rule wants nothing more, which the
    -- next reading says by itself; only a plan task is ticked done for the session.
    local ruled = type(baseline.prepared) == "table" and baseline.prepared.origin == "local"
    if complete and not ruled then
        self:SetLogisticsTick(baseline.rowKey, true, self:LogisticsPlanSequence())
        view.advanceFrom = baseline.rowKey
    end
    return true
end

-- The section's nav badge, re-read while the window is on screen. The badge reads the
-- plan and the host windows rather than this section's frames, so it moves while the
-- player looks at another section — and a section never opened has no repaint to carry
-- it. The shell re-reads every badge as the window opens.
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
            local shown = onScreen(view.container)
            local observed = false
            if shown then
                observed = observeGuided(BBB, view)
            else
                -- OFF SCREEN, NOTHING IS OBSERVED: a guided row the player cannot see
                -- has handed nothing over, so its reading goes, and the section arms a
                -- fresh one when it shows. A settle is different — it closes a call this
                -- addon made from the player's own press — and runs wherever it is.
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

local observeListener = nil

-- Every section whose pinned state offers the Reload press, re-pinned with the press
-- greyed for the fight or handed back after it. ON THE EDGE ITSELF, not on the
-- observe pass a frame later: a section showing a state view has its own container
-- hidden, so the observe pass would only mark it dirty and the press would stay live
-- for the whole fight.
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

    -- The title row: the section's name, its counts, and the list's search box. The
    -- name in the title face UI.SectionHeader draws every other section's in (the
    -- final review's design-1): in the heading face it stood at the size of the panel
    -- headings under it ("Mail" over "Your mailbox"), so the page had two first
    -- lines and no name, and the window two header patterns.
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
                    view.tab = id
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

    -- WHO SIZES THE LIST. In every section but Mail it is the stack's FILL child, and
    -- the fill slot hands it its size through UI.List's SetListSize seam, which
    -- supersedes a follow the list armed on an older size. Mail's plan list is a
    -- fixed-height child the stack sizes with SetHeight alone, and hears that size by
    -- following its frame.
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
    -- The search box's hint is the kit's (UI.SearchBox): the shared sentence where the
    -- box has room for it, one capitalised word with the sentence on its hover where
    -- it has not, measured again when the box or the text size changes.
    --
    -- THE MAIL SECTION'S SPLIT FOLLOWS A SEARCH. Its task-list rows share the height
    -- with the inbox pane by how many rows they are (`mailSplit`), so a search that
    -- narrows them, or matches nothing and shows the list's own state with its Clear
    -- search press, is a new split: the list is painted now rather than on its next
    -- frame, and the section re-flowed over what it shows.
    local planList = container.list
    if sectionId == "mail" and planList ~= nil and type(planList.SetFilter) == "function" then
        local setFilter = planList.SetFilter
        function planList:SetFilter(...)
            local a, b = setFilter(self, ...)
            call(self, "Refresh")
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
        view.skip = UI.Button(slots.tertiary, {
            kind = "ghost", width = PRESS_WIDTH.skip,
            key = "LOGISTICS_SKIP_ALWAYS", fallback = "Skip this item always",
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
        container.skip, container.unskip = view.skip, view.unskip
        call(view.skip, "Hide")
        call(view.unskip, "Hide")
        if sectionId == "mail" then
            container.sendRetry = UI.Button(slots.secondary, {
                kind = "secondary", width = 160, fit = true, minWidth = 120,
                -- `MailAdapter.lua`'s OWN key, read a second time rather than
                -- re-minted: the lane hands a sentence to a caller and a button takes
                -- a (key, fallback) pair, and a second key for one press is a second
                -- string a translator has to keep in step with the first.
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

    -- The stack, top to bottom. The list is the one fill child everywhere but the
    -- Mail section, where the inbox pane fills and the plan rows take a share.
    stack:Add(titleRow, { height = TITLE_HEIGHT })
    stack:Add(container.banner, { measure = true })
    if sectionId == "mail" then
        view.planSpec = { height = MAIL_LIST_MIN }
        stack:Add(container.list, view.planSpec)
        stack:Add(container.detail, { measure = true })
        view.inboxSpec = { fill = true, min = INBOX_LIST_MIN }
        stack:Add(container.collect, view.inboxSpec)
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
            plan:Add(container.list, { fill = true, min = LIST_MIN })
            if container.detail then plan:Add(container.detail, { measure = true }) end
            if container.note then plan:Add(container.note, { measure = true }) end
            if container.bar then plan:Add(container.bar, { measure = true }) end
        end
        -- The local tab, built by the file that owns it. It reads the player's own
        -- store; a build without that file simply has no second tab to show.
        local pane = ask(self, tabbed.builder, container.body, {
            tabRow = container.tabRow,
            onChange = function() BBB:RefreshLogisticsSection(sectionId) end,
        })
        container.localPane, view.localPane = pane, pane
    else
        stack:Add(container.list, { fill = true, min = LIST_MIN })
        if container.detail then stack:Add(container.detail, { measure = true }) end
        if container.note then stack:Add(container.note, { measure = true }) end
    end
    if container.bar and not tabbed then stack:Add(container.bar, { measure = true }) end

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
        BBB:SetLogisticsSelected(sectionId, nil, BBB:LogisticsPlanSequence())
        local view = views[sectionId]
        if view ~= nil then
            clearDetail(view)
            -- A section the player left observes nothing: its guided reading goes
            -- with the selection, and the next hand-off takes a fresh one.
            view.baseline = nil
            -- The refusal the bar read for the selected row goes with the selection
            -- too: the shell re-reads every badge after this edge, and a row nobody
            -- has selected is counted on the task list's own reading.
            view.refused = nil
        end
        -- The inbox pane's own leaving edge, and the charge goes with it: a COD
        -- figure standing over a section the player walked away from is a figure
        -- this surface is still rendering.
        if view ~= nil and view.collect ~= nil then
            view.collect.focus = nil
            clearCollectCharge(view.collect)
        end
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
        -- THE SHELL'S CONTRACT (UI/Window.lua, as UI/ViewTasks.lua answers it): warn
        -- with the number of blocked rows while any row is blocked, else ok with the
        -- number of rows a press can work, else nothing. It answered ok with every row
        -- on the list, so "+ 3" stood beside a list of one ready row, one finished and
        -- one waiting on the bank.
        if state == nil then return nil end
        if blocked > 0 then return "warn", blocked end
        if ready > 0 then return "ok", ready end
        return nil
    end
    -- The nav row's hover over a warn badge: the banner's own sentence, with the
    -- counts the badge shows ("1 of 3 rows cannot be started right now."). An ok badge
    -- keeps the shell's "Ready: 2".
    entry.badgeText = function()
        local state, blocked, _, total = S.badgeReading(BBB, sectionId)
        if state == nil or blocked == 0 then return nil end
        return BBB:LogisticsStateText(sectionId, "blocked", blocked, total)
    end
    -- File scope, the way UI/ViewDashboard.lua registers: the seam is
    -- order-tolerant in both directions, so a registration made before the player
    -- ever opens the window is held and applied on the selection that builds the
    -- host. It answers nil under the shell's kill switch and false on an entry it
    -- cannot use; neither raises and neither is worth a chat line.
    if type(UI.RegisterSection) == "function" then
        pcall(UI.RegisterSection, sectionId, entry)
    end
end
