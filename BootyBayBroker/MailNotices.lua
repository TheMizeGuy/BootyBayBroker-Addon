-- MailNotices.lua — Retail and WoW Forever only (no other manifest lists this file): the two things
-- the addon says of mail by itself.
--
-- MAIL THE GAME IS ABOUT TO DELETE, at the login's one turn (Notices.lua SayAtLogin): letters with
-- gold or goods that the game would destroy at their end, never one it would send back, on any
-- character of this economy, as its mailbox was last read (Mail.lua's sweep). Once when the soonest
-- has a week left, then every day of its last three, one line a day. The ends, how far the week's
-- line got and the day of the last line are the character's own note in its Dashboard snapshot
-- ("mailEnds"), so what one character said the next does not repeat.
--
-- WHAT A VISIT BROUGHT IN, once its takes go quiet: MailHistory.lua's count of the answered takes,
-- whoever made them, and how many letters a full bag left behind.
local _, BBB = ...

local DAY = 86400

local function callable(value) return type(value) == "function" end

local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b, c, d = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c, d
end

local function on(id) return ask("Preference", id) ~= false end

-- ── Mail about to be deleted ────────────────────────────────────────────────

local E = {
    NOTE = "mailEnds", VERSION = "1",
    WEEK = 7 * DAY, LAST = 3 * DAY,
    -- Two readings of one end differ by less; ends nearer each other than half a day are one line's.
    SAME = 1800, APART = DAY / 2,
}

-- "1~<end>,<end>~<the last end said a week ahead>~<the local day of the last line>".
function E.unpack(text)
    local model = { ends = {} }
    local version, ends, told, day = tostring(text or ""):match("^([^~]*)~([^~]*)~(%d*)~(%-?%d*)$")
    if version ~= E.VERSION then return model end
    for stamp in ends:gmatch("%d+") do model.ends[#model.ends + 1] = tonumber(stamp) end
    model.told, model.day = tonumber(told), tonumber(day)
    return model
end

function E.pack(model)
    local ends = {}
    for i, stamp in ipairs(model.ends) do ends[i] = ("%.0f"):format(stamp) end
    if #ends == 0 and model.day == nil then return nil end
    return E.VERSION .. "~" .. table.concat(ends, ",") .. "~"
        .. (model.told and ("%.0f"):format(model.told) or "") .. "~"
        .. (model.day and ("%.0f"):format(model.day) or "")
end

-- `ends` in place of what was known of the character `key`'s mailbox.
function E.keep(key, ends)
    local model = E.unpack(ask("DashboardNote", key, E.NOTE))
    table.sort(ends)
    model.ends = ends
    ask("DashboardKeepNote", key, E.NOTE, E.pack(model))
end

--- The letters this character's mailbox holds, as Mail.lua's sweep reads them: `ends` when each
--- runs out, `lost` where the game deletes it then with something in it.
function BBB:MailEndsObserveInbox(letters)
    local key = ask("GetCharacterKey")
    if key == nil or type(letters) ~= "table" then return end
    local lost, ends = {}, {}
    for _, letter in ipairs(letters) do
        if letter.lost and letter.ends then lost[#lost + 1] = letter.ends end
    end
    table.sort(lost)
    for _, stamp in ipairs(lost) do
        if #ends == 0 or stamp - ends[#ends] >= E.APART then ends[#ends + 1] = stamp end
    end
    E.keep(key, ends)
end

local function whenText(left)
    local days = math.floor(left / DAY)
    if days < 1 then return BBB.LocaleLabel("MAIL_ENDS_WHEN_HOURS", "in less than a day") end
    if days == 1 then return BBB.LocaleLabel("MAIL_ENDS_WHEN_DAY", "in 1 day") end
    return BBB.FormatLabel("MAIL_ENDS_WHEN_DAYS", "in %d days", days)
end

-- The line for `more` other characters besides `name`, whose mail goes first.
function E.text(name, left, more)
    local when = whenText(left)
    if more == 0 then
        return BBB.FormatLabel("MAIL_ENDS_ONE", "Mail on %s will be deleted %s.", name, when)
    elseif more == 1 then
        return BBB.FormatLabel("MAIL_ENDS_TWO",
            "Mail on %s will be deleted %s, and soon on 1 more character.", name, when)
    end
    return BBB.FormatLabel("MAIL_ENDS_MANY",
        "Mail on %s will be deleted %s, and soon on %d more characters.", name, when, more)
end

-- The characters the line would name now, and the day; nil while that cannot be told.
function E.due()
    if not on("chat.mailEnds") then return {} end
    local now, me = ask("ServerNow"), ask("GetCharacterKey")
    if type(now) ~= "number" or me == nil then return nil end
    local today = BBB.LocalDayIndex(now)
    local due = {}
    local heads = { { key = me, name = ask("GetPlayerName") } }
    for _, head in ipairs(ask("DashboardKnownCharacters", me) or {}) do
        if ask("CharacterForgotten", head.key, head.at or 0) ~= true then heads[#heads + 1] = head end
    end
    for _, head in ipairs(heads) do
        local model = E.unpack(ask("DashboardNote", head.key, E.NOTE))
        if model.day == today then return {} end
        for _, stamp in ipairs(model.ends) do
            if stamp > now then
                local left = stamp - now
                if left <= E.LAST or (left <= E.WEEK and stamp > (model.told or 0) + E.SAME) then
                    due[#due + 1] = { key = head.key, name = head.name or head.key, left = left, stamp = stamp,
                        model = model }
                end
                break
            end
        end
    end
    return due, today
end

-- What the login's turn says, marking it said; nil for nothing.
function E.speak()
    local due, today = E.due()
    if due == nil or #due == 0 then return nil end
    table.sort(due, function(a, b)
        if a.left ~= b.left then return a.left < b.left end
        return a.name < b.name
    end)
    for _, entry in ipairs(due) do
        entry.model.told, entry.model.day = entry.stamp, today
        ask("DashboardKeepNote", entry.key, E.NOTE, E.pack(entry.model))
    end
    local name = callable(BBB.SafeEcho) and BBB.SafeEcho(due[1].name, 64) or due[1].name
    return E.text(name, due[1].left, #due - 1)
end

--- A login: the line asks for its turn, and with no mail to warn of the login waits for none.
function BBB:MailEndsAtLogin()
    local ok, due = pcall(E.due)
    if ok and due ~= nil and #due == 0 then return end
    ask("SayAtLogin", "mail", E.speak)
end

-- ── What a visit brought in ─────────────────────────────────────────────────

-- `told` how many of the visit's letters are said already, `last` the page's words for the last
-- visit that took any, `armed` while a look at whether the takes are over is timed.
local V = { QUIET = 3, told = 0, last = nil, armed = false }

local function money(copper)
    local text = ask("FormatChatMoney", copper)
    return type(text) == "string" and text or tostring(copper)
end

--- A visit's sum in words, or nil for nothing to say: `{ sold, gold, bought, returned }` from two
--- letters on, and `left` letters behind where `full` says no bag slot is free. The gold is what the
--- letters of the sales held.
function BBB.MailVisitText(sum)
    local parts = {}
    if sum.sold == 1 then
        parts[1] = BBB.FormatLabel("MAIL_VISIT_SOLD_ONE", "%s from 1 sale", money(sum.gold))
    elseif sum.sold > 1 then
        parts[1] = BBB.FormatLabel("MAIL_VISIT_SOLD", "%s from %d sales", money(sum.gold), sum.sold)
    end
    if sum.bought == 1 then
        parts[#parts + 1] = BBB.LocaleLabel("MAIL_VISIT_BOUGHT_ONE", "1 bought")
    elseif sum.bought > 1 then
        parts[#parts + 1] = BBB.FormatLabel("MAIL_VISIT_BOUGHT", "%d bought", sum.bought)
    end
    if sum.returned == 1 then
        parts[#parts + 1] = BBB.LocaleLabel("MAIL_VISIT_RETURNED_ONE", "1 returned")
    elseif sum.returned > 1 then
        parts[#parts + 1] = BBB.FormatLabel("MAIL_VISIT_RETURNED", "%d returned", sum.returned)
    end
    local words = {}
    if sum.sold + sum.bought + sum.returned >= 2 then words[1] = table.concat(parts, ", ") .. "." end
    local left = sum.full and tonumber(sum.left) or 0
    if left == 1 then
        words[#words + 1] = BBB.LocaleLabel("MAIL_VISIT_FULL_ONE", "Bags full, 1 letter left.")
    elseif left > 1 then
        words[#words + 1] = BBB.FormatLabel("MAIL_VISIT_FULL", "Bags full, %d letters left.", left)
    end
    if #words == 0 then return nil end
    return table.concat(words, " ")
end

-- Whether no carried slot is free, counted as the game's own Open All counts them before it stops.
local function bagsFull()
    local container = rawget(_G, "C_Container")
    local count = type(container) == "table" and container.CalculateTotalNumberOfFreeBagSlots or nil
    return callable(count) and BBB.PlainValue(BBB.ClientCall(count)) == 0
end

local function commandPending()
    local box = rawget(_G, "C_Mail")
    return type(box) == "table" and callable(box.IsCommandPending)
        and BBB.PlainValue(BBB.ClientCall(box.IsCommandPending)) == true
end

local function clock()
    local now = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    return type(now) == "number" and now or nil
end

-- One line for the letters since the last one, and the whole visit's for the page.
local function tell()
    local sum, upTo, left = ask("MailVisitSummary", V.told)
    if type(sum) ~= "table" or upTo <= V.told then return end
    -- One letter alone says nothing, full bags or not: taken one at a time they would be counted down.
    local several = upTo - V.told > 1
    V.told = upTo
    V.last = BBB.MailVisitText((ask("MailVisitSummary", 0)))
    ask("MailHistoryRepaint")
    sum.left, sum.full = left, several and bagsFull()
    local line = on("chat.sales") and BBB.MailVisitText(sum) or nil
    if line ~= nil then ask("Print", line) end
end

local function look()
    V.armed = false
    local _, _, _, movedAt = ask("MailVisitSummary", V.told)
    local now = clock()
    local wait = movedAt and now and movedAt + V.QUIET - now or 0
    if commandPending() then wait = math.max(wait, 1) end
    if wait > 0 and BBB.ClientAfter(wait, look) then
        V.armed = true
        return
    end
    tell()
end

--- A take was made or answered at the mailbox.
function BBB:MailVisitMoved()
    if V.armed then return end
    V.armed = BBB.ClientAfter(V.QUIET, look) == true
end

--- The visit is over for good, a new one or a loading screen after it: what it owes is said now.
function BBB:MailVisitEnded()
    tell()
    V.told = 0
end

--- What the last mailbox visit brought in, for the Mail page, or nil.
function BBB:MailVisitLine()
    return V.last and BBB.FormatLabel("MAIL_VISIT_LAST", "Last visit: %s", V.last) or nil
end

-- ── The switch and the login's turn ─────────────────────────────────────────

if callable(BBB.RegisterPreference) then
    BBB:RegisterPreference({
        id = "chat.mailEnds", page = "sections", group = "alerts", kind = "toggle", default = true,
        read = function(self)
            local section = self:ProfileTable("chat")
            if not section then return nil end
            return section.mailEnds ~= false
        end,
        write = function(self, value)
            local section = self:ProfileTable("chat")
            if not section then return false end
            section.mailEnds = value and true or false
            return true
        end,
        label = function() return BBB.LocaleLabel("PREF_CHAT_MAIL_ENDS_LABEL", "Mail") end,
        text = function()
            return BBB.LocaleLabel("PREF_CHAT_MAIL_ENDS", "Say at login when mail is about to be deleted")
        end,
        hint = function()
            return BBB.LocaleLabel("PREF_CHAT_MAIL_ENDS_HINT",
                "For every character, as of its last visit to a mailbox.")
        end,
    })
end

do
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", function() BBB:MailEndsAtLogin() end)
        pcall(frame.RegisterEvent, frame, "PLAYER_LOGIN")
    end
end
