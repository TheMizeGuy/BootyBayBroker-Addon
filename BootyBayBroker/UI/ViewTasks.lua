-- UI/ViewTasks.lua — the Tasks section: the plan's own task list, every family in one
-- table, with a press that opens the section working each task and an Acknowledge press
-- for the note kinds (spec 2026-09-22 section 3.2). A workflow surface, not a price
-- surface: no money and no price accessor. It performs nothing ("Go to" navigates,
-- "Acknowledge" calls what `/bbb tasks ack <n>` calls). Row numbers and hidden rows are
-- the slash arm's; website text goes through the untrusted setter; a row's state is the
-- eligibility choke's verdict, re-read on opening and on window edges, never a timer; with
-- no list the section is never a dead page.

local _, BBB = ...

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

-- The admission bounds the plan ingest enforced (WorkflowPlan.lua's
-- MAX_WORKFLOW_TITLE_BYTES, and MAX_WORKFLOW_CHARACTER_UNITS' 64 UTF-16 units at three
-- UTF-8 bytes each), so every accepted string renders whole.
local TITLE_BYTES = 480
local CHARACTER_BYTES = 192
-- And MAX_WORKFLOW_BODY_BYTES for a task's body, drawn in at most DETAIL_LINES lines:
-- the wire's longest body needs more at the default window, so the block's hover carries
-- the whole of it.
local BODY_BYTES = 2000
local DETAIL_LINES = 3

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
    pick = function()
        return label("UI_TASKS_PICK",
            "Select a task to see where to do it.")
    end,
    titleNone = function() return label("UI_TASKS_TITLE_NONE", "No task list yet") end,
    -- A standalone install waits on no delivery, so its title says no "yet".
    titleStandalone = function() return label("UI_TASKS_TITLE_STANDALONE", "No task list") end,
    titleExpired = function()
        return label("UI_TASKS_TITLE_EXPIRED", "Your task list is out of date")
    end,
    titleNoClock = function()
        return label("UI_TASKS_TITLE_NO_CLOCK", "Waiting for the game's clock")
    end,
    titleEmpty = function() return label("UI_TASKS_TITLE_EMPTY", "Your task list is empty") end,
    titleNoLane = function() return label("UI_TASKS_TITLE_NO_LANE", "No task lists here") end,
    titleHidden = function()
        return label("UI_TASKS_TITLE_HIDDEN", "Nothing on your task list can be shown")
    end,
    -- The how-to an empty section shows, one step a line: the one menu state that sends
    -- the player to the site, because a task list is made there and nowhere else.
    stepInstall = function()
        return label("UI_TASKS_STEP_INSTALL", "Install the desktop app from bootybaybroker.com.")
    end,
    stepMake = function()
        return label("UI_TASKS_STEP_MAKE", "Write notes under In-game tasks on bootybaybroker.com.")
    end,
    stepPublish = function() return label("UI_TASKS_STEP_PUBLISH", "Press Publish there.") end,
    stepReload = function()
        return label("UI_TASKS_STEP_RELOAD", "With the desktop app running, press Reload now.")
    end,
    -- A client with no character lane (plain Classic Era) has no task list to wait
    -- for: the words Mail and Destroy use for the same fact.
    noneNoLane = function()
        return label("UI_TASKS_NONE_NO_LANE",
            "Task lists are not available on this version of WoW.")
    end,
    expired = function() return label("UI_TASKS_EXPIRED", "It has expired.") end,
    noClock = function()
        return label("UI_TASKS_NO_CLOCK",
            "The game has not given a time yet, so the task list cannot be shown.")
    end,
    empty = function()
        return label("UI_TASKS_EMPTY", "Nothing on it is for this account right now.")
    end,
    reload = function() return label("UI_TASKS_RELOAD", "Reload now") end,
    withoutList = function()
        return label("UI_TASKS_WITHOUT_LIST", "You can use these without a task list:")
    end,
    detailAnywhere = function() return label("UI_TASKS_DETAIL_ANYWHERE", "Anywhere") end,
    detailNote = function()
        return label("UI_TASKS_DETAIL_NOTE", "Read it, then acknowledge")
    end,
    detailAcked = function() return label("UI_TASKS_DETAIL_ACKED", "Acknowledged") end,
    detailRead = function() return label("UI_TASKS_DETAIL_READ", "Read it") end,
    detailByHand = function() return label("UI_TASKS_DETAIL_BY_HAND", "Do it by hand") end,
    whyPaused = function() return label("UI_TASKS_WHY_PAUSED", "Paused") end,
    wordToRead = function() return label("UI_TASKS_STATE_TO_READ", "To read") end,
    wordByHand = function() return label("UI_ACTION_TITLE_GUIDED", "Your move") end,
    noteSyncOff = function()
        return label("UI_TASKS_NOTE_SYNC_OFF",
            "a note on your task list; to acknowledge it, turn on \"Results of tasks you run in"
            .. " game\" in the desktop app.")
    end,
    noteSyncUnknown = function()
        return label("UI_TASKS_NOTE_SYNC_UNKNOWN",
            "a note on your task list; you can acknowledge it when \"Results of tasks you run in"
            .. " game\" is on in the desktop app.")
    end,
    complete = function()
        return label("UI_TASKS_COMPLETE_BECAUSE", "nothing is left to do on this task.")
    end,
    readyGather = function()
        return label("UI_TASKS_READY_GATHER",
            "collect them anywhere; the Crafting section's Gather tab counts what you have.")
    end,
    whyTaskExpired = function() return label("UI_TASKS_WHY_TASK_EXPIRED", "This task expired") end,
    taskExpired = function()
        return label("UI_TASKS_TASK_EXPIRED_BECAUSE", "this task expired.")
    end,
}

local function expiredAtText(stamp)
    return BBB.FormatLabel("UI_TASKS_EXPIRED_AT", "It expired at %s.", stamp)
end

-- The title row's meta: how many tasks the list holds, and the clock it is good until
-- where the plan names one. A static stamp, never a countdown: the expiry is one timer.
local function metaText(count, untilStamp)
    if untilStamp ~= nil then
        if count == 1 then
            return BBB.FormatLabel("UI_TASKS_META_ONE_UNTIL", "%d task · until %s", count,
                untilStamp)
        end
        return BBB.FormatLabel("UI_TASKS_META_MANY_UNTIL", "%d tasks · until %s", count,
            untilStamp)
    end
    if count == 1 then
        return BBB.FormatLabel("UI_TASKS_META_ONE", "%d task", count)
    end
    return BBB.FormatLabel("UI_TASKS_META_MANY", "%d tasks", count)
end

-- A task's progress in a few words ("20 of 40 done").
local function progressText(done, requested)
    return BBB.FormatLabel("UI_TASKS_DETAIL_PROGRESS", "%d of %d done", done, requested)
end

local function forText(name)
    return BBB.FormatLabel("UI_TASKS_DETAIL_FOR", "For %s", name)
end

local function goToText(sectionId)
    return BBB.FormatLabel("UI_TASKS_GO_TO", "Go to %s", sectionWord(sectionId))
end

-- ── Where a task runs ───────────────────────────────────────────────────────
--
-- The window a family's call needs open (WorkflowPlan.lua's WORKFLOW_ACTION_FRAMES),
-- named as a noun for a row that can run there now and as an instruction for a row
-- waiting on it: whole phrases, since a translation's article and case follow the verb. A
-- kind with no window runs anywhere.
local PLACE_TEXT = {
    auction = function() return label("UI_TASKS_PLACE_AH", "Auction house") end,
    mailbox = function() return label("UI_TASKS_PLACE_MAILBOX", "Mailbox") end,
    merchant = function() return label("UI_TASKS_PLACE_MERCHANT", "Merchant window") end,
    bank = function() return label("UI_TASKS_PLACE_BANK", "Bank") end,
    profession = function()
        return label("UI_TASKS_PLACE_PROFESSION", "Profession window")
    end,
}

local OPEN_TEXT = {
    auction = function() return label("UI_TASKS_OPEN_AH", "Open the auction house") end,
    mailbox = function() return label("UI_TASKS_OPEN_MAILBOX", "Open a mailbox") end,
    merchant = function() return label("UI_TASKS_OPEN_MERCHANT", "Talk to a merchant") end,
    bank = function() return label("UI_TASKS_OPEN_BANK", "Open your bank") end,
    profession = function()
        return label("UI_TASKS_OPEN_PROFESSION", "Open the profession window")
    end,
}

-- And a third time, as the selected row's state line after "Waiting:": a lower-case
-- fragment, one whole one per window, so no noun is spliced into a frame and the line
-- carries one colon, the bar's own.
local QUEUED_TEXT = {
    auction = function()
        return label("UI_TASKS_QUEUED_AH", "you can do it once the auction house is open.")
    end,
    mailbox = function()
        return label("UI_TASKS_QUEUED_MAILBOX", "you can do it once a mailbox is open.")
    end,
    merchant = function()
        return label("UI_TASKS_QUEUED_MERCHANT", "you can do it while you talk to a merchant.")
    end,
    bank = function()
        return label("UI_TASKS_QUEUED_BANK", "you can do it once your bank is open.")
    end,
    profession = function()
        return label("UI_TASKS_QUEUED_PROFESSION",
            "you can do it once the profession window is open.")
    end,
}

local PLACE_OF_KIND = {
    buy = "auction", post = "auction", cancel_scan = "auction",
    craft = "profession", mail = "mailbox", vendor = "merchant", move = "bank",
}

local function placeText(kind)
    local resolver = PLACE_TEXT[PLACE_OF_KIND[kind] or ""]
    if resolver == nil then return nil end
    return resolver()
end

local function openText(kind)
    local resolver = OPEN_TEXT[PLACE_OF_KIND[kind] or ""]
    if resolver == nil then return nil end
    return resolver()
end

-- The short reasons a blocked row's Details cell carries, by the choke's refusal
-- word. The whole sentence is the action bar's when the row is selected; these are
-- the cell's few words. A refusal not named here reads the general one.
local WHY_TEXT = {
    adapter_disabled = function() return label("UI_TASKS_WHY_OFF", "Switched off in the addon") end,
    adapter_unsupported = function()
        return label("UI_TASKS_WHY_UNSUPPORTED", "Not on this version of WoW")
    end,
    wrong_character = function()
        return label("UI_TASKS_WHY_CHARACTER", "Another character's task")
    end,
    wrong_realm = function() return label("UI_TASKS_WHY_REALM", "Another realm's task") end,
    in_combat = function() return label("UI_TASKS_WHY_COMBAT", "In combat") end,
    plan_stale = function() return label("UI_TASKS_WHY_STALE", "Task list out of date") end,
}

local function whyNeutralText()
    return label("UI_TASKS_WHY_NEUTRAL", "At a neutral auction house")
end

-- The website's sentence for a switched-off row whose own family it switched off for
-- this addon release, or nil: "in the addon" would not be true of it. The row carries
-- its family from the read (`refusedFamily`), since a row's cell asks on every bind.
local function releaseOffText(row)
    if row == nil or row.reason ~= "adapter_disabled" or row.family == nil then return nil end
    local said = BBB.ActionFamilyReleaseOffText
    if type(said) ~= "function" then return nil end
    local ok, text = pcall(said, BBB, row.family)
    if ok and type(text) == "string" then return text end
    return nil
end

local function whyOtherText() return label("UI_TASKS_WHY_OTHER", "Cannot run here") end

-- Whether the receipts lane can keep an acknowledgement here: "on", "off" where the
-- desktop app's own policy names the task lane switched off, else "unknown" (no policy,
-- or one this account era cannot read), which is not a switch the player turned.
local function noteSync()
    local fn = BBB.TaskSyncAllowed
    if type(fn) ~= "function" then return "unknown" end
    local ok, allowed = pcall(fn, BBB)
    if ok and allowed == true then return "on" end
    local policy = BBB.appInfo
    if type(policy) == "table" and policy.taskSyncEnabled == false then return "off" end
    return "unknown"
end

local function noteSyncText(sync)
    if sync == "off" then return TEXT.noteSyncOff() end
    return TEXT.noteSyncUnknown()
end

-- The choke's refusal sentence for a row, or nil where it has none: another character's
-- task names that character where the list does.
local function blockedText(row)
    local fn = BBB.LogisticsBlockedText
    if type(fn) ~= "function" then return nil end
    local ok, text = pcall(fn, BBB, row.reason, row.family, row.assigned)
    if ok and type(text) == "string" then return text end
    return nil
end

-- A task partly done leads its state line with how far it got.
local function withProgress(row, sentence)
    if row == nil or row.done == nil or row.requested == nil or row.done >= row.requested
        or type(sentence) ~= "string" then
        return sentence
    end
    return BBB.FormatLabel("UI_TASKS_PROGRESS_BECAUSE", "%d of %d done; %s", row.done,
        row.requested, sentence)
end

-- The row states: the badge the row wears (a shared status id from UI.STATUS_IDS, so
-- "Blocked" is the same amber mark here as in every list, or a tone and a word of this
-- section's own), the overview group it is counted under, the action bar's kind that
-- wears the same register on the state line, and the sentence that says why. A queued
-- row reads "Waiting" in the info register: its window is shut, which is not a fault.
-- A task for another character or realm is queued in the muted register, not blocked:
-- it is that character's to do.
local STATES = {
    ready = {
        status = "ready", group = "ready", barKind = "done",
        because = function(row)
            if row ~= nil and row.kind == "gather" then return TEXT.readyGather() end
            return withProgress(row, BBB.FormatLabel("UI_TASKS_READY_BECAUSE",
                "you can do it now in the %s section.", sectionWord(row.section)))
        end,
    },
    queued = {
        -- The bar's info kind, so its mark is the row badge's own "i".
        status = "waiting", group = "waiting", barKind = "pending",
        because = function(row)
            local resolver = row and QUEUED_TEXT[PLACE_OF_KIND[row.kind] or ""] or nil
            if resolver ~= nil then return withProgress(row, resolver()) end
            if type(BBB.LogisticsBlockedText) == "function" then
                local ok, text = pcall(BBB.LogisticsBlockedText, BBB, "house_closed")
                if ok and type(text) == "string" then return withProgress(row, text) end
            end
            return withProgress(row,
                label("UI_TASKS_QUEUED_BECAUSE", "you can do it once its window is open."))
        end,
    },
    blocked = {
        status = "blocked", group = "blocked", barKind = "stale",
        -- The choke's own sentence, unchanged. At a neutral auction house the scope's
        -- wire word is not the reason: the player is on the task's own realm, so the
        -- row says what the auction surfaces say.
        because = function(row)
            if row ~= nil and row.cause == "task_expired" then return TEXT.taskExpired() end
            if row ~= nil and row.cause == "neutral_house"
                and type(BBB.WorkflowNeutralHouseText) == "function" then
                local ok, text = pcall(BBB.WorkflowNeutralHouseText, BBB)
                if ok and type(text) == "string" then return text end
            end
            local released = releaseOffText(row)
            if released ~= nil then return released end
            return blockedText(row)
                or label("UI_TASKS_BLOCKED_BECAUSE", "this task cannot run here.")
        end,
    },
    elsewhere = {
        status = "queued", group = "queued", barKind = "disarmed",
        because = function(row)
            return blockedText(row)
                or label("UI_TASKS_BLOCKED_BECAUSE", "this task cannot run here.")
        end,
    },
    -- The game refused the family's call here (a latch this session, or the guided
    -- fallback a refusal persisted): the player makes it in the game's own window.
    handOnly = {
        tone = "info", word = TEXT.wordByHand, mark = "byHand", group = "handOnly",
        barKind = "pending",
        because = function(row)
            local said = nil
            local fn = BBB.ActionReasonText
            if type(fn) == "function" then
                local ok, text = pcall(fn, BBB, "player_executes")
                if ok and type(text) == "string" then said = text end
            end
            return withProgress(row, said
                or label("UI_TASKS_BLOCKED_BECAUSE", "this task cannot run here."))
        end,
    },
    -- A note: read, then acknowledged where the task lane keeps the answer.
    -- The word alone while the answer is kept: the Acknowledge press beside it is the ask.
    -- `mark`: the kit's own mark, so a note is not Waiting's twin (ownMark).
    waiting = {
        tone = "info", word = TEXT.wordToRead, mark = "toRead", group = "toRead",
        barKind = "guided",
        because = function(row)
            if row ~= nil and row.sync ~= nil and row.sync ~= "on" then
                return noteSyncText(row.sync)
            end
            return nil
        end,
    },
    -- Two sentences, by where the answer is: queued on this device, where the next
    -- reload or logout hands it to the desktop app, or already delivered by it.
    done = {
        status = "done", group = "done", barKind = "done",
        because = function(row)
            if row ~= nil and row.reason == "delivered" then
                return label("UI_TASKS_DONE_SYNCED_BECAUSE",
                    "acknowledged; the desktop app has synced it.")
            end
            return label("UI_TASKS_DONE_BECAUSE", "acknowledged; reload or log out to sync it.")
        end,
    },
    -- An action task whose own progress reached what it asks for.
    complete = {
        status = "done", group = "done", barKind = "done",
        because = function() return TEXT.complete() end,
    },
}

-- The kit's own mark a state or overview group names beside its word, on Retail and WoW
-- Forever (BBB.FIRST_OPEN); the Classic manifests keep the tone's mark.
local function ownMark(entry)
    if BBB.FIRST_OPEN ~= true or entry == nil then return nil end
    return entry.mark
end

-- The state's word, through the shared vocabulary or the state's own, resolved at
-- call time.
local function stateWord(state)
    local entry = STATES[state]
    if entry == nil then return nil end
    if entry.word ~= nil then return entry.word() end
    if type(UI.StatusWord) ~= "function" then return nil end
    return UI.StatusWord(entry.status)
end

-- What a row's Details cell says: where it runs, what it waits for, or why it cannot.
local function detailText(row)
    local state = row.state
    if state == "ready" then
        if row.done ~= nil and row.requested ~= nil then
            return progressText(row.done, row.requested)
        end
        return placeText(row.kind) or TEXT.detailAnywhere()
    elseif state == "queued" then
        return openText(row.kind) or whyOtherText()
    elseif state == "blocked" then
        if row.cause == "task_expired" then return TEXT.whyTaskExpired() end
        if row.cause == "neutral_house" then return whyNeutralText() end
        if releaseOffText(row) ~= nil then return TEXT.whyPaused() end
        local resolver = WHY_TEXT[row.reason or ""]
        if resolver ~= nil then return resolver() end
        return whyOtherText()
    elseif state == "elsewhere" then
        if row.reason == "wrong_character" and type(row.assigned) == "string" then
            return forText(row.assigned)
        end
        local resolver = WHY_TEXT[row.reason or ""]
        if resolver ~= nil then return resolver() end
        return whyOtherText()
    elseif state == "handOnly" then
        return TEXT.detailByHand()
    elseif state == "waiting" then
        if row.sync ~= nil and row.sync ~= "on" then return TEXT.detailRead() end
        return TEXT.detailNote()
    elseif state == "complete" then
        return progressText(row.requested or 0, row.requested or 0)
    end
    return TEXT.detailAcked()
end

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

-- A MOVE'S BANK LEG, FOR THE ROW'S WORDS ONLY: the choke names no window for a move, so a
-- bank move would read "Ready" anywhere while the Warehouse section lists it as waiting.
-- The leg is read as that section and the adapter read it (`BBB:MoveEndpoint`, shut only
-- on its own `house_closed`), one answer per endpoint per read. DISPLAY ONLY: it arms and
-- refuses nothing; a client without the reader keeps the choke's answer.
local function legShut(place, shut)
    if type(place) ~= "string" or place == "bags" then return false end
    local known = shut[place]
    if known == nil then
        local containers, why = ask("MoveEndpoint", place)
        known = containers == nil and why == "house_closed"
        shut[place] = known
    end
    return known
end

local function moveWaitsOnBank(block, shut)
    if type(block) ~= "table" then return false end
    return legShut(block.from, shut) or legShut(block.to, shut)
end

-- The choke's verdict on one task, as this section's five states. A done note's
-- reason says where its answer is, for the sentence that goes with it. A refusal's
-- fourth answer (the neutral house's) rides along as its cause. `shut` is the read's
-- own memo of the move endpoints (`legShut`).
-- The family a task switched off at the choke belongs to, which the refusal does not
-- name: a vendor task's own direction picks one of its two arms.
local function refusedFamily(task)
    if task.kind == "vendor" then
        local identity = ask("WorkflowTaskIdentity", task.taskUid)
        local direction = type(identity) == "table" and identity.direction or nil
        if direction == "sell" then return "vendor_sell" end
        if direction == "buy" then return "vendor_buy" end
        return nil
    end
    local families = ask("ActionFamiliesForKind", task.kind)
    return type(families) == "table" and families[1] or nil
end

-- HOW FAR AN ACTION TASK GOT, FOR THE ROW'S WORDS ONLY: the plan's own count, or the
-- family's own running total on this character where that is larger (each family's
-- published reader, the one its own section shows). A gather or a cancel sweep asks for
-- no quantity it could finish, so it never reads done. DISPLAY ONLY: it arms and refuses
-- nothing.
local PROGRESS = {
    buy = function(task, requested)
        local left = ask("AHBuyRemaining", task)
        if type(left) ~= "number" then return nil end
        return requested - left
    end,
    craft = function(task) return ask("CraftTaskProgress", task) end,
    move = function(task)
        local progress = ask("MoveProgress", task.taskUid)
        return type(progress) == "table" and tonumber(progress.qty) or nil
    end,
    destroy = function(task)
        local progress = ask("DestroyProgress", task.taskUid)
        return type(progress) == "table" and tonumber(progress.qty) or nil
    end,
    vendor = function(task)
        local progress = ask("VendorBuyProgress", task.taskUid)
        return type(progress) == "table" and tonumber(progress.qty) or nil
    end,
}

local NO_PROGRESS_KINDS = { gather = true, cancel_scan = true }

local function wholeCount(value)
    value = tonumber(value)
    if value == nil or value ~= value or value <= 0 or value == math.huge then return nil end
    return math.floor(value)
end

-- `done, requested` where some of the task is done, else nil.
local function progressOf(task)
    if NO_PROGRESS_KINDS[task.kind] or isNote(task.kind) then return nil end
    local plan = type(task.progress) == "table" and task.progress or nil
    local requested = wholeCount(task.requestedQty) or (plan and wholeCount(plan.requestedQty))
    if requested == nil then return nil end
    local done = plan and wholeCount(plan.qty) or 0
    local reader = PROGRESS[task.kind]
    if reader ~= nil then
        local ok, own = pcall(reader, task, requested)
        own = ok and wholeCount(own) or nil
        if own ~= nil and own > done then done = own end
    end
    if done <= 0 then return nil end
    if done > requested then done = requested end
    return done, requested
end

-- Whether a task names a character other than the one playing. The wire's string is
-- compared whole, as the choke compares it.
local function assignedElsewhere(task)
    local assigned = task.assignedCharacter
    if type(assigned) ~= "string" then return false end
    local name = ask("GetPlayerName")
    return type(name) ~= "string" or name ~= assigned
end

-- Whether the game refused this family's call here: the session latch the capability
-- probe reports (`cause`, the probe's own word), or the guided fallback a refusal
-- persisted (`StoredActionMechanism`), which only a refusal writes.
local function refusedHere(task, cause)
    if cause == "unverified_client" then return true end
    local family = refusedFamily(task)
    if family == nil then return false end
    return ask("StoredActionMechanism", family) == "player-executes"
end

-- Whether a task's own good-until time has passed by the server clock. Display only.
local function taskExpired(task)
    local untilAt = tonumber(task.validUntil)
    if untilAt == nil or untilAt ~= untilAt then return false end
    local now = ask("ServerNow")
    return type(now) == "number" and now == now and now >= untilAt
end

local function verdict(task, shut, done, requested)
    if isNote(task.kind) then
        local yes, delivered = acknowledged(task)
        if yes then return "done", delivered and "delivered" or "pending" end
        return "waiting"
    end
    if done ~= nil and done >= requested then return "complete" end
    local block, reason, _, cause = ask("WorkflowActionTask", task.taskUid)
    if block ~= nil then
        if task.kind == "move" and moveWaitsOnBank(block, shut) then
            return "queued", "house_closed"
        end
        if refusedHere(task, nil) then return "handOnly" end
        return "ready"
    end
    -- A family's own window probe can refuse before the choke's scope and character
    -- gates are asked: another realm's or character's task reads as theirs, never as a
    -- window this one should open. Asked in the choke's order; an absent reader keeps
    -- the choke's answer.
    if reason == "house_closed" then
        local inScope, axis = ask("MatchesWorkflowScope", task.scopeKind, task.scopeValue,
            task.scopeGameVersion)
        if inScope == false then
            return "elsewhere", axis == "character" and "wrong_character" or "wrong_realm"
        end
        if assignedElsewhere(task) then return "elsewhere", "wrong_character" end
        return "queued", reason
    end
    if reason == "wrong_character" or (reason == "wrong_realm" and cause ~= "neutral_house") then
        return "elsewhere", reason
    end
    if reason == "adapter_unsupported" and refusedHere(task, cause) then
        return "handOnly", reason, cause
    end
    -- The choke says plan_stale for the list's expiry and for the task's own `validUntil`
    -- alike; rows exist only under a current list, so a passed `validUntil` is the task's.
    if reason == "plan_stale" and taskExpired(task) then
        return "blocked", reason, "task_expired"
    end
    return "blocked", reason or "validation_failed", cause
end

-- ── The view ────────────────────────────────────────────────────────────────

local view = {
    container = nil, window = nil, list = nil, provider = nil, bar = nil,
    rows = {}, painting = false, dirty = true, listening = false,
    fighting = false,
}

-- THE COLUMNS, in two sets: the For column only while some row names a character (UI.List
-- rebuilds its heads when the set changes). The Details column says where a task runs or
-- why it cannot.
local SAMPLED_STATES = { "ready", "queued", "blocked", "elsewhere", "handOnly", "waiting",
    "done" }

local function statusSample()
    local widest, wide = "", 0
    for _, id in ipairs(SAMPLED_STATES) do
        local word = stateWord(id)
        if type(word) == "string" and #word > wide then widest, wide = word, #word end
    end
    return widest
end

-- The widest State word the rows say now (`view.writtenStates`, set by the fill): the
-- column's floor, so it shrinks to them before Details or Kind drops.
local function writtenStateSample(measure)
    local best, widest = nil, -1
    for _, word in ipairs(view.writtenStates or {}) do
        local width = type(measure) == "function" and measure(word) or #word
        if width > widest then best, widest = word, width end
    end
    return best
end

-- The Details column is measured from the widest string the rows carry and gives way
-- (dropOrder) rather than cut (the selected row's state line says it whole). The title's
-- floor is the widest title up to a typical length, so a narrow well drops Details
-- before it cuts ordinary titles; a longer title is cut with its whole string on hover.
local TITLE_SAMPLE_BYTES = 34

-- The widest of `texts` as the column draws them (`measure`), or nil for none.
function view.widestOf(texts, measure)
    local best, widest = nil, -1
    for _, text in ipairs(texts or {}) do
        local width = type(measure) == "function" and measure(text) or #text
        if width > widest then best, widest = text, width end
    end
    return best
end

local function detailsSample(measure)
    return view.widestOf(view.detailsSamples, measure) or OPEN_TEXT.auction()
end

-- The longest of `texts` by its bytes: the floor the title and Details columns keep
-- (`floorSample`), so each gives way at the width it always gave way at.
function view.longestOf(texts)
    local best = nil
    for _, text in ipairs(texts or {}) do
        if best == nil or #text > #best then best = text end
    end
    return best
end

local function detailsFloor()
    return view.longestOf(view.detailsSamples) or OPEN_TEXT.auction()
end

-- The widest Details the rows draw: the room those words keep (UI.List `want`).
local function detailsWant(measure) return view.widestOf(view.detailsSamples, measure) end

-- The floor every title column keeps however short the list's titles are: a typical
-- task title, so a narrow well gives the Details column up before the titles shrink.
local TITLE_FLOOR_SAMPLE = "Craft 4 Bolt of Linen Cloth"

local function titleFloor()
    local sample = view.longestOf(view.titleSamples)
    if sample == nil or #sample < #TITLE_FLOOR_SAMPLE then return TITLE_FLOOR_SAMPLE end
    return sample
end

-- The widest whole title the rows draw: the room the titles keep (UI.List `want`).
local function titleWant(measure) return view.widestOf(view.titleWants, measure) end

-- The sections a task can send the player to, each named by its nav word in the Kind
-- column; the column measures the widest of them so a translation longer than the
-- English is never cut.
local KIND_SECTIONS = { "shopping", "auctioning", "cancel", "crafting", "mail", "vendor",
    "warehouse", "destroy" }

local function kindSample(measure)
    local widest, width = TEXT.kindNote(), -1
    for _, id in ipairs(KIND_SECTIONS) do
        local word = sectionWord(id)
        local w = type(measure) == "function" and measure(word) or #word
        if w > width then widest, width = word, w end
    end
    local note = TEXT.kindNote()
    local w = type(measure) == "function" and measure(note) or #note
    if w > width then widest = note end
    return widest
end

local function titleSample(measure)
    local sample = view.widestOf(view.titleSamples, measure)
    if sample == nil then return TITLE_FLOOR_SAMPLE end
    local width = type(measure) == "function" and measure or string.len
    if width(sample) < width(TITLE_FLOOR_SAMPLE) then return TITLE_FLOOR_SAMPLE end
    return sample
end

-- The section's mark before the Kind word, in the room the column's inset keeps in front of
-- it (paintKindMark): the mark, then the sm gap to the word.
local KIND_MARK_UNITS = 12
local KIND_MARK_GAP = 4

-- The task leads its row in text.hi; the kind and the details are what the row is about,
-- in text.mid (rule L1 holds it on both stripes and under the hover and selection).
local function columns(withFor, unmarked)
    local set = {
        -- 44 rather than section 3.2's 32: a numeric head is right-justified clear of
        -- the 9-unit sort arrow, and "No." plus that reserve needs 33 units at the
        -- shipped face and 41 at a translation's 1.4x width. Quiet: the number is the
        -- slash arm's handle for the row, and the title is what the row says.
        { key = "num", titleId = "NUM", cell = "num", width = 44, color = "text.low" },
        -- The title takes twice the Details column's share of the room left over, and
        -- never less than the list's longest title up to a typical title's length
        -- (titleSample): in the minimum window's 528-unit well, or at a large text
        -- scale, the For and Details columns give way before an ordinary title is cut.
        { key = "task", titleId = "TASK", cell = "text", flex = 2,
          sample = titleSample, floorSample = titleFloor, want = titleWant },
        -- The kind reads as a section's nav word, measured (kindSample), so a longer
        -- translation widens it; its mark stands in the inset, inside the 96 units the
        -- column has always taken at the shipped face. A word that needs the mark's room
        -- takes the column without it (`unmarked`, view.kindMarked).
        -- It comes in only beside whole titles and Details (`yields`), as 0.55 brought it in.
        unmarked and { key = "kind", titleId = "KIND", cell = "text", width = 96,
          dropOrder = 1, yields = true, sample = kindSample, color = "text.mid" }
        or { key = "kind", titleId = "KIND", cell = "text",
          width = 96 - KIND_MARK_UNITS - KIND_MARK_GAP, dropOrder = 1, yields = true,
          sample = kindSample, color = "text.mid",
          inset = KIND_MARK_UNITS + KIND_MARK_GAP },
    }
    -- Where the width runs out, the Kind column gives way first (the Go to press names
    -- the section), then the For column (a task for another character says whose in its
    -- Details cell), and the Details column last (the selected row's state line says the
    -- same thing whole).
    if withFor then
        set[#set + 1] = { key = "for", titleId = "FOR", cell = "text", width = 90,
            dropOrder = 2 }
    end
    -- Never under its 74: a translation's longer word gives way only to what the rows
    -- say, before Details or Kind drops; the shipped face's columns stand where they did.
    set[#set + 1] = { key = "state", titleId = "STATE", cell = "badge", width = 74,
        minWidth = 74, sample = statusSample, floorSample = writtenStateSample }
    set[#set + 1] = { key = "details", titleKey = "UI_TASKS_COL_DETAILS",
        titleFallback = "Details", cell = "text", flex = 1, maxWidth = 300,
        dropOrder = 3, sample = detailsSample, floorSample = detailsFloor, want = detailsWant,
        color = "text.mid" }
    return set
end

local COLUMNS_WITH_FOR = columns(true)
local COLUMNS_PLAIN = columns(false)

-- The Kind head over the mark its cells draw, on Retail and WoW Forever; the Classic
-- manifests keep it over the word. Asked when the list is built, not here: FirstOpen.lua
-- loads after this file.
function view.kindHeads()
    for _, set in ipairs({ COLUMNS_WITH_FOR, COLUMNS_PLAIN }) do
        for _, column in ipairs(set) do
            if column.key == "kind" then column.headAtInset = BBB.FIRST_OPEN == true or nil end
        end
    end
end
view.unmarked = { [COLUMNS_WITH_FOR] = columns(true, true), [COLUMNS_PLAIN] = columns(false, true) }

-- Whether the Kind words fit beside their mark in the 96 units: the list's own measure of
-- the column with no floor of its own, less an empty set's.
function view.kindFitsMark()
    if type(UI.ListDeclaredWidth) ~= "function" then return true end
    local okBare, bare = pcall(UI.ListDeclaredWidth, {})
    local okOne, one = pcall(UI.ListDeclaredWidth, { { key = "kind", titleId = "KIND",
        cell = "text", width = 1, sample = kindSample } })
    if not okBare or not okOne or type(bare) ~= "number" or type(one) ~= "number" then
        return true
    end
    return one - bare <= 96 - KIND_MARK_UNITS - KIND_MARK_GAP
end

-- One palette ink on a text cell. Unlatched: the list dresses a pooled cell again for
-- whichever column it serves next, in that column's ink.
local function ink(cell, token)
    local theme = UI.Theme
    if type(theme) ~= "table" or type(theme.color) ~= "function" then return end
    local ok, r, g, b, a = pcall(theme.color, token)
    if not ok or type(r) ~= "number" then return end
    call(cell, "SetTextColor", r, g, b, a)
end

-- THE SECTION'S MARK before the Kind word: the nav's own picture for the section that
-- works the task (UI.SectionMark), none for a note. Made once per pooled row, on its first
-- bind that shows one, and pointed again after; shown only while the Kind column is.
local function paintKindMark(row, section)
    local cell = row.cells and row.cells.kind
    local list = row._list
    local wanted = cell ~= nil and section ~= nil and type(list) == "table"
        and view.kindMarked ~= false
        and type(list.ColumnShown) == "function" and list:ColumnShown("kind")
    local mark = row._kindMark
    if mark == nil then
        if not wanted or row._kindMarkTried or type(UI.SectionMark) ~= "function" then
            return
        end
        row._kindMarkTried = true
        mark = UI.SectionMark(row, nil, { size = KIND_MARK_UNITS, layer = "OVERLAY",
            token = "text.mid" })
        if mark == nil then return end
        row._kindMark = mark
    end
    if wanted and mark._kindCell ~= cell then
        mark._kindCell = cell
        call(mark, "ClearAllPoints")
        call(mark, "SetPoint", "RIGHT", cell, "LEFT", -KIND_MARK_GAP, 0)
    end
    local drawn = (wanted and UI.SetSectionMark(mark, section)) and true or false
    if mark._kindShown ~= drawn then
        mark._kindShown = drawn
        call(mark, drawn and "Show" or "Hide")
    end
end

-- One memoized cell. Hoisted to file scope rather than written as a closure inside
-- the refill loop, for the reason Logistics.lua gives for its own.
local function memo(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key, type(value) == "string" and value or tostring(value))
end

-- A plan item key (`i:<id>`, `i:<id>:<suffix>`) as a hover takes it: a variant's own
-- item string where the variant table names it, else the item's id.
local function hoverItemOf(key)
    if type(key) ~= "string" then return nil end
    local id, suffix = key:match("^i:(%d+):(%d+)$")
    if id == nil then id = key:match("^i:(%d+)$") end
    id = tonumber(id)
    if id == nil then return nil end
    suffix = tonumber(suffix)
    if suffix ~= nil then
        local version = ask("ItemVersionString", id, suffix)
        if type(version) == "string" then return version end
    end
    return id
end

-- The provider: it OWNS the rows, memoizes every display string when the rows change,
-- and its `bind` only reads and writes. Rows are addressed by ORDINAL — the display
-- number — which is stable across a sort, so a selection survives one.
local function makeProvider()
    view.kindHeads()
    local provider = {
        columns = COLUMNS_PLAIN,
        cache = UI.RowCache(COLUMNS_WITH_FOR),
        rows = {},
        index = {},
    }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end

    -- The one item a row's task is about, for the row's hover (UI.List): a craft's
    -- product, the item of every other action kind, a mail's or a sweep's only entry.
    -- Nothing for a note, or for a task naming several items or none: the plan's
    -- identity half, which arms nothing and carries no money, says which.
    function provider:hoverItem(id)
        local record = self.rows[id]
        if type(record) ~= "table" then return nil end
        local identity = ask("WorkflowTaskIdentity", record.taskUid)
        if type(identity) ~= "table" then return nil end
        local key = identity.outputItemKey or identity.itemKey
        local items = identity.items
        if key == nil and type(items) == "table" and #items == 1 and type(items[1]) == "table" then
            key = items[1].k
        end
        return hoverItemOf(key)
    end

    -- Every cell is written, a dropped column's too (UI.List hides it again after the
    -- bind), so a returning column shows its own row's words. The row's hover carries the
    -- whole of every cell the client cut short.
    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local cache = self.cache
        if cells.num then cells.num:SetNumber(cache:Get(id, "num")) end
        if cells.task then
            cells.task:SetUntrusted(cache:Get(id, "task"), TITLE_BYTES)
        end
        local record = self.rows[id]
        if cells.kind then
            cells.kind:SetUntrusted(cache:Get(id, "kind"))
            paintKindMark(row, record and record.section)
        end
        if cells["for"] then
            cells["for"]:SetUntrusted(cache:Get(id, "for"), CHARACTER_BYTES)
            -- A name is the cell's figure; the dash for nobody in particular is not.
            ink(cells["for"], (record and record.assigned ~= nil) and "text.hi" or "text.low")
        end
        if cells.details then
            cells.details:SetUntrusted(cache:Get(id, "details"))
        end
        local badge = cells.state
        if badge and record then
            local state = STATES[record.state]
            if state.word ~= nil then
                badge:SetState(state.tone, state.word, nil, ownMark(state))
            elseif type(badge.SetStatus) == "function" then
                badge:SetStatus(state.status)
            else
                badge:SetState(UI.StatusState and UI.StatusState(state.status) or "muted")
            end
        end
    end

    -- Sorting: the number and the task both sort by DISPLAY ORDER (section 3.2), the
    -- plan's own sequence; the kind, the character, the state and the details by what
    -- they read.
    local function displayOrder(i) return i end

    function provider:sort(key, dir)
        local byOrder = key == "num" or key == "task"
        return self.cache:SortIndex(self.index, key, dir ~= "desc",
            byOrder and displayOrder or nil)
    end

    function provider:setFilter()
        -- The whole list, always: a plan is bounded and this section has no search.
        self.cache:FilterIndex(self.index, #self.rows)
        return false
    end

    -- Refill from the plan. EVERY string a bind reads is built here, once per change,
    -- and the column set follows whether any row names a character.
    function provider:Fill(rows)
        self.rows = rows
        local cache = self.cache
        cache:InvalidateAll()
        local assigned = false
        local written, said = {}, {}
        for i = 1, #rows do
            local row = rows[i]
            memo(cache, i, "num", row.ordinal)
            memo(cache, i, "task", row.title)
            memo(cache, i, "kind", row.section and sectionWord(row.section) or TEXT.kindNote())
            memo(cache, i, "for", row.assigned or TEXT.forAnyone())
            local word = stateWord(row.state)
            memo(cache, i, "state", word)
            if type(word) == "string" and not said[word] then
                said[word] = true
                written[#written + 1] = word
            end
            memo(cache, i, "details", detailText(row))
            if row.assigned ~= nil then assigned = true end
        end
        view.writtenStates = written
        self.columns = assigned and COLUMNS_WITH_FOR or COLUMNS_PLAIN
        view.kindMarked = view.kindFitsMark()
        if not view.kindMarked then self.columns = view.unmarked[self.columns] end
        -- The two measured columns' samples, each the widest the list draws of: the
        -- details, and the titles (each bounded), sanitized, since a title arrives off
        -- disk. A character's name off the wire is not measured: the For column carries it
        -- too, and a long one is cut with its whole string on the row's hover.
        local details, titles, whole = {}, {}, {}
        for i = 1, #rows do
            local detail = rows[i].state ~= "elsewhere" and cache:Get(i, "details") or nil
            if type(detail) == "string" and detail ~= "" then details[#details + 1] = detail end
            local title = rows[i].title
            if type(title) == "string" and title ~= "" and type(BBB.SafeEcho) == "function" then
                local ok, safe = pcall(BBB.SafeEcho, title, TITLE_SAMPLE_BYTES)
                if ok and type(safe) == "string" then titles[#titles + 1] = safe end
                ok, safe = pcall(BBB.SafeEcho, title, UI.UNTRUSTED_DEFAULT_BYTES)
                if ok and type(safe) == "string" then whole[#whole + 1] = safe end
            end
        end
        view.detailsSamples, view.titleSamples, view.titleWants = details, titles, whole
        self.index = {}
        for i = 1, #rows do self.index[i] = i end
        return #rows
    end

    return provider
end

-- ── Tasks the item lock hides ───────────────────────────────────────────────
-- A task its own section leaves out because only locked stock could fill it (Logistics.lua's
-- four sections, Auctioning's rows) is left out here too, so the counts and Go to follow the
-- section. Another character's task and a note are not about these bags, and Crafting keeps
-- its rows (they say Locked there).
local LOCK_SECTION = { move = "warehouse", mail = "mail", vendor = "vendor", destroy = "destroy" }

-- Whether a stack of an item the task names is locked.
local function namesLockedItem(task)
    local containers = BBB.Containers
    if type(containers) ~= "table" or type(containers.playerHeldKey) ~= "function" then
        return false
    end
    local identity = ask("WorkflowTaskIdentity", task.taskUid)
    if type(identity) ~= "table" then return false end
    local keys = { identity.itemKey }
    for _, entry in ipairs(type(identity.items) == "table" and identity.items or {}) do
        if type(entry) == "table" then keys[#keys + 1] = entry.k end
    end
    for _, key in pairs(keys) do
        if type(key) == "string" and containers.playerHeldKey(key) then return true end
    end
    return false
end

-- Whether the row's own section hides its task for the lock. `sets` memoizes each logistics
-- section's left-out uids for one read.
local function lockHides(row, sets)
    if type(row) ~= "table" or row.state == "elsewhere" or isNote(row.kind)
        or type(row.task) ~= "table" or not namesLockedItem(row.task) then
        return false
    end
    local section = LOCK_SECTION[row.kind]
    if section ~= nil then
        sets = sets or {}
        if sets[section] == nil then
            local uids = ask("LogisticsLockHiddenUids", section)
            sets[section] = type(uids) == "table" and uids or {}
        end
        return sets[section][row.taskUid] == true
    end
    if row.kind == "post" and type(BBB.AHPostRow) == "function" then
        return ask("AHPostRow", row.taskUid) == nil
    end
    return false
end

-- The plan as this section's rows, one per displayable task in display order, each with
-- the choke's verdict, less the tasks the lock hides in their own sections (`lockHides`).
-- EVERY LAZY ADAPTER IS KNOCKED ON FIRST (`BBB:EnsureActionAdapters`, each adapter's
-- idempotent door): a family not yet registered this login would read
-- `adapter_unsupported`, "blocked" on every row of a fresh session.
local function readRows()
    ask("EnsureActionAdapters")
    local tasks = ask("WorkflowTasks")
    local rows = {}
    if type(tasks) ~= "table" then return rows end
    local shut, sync = {}, nil
    for i = 1, #tasks do
        local task = tasks[i]
        if type(task) == "table" then
            local done, requested = progressOf(task)
            local state, reason, cause = verdict(task, shut, done, requested)
            if state == "waiting" and sync == nil then sync = noteSync() end
            rows[#rows + 1] = {
                ordinal = i, task = task, taskUid = task.taskUid, kind = task.kind,
                title = task.title, assigned = task.assignedCharacter,
                section = SECTION_OF_KIND[task.kind], state = state, reason = reason,
                cause = cause,
                family = reason == "adapter_disabled" and refusedFamily(task) or nil,
                done = done, requested = requested,
                sync = state == "waiting" and sync or nil,
            }
        end
    end
    local kept, sets = {}, {}
    for _, row in ipairs(rows) do
        if not lockHides(row, sets) then kept[#kept + 1] = row end
    end
    return kept
end

-- ── Go to ───────────────────────────────────────────────────────────────────
--
-- The owning section first (`Select` builds and activates it), then its own selection
-- through the entry point each surface publishes; each surface mirrors the selection into
-- its own list.

-- A logistics row is keyed by its moveUid where it has one (spec 07 D1), read off the
-- section's own rows.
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
    buy = function(row) ask("ShoppingSelect", row.taskUid, true) end,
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
-- A jump goes to the task list even if the player left the section on a different tab.
for kind, where in pairs({ move = { "warehouse", "moves" }, mail = { "mail" },
    vendor = { "vendor", "plan" }, destroy = { "destroy", "plan" } }) do
    local sectionId, planTab = where[1], where[2]
    SELECT[kind] = function(row)
        if planTab ~= nil then ask("SelectLogisticsTab", sectionId, planTab) end
        ask("SelectLogisticsRow", sectionId, logisticsKey(sectionId, row.taskUid), true)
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

local function openSection(sectionId)
    local win = view.window
    if win == nil or type(win.Select) ~= "function" then return false end
    pcall(win.Select, win, sectionId, true)
    return true
end

local function goTo(row)
    if type(row) ~= "table" or row.section == nil then return false end
    -- A task locked since its row was drawn is no row of its section: the list lets it go.
    if lockHides(row) then
        BBB:TasksViewRefresh()
        return false
    end
    -- A section the player hid is neither opened nor acted on (the bar greys its press).
    if type(UI.SectionReachable) == "function" and not UI.SectionReachable(row.section) then
        return false
    end
    if not openSection(row.section) then return false end
    local select = SELECT[row.kind]
    if select then pcall(select, row) end
    return true
end

local function acknowledge(row)
    if type(row) ~= "table" or not isNote(row.kind) then return false end
    ask("AcknowledgeWorkflowTask", row.ordinal, true)
    BBB:TasksViewRefresh()
    return true
end

-- ── The action bar ──────────────────────────────────────────────────────────

-- The title of the task in the bar's context line. Untrusted like every title: the
-- bar's note is a catalog TextBlock and takes the catalog's untrusted setter, after
-- the context has made room for it.
local function blank() return "" end

-- The Acknowledge press's width: the kit's fit for its caption, never under the width
-- it is built at and never over the bar's secondary ceiling.
local ACK_WIDTH = 120

local function ackWidth(ack)
    local width = ack:FitWidth()
    local ceiling = tonumber(UI.ACTION_BAR_SECONDARY_MAX)
    if ceiling ~= nil and width > ceiling then width = ceiling end
    return width
end

-- The bar's note in the face of what it says: the hint small and quiet, the selected
-- task's own name at the body step in text.hi, the line the bar leads with. Through the
-- theme's own door, so a scale broadcast re-dresses it at the step asked for.
local function dressNote(bar, selected)
    local region = bar.contextNote and bar.contextNote.text
    if region == nil or view.noteSelected == selected then return end
    view.noteSelected = selected
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.applyFont) == "function" then
        pcall(theme.applyFont, region, selected and "body" or "small")
    end
    ink(region, selected and "text.hi" or "text.mid")
end

local function paintBarNow()
    local bar = view.bar
    if bar == nil then return end
    local row = selectedRow()
    local go, ack = view.go, view.ack
    if row == nil then
        bar:SetPrimary(nil)
        bar:SetSecondary(nil)
        dressNote(bar, false)
        bar:SetContext({ noteResolver = TEXT.pick })
        bar:SetState("idle")
        return
    end
    if row.section ~= nil and go ~= nil then
        view.goSection = row.section
        -- Still the way to the section, but not the bar's lead where the task cannot be
        -- done there: it expired, or it is another character's, and the section would
        -- only say so.
        local quiet = row.state == "elsewhere"
            or (row.state == "blocked" and row.cause == "task_expired")
        if type(go.SetKind) == "function" then go:SetKind(quiet and "secondary" or "primary") end
        go:Refresh()
        if type(UI.SectionPress) == "function" then UI.SectionPress(go, row.section) end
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
            ack:SetReason("UI_TASKS_DONE_BECAUSE", "acknowledged; reload or log out to sync it.")
        elseif row.sync == "off" then
            -- Greyed with the state line's own sentence: the receipts lane would refuse
            -- the press into chat, behind this window.
            ack:SetReason("UI_TASKS_NOTE_SYNC_OFF",
                "a note on your task list; to acknowledge it, turn on \"Results of tasks you"
                .. " run in game\" in the desktop app.")
        elseif row.sync ~= nil and row.sync ~= "on" then
            ack:SetReason("UI_TASKS_NOTE_SYNC_UNKNOWN",
                "a note on your task list; you can acknowledge it when \"Results of tasks you"
                .. " run in game\" is on in the desktop app.")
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
    dressNote(bar, true)
    bar:SetContext({ noteResolver = blank })
    if bar.contextNote then bar.contextNote:SetUntrusted(row.title, TITLE_BYTES) end
    bar:Layout()
    local state = STATES[row.state]
    -- `tone`: a state with its own word wears the row badge's register, as the rest do
    -- through their bar kind (a note's guided bar is the info "i", not a warning).
    bar:SetState(state.barKind, {
        tone = state.tone, mark = ownMark(state),
        titleResolver = function() return stateWord(row.state) end,
        becauseResolver = function() return state.because(row) end,
    })
end

-- The selected row whole on screen after the block took rows from a cut card or gave
-- them back, the list scrolled no further than that. The stack hands the list its new
-- height inside the reflow (the body's SetListSize), so the rows counted here are the
-- new ones.
local function keepSelectionInView()
    local list, provider = view.list, view.provider
    if list == nil or provider == nil or type(list.ScrollTo) ~= "function" then return end
    local id = list:Selection()[1]
    if id == nil then return end
    local index = nil
    for i = 1, provider:count() do
        if provider:idFor(i) == id then
            index = i
            break
        end
    end
    local whole = tonumber(call(list, "VisibleRows"))
    if index == nil or whole == nil or whole < 1 then return end
    local first = list:Offset() + 1
    if index < first then
        list:ScrollTo(index)
    elseif index > first + whole - 1 then
        list:ScrollTo(index - whole + 1)
    end
end

-- The words' card comes and goes with them.
local function showDetail(shown)
    call(view.detail, shown and "Show" or "Hide")
    if view.detailStrip then call(view.detailStrip, shown and "Show" or "Hide") end
end

-- The selected task's body under the card, or nothing: WorkflowPlan.lua's own reading
-- (`WorkflowTaskBodyText`, the one /bbb tasks prints), through the untrusted setter at
-- the admission bound. The stack re-flows only when the block came, went or re-folded.
local function paintDetail()
    local detail = view.detail
    if detail == nil then return end
    local row = selectedRow()
    local body = row ~= nil and ask("WorkflowTaskBodyText", row.task) or nil
    local before = call(detail, "IsShown") == true and detail:ContentHeight() or 0
    if type(body) == "string" then
        detail:SetUntrusted(body, BODY_BYTES)
        showDetail(true)
    else
        detail:Clear()
        showDetail(false)
    end
    local after = call(detail, "IsShown") == true and detail:ContentHeight() or 0
    if after ~= before and view.stack then
        view.stack:Reflow()
        keepSelectionInView()
    end
end

-- The presses, the context and the state each re-lay the bar whole: one layout a paint.
local function paintBar()
    paintDetail()
    local bar = view.bar
    if bar == nil or type(bar.HoldLayout) ~= "function" then return paintBarNow() end
    bar:HoldLayout()
    local ok, err = pcall(paintBarNow)
    bar:ReleaseLayout()
    if not ok then error(err, 0) end
end

-- ── The header's overview ───────────────────────────────────────────────────
--
-- The list's state split on the header's second row: one badge per group held, with its
-- count ("+ Ready 4"), the same glyph, colour and word as the rows' badges.
local OVERVIEW = {
    { id = "ready", status = "ready" },
    { id = "blocked", status = "blocked" },
    { id = "handOnly", tone = "info", word = TEXT.wordByHand, mark = "byHand" },
    { id = "waiting", status = "waiting" },
    { id = "toRead", tone = "info", word = TEXT.wordToRead, mark = "toRead" },
    { id = "queued", status = "queued" },
    { id = "done", status = "done" },
}

local function overviewCounts(rows)
    local counts = {}
    for i = 1, #OVERVIEW do counts[OVERVIEW[i].id] = 0 end
    for i = 1, #rows do
        local group = STATES[rows[i].state] and STATES[rows[i].state].group
        if group ~= nil and counts[group] ~= nil then
            counts[group] = counts[group] + 1
        end
    end
    return counts
end

local function paintOverview(rows)
    local header, strip = view.header, view.strip
    if header == nil or strip == nil then return end
    if rows == nil or #rows == 0 then
        call(header, "Mount", "tabs", nil)
        call(strip, "Hide")
        return
    end
    local counts = overviewCounts(rows)
    local gap = themeSpace("lg", 12)
    local x = 0
    for i = 1, #OVERVIEW do
        local group = OVERVIEW[i]
        local id = group.id
        local badge = strip.badges[id]
        if badge ~= nil then
            if counts[id] > 0 then
                if group.word ~= nil then
                    badge:SetState(group.tone, group.word, nil, ownMark(group))
                else
                    badge:SetStatus(group.status)
                end
                badge:SetCount(counts[id])
                -- The kit's padded width: the pill's ends clear of the mark and the figure.
                local w = badge:PaddedWidth()
                call(badge, "SetWidth", w)
                call(badge, "ClearAllPoints")
                call(badge, "SetPoint", "LEFT", strip, "LEFT", x, 0)
                call(badge, "Show")
                x = x + w + gap
            else
                badge:SetCount(nil)
                call(badge, "Hide")
            end
        end
    end
    local width = math.max(1, x - gap)
    call(strip, "SetWidth", width)
    call(strip, "Show")
    call(header, "Mount", "tabs", strip, width)
end

-- ── The section's own state, in the list's place ────────────────────────────
--
-- Rule 6. The four plan states draw here, under the section's heading, rather than
-- as a shell state that replaces the whole section: the title row stays, and the
-- presses to the player's own lists stand under the state's sentences.

local ROUTES = { "shopping", "auctioning", "crafting" }

-- The how-to's steps, in order; the layout numbers them, so no translation carries a
-- number. A standalone install has the app to get first.
local STEPS = { TEXT.stepMake, TEXT.stepPublish, TEXT.stepReload }
local STANDALONE_STEPS = { TEXT.stepInstall, TEXT.stepMake, TEXT.stepPublish, TEXT.stepReload }

-- Whether the desktop app writes this install, and whether this client has a lane
-- for a task list at all. Either answer missing reads as "it can": a sentence that
-- waits on a reload is the safe default on a build whose readers predate this one.
local function standalone()
    local yes = ask("IsStandalone")
    return yes == true
end

local function laneAvailable()
    local fn = BBB.IsCharacterUploadSupported
    if type(fn) ~= "function" then return true end
    local ok, supported = pcall(fn, BBB)
    if not ok then return true end
    return supported and true or false
end

-- A short stamp for the expiry, in the player's own language: the clock for today,
-- else the short date and the clock (the kit's one stamp, UI.WhenText, which reads the
-- Dashboard's UI_DASH_DATE_* short dates).
local function stampText(at)
    if type(at) ~= "number" or type(UI.WhenText) ~= "function" then return nil end
    local ok, text = pcall(UI.WhenText, at, ask("ServerNow"))
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- Whether a fight is on, for the Reload press: PLAYER_REGEN_DISABLED fires BEFORE
-- InCombatLockdown answers true, so the event is the fight's start (`view.fighting`, set
-- and cleared by BBB:OnTasksViewHostChanged), with the lockdown for an earlier fight.
local function fighting()
    if view.fighting then return true end
    return BBB.ActionKit.inCombat("open")
end

-- The model each plan state draws, built at call time: the state view's rows, the
-- how-to's `steps`, and `reload` where the Reload press stands under them.
local function stateModel(status, hidden)
    if status == "none" then
        -- The lane first: a client with no task lane has no list to come, whether or
        -- not a desktop app writes this install, so no step below may be said.
        if not laneAvailable() then
            return { titleResolver = TEXT.titleNoLane, becauseResolver = TEXT.noneNoLane }
        end
        if standalone() then
            return { titleResolver = TEXT.titleStandalone, steps = STANDALONE_STEPS,
                reload = true }
        end
        return { titleResolver = TEXT.titleNone, steps = STEPS, reload = true }
    elseif status == "expired" then
        local state = ask("WorkflowPlanState") or {}
        local at = tonumber(state.expiresAt)
        return {
            titleResolver = TEXT.titleExpired,
            becauseResolver = function()
                local stamp = stampText(at)
                if stamp ~= nil then return expiredAtText(stamp) end
                return TEXT.expired()
            end,
            -- The desktop app's next fetch has the site compile the list afresh, so
            -- nothing is to be made or published again.
            nextResolver = TEXT.stepReload, reload = true,
        }
    elseif status == "clockless" then
        return { titleResolver = TEXT.titleNoClock, becauseResolver = TEXT.noClock }
    end
    -- A list whose every row this version cannot show is not empty: its rows' count is
    -- the reason, as on /bbb tasks.
    if hidden then
        return { titleResolver = TEXT.titleHidden, becauseResolver = function() return hidden end }
    end
    return { titleResolver = TEXT.titleEmpty, becauseResolver = TEXT.empty }
end

-- The how-to's measure at the block's width: a number column as wide as its widest
-- number, then each step at the widest step's own width, so a step that folds keeps
-- its second line under its own text, never under its number. Answers the steps'
-- width and height; a model with none answers zero.
local function measureSteps(panel, blockW, rowGap, colGap)
    local steps = panel.steps
    local count = steps and steps.count or 0
    if count == 0 then return 0, 0 end
    local numW, textW = 0, 0
    for i = 1, count do
        numW = math.max(numW, math.ceil(UI.TextWidth(steps.numbers[i], 0)) + 1)
        textW = math.max(textW, math.ceil(UI.TextWidth(steps.lines[i], 0)) + 1)
    end
    local indent = numW + colGap
    if indent + textW > blockW then textW = math.max(blockW - indent, 1) end
    local h = 0
    for i = 1, count do
        call(steps.numbers[i], "SetWidth", numW)
        call(steps.lines[i], "SetWidth", textW)
        local lineH = UI.TextHeight(steps.lines[i], 0)
        steps.heights[i] = lineH
        h = h + lineH
        if i > 1 then h = h + rowGap end
    end
    steps.indent = indent
    return indent + textW, h
end

-- Lay the state out in the list's place, centred the way a list's own empty view is
-- (UI.StateView's "center" placement): the state's block, the how-to's steps as one
-- left-aligned block centred under it, the Reload press, then the line over the
-- presses and the presses, as one group about two fifths of the way down. The
-- presses wrap to a second row where one row would leave the panel. Re-run when the
-- panel's size moves (a sentence folds, a press re-fits).
local function layoutEmpty()
    local panel = view.empty
    if panel == nil or panel.state == nil then return end
    local stateView = panel.state
    local pad = themeSpace("md", 8)
    local sm = themeSpace("sm", 4)
    local lg = themeSpace("lg", 12)
    local width = call(panel, "GetWidth")
    local height = call(panel, "GetHeight")
    if type(width) ~= "number" or width <= 2 * pad then width = nil end
    if type(height) ~= "number" or height <= 0 then height = nil end
    local blockW = UI.STATE_CENTER_MAX_WIDTH or 440
    if width ~= nil and blockW > width - 2 * pad then blockW = width - 2 * pad end
    -- The state's block first, at its own size: it folds its sentences at the block
    -- width before it measures.
    local okBlock, blockH = pcall(stateView.Layout, stateView)
    blockH = okBlock and tonumber(blockH) or 0
    local inset = stateView._inset or pad
    local stepsW, stepsH = measureSteps(panel, blockW, sm, pad)
    local stepsGap = stepsH > 0 and sm or 0
    -- The Reload press under the steps (or the state's sentences), and the fight's
    -- line under it while it is greyed.
    local reload = panel.reload
    local reloadShown = reload ~= nil and panel.reloadShown == true
    local reloadH, noteH = 0, 0
    local reloadGap = stepsH > 0 and pad or sm
    if reloadShown then
        local h = call(reload, "GetHeight")
        reloadH = (type(h) == "number" and h > 0) and h or 24
        if panel.reloadNote ~= nil and panel.reloadNoteShown then
            call(panel.reloadNote, "SetWidth", blockW)
            noteH = sm + UI.TextHeight(panel.reloadNote, 0)
        end
    end
    local routes = panel.routes
    local captionH, pressH, rows = 0, 0, {}
    if routes ~= nil then
        call(routes.caption, "SetTextWidth", blockW)
        call(routes.caption, "SetWidth", blockW)
        local measuredH = call(routes.caption, "ContentHeight")
        captionH = (type(measuredH) == "number" and measuredH > 0) and measuredH
            or UI.TextHeight(routes.caption, 16)
        -- The presses, in rows that fit the panel.
        local room = (width or blockW + 2 * pad) - 2 * pad
        local row, rowW = {}, 0
        for i = 1, #routes.presses do
            local press = routes.presses[i]
            local open = type(UI.SectionReachable) ~= "function"
                or UI.SectionReachable(press._sectionId)
            call(press, open and "Show" or "Hide")
            local w = open and call(press, "FitWidth") or nil
            if open and type(w) ~= "number" then w = 140 end
            if open then
                call(press, "SetWidth", w)
                local need = (#row > 0) and (rowW + sm + w) or w
                if #row > 0 and need > room then
                    rows[#rows + 1] = { presses = row, width = rowW }
                    row = {}
                    need = w
                end
                row[#row + 1] = { press = press, width = w }
                rowW = need
                local h = call(press, "GetHeight")
                if type(h) == "number" and h > pressH then pressH = h end
            end
        end
        if #row > 0 then rows[#rows + 1] = { presses = row, width = rowW } end
        if pressH <= 0 then pressH = 22 end
    end
    local routesH = 0
    if #rows > 0 then routesH = lg + captionH + pad + #rows * pressH + (#rows - 1) * sm end
    local midH = stepsGap + stepsH
    if reloadShown then midH = midH + reloadGap + reloadH + noteH end
    local total = blockH + midH + routesH
    local top = pad
    if height ~= nil and height > total + 2 * pad then
        top = math.max(pad, math.floor((height - total) * 0.4))
    end
    -- The view is exactly its block's height, inset on both sides, so its own centring
    -- puts the block at its inset and the group's top is the one decided here.
    call(stateView, "ClearAllPoints")
    call(stateView, "SetPoint", "TOPLEFT", panel, "TOPLEFT", 0, -(top - inset))
    call(stateView, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT", 0, -(top - inset))
    call(stateView, "SetHeight", math.max(blockH + 2 * inset, 1))
    call(stateView, "Layout")
    local y = top + blockH
    local steps = panel.steps
    if stepsH > 0 then
        y = y + stepsGap
        local left = -math.floor(stepsW / 2)
        for i = 1, steps.count do
            if i > 1 then y = y + sm end
            call(steps.numbers[i], "ClearAllPoints")
            call(steps.numbers[i], "SetPoint", "TOPLEFT", panel, "TOP", left, -y)
            call(steps.lines[i], "ClearAllPoints")
            call(steps.lines[i], "SetPoint", "TOPLEFT", panel, "TOP", left + steps.indent, -y)
            y = y + (steps.heights[i] or 0)
        end
    end
    if reloadShown then
        y = y + reloadGap
        call(reload, "ClearAllPoints")
        call(reload, "SetPoint", "TOP", panel, "TOP", 0, -y)
        y = y + reloadH
        if noteH > 0 then
            call(panel.reloadNote, "ClearAllPoints")
            call(panel.reloadNote, "SetPoint", "TOP", panel, "TOP", 0, -(y + sm))
            y = y + noteH
        end
    end
    if routes == nil then return end
    -- The line over the presses goes with the last of them.
    call(routes.caption, #rows > 0 and "Show" or "Hide")
    if #rows == 0 then return end
    y = y + lg
    call(routes.caption, "ClearAllPoints")
    call(routes.caption, "SetPoint", "TOP", panel, "TOP", 0, -y)
    call(routes.caption, "SetJustifyH", "CENTER")
    y = y + captionH + pad
    for r = 1, #rows do
        local entry = rows[r]
        local x = -math.floor(entry.width / 2)
        for i = 1, #entry.presses do
            local item = entry.presses[i]
            call(item.press, "ClearAllPoints")
            call(item.press, "SetPoint", "TOPLEFT", panel, "TOP", x, -y)
            x = x + item.width + sm
        end
        y = y + pressH + sm
    end
end

-- The fight's line under a greyed Reload press, in the action bar's own combat words.
local function combatNote()
    local title = type(UI.ActionTitle) == "function" and UI.ActionTitle("combat") or nil
    local because = type(UI.CombatText) == "function" and UI.CombatText() or nil
    if type(title) == "string" and type(because) == "string" then
        return title .. ": " .. because
    end
    return UI.OpenOnCapital(UI.ReasonText("IN_COMBAT"))
end

-- The model's steps into the step rows, numbered by place; a row past them is emptied,
-- so no step a previous state drew stays behind it.
local function paintSteps(panel, list)
    local steps = panel.steps
    if steps == nil then return end
    local count = type(list) == "table" and math.min(#list, #steps.lines) or 0
    steps.count = count
    for i = 1, #steps.lines do
        local shown = i <= count
        if shown then
            local n = i
            steps.numbers[i]:SetResolver(function() return ("%d."):format(n) end)
            steps.lines[i]:SetResolver(list[i])
        else
            steps.numbers[i]:Clear()
            steps.lines[i]:Clear()
        end
        call(steps.numbers[i], shown and "Show" or "Hide")
        call(steps.lines[i], shown and "Show" or "Hide")
    end
end

-- Show the list, or the state in its place. The Reload press is offered GREYED in a
-- fight with the shared reason: `BBB:RequestSync` refuses there, into chat behind this
-- window, so a live press would do nothing the player could see. The fight's line
-- stands under it as under the shell's own states (UI/Window.lua), so the reason is on
-- screen and not only on the press's hover. The section repaints on
-- PLAYER_REGEN_ENABLED, which lifts it after the fight, and the click asks again in
-- case it came first.
local function showEmpty(model)
    local panel = view.empty
    if view.list then call(view.list, model and "Hide" or "Show") end
    if view.bar then call(view.bar, model and "Hide" or "Show") end
    if model and view.detail then
        view.detail:Clear()
        showDetail(false)
    end
    if panel == nil then return false end
    if model == nil then
        call(panel, "Hide")
        return true
    end
    panel.state:Set("empty", model)
    paintSteps(panel, model.steps)
    local reload = panel.reload
    panel.reloadShown = reload ~= nil and model.reload == true
    local greyed = panel.reloadShown and fighting()
    if reload ~= nil then
        if panel.reloadShown then
            reload:SetReason(greyed and "IN_COMBAT" or nil)
            reload:FitWidth()
        end
        call(reload, panel.reloadShown and "Show" or "Hide")
    end
    local note = panel.reloadNote
    panel.reloadNoteShown = greyed and note ~= nil
    if note ~= nil then
        if greyed then note:SetResolver(combatNote) else note:Clear() end
        call(note, greyed and "Show" or "Hide")
    end
    call(panel, "Show")
    layoutEmpty()
    return true
end

-- The rows this version could not show, in `/bbb tasks`'s own sentences, joined for
-- one line.
local function hiddenText(state)
    local lines = ask("WorkflowUndisplayableText", state)
    if type(lines) ~= "table" or #lines == 0 then return nil end
    return table.concat(lines, BBB.JoinSeparator())
end

local function paintBanner(hidden)
    if view.banner == nil then return end
    if hidden then
        view.banner:SetResolver(function() return hidden end)
        call(view.banner, "Show")
    else
        view.banner:Clear()
        call(view.banner, "Hide")
    end
end

local function paintMeta(count, expiresAt)
    local header = view.header
    if header == nil then return end
    if count == nil then
        header:SetMeta(nil)
    else
        header:SetMeta(function() return metaText(count, stampText(expiresAt)) end)
    end
end

local function paint()
    local container = view.container
    if container == nil or view.list == nil then return false end
    local state = ask("WorkflowPlanState") or {}
    local status = state.status
    local rows, hidden = {}, nil
    if status ~= "none" and status ~= "expired" and status ~= "clockless" then
        rows = readRows()
        hidden = hiddenText(state)
    end
    local picked = selectedRow()
    view.rows = rows
    if #rows == 0 then
        paintMeta(nil)
        paintOverview(nil)
        -- The empty list's hidden-row lines are its next step, not a banner over it.
        paintBanner(nil)
        showEmpty(stateModel(status, hidden))
        if view.stack then view.stack:Reflow() end
        return true
    end
    showEmpty(nil)
    paintMeta(#rows, tonumber(state.expiresAt))
    paintOverview(rows)
    paintBanner(hidden)
    view.provider:Fill(rows)
    view.list:SetProvider(view.provider)
    -- A row's id is its place in the list: the picked task keeps its pick at its new place,
    -- and one no longer listed lets it go.
    if picked ~= nil and type(view.list.SetSelection) == "function" then
        local at = nil
        for i, row in ipairs(rows) do
            if row.taskUid == picked.taskUid then
                at = i
                break
            end
        end
        if view.list:Selection()[1] ~= at then view.list:SetSelection(at and { at } or {}) end
    end
    if view.stack then view.stack:Reflow() end
    paintBar()
    return true
end

-- ── The verdicts the nav badge reads ────────────────────────────────────────
--
-- The badge is read on EVERY section change, and each verdict is a pass through the
-- choke, so the rows are kept and re-read only when something they depend on moved (the
-- plan's status, sequence and expiry, the families the website paused for this release,
-- or a window, a fight or a task's own deadline: `invalidations`).
local invalidations = 0
local cached = { key = nil, rows = nil }

local function planKey()
    local state = ask("WorkflowPlanState") or {}
    local paused = ask("ActionFamiliesReleaseOff")
    return ("%s:%s:%s:%d:%s"):format(tostring(state.status), tostring(state.planSequence),
        tostring(state.expiresAt), invalidations,
        type(paused) == "table" and table.concat(paused, ",") or "")
end

-- A family books progress with no edge the key hears (a buy settles on its own deadline),
-- so each row the badge counts has its progress re-read against the kept one; a finished
-- row leaves the count, and progress never goes back, so no other row can change it.
local BADGE_COUNTED = { ready = true, handOnly = true, blocked = true }

local function progressMoved(rows)
    if type(rows) ~= "table" then return false end
    for i = 1, #rows do
        local row = rows[i]
        if BADGE_COUNTED[row.state] and type(row.task) == "table"
            and progressOf(row.task) ~= row.done then
            return true
        end
    end
    return false
end

-- ── The plan's own deadline ─────────────────────────────────────────────────
--
-- ONE timer at the next deadline, never a poll: the resident plan's `expiresAt`, or a
-- task's own `validUntil` falling inside it (the choke refuses that task from then on).
-- It repaints a section on screen, marks a hidden one dirty, and refreshes every nav
-- badge, since each family section counted the list's rows too. Armed wherever the rows
-- are read, once per deadline; the read it causes arms the next.
local expiry = { armedFor = nil }

-- The earliest of the plan's expiry and every task's own deadline still ahead.
local function nextDeadline(planEnds, now)
    local at = planEnds
    local tasks = ask("WorkflowTasks")
    if type(tasks) ~= "table" then return at end
    for i = 1, #tasks do
        local task = tasks[i]
        local own = type(task) == "table" and tonumber(task.validUntil) or nil
        if own ~= nil and own == own and own > now and own < at then at = own end
    end
    return at
end

local function armExpiry()
    local state = ask("WorkflowPlanState") or {}
    if state.status ~= "active" then return false end
    local planEnds = tonumber(state.expiresAt)
    local now = ask("ServerNow")
    local timer = _G.C_Timer
    if planEnds == nil or type(now) ~= "number" or now ~= now
        or type(timer) ~= "table" or type(timer.After) ~= "function" then
        return false
    end
    local at = nextDeadline(planEnds, now)
    local key = tostring(state.planSequence) .. ":" .. tostring(at)
    if expiry.armedFor == key then return false end
    -- A deadline that fired while the server clock was still short of it (a server-time
    -- resync behind the frame clock) is armed once more, at the server's own distance
    -- from it, which a clock that keeps time reaches; a clock that never does must still
    -- stop waking the same repaint.
    if expiry.firedFor == key then
        if expiry.rearmedFor == key then return false end
        expiry.rearmedFor = key
    end
    expiry.armedFor = key
    -- One second past the deadline: the plan reads "expired" once the clock has
    -- reached it, and a timer that woke a frame early would repaint it as active.
    local delay = at - now + 1
    if delay < 0 then delay = 0 end
    local ok = pcall(timer.After, delay, function()
        if expiry.armedFor ~= key then return end
        expiry.armedFor, expiry.firedFor = nil, key
        -- A task's own deadline moves no part of the plan's state: the badge's kept
        -- rows are stale from here.
        invalidations = invalidations + 1
        if view.container ~= nil and call(view.container, "IsVisible") == true then
            BBB:TasksViewRefresh()
        else
            view.dirty = true
        end
        if type(UI.RefreshSectionBadges) == "function" then
            pcall(UI.RefreshSectionBadges)
        end
    end)
    if not ok then expiry.armedFor = nil end
    return ok
end

local function currentRows()
    local key = planKey()
    if cached.key ~= key or progressMoved(cached.rows) then
        cached.key, cached.rows = key, readRows()
        armExpiry()
    end
    return cached.rows
end

-- ── The windows and the fight the verdicts read ─────────────────────────────
--
-- Each window edge (auction house, mailbox, bank, merchant, profession) and combat
-- re-reads the verdicts, at once while on screen, else on the next showing. Through
-- Collectors' fan-out, each pcall'd, never a bare RegisterEvent, and wired on first use.
local HOST_EVENTS = {
    "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "MAIL_SHOW", "MAIL_CLOSED",
    "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "MERCHANT_SHOW", "MERCHANT_CLOSED",
    "TRADE_SKILL_SHOW", "TRADE_SKILL_CLOSE", "CRAFT_SHOW", "CRAFT_CLOSE",
    "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
}

local function ensureListening()
    if view.listening then return end
    view.listening = true
    -- A lock pressed or released moves which tasks the sections hide, with no window edge:
    -- read again on the next frame, as the sections are.
    local containers = BBB.Containers
    if type(containers) == "table" and type(containers.onLockChange) == "function" then
        containers.onLockChange(function()
            if view.lockDue then return end
            view.lockDue = true
            local function reread()
                view.lockDue = nil
                BBB:OnTasksViewHostChanged("ITEM_LOCK_CHANGED")
            end
            if not (type(BBB.ClientAfter) == "function" and BBB.ClientAfter(0, reread)) then
                reread()
            end
        end)
    end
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

-- Collectors' fan-out hands each listener the event's name. The fight's two edges set
-- and clear `view.fighting` BEFORE the repaint, because PLAYER_REGEN_DISABLED fires
-- while InCombatLockdown still answers false.
function BBB:OnTasksViewHostChanged(event)
    if event == "PLAYER_REGEN_DISABLED" then
        view.fighting = true
    elseif event == "PLAYER_REGEN_ENABLED" then
        view.fighting = false
    end
    invalidations = invalidations + 1
    if visible() then
        self:TasksViewRefresh()
        return
    end
    view.dirty = true
    -- The nav badge re-reads every task through the choke, so a closed window's waits for
    -- its next showing (its OnShow reads every badge) rather than paying it per fight;
    -- a reader outside the window asks again and finds the key moved.
    local win = type(UI.WindowFrame) == "function" and UI.WindowFrame() or nil
    if call(win, "IsVisible") == true and type(UI.RefreshSectionBadge) == "function" then
        pcall(UI.RefreshSectionBadge, SECTION_ID)
    end
end

-- ── The build ───────────────────────────────────────────────────────────────
--
-- One UI.Stack (spec section 3.2): the section header (nav word, task count, the state
-- split on its second row), the hidden-row banner while it has something to say, the list
-- or the section's own state taking the rest, and the action bar at the foot. Built once,
-- on first selection.

local function buildEmpty(parent)
    -- The well the list would stand on: the state takes the list's place, not a card's.
    local panel = UI.Panel(parent, {
        material = "well",
        point = { { "TOPLEFT", parent, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0 } },
    })
    if panel == nil then return nil end
    if type(UI.StateView) == "function" then
        panel.state = UI.StateView(panel, {
            placement = "center",
            point = { { "TOPLEFT", panel, "TOPLEFT", 0, 0 },
                { "TOPRIGHT", panel, "TOPRIGHT", 0, 0 } },
            height = 96,
        })
    end
    -- The how-to's rows, as many as the longest list of steps; a long step folds to a
    -- third line at most (German and Russian in the smallest window).
    local steps = { numbers = {}, lines = {}, heights = {}, count = 0 }
    for i = 1, #STANDALONE_STEPS do
        steps.numbers[i] = UI.Label(panel, { font = "body", color = "text.low",
            justify = "RIGHT" })
        steps.lines[i] = UI.Label(panel, { font = "body", color = "text.mid", wrap = true,
            maxLines = 3 })
        call(steps.numbers[i], "Hide")
        call(steps.lines[i], "Hide")
    end
    panel.steps = steps
    -- At the window's one press height, as the presses under it.
    panel.reload = UI.Button(panel, {
        kind = "secondary", fit = true, minWidth = 140, size = "lg",
        onClick = function()
            if fighting() then return end
            ask("RequestSync")
        end,
    })
    if panel.reload then
        panel.reload:SetWords(TEXT.reload)
        call(panel.reload, "Hide")
    end
    panel.reloadNote = UI.Label(panel, { font = "small", color = "text.mid", wrap = true,
        maxLines = 2, justify = "CENTER" })
    local routes = { presses = {} }
    routes.caption = UI.TextBlock(panel, { maxLines = 3, font = "small", color = "text.mid",
        justify = "CENTER" })
    if routes.caption then routes.caption:SetResolver(TEXT.withoutList) end
    for i = 1, #ROUTES do
        local sectionId = ROUTES[i]
        -- At the window's one press height, the shell's own state press's.
        local press = UI.Button(panel, {
            kind = "secondary", fit = true, minWidth = 120, size = "lg",
            onClick = function() openSection(sectionId) end,
        })
        if press then
            press:SetWords(function() return goToText(sectionId) end)
            press._sectionId = sectionId
            routes.presses[#routes.presses + 1] = press
            -- A HANDLE per press, so the frame walk reaches each caption.
            panel["route" .. i] = press
        end
    end
    panel.routes = routes
    panel.routeCaption = routes.caption
    call(panel, "SetScript", "OnSizeChanged", function() layoutEmpty() end)
    call(panel, "Hide")
    return panel
end

local function buildOverview(header)
    local strip = UI.Frame(header, { height = UI.SECTION_SUB_ROW or 22, width = 1 })
    if strip == nil then return nil end
    strip.badges = {}
    for i = 1, #OVERVIEW do
        local group = OVERVIEW[i]
        local id = group.id
        local badge = UI.Badge(strip, { status = group.status, state = group.tone,
            key = group.word, width = 60, point = { "LEFT", strip, "LEFT", 0, 0 } })
        if badge then
            strip.badges[id] = badge
            -- A HANDLE on the strip, so the frame walk reaches the badge's words.
            strip[id] = badge
            call(badge, "Hide")
        end
    end
    call(strip, "Hide")
    return strip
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

    if type(UI.SectionHeader) == "function" then
        view.header = UI.SectionHeader(host, {
            titleResolver = function() return sectionWord(SECTION_ID) end,
        })
        container.header = view.header
        if view.header then
            view.strip = buildOverview(view.header)
            view.header.overview = view.strip
            stack:Add(view.header, { measure = true })
        end
    end

    view.banner = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    container.banner = view.banner
    if view.banner then
        call(view.banner, "Hide")
        stack:Add(view.banner, { measure = true })
    end

    -- THE BODY is the stack's one fill child, and it holds two things pinned on all
    -- four corners: the list, and the section's own state in its place (rule 6). One
    -- is shown at a time, so the heading and the bar's slot never move between them.
    local body = UI.Frame(host, { point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    container.body = body
    view.provider = makeProvider()
    view.list = body and UI.List(body, {
        sectionId = SECTION_ID, selectionMode = "single",
        point = { { "TOPLEFT", body, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0 } },
        onSelectionChanged = function() paintBar() end,
        -- A double-click is the Go to press, for the row it lands on.
        onActivate = function(id) goTo(view.rows[id]) end,
    }) or nil
    container.list = view.list
    view.empty = body and buildEmpty(body) or nil
    container.empty = view.empty
    if body then
        -- THE STACK'S FILL, whole: the list's well runs down to the selected task's
        -- words and the bar however few rows it holds, and those hold the foot. The list
        -- takes the body's height in the same pass, not a frame later from its own size
        -- follow.
        function body:SetListSize(width, height)
            local h = tonumber(height)
            if h == nil then return end
            call(self, "SetHeight", h)
            if view.list ~= nil then call(view.list, "SetListSize", width, h) end
        end
        stack:Add(body, { fill = true, min = 60 })
    end

    -- The selected task's own words, as the website wrote them: sanitized and bounded,
    -- the whole of a long one on the block's hover, in text.mid on a card of their own
    -- inset from its sides as the rows and the bar are, so the title stays the line that
    -- leads. The card stands a hair over and under its words and a step off the list:
    -- every further unit there is a row of the list's.
    local strip = UI.Panel(host, { material = "card" })
    view.detailStrip, container.detailStrip = strip, strip
    view.detail = UI.TextBlock(strip or host, { maxLines = DETAIL_LINES, font = "body",
        color = "text.mid" })
    container.detail = view.detail
    if strip and view.detail then
        local side = strip.padding or themeSpace("md", 8)
        local pad = themeSpace("xs", 2)
        call(view.detail, "SetPoint", "TOPLEFT", strip, "TOPLEFT", side, -pad)
        call(view.detail, "SetPoint", "TOPRIGHT", strip, "TOPRIGHT", -side, -pad)
        -- Measured by the stack as its words plus the card's padding, at the width the
        -- words have inside it.
        function strip:SetTextWidth(width)
            local w = tonumber(width)
            if w == nil then return false end
            return view.detail:SetTextWidth(w - 2 * side)
        end
        function strip:ContentHeight()
            local h = view.detail:ContentHeight()
            if h <= 0 then return 0 end
            return h + 2 * pad
        end
    end
    local block = (strip and view.detail) and strip or view.detail
    if block then
        showDetail(false)
        stack:Add(block, { measure = true })
    end

    view.bar = UI.ActionBar(host, {})
    container.bar = view.bar
    if view.bar then
        -- "Go to": a plain press, because navigation is not an economic action. Its
        -- caption is a Label of ours fed a resolver, for the reason the shell's own
        -- steppers take one, and it tells the bar how wide it needs to be.
        view.go = UI.Button(view.bar.slots.primary, {
            kind = "primary", minWidth = 0, onClick = function() goTo(selectedRow()) end,
        })
        if view.go then
            -- The press's own caption, so its ink follows its kind (`SetKind`).
            view.go:SetWords(function() return goToText(view.goSection) end)
            view.go.label = view.go.caption
            function view.go:SetBarMode() end
            function view.go:BarPressWidth() return self:FitWidth() end
            call(view.go, "Hide")
            -- One slot under every section the press can name.
            local family = {}
            for i = 1, #KIND_SECTIONS do
                local sectionId = KIND_SECTIONS[i]
                family[i] = function() return goToText(sectionId) end
            end
            call(view.bar, "SetPrimaryFamily", family)
        end
        view.ack = UI.Button(view.bar.slots.secondary, {
            kind = "secondary", caption = "ACKNOWLEDGE", width = ACK_WIDTH,
            minWidth = ACK_WIDTH, onClick = function() acknowledge(selectedRow()) end,
        })
        if view.ack then call(view.ack, "Hide") end
        container.go, container.ack = view.go, view.ack
        stack:Add(view.bar, { measure = true })
        -- A bar that tells its host its height (`bar:OnHeight`) has the list laid to its
        -- top in the same call; one without it re-flows this stack itself.
        local bar = view.bar
        if type(bar.OnHeight) == "function" then
            pcall(bar.OnHeight, bar, function()
                if stack._barFlowing then return end
                stack._barFlowing = true
                pcall(stack.Reflow, stack)
                stack._barFlowing = nil
                -- The list just gave the bar its rows: the selected one stays on screen.
                keepSelectionInView()
            end)
        end
        -- The bar stands at its least, its press row on the section's own foot: the
        -- band's room over, between and under its rows is a row of the list's.
        call(bar, "SetSnug", true)
        call(bar, "SetFixed", true)
    end

    -- A font that moved moves every measured width: the header re-lays itself, the
    -- overview badges and the routes are sized again. The list re-lays its columns on
    -- the same broadcast, in whichever order the listeners hear it and with no rebind,
    -- so the rows are bound again on the next turn and each kind mark follows its column.
    view.rebindMarks = function()
        view.marksArmed = nil
        if view.list ~= nil and call(view.list, "IsVisible") == true then view.list:Refresh() end
    end
    function container:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "scale" then return end
        paintOverview(view.rows)
        layoutEmpty()
        if view.stack then view.stack:Reflow() end
        local timer = _G.C_Timer
        if not view.marksArmed and type(timer) == "table" and type(timer.After) == "function" then
            view.marksArmed = pcall(timer.After, 0, view.rebindMarks) or nil
        end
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
-- any row is blocked, else ok with the count of rows this character can do now (by
-- hand included), else nothing. Another character's task, a done one, a note and one
-- the website's release switch paused (as Logistics and Auctioning count it) are
-- neither.
entry.badge = function()
    ensureListening()
    local rows = currentRows()
    if type(rows) ~= "table" or #rows == 0 then return nil end
    local ready, blocked = 0, 0
    for i = 1, #rows do
        local state = rows[i].state
        if state == "ready" or state == "handOnly" then ready = ready + 1 end
        if state == "blocked" and releaseOffText(rows[i]) == nil then blocked = blocked + 1 end
    end
    if blocked > 0 then return "warn", blocked end
    if ready > 0 then return "ok", ready end
    return nil
end

-- On Retail and WoW Forever the row stands only while a task list with something on it is
-- here, asked at each opening of the window: without one the page can only say how to get one.
entry.navLive = true
entry.navShown = function()
    if BBB.FIRST_OPEN ~= true then return true end
    local state = ask("WorkflowPlanState")
    return type(state) == "table" and state.status ~= "none"
        and (tonumber(state.taskCount) or 0) + (tonumber(state.undisplayableTasks) or 0) > 0
end

if type(UI.RegisterSection) == "function" then
    UI.RegisterSection(SECTION_ID, entry)
end
