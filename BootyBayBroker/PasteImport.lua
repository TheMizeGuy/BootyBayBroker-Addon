-- PasteImport.lua — lane C of the live lanes (docs/addon-design.md decision 24):
-- `/bbb paste` takes the desktop app's `BBB1!` string (pack v1 kind 1 PRICES chunks),
-- decodes it under pcall, admits each chunk through Bridge's AdmitPriceTable under the
-- file path's own rules, then resettles prices.
-- Invariants: a scan record (PASTE_WRONG_KIND) and a record whose token is not this
-- install's APP_INFO.pasteToken (PASTE_WRONG_INSTALL) are refused; no plan, policy or scan
-- crosses this lane, and nothing here reads a price. The box takes at most PASTE_MAX_BYTES.
local _, BBB = ...

BBB.PASTE_MAX_BYTES = 2 * 1024 * 1024
-- Named because Escape's list (`UISpecialFrames`) is a list of names; run.lua's
-- `^BootyBayBroker` leak sweep sees it, so a suite that opens it clears it.
BBB.PASTE_FRAME_NAME = "BootyBayBrokerPaste"

-- The window and its one escape registration, ONE table.
local paste = { frame = nil, escape = nil }

local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, ...)
    if not ok then return false end
    if value == nil then return true end
    return value
end

local function space(token, fallback)
    local theme = BBB.UI and BBB.UI.Theme
    if type(theme) == "table" and type(theme.space) == "function" then
        local ok, value = pcall(theme.space, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

-- The columns whose zero is a value the file line carries as 0: the service serves every
-- row a number in each, save a confidence on a row with no listing, which no bound bit
-- marks and so judges as 0 does.
local ZERO_IS_A_VALUE = { numAuctions = true, valueFlags = true, confidence = true }

-- One decoded kind-1 record as the chunk table the bridge reads. Pack writes a zero
-- for an absent cell and "" for a finite delivery, where the file writes nothing, so
-- both come back as nil, outside ZERO_IS_A_VALUE. `observedAt` is the record's own, the
-- stamp the file line carries, so a pasted chunk is dated and arbitrated exactly as the
-- file's would be.
local function chunkFromRecord(rec)
    local width = #rec.fields
    local keep = {}
    for f = 2, width do keep[f] = ZERO_IS_A_VALUE[rec.fields[f]] == true end
    local data = {}
    for i, row in ipairs(rec.data) do
        local copy = { row[1] }
        for f = 2, width do
            local cell = row[f]
            if cell ~= 0 or keep[f] then copy[f] = cell end
        end
        data[i] = copy
    end
    local continuous = rec.deliveryMode == "continuous"
    return {
        downloadTime = rec.downloadTime,
        expiresAt = rec.expiresAt,
        gameVersion = rec.gameVersion,
        deliveryMode = continuous and "continuous" or nil,
        observedAt = rec.observedAt,
        fields = rec.fields,
        data = data,
        itemObservedAt = rec.itemObservedAt,
    }
end

-- The window's result label says it where the window is on screen; chat only where not.
local function show(self, text)
    local frame = paste.frame
    if frame and frame.result then frame.result:SetResolver(function() return text end) end
    if frame and frame.result and type(frame.IsVisible) == "function" then
        local ok, visible = pcall(frame.IsVisible, frame)
        if ok and visible then return end
    end
    if type(self.Print) == "function" then pcall(self.Print, self, text) end
end

local function refuse(self, reason)
    show(self, BBB.LocaleLabel("PASTE_REFUSED",
        "Those prices could not be imported; copy them again from the desktop app."))
    return false, reason
end

local function wrongKind(self)
    show(self, BBB.LocaleLabel("PASTE_WRONG_KIND",
        "That text carries a scan rather than the desktop app's prices, so nothing was imported."))
    return false, "wrong_kind"
end

local function wrongInstall(self)
    show(self, BBB.LocaleLabel("PASTE_WRONG_INSTALL",
        "That text was copied for another install of the desktop app, so nothing was imported."))
    return false, "wrong_install"
end

-- Import a pasted string. Answers true, the number of realms whose prices it changed here
-- (this realm's, so one) and that chunk's delivery stamp; or false and one word:
-- kill_switch, empty, size, codec, Pack's own reason (prefix, base64, checksum, ...),
-- wrong_kind, wrong_install, this realm's chunk's admission refusal (game_version,
-- window, shape) or `older` when the delivery already resident is newer, other_realm when
-- every chunk was for another realm, or else the first chunk's refusal. Says one
-- sentence either way (show).
function BBB:ImportPastedText(text)
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then return refuse(self, "kill_switch") end
    if type(text) ~= "string" or not text:find("%S") then return refuse(self, "empty") end
    if #text > BBB.PASTE_MAX_BYTES then return refuse(self, "size") end
    local Pack = self.Pack
    if type(Pack) ~= "table" or type(Pack.decodeText) ~= "function"
        or type(Pack.decodeAll) ~= "function" then
        return refuse(self, "codec")
    end
    -- Every record names the install that copied it, and it must be the one that writes
    -- this install's AppData.lua. No token here (a standalone install, or a desktop app
    -- that predates the lane) admits nothing.
    local okToken, want = false, nil
    if type(self.HelperPasteToken) == "function" then
        okToken, want = pcall(self.HelperPasteToken, self)
    end
    if not okToken or type(want) ~= "string" then want = nil end
    -- The first record's kind and token off the head of the text, before anything else
    -- is decoded: text this install did not copy costs a few hundred bytes, not its rows.
    if type(Pack.peekText) == "function" then
        local okPeek, kind, head = pcall(Pack.peekText, text)
        if not okPeek then return refuse(self, "codec") end
        if not kind then return refuse(self, head or "codec") end
        if kind ~= Pack.KIND_PRICES then return wrongKind(self) end
        if type(head) ~= "table" or want == nil or head.token ~= want then
            return wrongInstall(self)
        end
    end
    local okText, bytes, whyText = pcall(Pack.decodeText, text)
    if not okText then return refuse(self, "codec") end
    if not bytes then return refuse(self, whyText or "codec") end
    local okAll, records, whyAll = pcall(Pack.decodeAll, bytes)
    if not okAll then return refuse(self, "codec") end
    if not records then return refuse(self, whyAll or "codec") end
    for _, rec in ipairs(records) do
        if rec.kind ~= Pack.KIND_PRICES then return wrongKind(self) end
    end
    for _, rec in ipairs(records) do
        if want == nil or rec.token ~= want then return wrongInstall(self) end
    end
    if type(self.AdmitPriceTable) ~= "function" then return refuse(self, "codec") end
    local okKey, here = false, nil
    if type(self.GetDataKey) == "function" then okKey, here = pcall(self.GetDataKey, self) end
    if not okKey then here = nil end
    local landedKeys, landed, newest = {}, 0, nil
    local admitted, firstWhy, hereWhy = 0, nil, nil
    for _, rec in ipairs(records) do
        local okChunk, chunk = pcall(chunkFromRecord, rec)
        local okAdmit, ok, resident = false, false, "shape"
        if okChunk then
            okAdmit, ok, resident = pcall(self.AdmitPriceTable, self, rec.key, chunk)
        end
        if okAdmit and ok then
            admitted = admitted + 1
            if resident == true then
                if not landedKeys[rec.key] then
                    landedKeys[rec.key] = true
                    landed = landed + 1
                end
                if newest == nil or rec.downloadTime > newest then newest = rec.downloadTime end
            elseif rec.key == here and hereWhy == nil then
                hereWhy = "older"
            end
        else
            local why = okAdmit and resident or "shape"
            if firstWhy == nil then firstWhy = why end
            if rec.key == here and hereWhy == nil then hereWhy = why end
        end
    end
    -- The settle releases every other realm's chunk undecoded, so those changed nothing.
    if admitted > 0 and type(self.LiveResettle) == "function" then
        pcall(self.LiveResettle, self, { "PRICES" })
    end
    if landed == 0 then
        -- Copying again would bring the same older prices, so this one says what happened.
        if hereWhy == "older" then
            show(self, BBB.LocaleLabel("PASTE_OLDER",
                "Those prices are older than the ones this realm already has; nothing changed."))
            return false, hereWhy
        end
        if hereWhy ~= nil then return refuse(self, hereWhy) end
        if admitted == 0 then return refuse(self, firstWhy or "shape") end
        show(self, BBB.LocaleLabel("PASTE_IMPORTED_NONE_HERE",
            "Those prices are for other realms; nothing changed for this one."))
        return false, "other_realm"
    end
    -- Only this realm's chunk can land (AdmitPriceTable makes no other resident), so the
    -- sentence names one realm.
    local age = type(self.AgeSinceText) == "function" and self:AgeSinceText(newest) or nil
    age = age or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
    show(self, BBB.FormatLabel("PASTE_IMPORTED_ONE", "Prices imported for 1 realm, updated %s.",
        age))
    return true, landed, newest
end

-- ── The window ──────────────────────────────────────────────────────────────

local function registerEscape()
    if paste.escape ~= nil then return paste.escape end
    local list = rawget(_G, "UISpecialFrames")
    if type(list) ~= "table" then return nil end
    for i = 1, #list do
        if list[i] == BBB.PASTE_FRAME_NAME then
            paste.escape = "already"
            return paste.escape
        end
    end
    if not pcall(table.insert, list, BBB.PASTE_FRAME_NAME) then return nil end
    paste.escape = "inserted"
    return paste.escape
end

local function importFromBox()
    local frame = paste.frame
    local box = frame and frame.box
    if box == nil then return end
    local ok, landed = pcall(BBB.ImportPastedText, BBB, box:GetContents())
    -- A landed paste leaves the box empty, so 2 MiB of text is not held for the session.
    if ok and landed then box:SetContents("") end
end

local function build()
    local UI = BBB.UI
    if type(UI) ~= "table" or type(UI.Frame) ~= "function" or type(UI.Label) ~= "function"
        or type(UI.Button) ~= "function" or type(UI.EditBox) ~= "function" then
        return nil
    end
    if type(rawget(_G, "CreateFrame")) ~= "function" then return nil end
    local parent = rawget(_G, "UIParent")
    local pad, gap = space("lg", 12), space("md", 8)
    local width, height = 440, 300
    local press = tonumber(UI.WINDOW_HIT_TARGET) or 20
    local frame = UI.Frame(parent, {
        name = BBB.PASTE_FRAME_NAME, width = width, height = height,
        bg = "bg.window", border = "line.hard", strata = "DIALOG",
        point = { "CENTER", parent, "CENTER", 0, 0 },
    })
    if not frame then return nil end
    call(frame, "Hide")
    call(frame, "EnableMouse", true)
    call(frame, "SetClampedToScreen", true)
    call(frame, "SetToplevel", true)
    frame.title = UI.Label(frame, {
        font = "head", color = "text.hi",
        point = { { "TOPLEFT", frame, "TOPLEFT", pad, -pad },
                  { "TOPRIGHT", frame, "TOPRIGHT", -pad, -pad } },
    })
    if frame.title then
        call(frame.title, "SetWordWrap", false)
        frame.title:SetResolver(function()
            return BBB.LocaleLabel("PASTE_TITLE", "Paste prices")
        end)
    end
    local above = frame.title or frame
    frame.help = UI.Label(frame, {
        font = "small", color = "text.mid", wrap = true, maxLines = 2,
        point = { { "TOPLEFT", above, frame.title and "BOTTOMLEFT" or "TOPLEFT",
                    frame.title and 0 or pad, -gap },
                  { "TOPRIGHT", above, frame.title and "BOTTOMRIGHT" or "TOPRIGHT",
                    frame.title and 0 or -pad, -gap } },
    })
    if frame.help then
        frame.help:SetResolver(function()
            return BBB.LocaleLabel("PASTE_HELP",
                "Press Copy prices for /bbb paste in the desktop app, paste the text here, then press Import.")
        end)
    end
    frame.import = UI.Button(frame, {
        kind = "primary", fit = true, minWidth = 80, height = press,
        point = { "BOTTOMLEFT", frame, "BOTTOMLEFT", pad, pad },
        onClick = importFromBox,
    })
    if frame.import then
        frame.import:SetWords(function() return BBB.LocaleLabel("PASTE_IMPORT", "Import") end)
    end
    frame.close = UI.Button(frame, {
        kind = "ghost", caption = "CLOSE", fit = true, minWidth = 60, height = press,
        point = { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -pad, pad },
        onClick = function() call(frame, "Hide") end,
    })
    -- The outcome sentence, above the presses: while the window is up it is said here
    -- alone.
    frame.result = UI.Label(frame, {
        font = "small", color = "text.mid", wrap = true, maxLines = 2,
        point = { { "BOTTOMLEFT", frame, "BOTTOMLEFT", pad, pad + press + gap },
                  { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -pad, pad + press + gap } },
    })
    -- The box sits in a scroll frame, which clips it: a multi-line box draws its text
    -- past its own edges otherwise, and a paste runs to megabytes.
    local helpBottom = frame.help or above
    frame.scroll = UI.Frame(frame, {
        kind = "ScrollFrame", bg = "bg.row", border = "line.hard",
        point = { { "TOPLEFT", helpBottom, "BOTTOMLEFT", 0, -gap },
                  { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -pad,
                    pad + press + gap + 2 * (tonumber(UI.WINDOW_HIT_TARGET) or 20) } },
    })
    local host = frame.scroll or frame
    frame.box = UI.EditBox(host, {
        width = width - 2 * pad, height = 120,
        point = { "TOPLEFT", host, "TOPLEFT", 0, 0 },
    })
    if frame.box then
        call(frame.box, "SetMultiLine", true)
        call(frame.box, "SetMaxBytes", BBB.PASTE_MAX_BYTES)
        if frame.scroll then call(frame.scroll, "SetScrollChild", frame.box) end
        -- Escape in the focused box closes the window in one press; the box's own
        -- handler only drops the focus.
        call(frame.box, "SetScript", "OnEscapePressed", function(self)
            call(self, "ClearFocus")
            call(frame, "Hide")
        end)
    end
    if frame.scroll and frame.box then
        -- A click anywhere in the clipped well puts the keys in the box.
        call(frame.scroll, "EnableMouse", true)
        call(frame.scroll, "SetScript", "OnMouseDown", function()
            call(frame.box, "SetFocus")
        end)
    end
    return frame
end

-- Open the paste window, its box focused. Truthy only when it is on screen; the
-- shell's kill switch closes this window with the rest of the shell.
function BBB:OpenPasteImport()
    local UI = self.UI
    if type(UI) ~= "table" or type(UI.ShellEnabled) ~= "function" then return false end
    local okShell, enabled = pcall(UI.ShellEnabled)
    if not okShell or enabled ~= true then return false end
    if paste.frame == nil then paste.frame = build() end
    local frame = paste.frame
    if frame == nil then return false end
    registerEscape()
    if frame.title then frame.title:Refresh() end
    if frame.help then frame.help:Refresh() end
    if frame.result then frame.result:Clear() end
    if not call(frame, "Show") then return false end
    call(frame, "Raise")
    if frame.box then call(frame.box, "SetFocus") end
    return true
end
