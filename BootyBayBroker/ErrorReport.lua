-- ErrorReport.lua — Retail and WoW Forever (_Mainline.toc alone lists this file): the report a
-- player copies for us, and the box it opens in with its text selected for Ctrl+C. /bbb errors, the
-- mark in the window's footer and Help's Report a problem (UI/Window.lua) open it. The text is
-- English whatever the client speaks. It holds the session's faults (Verify.lua keeps the list) and
-- what they may rest on, the other addons loaded among it; it names no character and no realm, and
-- leaves the game only by the player's own paste. The file also says in chat, once a session, that
-- the game blocked an action and named this addon.

local ADDON_NAME, BBB = ...

-- Named because Escape's list (`UISpecialFrames`) is a list of names; a suite that opens it clears it.
BBB.REPORT_FRAME_NAME = "BootyBayBrokerReport"

local R = {
    -- The website's form takes 4,000 characters: what this leaves is the player's own words.
    MAX_BYTES = 3400,
    -- The most of it the faults take, so that the other addons keep a share.
    FAULT_BYTES = 2200,
    WIDTH = 460, HEIGHT = 330, WHEEL = 40,
    -- The window, its one escape registration, the text it holds, and whether the chat line was said.
    frame = nil, escape = nil, text = "", said = false,
}

local function callable(value) return type(value) == "function" end

local function call(object, method, ...)
    if type(object) ~= "table" or not callable(object[method]) then return nil end
    local ok, result = pcall(object[method], object, ...)
    if not ok then return nil end
    return result
end

-- The addon's own answer to `name`, or nothing where it has none or it raised.
local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b
end

-- The client's answers to a global call, plain: a secret reads as none.
local function client(name, ...)
    local ok, a, b = BBB.ClientCallAll(rawget(_G, name), ...)
    if not ok then return nil end
    return BBB.PlainValue(a), BBB.PlainValue(b)
end

-- ── The text ────────────────────────────────────────────────────────────────

local KINDS = { startup = "Startup", command = "Command", event = "Event", data = "Data",
    blocked = "Blocked", forbidden = "Forbidden" }
local GAMES = { retail = "Retail", forever = "WoW Forever" }

local function clock(at)
    if type(at) ~= "number" then return "?" end
    local text = client("date", "%H:%M:%S", at)
    return type(text) == "string" and text ~= "" and text or "?"
end

-- How old a server stamp is, or nil without both clocks.
local function age(at)
    local now = ask("ServerNow")
    if type(at) ~= "number" or type(now) ~= "number" or at > now then return nil end
    local minutes = math.floor((now - at) / 60)
    if minutes < 60 then return minutes .. " m" end
    if minutes < 1440 then return math.floor(minutes / 60) .. " h" end
    return math.floor(minutes / 1440) .. " d"
end

-- `text` with the character's and the realm's names taken out where they stand as words, the longest
-- first. Every byte past ASCII is a letter's.
local function nameless(text)
    local names = {}
    local function add(name, stands)
        if type(name) == "string" and #name > 2 then names[#names + 1] = { name, stands } end
    end
    add(ask("GetPlayerName"), "<character>")
    add(client("UnitName", "player"), "<character>")
    for _, reader in ipairs({ "GetDisplayRealmName", "GetKnownRealmName", "GetUploadRealmName" }) do
        add(ask(reader), "<realm>")
    end
    table.sort(names, function(a, b) return #a[1] > #b[1] end)
    for _, name in ipairs(names) do
        text = text:gsub("%f[%w\128-\255]" .. name[1]:gsub("%p", "%%%0") .. "%f[^%w\128-\255]", name[2])
    end
    return text
end

local function faultLine(row)
    local when = clock(row.first)
    if row.count > 1 then when = ("%s to %s, %d times"):format(when, clock(row.last), row.count) end
    return ("%s  %s: %s"):format(when, KINDS[row.kind] or row.kind, nameless(row.text))
end

-- The folders that are this addon's own: itself, what the desktop app fills, and BootyBayBroker Data.
local function ours(folder)
    return folder == ADDON_NAME or folder:find("^BootyBayBroker_Live%d") ~= nil or BBB.IsDataFolder(folder)
end

local function addOnsCall(name)
    local ns = rawget(_G, "C_AddOns")
    local ok, fn = pcall(function() return ns[name] end)
    return ok and callable(fn) and fn or rawget(_G, name)
end

-- The other addons loaded, "Folder version" each, in the client's own order; nil where it gives no count.
local function otherAddons()
    local out = {}
    local info, loaded, meta = addOnsCall("GetAddOnInfo"), addOnsCall("IsAddOnLoaded"), addOnsCall("GetAddOnMetadata")
    local count = tonumber((BBB.PlainValue(BBB.ClientCall(addOnsCall("GetNumAddOns")))))
    if count == nil then return nil end
    for i = 1, math.min(count, 2000) do
        local folder = BBB.PlainValue(BBB.ClientCall(info, i))
        if type(folder) == "string" and folder ~= "" and not ours(folder)
            and BBB.PlainValue(BBB.ClientCall(loaded, folder)) then
            local version = BBB.PlainValue(BBB.ClientCall(meta, folder, "Version"))
            version = type(version) == "string" and BBB.SafeEcho(version, 20) or ""
            out[#out + 1] = BBB.SafeEcho(folder, 40) .. (version ~= "" and " " .. version or "")
        end
    end
    return out
end

-- What a fault may rest on, a line each: the rules, the desktop app, the prices with their age, the
-- last scan, and how large the window and its text are drawn.
local function facts()
    local out = {}
    local region = ask("GetUploadRegionKey")
    region = type(region) == "string" and region:match("(%u%u)$") or nil
    local rules = nil
    if ask("GetGameVersion") == "forever" then
        rules = ask("ForeverRulesetHardcore") == true and "Hardcore rules" or "normal rules"
    end
    if region or rules then
        out[#out + 1] = (region or "region not known") .. (rules and ", " .. rules or "")
    end
    -- The app writes its version before anyone signs in to it.
    local app = type(BBB.appInfo) == "table" and BBB.appInfo.appVersion or nil
    app = type(app) == "string" and BBB.SafeEcho(app) or "version not known"
    local refusal = ask("AppInfoRefusal")
    if refusal ~= nil then
        app = ("%s, settings refused (%s)"):format(app, tostring(refusal))
    elseif ask("AppNotSignedIn") == true then
        app = app .. ", not signed in"
    elseif ask("CollectionPolicyUnwritten") ~= false then
        app = "none"
    end
    out[#out + 1] = "Desktop app: " .. app
    local prices = {}
    local function source(name, held, at)
        local old = age(at)
        if held then prices[#prices + 1] = name .. (old and " " .. old .. " old" or " of unknown age") end
    end
    local delivered = ask("DeliveredObservedAt") or ask("DeliveredFetchedAt")
    source("desktop app", delivered ~= nil, delivered)
    local open, packagedAt = ask("PackagedPricesOpen")
    source("BootyBayBroker Data", open == true, packagedAt)
    local scan = ask("GetLastScanAt")
    source("own scan", scan ~= nil, scan)
    out[#out + 1] = "Prices: " .. (#prices > 0 and table.concat(prices, ", ") or "none")
    local scanned = age(ask("LastScanSavedAt"))
    out[#out + 1] = "Last scan: " .. (scanned and scanned .. " ago" or "none")
    local ui = BBB.UI
    local ok, state = pcall(function() return ui.WindowState() end)
    if ok and type(state) == "table" and tonumber(state.width) and tonumber(state.height) then
        local parent = tonumber(call(rawget(_G, "UIParent"), "GetEffectiveScale"))
        local wide, high = client("GetPhysicalScreenSize")
        out[#out + 1] = ("Window: %.0f x %.0f, scale %.0f%%"):format(state.width, state.height,
                (tonumber(state.scale) or 1) * 100)
            .. (parent and (", UI scale %.2f"):format(parent) or "")
            .. (tonumber(wide) and tonumber(high) and (", screen %.0f x %.0f"):format(wide, high) or "")
    end
    return out
end

--- The report: this addon's and the game's versions, the session's faults as many as fit, the first
--- seen first, what they may rest on, and the other addons loaded, as many as fit. At most
--- R.MAX_BYTES, what was left out counted.
function BBB:ErrorReportText()
    local version, build = client("GetBuildInfo")
    local out, used = {}, 0
    local function add(line)
        line = BBB.SafeEcho(line, 600)
        out[#out + 1], used = line, used + #line + 1
    end
    add(("BootyBayBroker %s, %s %s (%s), %s"):format(tostring(BBB.version),
        GAMES[ask("GetGameVersion")] or tostring(ask("GetGameVersion")), tostring(version), tostring(build),
        tostring((client("GetLocale")))))
    out[#out + 1], used = "", used + 1
    local rows, dropped = self:ErrorLogRows()
    local all, listed = #rows + dropped, 0
    add(all == 0 and "No errors this session" or all == 1 and "1 error this session"
        or all .. " errors this session")
    local top = used + R.FAULT_BYTES
    for _, row in ipairs(rows) do
        local line = faultLine(row)
        if used + #line + 1 > top then break end
        add(line)
        listed = listed + 1
    end
    if listed < all then add(("and %d more"):format(all - listed)) end
    out[#out + 1], used = "", used + 1
    for _, line in ipairs(facts()) do add(line) end
    out[#out + 1], used = "", used + 1
    local others = otherAddons()
    local line = others == nil and "Other addons: not known"
        or ("%d other addon%s loaded%s"):format(#others, #others == 1 and "" or "s", #others > 0 and ": " or "")
    -- The count of those left out keeps its room: "and 1999 more".
    local room = R.MAX_BYTES - used - 14
    for i, name in ipairs(others or {}) do
        local more = (i > 1 and ", " or "") .. name
        if #line + #more > room then
            line = line .. (" and %d more"):format(#others - i + 1)
            break
        end
        line = line .. more
    end
    out[#out + 1] = line
    return table.concat(out, "\n")
end

-- ── The box ─────────────────────────────────────────────────────────────────

local function space(token, fallback)
    local theme = BBB.UI.Theme
    local value = type(theme) == "table" and callable(theme.space) and theme.space(token) or nil
    return type(value) == "number" and value or fallback
end

-- The report's box at its top with all of it selected, so that Ctrl+C takes it.
function R.select()
    local box = R.frame and R.frame.box
    call(box, "SetFocus")
    call(box, "SetCursorPosition", 0)
    call(box, "HighlightText")
end

function R.fill()
    call(R.frame.box, "SetText", R.text)
    call(R.frame.scroll, "SetVerticalScroll", 0)
    call(R.frame.bar, "SetOffset", 0)
    R.select()
end

-- Built on the first open and kept. The report stands in a box of many lines that scrolls; under it
-- the website's address, selected by a click, for the browser.
function R.build(UI)
    local parent = rawget(_G, "UIParent")
    local pad, gap = space("lg", 12), space("md", 8)
    local press = callable(UI.Theme.control) and tonumber((UI.Theme.control("lg"))) or 24
    local frame = UI.Frame(parent, { name = BBB.REPORT_FRAME_NAME, width = R.WIDTH, height = R.HEIGHT,
        material = "overlay", bg = "bg.window", border = "line.hard", strata = "DIALOG",
        point = { "CENTER", parent, "CENTER", 0, 0 } })
    if frame == nil then return nil end
    call(frame, "Hide")
    call(frame, "EnableMouse", true)
    call(frame, "SetClampedToScreen", true)
    call(frame, "SetToplevel", true)
    frame.title = UI.Label(frame, { font = "head", color = "text.head",
        point = { { "TOPLEFT", frame, "TOPLEFT", pad, -pad }, { "TOPRIGHT", frame, "TOPRIGHT", -pad, -pad } } })
    frame.title:SetResolver(function() return BBB.LocaleLabel("UI_SETTINGS_REPORT", "Report a problem") end)
    frame.close = UI.Button(frame, { kind = "secondary", caption = "CLOSE", fit = true, minWidth = 60,
        height = press, point = { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -pad, pad },
        onClick = function() call(frame, "Hide") end })
    frame.address = UI.EditBox(frame, { height = press,
        point = { { "BOTTOMLEFT", frame, "BOTTOMLEFT", pad, pad }, { "RIGHT", frame.close, "LEFT", -gap, 0 } },
        -- Any edit puts the address back, so a stray key cannot change what is copied.
        onChange = function(text)
            if text == BBB.FEEDBACK_URL then return end
            frame.address:SetContents(BBB.FEEDBACK_URL)
            call(frame.address, "HighlightText")
        end })
    frame.hint = UI.Label(frame, { font = "small", color = "text.mid", wrap = true, maxLines = 2,
        point = { { "BOTTOMLEFT", frame, "BOTTOMLEFT", pad, pad + press + gap },
            { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -pad, pad + press + gap } } })
    frame.hint:SetResolver(function()
        return BBB.LocaleLabel("ERRORS_BOX_HINT",
            "Copy the report with Ctrl+C (Cmd+C on a Mac). Paste it on this web page and say what happened:")
    end)
    local bar = UI.SCROLLBAR_WIDTH or 13
    -- The box draws its text past its own edges: the scroll frame clips it.
    frame.scroll = UI.Frame(frame, { kind = "ScrollFrame", material = "well", bg = "bg.well", border = "line.hard",
        point = { { "TOPLEFT", frame.title, "BOTTOMLEFT", 0, -gap },
            { "BOTTOMRIGHT", frame.hint, "TOPRIGHT", -bar, gap } } })
    if frame.scroll == nil then return nil end
    local box = UI.Frame(frame.scroll, { kind = "EditBox", width = R.WIDTH - 2 * pad - bar, height = 100,
        point = { "TOPLEFT", frame.scroll, "TOPLEFT", 0, 0 } })
    if box == nil then return nil end
    frame.box = box
    call(box, "SetAutoFocus", false)
    call(box, "SetMultiLine", true)
    call(box, "SetTextInsets", 8, 8, 6, 6)
    if type(UI.Theme) == "table" and callable(UI.Theme.applyFont) then pcall(UI.Theme.applyFont, box, "small") end
    local r, g, b = BBB.PaletteRGB("token", "text.hi", 0.93, 0.92, 0.90)
    call(box, "SetTextColor", r, g, b)
    call(frame.scroll, "SetScrollChild", box)
    call(box, "SetScript", "OnTextChanged", function(_, typed)
        if typed then R.fill() end
    end)
    call(box, "SetScript", "OnEditFocusGained", function(self) call(self, "HighlightText") end)
    call(box, "SetScript", "OnEditFocusLost", function(self) call(self, "HighlightText", 0, 0) end)
    -- Escape in either box closes the window in one press. A click in the one that has the keyboard
    -- lets its selection go, so it is made again as the button comes up.
    for _, field in pairs({ box = box, address = frame.address }) do
        call(field, "SetScript", "OnEscapePressed", function(self)
            call(self, "ClearFocus")
            call(frame, "Hide")
        end)
        call(field, "SetScript", "OnMouseUp", function(self) call(self, "HighlightText") end)
    end
    frame.bar = UI.ScrollBar(frame, { point = { { "TOPLEFT", frame.scroll, "TOPRIGHT", 0, 0 },
        { "BOTTOMLEFT", frame.scroll, "BOTTOMRIGHT", 0, 0 } },
        onChange = function(offset) call(frame.scroll, "SetVerticalScroll", offset) end })
    call(frame.bar, "SetRange", 0, 0)
    local function scrollTo(offset)
        local range = tonumber(call(frame.scroll, "GetVerticalScrollRange")) or 0
        offset = math.max(0, math.min(offset, range))
        call(frame.scroll, "SetVerticalScroll", offset)
        call(frame.bar, "SetOffset", offset)
    end
    call(frame.scroll, "EnableMouse", true)
    call(frame.scroll, "EnableMouseWheel", true)
    call(frame.scroll, "SetScript", "OnMouseDown", R.select)
    call(frame.scroll, "SetScript", "OnMouseWheel", function(self, delta)
        scrollTo((tonumber(call(self, "GetVerticalScroll")) or 0) - delta * R.WHEEL)
    end)
    call(frame.scroll, "SetScript", "OnScrollRangeChanged", function(self, _, range)
        local height = tonumber(call(self, "GetHeight")) or 0
        call(frame.bar, "SetRange", height + (tonumber(range) or 0), height)
    end)
    return frame
end

local function registerEscape()
    local list = rawget(_G, "UISpecialFrames")
    if R.escape ~= nil or type(list) ~= "table" then return end
    for i = 1, #list do
        if list[i] == BBB.REPORT_FRAME_NAME then
            R.escape = "already"
            return
        end
    end
    if pcall(table.insert, list, BBB.REPORT_FRAME_NAME) then R.escape = "inserted" end
end

--- Open the box with the report as of now, all of it selected. True only once it is on screen: the
--- shell's kill switch keeps it shut with the rest.
function BBB:OpenErrorReport()
    local UI = self.UI
    if type(UI) ~= "table" or not callable(UI.ShellEnabled) then return false end
    local ok, enabled = pcall(UI.ShellEnabled)
    if not ok or enabled ~= true then return false end
    if R.frame == nil then
        local built, frame = pcall(R.build, UI)
        if not built or frame == nil then return false end
        R.frame = frame
    end
    registerEscape()
    R.text = self:ErrorReportText()
    call(R.frame, "Show")
    if call(R.frame, "IsShown") ~= true then return false end
    call(R.frame, "Raise")
    R.frame.address:SetContents(BBB.FEEDBACK_URL)
    R.fill()
    return true
end

-- ── Chat ────────────────────────────────────────────────────────────────────

local function countWords(count)
    if count == 0 then
        return BBB.LocaleLabel("ERRORS_COPY_NONE", "No errors this session. Copy the report from the box.")
    elseif count == 1 then
        return BBB.LocaleLabel("ERRORS_COPY_ONE", "1 error this session. Copy the report from the box.")
    end
    return BBB.FormatLabel("ERRORS_COPY_MANY", "%d errors this session. Copy the report from the box.", count)
end

--- `/bbb errors` opens the report and says in one line how many errors it holds; `/bbb errors clear`
--- empties the list. Answers false for any other word.
function BBB:PrintErrorLog(arg)
    if arg == "clear" then
        self:ClearErrorLog()
        self:Print(BBB.LocaleLabel("ERRORS_CLEARED", "Error list cleared."))
        return true
    end
    if arg ~= "" then return false end
    if self:OpenErrorReport() then
        local rows, dropped = self:ErrorLogRows()
        self:Print(countWords(#rows + dropped))
        return true
    end
    -- Where no box can open, chat is all there is.
    local lines = {}
    for line in (self:ErrorReportText() .. "\n" .. BBB.FEEDBACK_URL):gmatch("[^\n]+") do lines[#lines + 1] = line end
    self:PrintReport(lines)
    return true
end

-- Whether the call the game just refused is answered for elsewhere: a press of ours says so on its
-- page (it makes each call under a pending-action token, WorkflowPlan.lua), the item lock takes the
-- refusals of its own calls, and another addon's price update answers for what it calls. The refusal is
-- heard inside the call, so the lock's file stands in the chain.
local function answered()
    if ask("WorkflowActionJustMade") == true or ask("PriceUpdateRunning") ~= nil then return true end
    local stack = rawget(_G, "debugstack")
    if not callable(stack) then return false end
    local ok, chain = pcall(stack, 1, 40, 40)
    chain = ok and BBB.PlainValue(chain) or nil
    return type(chain) == "string"
        and chain:find("[/\\]" .. ADDON_NAME .. "[/\\]ItemLock%w*%.lua") ~= nil
end

--- The game blocked an action and named this addon (Verify.lua hears it, inside the blocked call):
--- said once a session, on a turn of its own, with what helps.
function BBB:SayActionBlocked()
    if R.said or answered() then return end
    R.said = true
    local function say()
        self:Print(BBB.LocaleLabel("ERRORS_ACTION_BLOCKED",
            "An action failed because of this addon. /reload usually fixes it; to report it, type /bbb errors."))
    end
    if not BBB.ClientAfter(1, say) then say() end
end
