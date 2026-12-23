-- UI/CopyText.lua — Retail and WoW Forever (`_Mainline.toc` alone lists it): one small window that
-- holds a text for the player to copy, selected whole as it opens, since the game lets no addon copy
-- for them. UI.ShowCopyText takes any surface's text; the Ledger's Copy press (UI/ViewLedger.lua) and a
-- shopping list's Copy as text (UI/ShoppingMenu.lua) open it. It reads nothing, keeps nothing and sends
-- nothing.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI
local label = BBB.LocaleLabel

local W = { WIDTH = 460, HEIGHT = 300, WHEEL = 40, frame = nil, text = nil }

local function callable(value) return type(value) == "function" end

local function call(object, method, ...)
    if type(object) ~= "table" or not callable(object[method]) then return nil end
    local ok, result = pcall(object[method], object, ...)
    if not ok then return nil end
    return result
end

local function space(token, fallback)
    local theme = UI.Theme
    local ok, value = false, nil
    if type(theme) == "table" and callable(theme.space) then ok, value = pcall(theme.space, token) end
    return ok and type(value) == "number" and value or fallback
end

function W.select()
    call(W.frame.box, "SetFocus")
    call(W.frame.box, "HighlightText")
end

-- `text` into `box`, and into W.text as the box then holds it: nil until it does, since the box can tell of
-- its own change on the way.
function W.put(box, text)
    W.text = nil
    W.text = box:SetContents(text)
end

function W.build()
    if not (callable(UI.Frame) and callable(UI.Label) and callable(UI.Button) and callable(UI.EditBox)) then
        return nil
    end
    local pad, gap = space("lg", 12), space("md", 8)
    local parent = rawget(_G, "UIParent")
    local frame = UI.Frame(parent, { width = W.WIDTH, height = W.HEIGHT, bg = "bg.window",
        border = "line.hard", strata = "DIALOG", point = { "CENTER", parent, "CENTER", 0, 0 } })
    if frame == nil then return nil end
    call(frame, "Hide")
    call(frame, "EnableMouse", true)
    call(frame, "SetClampedToScreen", true)
    call(frame, "SetToplevel", true)
    frame.title = UI.Label(frame, { font = "head", color = "text.head", point = {
        { "TOPLEFT", frame, "TOPLEFT", pad, -pad }, { "TOPRIGHT", frame, "TOPRIGHT", -pad, -pad } } })
    call(frame.title, "SetWordWrap", false)
    frame.close = UI.Button(frame, { kind = "secondary", caption = "CLOSE", fit = true, minWidth = 60,
        height = tonumber(UI.WINDOW_HIT_TARGET) or 22,
        point = { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -pad, pad },
        onClick = function() call(frame, "Hide") end })
    frame.hint = UI.Label(frame, { font = "small", color = "text.mid", wrap = true, maxLines = 3, point = {
        { "TOPLEFT", frame.title, "BOTTOMLEFT", 0, -gap }, { "TOPRIGHT", frame.title, "BOTTOMRIGHT", 0, -gap } } })
    -- A box draws its text past its own edges, so a scroll frame clips it.
    frame.scroll = UI.Frame(frame, { kind = "ScrollFrame", bg = "bg.row", border = "line.hard", point = {
        { "TOPLEFT", frame.hint, "BOTTOMLEFT", 0, -gap },
        { "BOTTOMRIGHT", frame.close, "TOPRIGHT", 0, gap } } })
    frame.box = UI.EditBox(frame.scroll, { width = W.WIDTH - 2 * pad, height = 40, maxLetters = 0,
        multiLine = true,
        -- Any edit puts the text back.
        onChange = function(text)
            if W.text == nil or text == W.text then return end
            W.put(frame.box, W.text)
            W.select()
        end })
    if frame.box == nil or frame.scroll == nil then return nil end
    call(frame.box, "SetScript", "OnEscapePressed", function(box)
        call(box, "ClearFocus")
        call(frame, "Hide")
    end)
    call(frame.scroll, "SetScrollChild", frame.box)
    call(frame.scroll, "EnableMouse", true)
    call(frame.scroll, "SetScript", "OnMouseDown", W.select)
    call(frame.scroll, "EnableMouseWheel", true)
    call(frame.scroll, "SetScript", "OnMouseWheel", function(scroll, delta)
        local most = tonumber(call(scroll, "GetVerticalScrollRange")) or 0
        local at = (tonumber(call(scroll, "GetVerticalScroll")) or 0) - (tonumber(delta) or 0) * W.WHEEL
        call(scroll, "SetVerticalScroll", math.max(0, math.min(most, at)))
    end)
    -- The text goes with the window: a hidden region keeps what it held.
    call(frame, "HookScript", "OnHide", function()
        if callable(UI.ReleaseEscape) then UI.ReleaseEscape(frame) end
        W.put(frame.box, "")
    end)
    return frame
end

--- What the window's hint says before a surface's own words: how the text is copied.
function UI.CopyTextHint()
    return label("UI_COPY_TEXT_HINT", "Press Ctrl+C (Cmd+C on a Mac) to copy.")
end

--- Show `opts.text`, selected whole, under `opts.title` and the hint, each a resolver
--- (UI.CopyTextHint where a surface gives none); a title the player gave is a string. Answers whether
--- the window opened.
function UI.ShowCopyText(opts)
    if type(opts) ~= "table" or type(opts.text) ~= "string" or opts.text == "" then return false end
    W.frame = W.frame or W.build()
    local frame = W.frame
    if frame == nil then return false end
    W.put(frame.box, opts.text)
    if W.text == "" then return false end
    call(frame.title, type(opts.title) == "string" and "SetUntrusted" or "SetResolver", opts.title)
    call(frame.hint, "SetResolver", opts.hint or UI.CopyTextHint)
    call(frame.scroll, "SetVerticalScroll", 0)
    call(frame, "Show")
    call(frame, "Raise")
    if callable(UI.HoldEscape) then UI.HoldEscape(frame, function(held) call(held, "Hide") end) end
    W.select()
    return true
end

--- The window, once a text was shown (nil before).
function UI.CopyTextFrame() return W.frame end
