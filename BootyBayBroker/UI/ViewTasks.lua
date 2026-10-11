-- UI/ViewTasks.lua — the Tasks section: the plan's own task list in the window, every
-- family in one table, with a press that opens the section that works each task and an
-- Acknowledge press for the note kinds (spec 2026-09-22 section 3.2, decision D1,
-- finding A8-11). Before this file the sidebar's second row opened on "not available"
-- on every flavor, though the task list is the product's centre and `/bbb tasks`
-- already proved the data was there.
--
-- FIVE RULES DECIDE EVERY SHAPE BELOW.
--
-- 1. A WORKFLOW SURFACE, NOT A PRICE SURFACE (docs/workflow-plans-design.md 4.2). The
--    section renders no money and calls no price accessor: a task's own figures stay
--    in the section that works it, beside the live listing that backs them. What a
--    row carries is the task's identity — its number, its title, its kind, whom it is
--    for — and the eligibility choke's verdict on it.
--
-- 2. IT PERFORMS NOTHING. "Go to" is navigation and "Acknowledge" records a receipt
--    through the very function `/bbb tasks ack <n>` calls. Neither is an economic
--    action, so neither is a UI.ConfirmButton, and no press here reaches an adapter.
--
-- 3. THE WORDS ARE THE SLASH ARM'S. The four plan states read `/bbb tasks`'s own
--    sentences (`CMD_TASKS_*`), the rows it could not show are counted by
--    `BBB:WorkflowUndisplayableText` — so `blockedTasks` means here what it means
--    there, the action blocks refused when the plan was ACCEPTED — and a row's number
--    is the number the slash list prints. The window and the command cannot drift.
--
-- 4. WEBSITE TEXT IS UNTRUSTED. A task's title and its assigned character arrive off
--    disk, so they reach the screen through the catalog's untrusted setter, bounded by
--    the admission bounds the bridge enforced. The character is rendered as the wire
--    carries it: this file does not parse the character grammar, and a WoW Forever
--    name keeps its space.
--
-- 5. A ROW'S STATE IS THE CHOKE'S VERDICT, READ WHEN IT IS PAINTED. `ready` is a task
--    the choke would arm here and now; `queued` one whose window is shut, which runs
--    from its own section; `blocked` any other refusal, in the choke's own sentence;
--    `waiting` a note the player has not acknowledged, and `done` one they have. It is
--    re-read when the section opens and when a window the verdicts read opens or
--    closes — never on a timer.
--
-- LOAD POSITION. Inside the UI block, after UI\ViewLedger.lua and before
-- Locales\enUS.lua in every TOC: it registers into the shell's section seam, which
-- loads before it, and every string below resolves at CALL time.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION, resolved to a string at call time: the locale table does not
-- exist when this file loads. The formatted sentences call `BBB.FormatLabel` by that
-- name, which is the name test_locales' scanner reads a key and its fallback under.
local label = BBB.LocaleLabel

local SECTION_ID = "tasks"

-- One guarded method call, the shape every file in the toolkit uses.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, ...)
    if not ok then return false end
    if value == nil then return true end
    return value
end

-- The design system, read at call time: a density or a scale a player changes is a
-- different answer on the next paint.
local function themeSpace(token, fallback)
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.space) == "function" then
        local ok, value = pcall(theme.space, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

local function themeRow(token, fallback)
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.row) == "function" then
        local ok, value = pcall(theme.row, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

-- The admission bounds the bridge enforced (Bridge.lua's MAX_WORKFLOW_TITLE_BYTES, and
-- MAX_WORKFLOW_CHARACTER_UNITS' 64 UTF-16 units at their worst-case three UTF-8 bytes
-- each). Rendering at the admission bound shows every accepted string whole; a smaller
-- display cap would cut valid multibyte titles the plan validator already let through.
local TITLE_BYTES = 480
local CHARACTER_BYTES = 192

-- Which section works each kind. A note kind has none: it is read, not worked.
local SECTION_OF_KIND = {
    buy = "shopping", post = "auctioning", cancel_scan = "cancel",
    craft = "crafting", gather = "crafting",
    move = "warehouse", mail = "mail", vendor = "vendor", destroy = "destroy",
}

-- The note kinds (Actions.lua's ACTION_NOTE_KINDS, read at call time where it is
-- published), which carry no action block and are the ones Acknowledge is for.
local NOTE_KINDS_FALLBACK = { acknowledge = true, manual_note = true, restock_note = true }

local function isNote(kind)
    local list = BBB.ACTION_NOTE_KINDS
    if type(list) == "table" then
        for i = 1, #list do
            if list[i] == kind then return true end
        end
        return false
    end
    return NOTE_KINDS_FALLBACK[kind] == true
end

-- ── The vocabulary ──────────────────────────────────────────────────────────
--
-- One-line resolvers holding their literal keys beside their literal fallbacks, the
-- only shape test_locales' scanner reads.

local function sectionWord(id)
    if type(UI.SectionLabel) ~= "function" then return id or "" end
    return UI.SectionLabel(id) or id or ""
end

local TEXT = {
    kindNote = function() return label("UI_TASKS_KIND_NOTE", "Note") end,
    forAnyone = function() return label("UI_TASKS_FOR_ANYONE", "—") end,
    pick = function() return label("UI_TASKS_PICK", "pick a task to see where it runs.") end,
    titleNone = function() return label("UI_TASKS_TITLE_NONE", "No task list yet") end,
    titleExpired = function()
        return label("UI_TASKS_TITLE_EXPIRED", "Your task list is out of date")
    end,
    titleNoClock = function()
        return label("UI_TASKS_TITLE_NO_CLOCK", "Waiting for the game's clock")
    end,
    -- `/bbb tasks`'s own four sentences, read here so the two cannot drift.
    none = function()
        -- Standalone mode (Bridge.lua `BBB:IsStandalone`) waits on no delivery.
        local fn = BBB.IsStandalone
        if type(fn) == "function" then
            local ok, standalone = pcall(fn, BBB)
            if ok and standalone == true then
                return label("CMD_TASKS_NONE_STANDALONE",
                    "no task list is on this device — the desktop app delivers them; your"
                    .. " own lists are in Shopping, Auctioning and Crafting")
            end
        end
        return label("CMD_TASKS_NONE",
            "no task list is on this device — /reload after the desktop app"
            .. " delivers one")
    end,
    expired = function()
        return label("CMD_TASKS_EXPIRED",
            "your task list has expired — the desktop app fetches a fresh one;"
            .. " /reload picks it up")
    end,
    noClock = function()
        return label("CMD_TASKS_NO_CLOCK",
            "the game has not given a time yet, so the task list cannot be shown")
    end,
    empty = function()
        return label("CMD_TASKS_EMPTY",
            "your task list is empty — nothing is published for this account right now")
    end,
}

local function headerText(count)
    return BBB.FormatLabel("CMD_TASKS_HEADER", "your task list — %d to do", count)
end

local function goToText(sectionId)
    return BBB.FormatLabel("UI_TASKS_GO_TO", "Go to %s", sectionWord(sectionId))
end

-- The five row states: the word the row shows, the register its glyph wears (rule
-- L2 — the word itself stays text.hi inside a row), the action bar's kind that wears
-- the same register on the state line, and the sentence that says why.
local STATES = {
    ready = {
        word = function() return label("UI_TASKS_STATE_READY", "ready") end,
        badge = "ok", barKind = "done",
        because = function(row)
            return BBB.FormatLabel("UI_TASKS_READY_BECAUSE",
                "this task can run now from the %s section.", sectionWord(row.section))
        end,
    },
    queued = {
        word = function() return label("UI_TASKS_STATE_QUEUED", "queued") end,
        badge = "muted", barKind = "disarmed",
        because = function(row)
            return BBB.FormatLabel("UI_TASKS_QUEUED_BECAUSE",
                "this runs from the %s section; open it there.", sectionWord(row.section))
        end,
    },
    blocked = {
        word = function() return label("UI_TASKS_STATE_BLOCKED", "blocked") end,
        badge = "warn", barKind = "stale",
        -- The choke's own sentence, unchanged: a task that belongs to another
        -- character says so in the words every section already uses for it. At a
        -- neutral auction house the scope's wire word is not the reason: the player
        -- is on the task's own realm, so the row says what the auction surfaces say.
        because = function(row)
            if row ~= nil and row.cause == "neutral_house"
                and type(BBB.WorkflowNeutralHouseText) == "function" then
                local ok, text = pcall(BBB.WorkflowNeutralHouseText, BBB)
                if ok and type(text) == "string" then return text end
            end
            local fn = BBB.LogisticsBlockedText
            if type(fn) == "function" then
                local ok, text = pcall(fn, BBB, row.reason)
                if ok and type(text) == "string" then return text end
            end
            return label("UI_TASKS_BLOCKED_BECAUSE", "this task cannot run here.")
        end,
    },
    waiting = {
        word = function() return label("UI_TASKS_STATE_WAITING", "waiting") end,
        badge = "warn", barKind = "guided",
        because = function()
            return label("UI_TASKS_WAITING_BECAUSE",
                "a note on your task list; press Acknowledge once you have read it.")
        end,
    },
    -- Two sentences, by where the answer is: queued on this device, where the next
    -- /reload or logout hands it to the desktop app, or already delivered by it.
    done = {
        word = function() return label("UI_TASKS_STATE_DONE", "done") end,
        badge = "ok", barKind = "done",
        because = function(row)
            if row ~= nil and row.reason == "delivered" then
                return label("UI_TASKS_DONE_SYNCED_BECAUSE",
                    "acknowledged; the desktop app has synced it.")
            end
            return label("UI_TASKS_DONE_BECAUSE", "acknowledged; /reload or log out to sync.")
        end,
    },
}

-- ── Guarded reads of the addon's own accessors ──────────────────────────────

local function ask(method, ...)
    local fn = BBB[method]
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c, d
end

-- Whether the receipts lane holds an acknowledgement of this exact task revision, and
-- whether the desktop app has already delivered it. Feature-detected: where no reader
-- is published a note stays `waiting`, which is what the section can honestly say, and
-- an answer the reader does not call delivered is still on this device.
local function acknowledged(task)
    local fn = BBB.WorkflowTaskAcknowledged
    if type(fn) ~= "function" then return false, false end
    local ok, yes, delivered = pcall(fn, BBB, task.taskUid, task.revision)
    if not ok or yes ~= true then return false, false end
    return true, delivered == true
end

-- The choke's verdict on one task, as this section's five states. A done note's
-- reason says where its answer is, for the sentence that goes with it. A refusal's
-- fourth answer (the neutral house's) rides along as its cause.
local function verdict(task)
    if isNote(task.kind) then
        local yes, delivered = acknowledged(task)
        if yes then return "done", delivered and "delivered" or "pending" end
        return "waiting"
    end
    local block, reason, _, cause = ask("WorkflowActionTask", task.taskUid)
    if block ~= nil then return "ready" end
    if reason == "house_closed" then return "queued", reason end
    return "blocked", reason or "validation_failed", cause
end

-- ── The view ────────────────────────────────────────────────────────────────

local view = {
    container = nil, window = nil, list = nil, provider = nil, bar = nil,
    rows = {}, pinned = false, painting = false, dirty = true, listening = false,
}

local COLUMNS = {
    -- 44 rather than section 3.2's 32: a numeric head is right-justified clear of the
    -- 9-unit sort arrow, and "No." plus that reserve needs 33 units at the shipped
    -- face and 41 at a translation's 1.4x width.
    { key = "num", titleId = "NUM", cell = "num", width = 44 },
    -- 200 rather than section 3.2's 160, measured in the 528-unit well of the minimum
    -- window: at 160 the title column settled at 180 and cut ordinary titles by a few
    -- units, where 200 lets the For column (priority 3) give way first and leaves
    -- the title 258 (324 in the default window's 688-unit well).
    { key = "task", titleId = "TASK", cell = "text", flex = true, min = 200 },
    -- 96 rather than 80: the kind reads as a section's nav word, and "Cancel scan"
    -- measures 87 units at a translation's 1.4x width.
    { key = "kind", titleId = "KIND", cell = "text", width = 96 },
    { key = "for", titleId = "FOR", cell = "text", width = 90, priority = 3 },
    { key = "state", titleId = "STATE", cell = "badge", width = 90, priority = 2 },
}

-- One memoized cell. Hoisted to file scope rather than written as a closure inside
-- the refill loop, for the reason Logistics.lua gives for its own.
local function memo(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key, type(value) == "string" and value or tostring(value))
end

-- The provider: it OWNS the rows, memoizes every display string when the rows change,
-- and its `bind` only reads and writes. Rows are addressed by ORDINAL — the display
-- number — which is stable across a sort, so a selection survives one.
local function makeProvider()
    local provider = {
        columns = COLUMNS,
        cache = UI.RowCache(COLUMNS),
        rows = {},
        index = {},
    }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end

    -- Every cell is written, a dropped column's too: UI.List takes a dropped
    -- column's cell back off the screen after the bind (the untrusted setter shows
    -- what it writes), so a column the width brings back shows its own row's words.
    -- The row's hover carries the whole string of every cell the client cut short —
    -- a website-authored title, a first-and-last Forever name — which is the list's
    -- own hover for a row with no item to show.
    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local cache = self.cache
        if cells.num then cells.num:SetNumber(cache:Get(id, "num")) end
        if cells.task then
            cells.task:SetUntrusted(cache:Get(id, "task"), TITLE_BYTES)
        end
        if cells.kind then
            cells.kind:SetUntrusted(cache:Get(id, "kind"))
        end
        if cells["for"] then
            cells["for"]:SetUntrusted(cache:Get(id, "for"), CHARACTER_BYTES)
        end
        local badge = cells.state
        local record = self.rows[id]
        if badge and record then
            local state = STATES[record.state]
            badge:SetState(state.badge)
            if badge.text then badge.text:SetResolver(state.word) end
        end
    end

    -- Sorting: the number and the task both sort by DISPLAY ORDER (section 3.2), the
    -- plan's own sequence; the kind, the character and the state by what they read.
    function provider:sort(key, dir)
        local ascending = dir ~= "desc"
        local cache = self.cache
        local byOrder = key == "num" or key == "task"
        table.sort(self.index, function(a, b)
            if not byOrder then
                local av, bv = cache:Get(a, key), cache:Get(b, key)
                if av ~= bv then
                    if av == nil then return false end
                    if bv == nil then return true end
                    if ascending then return av < bv end
                    return av > bv
                end
            end
            if ascending or not byOrder then return a < b end
            return a > b
        end)
        return true
    end

    function provider:setFilter()
        -- The whole list, always: a plan is bounded and this section has no search.
        for i = 1, #self.rows do self.index[i] = i end
        for i = #self.rows + 1, #self.index do self.index[i] = nil end
        return false
    end

    -- Refill from the plan. EVERY string a bind reads is built here, once per change.
    function provider:Fill(rows)
        self.rows = rows
        local cache = self.cache
        cache:InvalidateAll()
        for i = 1, #rows do
            local row = rows[i]
            memo(cache, i, "num", row.ordinal)
            memo(cache, i, "task", row.title)
            memo(cache, i, "kind", row.section and sectionWord(row.section) or TEXT.kindNote())
            memo(cache, i, "for", row.assigned or TEXT.forAnyone())
            memo(cache, i, "state", STATES[row.state].word())
        end
        self.index = {}
        for i = 1, #rows do self.index[i] = i end
        return #rows
    end

    return provider
end

-- The plan as this section's rows: one per displayable task, in display order, each
-- carrying the choke's verdict.
--
-- EVERY LAZY ADAPTER IS KNOCKED ON FIRST. Most families register their adapter the
-- first time their own window opens, and the choke asked before that answers
-- `adapter_unsupported` — a fact about this login, not about the task, which would
-- read as "blocked" on every row of a fresh session. `BBB:EnsureActionAdapters` is
-- each adapter's own idempotent door (the step `/bbb verify` takes); it performs
-- nothing and raises nothing.
local function readRows()
    ask("EnsureActionAdapters")
    local tasks = ask("WorkflowTasks")
    local rows = {}
    if type(tasks) ~= "table" then return rows end
    for i = 1, #tasks do
        local task = tasks[i]
        if type(task) == "table" then
            local state, reason, cause = verdict(task)
            rows[#rows + 1] = {
                ordinal = i, task = task, taskUid = task.taskUid, kind = task.kind,
                title = task.title, assigned = task.assignedCharacter,
                section = SECTION_OF_KIND[task.kind], state = state, reason = reason,
                cause = cause,
            }
        end
    end
    return rows
end

-- ── Go to ───────────────────────────────────────────────────────────────────
--
-- The owning section first — `Select` builds it and activates it — then that
-- section's own selection, through the entry point each surface publishes. Each
-- surface mirrors its selection into its own list (spec section 2.2), so the
-- highlight follows the jump there rather than being reached into from here.

-- A logistics row is keyed by its moveUid where it has one (spec 07 D1), so the key
-- is read off the section's own rows rather than assumed to be the task's uid.
local function logisticsKey(sectionId, taskUid)
    local rows = ask("LogisticsRows", sectionId)
    if type(rows) == "table" then
        for i = 1, #rows do
            local row = rows[i]
            if type(row) == "table" and row.taskUid == taskUid and row.key ~= nil then
                return row.key
            end
        end
    end
    return taskUid
end

local SELECT = {
    buy = function(row) ask("ShoppingSelect", row.taskUid) end,
    post = function(row) ask("AuctioningSelect", row.taskUid) end,
    craft = function(row)
        ask("SelectCraftingTab", "queue")
        ask("SelectCraftRow", row.taskUid)
    end,
    gather = function(row)
        ask("SelectCraftingTab", "gather")
        ask("SelectCraftGatherRow", row.taskUid)
    end,
    -- No per-task selection for a cancel scan: its rows are the player's own
    -- auctions, which the task does not name, and the section works the plan's
    -- cancel task itself.
}
-- The Warehouse and the Vendor are TABBED sections that keep the player's last tab
-- (Logistics.lua), so the press turns to the tab that lists the plan's rows first,
-- the way the gather press turns Crafting's: a task selected on the Rules or History
-- tab is a selection no one can see.
for kind, where in pairs({ move = { "warehouse", "moves" }, mail = { "mail" },
    vendor = { "vendor", "plan" }, destroy = { "destroy" } }) do
    local sectionId, planTab = where[1], where[2]
    SELECT[kind] = function(row)
        if planTab ~= nil then ask("SelectLogisticsTab", sectionId, planTab) end
        ask("SelectLogisticsRow", sectionId, logisticsKey(sectionId, row.taskUid))
    end
end

local function selectedRow()
    local list = view.list
    if list == nil then return nil end
    local ids = list:Selection()
    local ordinal = ids[1]
    if ordinal == nil then return nil end
    return view.rows[ordinal]
end

local function goTo(row)
    if type(row) ~= "table" or row.section == nil then return false end
    local win = view.window
    if win == nil or type(win.Select) ~= "function" then return false end
    pcall(win.Select, win, row.section, true)
    local select = SELECT[row.kind]
    if select then pcall(select, row) end
    return true
end

local function acknowledge(row)
    if type(row) ~= "table" or not isNote(row.kind) then return false end
    ask("AcknowledgeWorkflowTask", row.ordinal)
    BBB:TasksViewRefresh()
    return true
end

-- ── The action bar ──────────────────────────────────────────────────────────

-- The title of the task in the bar's context line. Untrusted like every title: the
-- bar's note is a catalog TextBlock and takes the catalog's untrusted setter, after
-- the context has made room for it.
local function blank() return "" end

-- The Acknowledge press's width: its caption with the lg inset either side, never
-- under the width it is built at and never over the bar's secondary ceiling.
local ACK_WIDTH = 120

local function ackWidth(ack)
    local caption = ack.caption and UI.TextWidth(ack.caption, 0) or 0
    local width = caption + 2 * themeSpace("lg", 12)
    if width < ACK_WIDTH then width = ACK_WIDTH end
    local ceiling = tonumber(UI.ACTION_BAR_SECONDARY_MAX)
    if ceiling ~= nil and width > ceiling then width = ceiling end
    return width
end

local function paintBar()
    local bar = view.bar
    if bar == nil then return end
    local row = selectedRow()
    local go, ack = view.go, view.ack
    if row == nil then
        bar:SetPrimary(nil)
        bar:SetSecondary(nil)
        bar:SetContext({ noteResolver = TEXT.pick })
        bar:SetState("idle")
        return
    end
    if row.section ~= nil and go ~= nil then
        view.goSection = row.section
        if go.label then go.label:Refresh() end
        bar:SetPrimary(go)
    else
        bar:SetPrimary(nil)
    end
    if isNote(row.kind) and ack ~= nil then
        if row.state == "done" and row.reason == "delivered" then
            -- Greyed with the done state's own sentence: pressing it again would only
            -- print that the task is already acknowledged.
            ack:SetReason("UI_TASKS_DONE_SYNCED_BECAUSE",
                "acknowledged; the desktop app has synced it.")
        elseif row.state == "done" then
            ack:SetReason("UI_TASKS_DONE_BECAUSE", "acknowledged; /reload or log out to sync.")
        else
            ack:SetReason(nil)
        end
        -- SIZED BEFORE IT MOUNTS. The bar measures a secondary by GetWidth after
        -- anchoring it across its slot, and the client answers that from the slot's
        -- own width: a slot the idle bar folded to one unit handed the press back one
        -- unit wide, its caption spilling past the window. Widening the slot first
        -- gives that measure the press's own width.
        local slot = bar.slots and bar.slots.secondary
        if slot ~= nil then call(slot, "SetWidth", ackWidth(ack)) end
        bar:SetSecondary(ack)
    else
        bar:SetSecondary(nil)
    end
    bar:SetContext({ noteResolver = blank })
    if bar.contextNote then bar.contextNote:SetUntrusted(row.title, TITLE_BYTES) end
    bar:Layout()
    local state = STATES[row.state]
    bar:SetState(state.barKind, {
        titleResolver = state.word,
        becauseResolver = function() return state.because(row) end,
    })
end

-- ── Painting ────────────────────────────────────────────────────────────────

-- The section's own state view for the plan states that replace the list. The next
-- step is suppressed where `/bbb tasks`'s sentence already names it.
local NO_NEXT = function() return nil end

local function pin(variant, model)
    local win = view.window
    if win == nil or type(win.SetSectionState) ~= "function" then return false end
    view.pinned = true
    local ok = pcall(win.SetSectionState, win, SECTION_ID, variant, model)
    return ok
end

local function unpin()
    if not view.pinned then return false end
    view.pinned = false
    local win = view.window
    if win == nil or type(win.ClearSectionState) ~= "function" then return false end
    return (pcall(win.ClearSectionState, win, SECTION_ID))
end

-- The rows this version could not show, in `/bbb tasks`'s own sentences, joined for
-- one line.
local function hiddenText(state)
    local lines = ask("WorkflowUndisplayableText", state)
    if type(lines) ~= "table" or #lines == 0 then return nil end
    return table.concat(lines, " · ")
end

local function paint()
    local container = view.container
    if container == nil or view.list == nil then return false end
    local state = ask("WorkflowPlanState") or {}
    local status = state.status
    if status == "none" then
        view.rows = {}
        return pin("empty", { titleResolver = TEXT.titleNone, becauseResolver = TEXT.none,
            nextResolver = NO_NEXT })
    elseif status == "expired" then
        view.rows = {}
        return pin("empty", { titleResolver = TEXT.titleExpired,
            becauseResolver = TEXT.expired, nextResolver = NO_NEXT })
    elseif status == "clockless" then
        view.rows = {}
        return pin("empty", { titleResolver = TEXT.titleNoClock,
            becauseResolver = TEXT.noClock, nextResolver = NO_NEXT })
    end
    local rows = readRows()
    view.rows = rows
    local hidden = hiddenText(state)
    if #rows == 0 then
        return pin("empty", { becauseResolver = TEXT.empty,
            nextResolver = hidden and function() return hidden end or nil })
    end
    unpin()
    if view.meta then
        view.meta:SetResolver(function() return headerText(#rows) end)
    end
    if view.banner then
        if hidden then
            view.banner:SetResolver(function() return hidden end)
            call(view.banner, "Show")
        else
            view.banner:Clear()
            call(view.banner, "Hide")
        end
    end
    view.provider:Fill(rows)
    view.list:SetProvider(view.provider)
    view.list:Refresh()
    if view.stack then view.stack:Reflow() end
    paintBar()
    return true
end

-- ── The verdicts the nav badge reads ────────────────────────────────────────
--
-- The badge is read on EVERY section change, whether or not the player has opened
-- this section, and each verdict is a pass through the eligibility choke. So the
-- rows are kept between reads and re-read only when something they depend on moved:
-- the plan (its status, sequence and expiry), or a window or a fight the choke asks
-- about (the host events below bump `invalidations`).
local invalidations = 0
local cached = { key = nil, rows = nil }

local function planKey()
    local state = ask("WorkflowPlanState") or {}
    return ("%s:%s:%s:%d"):format(tostring(state.status), tostring(state.planSequence),
        tostring(state.expiresAt), invalidations)
end

-- ── The plan's own deadline ─────────────────────────────────────────────────
--
-- A task list expires at its `expiresAt` whether or not anything else moves, and a
-- list left saying "ready" past it sends the player to tasks the choke now refuses
-- (the badge with it). So ONE timer is armed at the resident plan's expiry, never a
-- poll: it repaints a section on screen, marks a hidden one dirty for its next
-- showing, and refreshes the nav badge either way. Armed wherever the rows are read
-- (a paint, or the badge's own read), once per plan.
local expiry = { armedFor = nil }

local function armExpiry()
    local state = ask("WorkflowPlanState") or {}
    if state.status ~= "active" then return false end
    local at = tonumber(state.expiresAt)
    local now = ask("ServerNow")
    local timer = _G.C_Timer
    if at == nil or type(now) ~= "number" or now ~= now
        or type(timer) ~= "table" or type(timer.After) ~= "function" then
        return false
    end
    local key = tostring(state.planSequence) .. ":" .. tostring(at)
    if expiry.armedFor == key then return false end
    expiry.armedFor = key
    -- One second past the deadline: the plan reads "expired" once the clock has
    -- reached it, and a timer that woke a frame early would repaint it as active.
    local delay = at - now + 1
    if delay < 0 then delay = 0 end
    local ok = pcall(timer.After, delay, function()
        if expiry.armedFor ~= key then return end
        expiry.armedFor = nil
        if view.container ~= nil and call(view.container, "IsVisible") == true then
            BBB:TasksViewRefresh()
            return
        end
        view.dirty = true
        if type(UI.RefreshSectionBadge) == "function" then
            pcall(UI.RefreshSectionBadge, SECTION_ID)
        end
    end)
    if not ok then expiry.armedFor = nil end
    return ok
end

local function currentRows()
    local key = planKey()
    if cached.key ~= key then
        cached.key, cached.rows = key, readRows()
        armExpiry()
    end
    return cached.rows
end

-- ── The windows and the fight the verdicts read ─────────────────────────────
--
-- A row's state reads windows the player opens elsewhere — the auction house, the
-- mailbox, the bank, a merchant, a profession — and combat. A list left saying
-- "queued" after the mailbox opened would send the player somewhere they already
-- are, so each of these edges re-reads the verdicts: at once while the section is on
-- screen, on its next showing otherwise. Through Collectors' fan-out, each in its
-- own pcall, never a bare RegisterEvent (the shell's rule 5), and wired on first
-- use rather than at load: a player who never opens the window pays for none.
local HOST_EVENTS = {
    "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "MAIL_SHOW", "MAIL_CLOSED",
    "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "MERCHANT_SHOW", "MERCHANT_CLOSED",
    "TRADE_SKILL_SHOW", "TRADE_SKILL_CLOSE", "CRAFT_SHOW", "CRAFT_CLOSE",
    "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
}

local function ensureListening()
    if view.listening then return end
    view.listening = true
    if type(BBB.AddEventListener) ~= "function" then return end
    for i = 1, #HOST_EVENTS do
        pcall(BBB.AddEventListener, BBB, HOST_EVENTS[i], "OnTasksViewHostChanged")
    end
end

local function visible()
    local container = view.container
    return container ~= nil and call(container, "IsVisible") == true
end

--- Repaint the section from the plan, now. Answers whether it painted.
function BBB:TasksViewRefresh()
    if view.container == nil or view.painting then return false end
    view.painting = true
    local ok, painted = pcall(paint)
    view.painting = false
    view.dirty = not ok
    -- The rows just read are the badge's too, and the plan they came from arms its
    -- expiry.
    cached.key, cached.rows = planKey(), view.rows
    armExpiry()
    if type(UI.RefreshSectionBadge) == "function" then
        pcall(UI.RefreshSectionBadge, SECTION_ID)
    end
    return ok and painted == true
end

function BBB:OnTasksViewHostChanged()
    invalidations = invalidations + 1
    if visible() then
        self:TasksViewRefresh()
    else
        view.dirty = true
        if type(UI.RefreshSectionBadge) == "function" then
            pcall(UI.RefreshSectionBadge, SECTION_ID)
        end
    end
end

--- The section's own container, for the frame walks and the harness.
function BBB:TasksViewFrame() return view.container end

-- ── The build ───────────────────────────────────────────────────────────────
--
-- One UI.Stack (spec section 3.2): the title row (24), the hidden-row banner (only
-- while there is something to say), the list taking the rest, and the action bar
-- (48) at the foot. Built once, on the section's first selection.

-- The meta line starts where the heading ends, so the two never share ink.
local function placeMeta(titleRow)
    local meta = view.meta
    if meta == nil or titleRow == nil then return end
    local left = UI.TextWidth(titleRow.heading, 0) + themeSpace("lg", 12)
    call(meta, "ClearAllPoints")
    call(meta, "SetPoint", "TOPLEFT", titleRow, "TOPLEFT", left, -4)
    call(meta, "SetPoint", "TOPRIGHT", titleRow, "TOPRIGHT", 0, -4)
end

local function build(container, win)
    view.container, view.window = container, win
    if type(UI.Stack) ~= "function" or type(UI.List) ~= "function"
        or type(UI.ActionBar) ~= "function" then
        return true
    end
    local stack = UI.Stack(container, {
        gap = "sm",
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
                  { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } },
    })
    if stack == nil then return true end
    view.stack, container.stack = stack, stack
    local host = stack:Host()

    local rowHeight = themeRow("nav", 24)
    local titleRow = UI.Frame(host, { height = rowHeight })
    container.titleRow = titleRow
    if titleRow then
        titleRow.heading = UI.Label(titleRow, {
            font = "head", color = "text.hi",
            point = { "LEFT", titleRow, "LEFT", 0, 0 },
        })
        if titleRow.heading then
            titleRow.heading:SetResolver(function() return sectionWord(SECTION_ID) end)
        end
        view.meta = UI.TextBlock(titleRow, {
            maxLines = 1, font = "small", color = "text.mid", justify = "RIGHT",
        })
        container.meta = view.meta
        placeMeta(titleRow)
        stack:Add(titleRow, { height = rowHeight })
    end

    view.banner = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    container.banner = view.banner
    if view.banner then
        call(view.banner, "Hide")
        stack:Add(view.banner, { measure = true })
    end

    view.provider = makeProvider()
    -- A list body wears the panel ground and a hard edge (spec section 1.3), so the
    -- table reads as one surface down to the action bar however few rows it holds.
    -- The stack's fill slot hands the list its size (UI.List's SetListSize seam), and
    -- a size handed over there supersedes whatever the list's own follow had armed.
    view.list = UI.List(host, {
        sectionId = SECTION_ID, selectionMode = "single",
        bg = "bg.panel", border = "line.hard",
        onSelectionChanged = function() paintBar() end,
        -- A double-click is the Go to press, for the row it lands on.
        onActivate = function(id) goTo(view.rows[id]) end,
    })
    container.list = view.list
    if view.list then stack:Add(view.list, { fill = true, min = 60 }) end

    view.bar = UI.ActionBar(host, {})
    container.bar = view.bar
    if view.bar then
        -- "Go to": a plain press, because navigation is not an economic action. Its
        -- caption is a Label of ours fed a resolver, for the reason the shell's own
        -- steppers take one, and it tells the bar how wide it needs to be.
        view.go = UI.Button(view.bar.slots.primary, {
            kind = "primary", onClick = function() goTo(selectedRow()) end,
        })
        if view.go then
            view.go.label = UI.Label(view.go, {
                font = "body", color = "accent.text", justify = "CENTER",
                point = { "CENTER", view.go, "CENTER", 0, 0 },
            })
            if view.go.label then
                view.go.label:SetResolver(function() return goToText(view.goSection) end)
            end
            function view.go:SetBarMode() end
            function view.go:BarPressWidth()
                local caption = self.label and UI.TextWidth(self.label, 0) or 0
                return caption + 2 * themeSpace("lg", 12)
            end
            call(view.go, "Hide")
        end
        view.ack = UI.Button(view.bar.slots.secondary, {
            kind = "secondary", caption = "ACKNOWLEDGE", width = ACK_WIDTH,
            onClick = function() acknowledge(selectedRow()) end,
        })
        if view.ack then call(view.ack, "Hide") end
        container.go, container.ack = view.go, view.ack
        stack:Add(view.bar, { measure = true })
    end

    -- A font that moved moves the heading's width, and the meta line starts after it.
    function container:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "scale" then return end
        placeMeta(titleRow)
        if view.stack then view.stack:Reflow() end
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(container) end

    -- Shown again after the player looked elsewhere: repaint only if a window or the
    -- fight moved the verdicts while the section was out of sight.
    call(container, "SetScript", "OnShow", function()
        if view.dirty then BBB:TasksViewRefresh() end
    end)

    ensureListening()
    stack:Reflow()
    BBB:TasksViewRefresh()
    return true
end

-- ── The registration ────────────────────────────────────────────────────────

local entry = {}

entry.build = function(container, win)
    return build(container, win)
end

entry.activate = function()
    return BBB:TasksViewRefresh()
end

-- The nav row's badge (spec section 1.4): warn with the count of blocked rows while
-- any row is blocked, else ok with the count of ready rows, else nothing.
entry.badge = function()
    ensureListening()
    local rows = currentRows()
    if type(rows) ~= "table" or #rows == 0 then return nil end
    local ready, blocked = 0, 0
    for i = 1, #rows do
        local state = rows[i].state
        if state == "ready" then ready = ready + 1 end
        if state == "blocked" then blocked = blocked + 1 end
    end
    if blocked > 0 then return "warn", blocked end
    if ready > 0 then return "ok", ready end
    return nil
end

if type(UI.RegisterSection) == "function" then
    UI.RegisterSection(SECTION_ID, entry)
end
