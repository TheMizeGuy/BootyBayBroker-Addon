-- The Tasks section: the synced task list in one table, with a press that opens the section working
-- each task and Acknowledge for the note kinds. It runs no task itself and shows no money.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- A function, because the locale table does not exist when this file loads. Formatted sentences
-- call `BBB.FormatLabel` by that name, which test_locales' scanner looks for.
local label = BBB.LocaleLabel

local SECTION_ID = "tasks"

local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, ...)
    if not ok then return false end
    if value == nil then return true end
    return value
end

-- Read at call time, since a player can change the density or the scale.
local function themeSpace(token, fallback)
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.space) == "function" then
        local ok, value = pcall(theme.space, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

-- The longest title and character name the plan ingest accepts (WorkflowPlan.lua), so each is drawn
-- whole.
local TITLE_BYTES = 480
local CHARACTER_BYTES = 192
-- The longest body it accepts. The block draws `DETAIL_LINES` lines and its hover the whole.
local BODY_BYTES = 2000
local DETAIL_LINES = 3

local SECTION_OF_KIND = {
    buy = "shopping", post = "auctioning", cancel_scan = "cancel",
    craft = "crafting", gather = "crafting",
    move = "warehouse", mail = "mail", vendor = "vendor", destroy = "destroy",
}

local function isNote(kind)
    for _, note in ipairs(BBB.ACTION_NOTE_KINDS) do
        if note == kind then return true end
    end
    return false
end

-- ── The vocabulary ──────────────────────────────────────────────────────────
--
-- One-line resolvers, each key beside its English text: the only shape test_locales' scanner reads.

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
    -- A standalone install waits for nothing, so its title says no "yet".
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
    -- The steps an empty section shows. A task list is made on the website and nowhere else.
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
    -- A client without character uploads (plain Classic Era) never gets a task list.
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

-- A fixed time, never a countdown: nothing redraws it as the time passes.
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
-- The window each kind needs open, which must agree with `WORKFLOW_ACTION_FRAMES` in
-- WorkflowPlan.lua. A kind with none runs anywhere. Each phrase is whole, because a translation's
-- article and case follow the verb.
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

-- The state line after "Waiting:", so each is a lower-case fragment with no colon of its own.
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

-- Keyed by the refusal word of `BBB:WorkflowActionTask`. The cell gets a few words; the action bar
-- says the whole sentence.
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
}

local function whyNeutralText()
    return label("UI_TASKS_WHY_NEUTRAL", "At a neutral auction house")
end

-- The website can switch a family off for this addon release. "Switched off in the addon" would not
-- be true of such a row, so it gets this sentence instead.
local function releaseOffText(row)
    if row == nil or row.reason ~= "adapter_disabled" or row.family == nil then return nil end
    local said = BBB.ActionFamilyReleaseOffText
    if type(said) ~= "function" then return nil end
    local ok, text = pcall(said, BBB, row.family)
    if ok and type(text) == "string" then return text end
    return nil
end

local function whyOtherText() return label("UI_TASKS_WHY_OTHER", "Cannot run here") end

-- Whether an acknowledgement can be kept here: "on", "off" where the desktop app's policy says so,
-- else "unknown" (no policy, or one this account cannot read), which is not a switch the player
-- turned.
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

local function blockedText(row)
    local fn = BBB.LogisticsBlockedText
    if type(fn) ~= "function" then return nil end
    local ok, text = pcall(fn, BBB, row.reason, row.family, row.assigned)
    if ok and type(text) == "string" then return text end
    return nil
end

-- The section's own sentence for an item the player skips in every task, by the task's kind.
local IGNORED_TEXT = {
    move = { "MoveRefusalText", "locally_ignored" }, vendor = { "VendorRefusalText", "locally_ignored" },
    destroy = { "DestroyRefusalText", "locally_ignored" }, mail = { "MailSendRefusalText", "item_ignored" },
}

-- A skip in Shopping has no sentence of its own: the word says it.
local function skippedText(row)
    if row.kind == "buy" then return nil end
    if row.reason == "ignored" then
        local said = IGNORED_TEXT[row.kind]
        local ok, text = pcall(BBB[said[1]], BBB, said[2])
        return ok and type(text) == "string" and text or nil
    end
    return label("LOGISTICS_SKIPPED_TASK",
        "you skipped this task; it is offered again after a reload or the next task list.")
end

local function withProgress(row, sentence)
    if row == nil or row.done == nil or row.requested == nil or row.done >= row.requested
        or type(sentence) ~= "string" then
        return sentence
    end
    return BBB.FormatLabel("UI_TASKS_PROGRESS_BECAUSE", "%d of %d done; %s", row.done,
        row.requested, sentence)
end

-- `status`, or `tone` and `word`, make the row's badge; `group` is its overview count; `barKind` is
-- its look in the action bar. A task for another character or realm is muted, not blocked: it is
-- that character's to do.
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
        -- The info kind, so the bar wears the same mark as the row's badge.
        status = "waiting", group = "waiting", barKind = "pending",
        because = function(row)
            local resolver = QUEUED_TEXT[PLACE_OF_KIND[row.kind] or ""]
            return resolver and withProgress(row, resolver()) or nil
        end,
    },
    blocked = {
        status = "blocked", group = "blocked", barKind = "stale",
        -- At a neutral auction house the refusal word says wrong realm, but the player is on the
        -- task's own realm, so the row says what the auction sections say.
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
    -- Taken off by the player in the task's section, which is also where it is taken back. Only a
    -- purchase has no press for that: it stays skipped until the website changes the task.
    skipped = {
        status = "skipped", mark = "skipped", group = "skipped", barKind = "disarmed",
        because = skippedText,
    },
    -- The game refused this family's call here, so the player does it in the game's own window.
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
    -- `mark`: the kit's own mark, so a note is not Waiting's twin.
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
    -- Either still on this device, until a reload or logout hands it to the desktop app, or already
    -- synced by the app.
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

local function stateWord(state)
    local entry = STATES[state]
    if entry == nil then return nil end
    if entry.word ~= nil then return entry.word() end
    if type(UI.StatusWord) ~= "function" then return nil end
    return UI.StatusWord(entry.status)
end

local function detailText(row)
    local state = row.state
    if state == "ready" then
        if row.done ~= nil and row.requested ~= nil then
            return progressText(row.done, row.requested)
        end
        return placeText(row.kind) or TEXT.detailAnywhere()
    elseif state == "queued" then
        return openText(row.kind)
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
    elseif state == "skipped" then
        return placeText(row.kind) or TEXT.detailAnywhere()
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

-- Whether this task revision is acknowledged, and whether the desktop app has synced it. Without a
-- reader the note stays `waiting`.
local function acknowledged(task)
    local fn = BBB.WorkflowTaskAcknowledged
    if type(fn) ~= "function" then return false, false end
    local ok, yes, delivered = pcall(fn, BBB, task.taskUid, task.revision)
    if not ok or yes ~= true then return false, false end
    return true, delivered == true
end

-- Display only. `WorkflowActionTask` names no window for a move, so a bank move would read Ready
-- anywhere while the Warehouse section shows it waiting. `shut` keeps one answer per endpoint for
-- one read.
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

-- Display only, for the same reason: some profession's window is enough for `WorkflowActionTask`,
-- while the press refuses a craft in another profession's window or in another player's book.
local function craftWaitsOnWindow(block)
    if ask("CraftForeignRead") ~= nil then return true end
    local open, child = ask("CraftOpenLineNames")
    local wanted = block.recipe.profession
    return type(open) == "string" and wanted ~= open and wanted ~= child
end

-- The family a switched-off task belongs to, which the refusal does not name. A vendor task's
-- direction picks between two.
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

-- ── What a task's own section says of it ────────────────────────────────────

local LOGISTICS_SECTION = { move = "warehouse", mail = "mail", vendor = "vendor", destroy = "destroy" }

-- A section's rows by task, or false where it gives none. `reads` keeps them for one read.
local function sectionRows(id, reads, method, ...)
    if reads[id] == nil then
        local rows = ask(method, ...)
        reads[id] = type(rows) == "table" and {} or false
        for _, row in ipairs(reads[id] and rows or {}) do
            if type(row.taskUid) == "string" then reads[id][row.taskUid] = row end
        end
    end
    return reads[id]
end

-- "done" where the section has nothing left to do on the task: finished there, ticked by the player
-- or covered by goods he holds. "skipped" where he took the task off and "ignored" where he took its
-- item off every task. "absent" where the section leaves it out: only locked stock could fill it, or
-- a rule of the player's moves its item. Else false. Then how much of it is done, and of how much.
local function sectionSays(task, reads)
    local uid, sectionId = task.taskUid, LOGISTICS_SECTION[task.kind]
    if sectionId ~= nil then
        local rows = sectionRows(sectionId, reads, "LogisticsRows", sectionId)
        local row = rows and rows[uid]
        if not row then return rows and "absent" end
        local sequence = ask("LogisticsPlanSequence")
        local over = (row.done or ask("LogisticsTicked", row.key, sequence) == true) and "done" or false
        for _, key in ipairs(row.itemKeys or { row.itemKey }) do
            if ask("LogisticsIgnored", key) == true then over = "ignored" end
        end
        if ask("LogisticsTaskSkipped", row.key, sequence) == true then over = "skipped" end
        return over, row.progress.qty, row.progress.requestedQty
    elseif task.kind == "gather" then
        local rows = sectionRows("gather", reads, "CraftGatherRows")
        local row = rows and rows[uid]
        if row then return row.done and "done" or false, nil, row.need end
    elseif task.kind == "post" then
        -- Away from the house its rows are a preview, and the saved count of what the task listed
        -- stands in for them. Where the game's own window is not up, every read makes them all anew.
        local rows = ask("AHVisitOpen") == true and sectionRows("post", reads, "AHPostQueue")
        local row = rows and rows[uid]
        if not row then return false, ask("AHPostTaskListed", uid, task.revision) end
        return row.state == "done" and "done" or false, row.posted, row.qty
    elseif task.kind == "buy" then
        if ask("ShoppingIsSkipped", uid) == true then return "skipped" end
        -- What the player took off as held already leaves less to buy, or nothing.
        local held, plan = tonumber((ask("ShoppingStockOffset", uid))) or 0, task.progress
        if held > 0 and ask("ShoppingRemaining", task) == 0 then
            return "done", nil, task.requestedQty or (type(plan) == "table" and plan.requestedQty)
        end
    end
    return false
end

-- Display only: how far a task got, as the plan's count or this character's own running total,
-- whichever is larger. A gather or a cancel scan asks for no quantity it could finish.
local PROGRESS = {
    buy = function(task, requested)
        local left = ask("AHBuyRemaining", task)
        if type(left) ~= "number" then return nil end
        return requested - left
    end,
    craft = function(task) return ask("CraftTaskProgress", task) end,
}

local NO_PROGRESS_KINDS = { gather = true, cancel_scan = true }

local function wholeCount(value)
    value = tonumber(value)
    if value == nil or value ~= value or value <= 0 or value == math.huge then return nil end
    return math.floor(value)
end

-- `done, requested` where some of the task is done, else nil. `own` and `want` are its section's.
local function progressOf(task, own, want)
    if NO_PROGRESS_KINDS[task.kind] or isNote(task.kind) then return nil end
    local plan = type(task.progress) == "table" and task.progress or nil
    local requested = wholeCount(task.requestedQty) or (plan and wholeCount(plan.requestedQty))
        or wholeCount(want)
    if requested == nil then return nil end
    local done = plan and wholeCount(plan.qty) or 0
    local reader = PROGRESS[task.kind]
    if reader ~= nil then
        local ok, count = pcall(reader, task, requested)
        own = ok and count or nil
    end
    own = wholeCount(own)
    if own ~= nil and own > done then done = own end
    if done <= 0 then return nil end
    if done > requested then done = requested end
    return done, requested
end

-- The refusal word where the task is another realm's or character's, else nil. A name is compared
-- whole, as `WorkflowActionTask` compares it.
local function elsewhereWord(task)
    local inScope, axis = ask("MatchesWorkflowScope", task.scopeKind, task.scopeValue,
        task.scopeGameVersion)
    if inScope == false then
        return axis == "character" and "wrong_character" or "wrong_realm"
    end
    local assigned = task.assignedCharacter
    if type(assigned) ~= "string" or assigned == ask("GetPlayerName") then return nil end
    return "wrong_character"
end

-- `unverified_client` is a refusal from this session. A stored `player-executes` is an earlier one:
-- only a refusal writes it.
local function refusedHere(task, cause)
    if cause == "unverified_client" then return true end
    local family = refusedFamily(task)
    if family == nil then return false end
    return ask("StoredActionMechanism", family) == "player-executes"
end

-- By the server clock. Display only.
local function taskExpired(task)
    local untilAt = tonumber(task.validUntil)
    if untilAt == nil or untilAt ~= untilAt then return false end
    local now = ask("ServerNow")
    return type(now) == "number" and now == now and now >= untilAt
end

local function verdict(task, shut, over, done, requested)
    if isNote(task.kind) then
        local yes, delivered = acknowledged(task)
        if yes then return "done", delivered and "delivered" or "pending" end
        return "waiting"
    end
    if over == "done" or (done ~= nil and done >= requested) then return "complete" end
    local block, reason, _, cause = ask("WorkflowActionTask", task.taskUid)
    -- A shut window, a fight, a switch and the task's own time are reported before the realm and
    -- the character are checked, so whose task it is comes first here: another character's is
    -- muted, whatever else stops it.
    local theirs = block == nil and elsewhereWord(task) or nil
    if theirs ~= nil then return "elsewhere", theirs end
    if over == "skipped" or over == "ignored" then return "skipped", over end
    if block ~= nil then
        if (task.kind == "move" and moveWaitsOnBank(block, shut))
            or (task.kind == "craft" and craftWaitsOnWindow(block)) then
            return "queued", "house_closed"
        end
        if refusedHere(task, nil) then return "handOnly" end
        return "ready"
    end
    if reason == "house_closed" then return "queued", reason end
    if reason == "adapter_unsupported" and refusedHere(task, cause) then
        return "handOnly", reason, cause
    end
    -- `plan_stale` also covers a task's own `validUntil`. Rows exist only under a current list, so
    -- a passed `validUntil` is the task's.
    if reason == "plan_stale" and taskExpired(task) then
        return "blocked", reason, "task_expired"
    end
    return "blocked", reason or "validation_failed", cause
end

-- ── The view ────────────────────────────────────────────────────────────────

local view = {
    container = nil, list = nil, provider = nil, bar = nil,
    rows = {}, painting = false, dirty = true, listening = false,
    fighting = false,
}

-- The For column is there only while some row names a character.
local SAMPLED_STATES = { "ready", "queued", "blocked", "elsewhere", "skipped", "handOnly",
    "waiting", "done" }

local function statusSample()
    local widest, wide = "", 0
    for _, id in ipairs(SAMPLED_STATES) do
        local word = stateWord(id)
        if type(word) == "string" and #word > wide then widest, wide = word, #word end
    end
    return widest
end

-- The widest State word the rows use now. The column shrinks to it before Details or Kind drops.
local function writtenStateSample(measure)
    local best, widest = nil, -1
    for _, word in ipairs(view.writtenStates or {}) do
        local width = type(measure) == "function" and measure(word) or #word
        if width > widest then best, widest = word, width end
    end
    return best
end

-- Titles are measured up to this length, so a narrow window drops Details before it cuts an
-- ordinary title. A longer title is cut, with the whole of it on hover.
local TITLE_SAMPLE_BYTES = 34

-- A text's bytes, by which the floors go, but a Korean syllable's three as the 1.8 letters it is wide.
function view.sizeOf(text)
    local _, wide = text:gsub("[\227-\237]", "")
    return #text - 1.2 * wide
end

-- `measure` gives the drawn width; without it the byte length stands in.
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

-- The longest by bytes: the floor at which the title and Details columns give way.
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

local function detailsWant(measure) return view.widestOf(view.detailsSamples, measure) end

-- The least a title column keeps however short the titles are, so a narrow window gives up Details
-- first.
local TITLE_FLOOR_SAMPLE = "Craft 4 Bolt of Linen Cloth"

local function titleFloor()
    local sample = view.longestOf(view.titleSamples)
    if sample == nil or view.sizeOf(sample) < #TITLE_FLOOR_SAMPLE then return TITLE_FLOOR_SAMPLE end
    return sample
end

local function titleWant(measure) return view.widestOf(view.titleWants, measure) end

-- The Kind column measures these names, so a translation longer than the English is never cut.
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

-- The mark drawn before the Kind word, and the gap between them.
local KIND_MARK_UNITS = 12
local KIND_MARK_GAP = 4

local function columns(withFor, unmarked)
    local set = {
        -- 44, because a right-aligned head also keeps room for the 9-unit sort arrow: "No." needs
        -- 33 units, and 41 in a longer translation.
        { key = "num", titleId = "NUM", cell = "num", width = 44, color = "text.low" },
        -- Twice the share of Details. In the smallest window, or at a large text scale, For and
        -- Details give way before an ordinary title is cut.
        { key = "task", titleId = "TASK", cell = "text", flex = 2,
          sample = titleSample, floorSample = titleFloor, want = titleWant },
        -- 96 units with the mark's inset inside them; where a translation needs the mark's room,
        -- `unmarked` gives the word the whole column. `yields`: shown only beside whole titles and
        -- Details.
        unmarked and { key = "kind", titleId = "KIND", cell = "text", width = 96,
          dropOrder = 1, yields = true, sample = kindSample, color = "text.mid" }
        or { key = "kind", titleId = "KIND", cell = "text",
          width = 96 - KIND_MARK_UNITS - KIND_MARK_GAP, dropOrder = 1, yields = true,
          sample = kindSample, color = "text.mid",
          inset = KIND_MARK_UNITS + KIND_MARK_GAP },
    }
    -- Drop order: Kind first (the Go to press names the section), then For (Details names the
    -- character), then Details (the selected row's state line says it whole).
    if withFor then
        set[#set + 1] = { key = "for", titleId = "FOR", cell = "text", width = 90,
            dropOrder = 2 }
    end
    -- A longer translation widens this column, which shrinks back to the words in use before
    -- Details or Kind drops.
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

-- On Retail and WoW Forever the Kind head stands over the mark. Asked when the list is built,
-- because FirstOpen.lua loads after this file.
function view.kindHeads()
    for _, set in ipairs({ COLUMNS_WITH_FOR, COLUMNS_PLAIN }) do
        for _, column in ipairs(set) do
            if column.key == "kind" then column.headAtInset = BBB.FIRST_OPEN == true or nil end
        end
    end
end
view.unmarked = { [COLUMNS_WITH_FOR] = columns(true, true), [COLUMNS_PLAIN] = columns(false, true) }

-- Whether the Kind words fit beside their mark in the column's 96 units.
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

-- Not cached: the list dresses a pooled cell again, in the ink of whichever column it serves next.
local function ink(cell, token)
    local theme = UI.Theme
    if type(theme) ~= "table" or type(theme.color) ~= "function" then return end
    local ok, r, g, b, a = pcall(theme.color, token)
    if not ok or type(r) ~= "number" then return end
    call(cell, "SetTextColor", r, g, b, a)
end

-- The mark is made once per pooled row, on the first bind that shows one. A note has none.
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

-- At file scope, so the refill loop makes no closure per cell.
local function memo(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key, type(value) == "string" and value or tostring(value))
end

-- `i:<id>` or `i:<id>:<suffix>` as a hover takes it: the variant's item string where one is known,
-- else the id.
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

-- Rows are addressed by their place in the task list, which a sort does not change, so a selection
-- survives one.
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

    -- The one item a task is about; nil for a note or a task naming several items.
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

    -- A dropped column's cell is written too, so a column that returns shows its own row's words.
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
            ink(cells["for"], (record and record.assigned ~= nil) and "text.hi" or "text.low")
        end
        if cells.details then
            cells.details:SetUntrusted(cache:Get(id, "details"))
        end
        local badge = cells.state
        if badge and record then
            local state = STATES[record.state]
            if state.word ~= nil then
                badge:SetState(state.tone, state.word, nil, state.mark)
            elseif type(badge.SetStatus) == "function" then
                badge:SetStatus(state.status)
            else
                badge:SetState(UI.StatusState and UI.StatusState(state.status) or "muted")
            end
        end
    end

    -- The number and the title both sort by the list's own order, the rest by what they read.
    local function displayOrder(i) return i end

    function provider:sort(key, dir)
        local byOrder = key == "num" or key == "task"
        return self.cache:SortIndex(self.index, key, dir ~= "desc",
            byOrder and displayOrder or nil)
    end

    function provider:setFilter()
        -- This section has no search.
        self.cache:FilterIndex(self.index, #self.rows)
        return false
    end

    -- Every string `bind` reads is built here, once per change.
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
        -- What the columns are measured from. Titles come off disk, so they are sanitized and
        -- bounded. Another character's name is not measured: the For column shows it too, and a
        -- long one is whole on the row's hover.
        local details, titles, whole = {}, {}, {}
        for i = 1, #rows do
            local detail = rows[i].state ~= "elsewhere" and cache:Get(i, "details") or nil
            if type(detail) == "string" and detail ~= "" then details[#details + 1] = detail end
            local title = rows[i].title
            if type(title) == "string" and title ~= "" and type(BBB.SafeEcho) == "function" then
                local bytes = math.floor(TITLE_SAMPLE_BYTES * #title / view.sizeOf(title))
                local ok, safe = pcall(BBB.SafeEcho, title, bytes)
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

-- ── Tasks their own section leaves out ──────────────────────────────────────
--
-- They are left out here too, so the counts and Go to follow the section. Crafting keeps a row that
-- only locked stock could fill and says Locked there.
local function namesLockedItem(task)
    local containers = BBB.Containers
    if type(containers) ~= "table" or type(containers.playerHeldKey) ~= "function" then
        return false
    end
    local identity = ask("WorkflowTaskIdentity", task.taskUid)
    local key = type(identity) == "table" and identity.itemKey or nil
    return type(key) == "string" and containers.playerHeldKey(key) == true
end

-- `over` is what the section said of it at this read.
local function leftOut(row, over)
    if row.state == "elsewhere" then return false end
    if row.kind == "post" and type(BBB.AHPostRow) == "function" then
        return namesLockedItem(row.task) and ask("AHPostRow", row.taskUid) == nil
    end
    return over == "absent"
end

-- Adapters register lazily, so all of them are asked for first: an unregistered family reads
-- `adapter_unsupported`, which would show every row of a fresh session as blocked.
local function readRows()
    ask("EnsureActionAdapters")
    local tasks = ask("WorkflowTasks")
    local rows = {}
    if type(tasks) ~= "table" then return rows end
    local shut, reads, sync = {}, {}, nil
    for i = 1, #tasks do
        local task = tasks[i]
        if type(task) == "table" then
            local over, own, want = sectionSays(task, reads)
            local done, requested = progressOf(task, own, want)
            if over == "done" and requested == nil then requested = wholeCount(want) end
            local state, reason, cause = verdict(task, shut, over, done, requested)
            if state == "waiting" and sync == nil then sync = noteSync() end
            rows[#rows + 1] = {
                ordinal = i, task = task, taskUid = task.taskUid, kind = task.kind,
                title = task.title, assigned = task.assignedCharacter,
                section = SECTION_OF_KIND[task.kind], state = state, reason = reason,
                cause = cause,
                family = reason == "adapter_disabled" and refusedFamily(task) or nil,
                over = over, done = done, requested = requested,
                sync = state == "waiting" and sync or nil,
            }
        end
    end
    local kept = { absent = {} }
    for _, row in ipairs(rows) do
        local into = leftOut(row, row.over) and kept.absent or kept
        into[#into + 1] = row
    end
    return kept
end

-- ── Go to ───────────────────────────────────────────────────────────────────
--
-- The section is selected first, since that builds it, then the row through the section's own entry
-- point.

-- A logistics row is keyed by its `moveUid` where it has one, so the key is read off the section's
-- own rows.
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
    cancel_scan = function(row) ask("CancelScanTaskNext", row.taskUid) end,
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

-- Wherever it is: an auction house list stands on the house's own tab while that is open.
local function openSection(sectionId)
    return type(UI.ShowSection) == "function" and UI.ShowSection(sectionId) == true
end

local function goTo(row)
    if type(row) ~= "table" or row.section == nil then return false end
    -- The task's items may have been locked since its row was drawn; its section no longer shows
    -- it.
    if leftOut(row, (sectionSays(row.task, {}))) then
        BBB:TasksViewRefresh()
        return false
    end
    -- A section the player hid is never opened.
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

-- Used as the context's note, which only makes room for the title. The title is untrusted text, so
-- the note's `SetUntrusted` writes it.
local function blank() return "" end

-- The bar's secondary slot has a ceiling; the press never asks for more.
local ACK_WIDTH = 120

local function ackWidth(ack)
    local width = ack:FitWidth()
    local ceiling = tonumber(UI.ACTION_BAR_SECONDARY_MAX)
    if ceiling ~= nil and width > ceiling then width = ceiling end
    return width
end

-- The hint is small and quiet, the selected task's name in the body face. Set through the theme, so
-- a scale change dresses it again at the same step.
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
        -- The section cannot do an expired task or another character's, nor one the player skips, so
        -- the press is not the bar's lead.
        local quiet = row.state == "elsewhere" or row.state == "skipped"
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
            -- Pressed again, it would only print that the task is already acknowledged.
            ack:SetReason("UI_TASKS_DONE_SYNCED_BECAUSE",
                "acknowledged; the desktop app has synced it.")
        elseif row.state == "done" then
            ack:SetReason("UI_TASKS_DONE_BECAUSE", "acknowledged; reload or log out to sync it.")
        elseif row.sync == "off" then
            -- Pressed, it would be refused in chat, behind this window.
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
        -- Size the slot before mounting. The client answers a secondary's width from the slot it is
        -- anchored across, and an idle bar folds that slot to one unit, which would leave the press
        -- one unit wide.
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
    -- `tone` gives a state with its own word the look of its row badge instead of the bar kind's.
    bar:SetState(state.barKind, {
        tone = state.tone, mark = state.mark,
        titleResolver = function() return stateWord(row.state) end,
        becauseResolver = function() return state.because(row) end,
    })
end

-- The task's words can take rows from the list, so the selected row is scrolled back into view, no
-- further than needed. The reflow has already given the list its new height.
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

local function showDetail(shown)
    call(view.detail, shown and "Show" or "Hide")
    if view.detailStrip then call(view.detailStrip, shown and "Show" or "Hide") end
end

-- The stack is laid out again only when the height of the task's words changed.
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

-- Each part of the paint would lay the bar out again; holding it makes one layout.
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
-- One badge per group with its count, worded and coloured as the rows' badges are.
local OVERVIEW = {
    { id = "ready", status = "ready" },
    { id = "blocked", status = "blocked" },
    { id = "handOnly", tone = "info", word = TEXT.wordByHand, mark = "byHand" },
    { id = "waiting", status = "waiting" },
    { id = "toRead", tone = "info", word = TEXT.wordToRead, mark = "toRead" },
    { id = "queued", status = "queued" },
    { id = "skipped", status = "skipped" },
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

-- Where the groups are wider than the page, the last ones keep their mark and their count alone, as
-- the sidebar's badges do.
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
    local shown, width = {}, -gap
    for _, group in ipairs(OVERVIEW) do
        local badge, count = strip.badges[group.id], counts[group.id]
        if badge ~= nil and count > 0 then
            if group.word ~= nil then
                badge:SetState(group.tone, group.word, nil, group.mark)
            else
                badge:SetStatus(group.status)
            end
            badge:SetCount(count)
            shown[#shown + 1] = group
            width = width + gap + badge:PaddedWidth()
        elseif badge ~= nil then
            badge:SetCount(nil)
            call(badge, "Hide")
        end
    end
    -- No number, or 0, until the client has laid the page out; its size event then paints again.
    local room = call(header, "GetWidth")
    for i = #shown, 1, -1 do
        if type(room) ~= "number" or room <= 0 or width <= room then break end
        local group = shown[i]
        local badge = strip.badges[group.id]
        width = width - badge:PaddedWidth()
        badge:SetState(group.tone or UI.StatusState(group.status), nil, nil, group.mark or group.status)
        width = width + badge:PaddedWidth()
    end
    local x = 0
    for _, group in ipairs(shown) do
        local badge = strip.badges[group.id]
        -- `PaddedWidth` keeps the badge's ends clear of its mark and figure.
        local w = badge:PaddedWidth()
        call(badge, "SetWidth", w)
        call(badge, "ClearAllPoints")
        call(badge, "SetPoint", "LEFT", strip, "LEFT", x, 0)
        call(badge, "Show")
        x = x + w + gap
    end
    width = math.max(1, width)
    call(strip, "SetWidth", width)
    call(strip, "Show")
    call(header, "Mount", "tabs", strip, width)
end

-- ── The section's own state, in the list's place ────────────────────────────
--
-- Drawn here and not as a shell state, which would replace the heading too.

local ROUTES = { "shopping", "auctioning", "crafting" }

-- The layout numbers the steps, so no translation carries a number.
local STEPS = { TEXT.stepMake, TEXT.stepPublish, TEXT.stepReload }
local STANDALONE_STEPS = { TEXT.stepInstall, TEXT.stepMake, TEXT.stepPublish, TEXT.stepReload }

-- A missing reader counts as a client the desktop app can send a task list to: asking for a reload
-- is the safe default.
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

-- The time alone for today, else the short date and the time.
local function stampText(at)
    if type(at) ~= "number" or type(UI.WhenText) ~= "function" then return nil end
    local ok, text = pcall(UI.WhenText, at, ask("ServerNow"))
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- `PLAYER_REGEN_DISABLED` fires before `InCombatLockdown` answers true, so the flag that event sets
-- is read first.
local function fighting()
    if view.fighting then return true end
    return BBB.ActionKit.inCombat("open")
end

-- `steps` are the how-to's lines; `reload` puts the Reload press under them.
local function stateModel(status, hidden)
    if status == "none" then
        -- First, because no step helps on a client that can have no task list.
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
            -- The website compiles the list afresh at the desktop app's next fetch, so nothing has
            -- to be published again.
            nextResolver = TEXT.stepReload, reload = true,
        }
    elseif status == "clockless" then
        return { titleResolver = TEXT.titleNoClock, becauseResolver = TEXT.noClock }
    end
    -- A list whose every row this version cannot show is not empty: say how many it could not show.
    if hidden then
        return { titleResolver = TEXT.titleHidden, becauseResolver = function() return hidden end }
    end
    return { titleResolver = TEXT.titleEmpty, becauseResolver = TEXT.empty }
end

-- Each step has its own column beside its number, so a folded line never runs under the number.
-- Answers the steps' width and height.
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

-- Lays the state, the steps and the presses out as one centred group, about two fifths of the way
-- down. Runs again whenever the panel's size changes.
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
    -- First, because it folds its sentences at this width before it measures.
    local okBlock, blockH = pcall(stateView.Layout, stateView)
    blockH = okBlock and tonumber(blockH) or 0
    local inset = stateView._inset or pad
    local stepsW, stepsH = measureSteps(panel, blockW, sm, pad)
    local stepsGap = stepsH > 0 and sm or 0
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
    -- Exactly the block's height plus its inset, so the view's own centring does not move it.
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
    -- The caption goes when no press is left under it.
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

local function combatNote()
    return UI.ActionTitle("combat") .. ": " .. UI.CombatText()
end

-- Rows past the model's steps are cleared, so none of a previous state's stays.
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

-- In combat the Reload press is greyed with its reason under it: `BBB:RequestSync` would refuse
-- into chat, behind this window. `PLAYER_REGEN_ENABLED` repaints the section.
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

-- How many tasks this version could not show, in the words of `/bbb tasks`.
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
    local picked = selectedRow() or view.picked
    view.rows, view.picked = rows, nil
    if #rows == 0 then
        -- Kept until rows return, because the hidden list still marks the place it stood in.
        view.picked = picked
        paintMeta(nil)
        paintOverview(nil)
        -- With no rows, the count of hidden ones is part of the empty state instead.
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
    -- A row's id is its place in the list, so the selected task is found again by its uid.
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
-- The badge is read on every section change and each verdict is costly, so the rows are kept until
-- something they depend on moves. `invalidations` counts the windows, fights and deadlines the
-- plan's state does not show.
local invalidations = 0
local cached = { key = nil, rows = nil }

-- The profession window's book, asked at every read: WoW Forever's window may turn to another profession
-- without an event.
local function openBook()
    local open, child = ask("CraftOpenLineNames")
    return ("%s:%s:%s"):format(tostring(open), tostring(child), tostring((ask("CraftForeignRead"))))
end

local function planKey()
    local state = ask("WorkflowPlanState") or {}
    local paused = ask("ActionFamiliesReleaseOff")
    return ("%s:%s:%s:%d:%s:%s"):format(tostring(state.status), tostring(state.planSequence),
        tostring(state.expiresAt), invalidations,
        type(paused) == "table" and table.concat(paused, ",") or "", openBook())
end

-- A section finishes a task, and a skip, a tick or a rule comes and goes, with no event `planKey`
-- sees, so what these rows and the left out ones stand on is read again. The finished ones too: a
-- section counts what is on its way, and the game may still refuse it. The other states wait for a
-- window, belong to somebody else or are notes.
local BADGE_MOVES = { ready = true, handOnly = true, blocked = true, complete = true, skipped = true }

local function sectionsMoved(rows)
    if type(rows) ~= "table" then return false end
    local reads = {}
    local function moved(row)
        local over, own, want = sectionSays(row.task, reads)
        return over ~= row.over or progressOf(row.task, own, want) ~= row.done
    end
    for _, row in ipairs(rows) do
        if BADGE_MOVES[row.state] and moved(row) then return true end
    end
    for _, row in ipairs(rows.absent or {}) do
        if moved(row) then return true end
    end
    return false
end

-- ── The plan's own deadline ─────────────────────────────────────────────────
--
-- One timer at the next deadline, never a poll: the list's `expiresAt`, or an earlier task's
-- `validUntil`. It refreshes every section's badge, since each counts the list's rows too.
local expiry = { armedFor = nil }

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
    -- The server clock can still be short of the deadline when the timer fires. It is armed once
    -- more and no further, or a stuck clock would wake the same repaint for ever.
    if expiry.firedFor == key then
        if expiry.rearmedFor == key then return false end
        expiry.rearmedFor = key
    end
    expiry.armedFor = key
    -- One second late: a timer that wakes a frame early would repaint the list as active.
    local delay = at - now + 1
    if delay < 0 then delay = 0 end
    local ok = pcall(timer.After, delay, function()
        if expiry.armedFor ~= key then return end
        expiry.armedFor, expiry.firedFor = nil, key
        -- A task's own deadline changes nothing else in `planKey`.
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
    if cached.key ~= key or sectionsMoved(cached.rows) then
        cached.key, cached.rows = key, readRows()
        armExpiry()
    end
    return cached.rows
end

-- ── The windows and the fight the verdicts read ─────────────────────────────
--
-- Each of these re-reads the verdicts, at once while on screen, else at the next showing. Heard
-- through `BBB:AddEventListener`, because AceEvent keeps one callback per addon and event.
local HOST_EVENTS = {
    "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "MAIL_SHOW", "MAIL_CLOSED",
    "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "MERCHANT_SHOW", "MERCHANT_CLOSED",
    "TRADE_SKILL_SHOW", "TRADE_SKILL_CLOSE", "CRAFT_SHOW", "CRAFT_CLOSE",
    "TRADE_SKILL_LIST_UPDATE", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
}

local function visible()
    local container = view.container
    return container ~= nil and call(container, "IsVisible") == true
end

local function readAgain()
    invalidations = invalidations + 1
    if visible() then
        BBB:TasksViewRefresh()
        return
    end
    view.dirty = true
    -- With the window closed the badge waits for its next showing, so a fight does not cost a read
    -- of every task.
    local win = type(UI.WindowFrame) == "function" and UI.WindowFrame() or nil
    if call(win, "IsVisible") == true and type(UI.RefreshSectionBadge) == "function" then
        pcall(UI.RefreshSectionBadge, SECTION_ID)
    end
end

-- One read on the next frame for all that asks inside this one. Answers false without a timer.
local function readNextFrame()
    if view.readDue then return true end
    view.readDue = true
    local armed = type(BBB.ClientAfter) == "function" and BBB.ClientAfter(0, function()
        view.readDue = nil
        readAgain()
    end)
    if not armed then view.readDue = nil end
    return armed and true or false
end

-- `TRADE_SKILL_LIST_UPDATE` comes at every craft and filter too, and from `BBB:CraftKnownNudge` where a
-- window turned with no event. It counts only where the book is another one.
local function sameBook()
    local book = openBook()
    if view.book == book then return true end
    view.book = book
    return false
end

local function ensureListening()
    if view.listening then return end
    view.listening = true
    -- A lock changes which tasks the sections hide with no window event. Read on the next frame, as
    -- the sections do.
    local containers = BBB.Containers
    if type(containers) == "table" and type(containers.onLockChange) == "function" then
        containers.onLockChange(function()
            if not readNextFrame() then readAgain() end
        end)
    end
    if type(BBB.AddEventListener) ~= "function" then return end
    for i = 1, #HOST_EVENTS do
        pcall(BBB.AddEventListener, BBB, HOST_EVENTS[i], "OnTasksViewHostChanged")
    end
end

--- Repaints the section now; answers whether it painted.
function BBB:TasksViewRefresh()
    if view.container == nil or view.painting then return false end
    view.painting = true
    local ok, painted = pcall(paint)
    view.painting = false
    view.dirty = not ok
    -- The rows just read serve the badge too.
    cached.key, cached.rows = planKey(), view.rows
    armExpiry()
    if type(UI.RefreshSectionBadge) == "function" then
        pcall(UI.RefreshSectionBadge, SECTION_ID)
    end
    return ok and painted == true
end

-- The flag is set before the repaint, because `PLAYER_REGEN_DISABLED` fires while
-- `InCombatLockdown` still answers false. For the same reason, and because the game shows most
-- windows on another event than their own, all of it is read once more on the next frame.
function BBB:OnTasksViewHostChanged(event)
    if event == "TRADE_SKILL_LIST_UPDATE" and sameBook() then return end
    if event == "PLAYER_REGEN_DISABLED" then
        view.fighting = true
    elseif event == "PLAYER_REGEN_ENABLED" then
        view.fighting = false
    end
    readAgain()
    readNextFrame()
end

-- ── The build ───────────────────────────────────────────────────────────────

local function buildEmpty(parent)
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
    -- A long step folds to three lines at most (German and Russian in the smallest window).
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
        local press = UI.Button(panel, {
            kind = "secondary", fit = true, minWidth = 120, size = "lg",
            onClick = function() openSection(sectionId) end,
        })
        if press then
            press:SetWords(function() return goToText(sectionId) end)
            press._sectionId = sectionId
            routes.presses[#routes.presses + 1] = press
            -- A named handle, so a walk over the frame's fields reaches the caption.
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
            -- A named handle, so a walk over the frame's fields reaches the badge.
            strip[id] = badge
            call(badge, "Hide")
        end
    end
    call(strip, "Hide")
    return strip
end

local function build(container)
    view.container = container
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
            call(view.header, "HookScript", "OnSizeChanged", function() paintOverview(view.rows) end)
            stack:Add(view.header, { measure = true })
        end
    end

    view.banner = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    container.banner = view.banner
    if view.banner then
        call(view.banner, "Hide")
        stack:Add(view.banner, { measure = true })
    end

    -- The list and the state that takes its place share this frame, one shown at a time, so the
    -- heading and the bar never move between them.
    local body = UI.Frame(host, { point = { "TOPLEFT", host, "TOPLEFT", 0, 0 } })
    container.body = body
    view.provider = makeProvider()
    view.list = body and UI.List(body, {
        sectionId = SECTION_ID, selectionMode = "single",
        point = { { "TOPLEFT", body, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0 } },
        onSelectionChanged = function() paintBar() end,
        -- A double-click does what the Go to press does.
        onActivate = function(id) goTo(view.rows[id]) end,
    }) or nil
    container.list = view.list
    view.empty = body and buildEmpty(body) or nil
    container.empty = view.empty
    if body then
        -- Gives the list the body's height in the same pass; following its own size change would
        -- come a frame later.
        function body:SetListSize(width, height)
            local h = tonumber(height)
            if h == nil then return end
            call(self, "SetHeight", h)
            if view.list ~= nil then call(view.list, "SetListSize", width, h) end
        end
        stack:Add(body, { fill = true, min = 60 })
    end

    -- The selected task's words, on a card of their own. Its padding is thin because every further
    -- unit is taken from the list.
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
        -- A plain button, not a confirm press: it only navigates.
        view.go = UI.Button(view.bar.slots.primary, {
            kind = "primary", minWidth = 0, onClick = function() goTo(selectedRow()) end,
        })
        if view.go then
            -- The button's own caption, so its ink follows `SetKind`.
            view.go:SetWords(function() return goToText(view.goSection) end)
            view.go.label = view.go.caption
            call(view.go, "Hide")
            -- The slot is as wide as the widest section name, so it does not change with the task.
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
        -- A bar that tells its height has the list laid out to its top in the same call.
        local bar = view.bar
        if type(bar.OnHeight) == "function" then
            pcall(bar.OnHeight, bar, function()
                if stack._barFlowing then return end
                stack._barFlowing = true
                pcall(stack.Reflow, stack)
                stack._barFlowing = nil
                -- The bar may have just taken rows from the list.
                keepSelectionInView()
            end)
        end
        -- The bar stays at its smallest height; the room it saves goes to the list.
        call(bar, "SetSnug", true)
        call(bar, "SetFixed", true)
    end

    -- A scale change moves every measured width. The list lays its columns out on the same
    -- broadcast, before or after this and without a rebind, so its rows are bound again on the next
    -- frame and each kind mark follows its column.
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

entry.build = build

entry.activate = function()
    return BBB:TasksViewRefresh()
end

-- Blocked rows are counted first, else the rows this character can do now. Another character's
-- task, a note, a finished or skipped task and one the website paused count for neither.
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

-- On Retail and WoW Forever the section is in the navigation only while a task list has something
-- on it: without one the page could only say how to get one.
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
