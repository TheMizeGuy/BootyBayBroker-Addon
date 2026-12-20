-- FirstOpen.lua — what a first-time player meets on Retail and WoW Forever: the undercut
-- list named for what it holds, and the addon's name in its own gold in chat. `_Mainline.toc` alone lists this file, after every locale file, so
-- the shared files' first-open behaviour (Core.lua's login note for an install the desktop
-- app writes and its status verdict, the Market's no-price presses, its folded band and
-- dimmed ages) asks `BBB.FIRST_OPEN` and stays as it was on the Classic manifests.

local _, BBB = ...

local label = BBB.LocaleLabel

BBB.FIRST_OPEN = true

-- The words these clients read in place of the shared keys' own, in the client's locale:
-- the shared key keeps its value for the Classic manifests, and every caller keeps asking
-- for it by name.
local REWORDED = {
    -- The panel beside a vendor lists what to sell unless the player picks the worth-more
    -- list, so the minimum governs the worth-more list and the warning, not the panel.
    UI_SETTINGS_VENDOR_NOTE = function()
        return label("UI_SETTINGS_VENDOR_NOTE_WORTH_MORE", "An item is worth more at auction if"
            .. " it sells for at least this much above the vendor price, after the cut.")
    end,
    UI_NAV_CANCEL = function() return label("UI_NAV_UNDERCUTS", "Undercuts") end,
    UI_DOCK_TAB_CANCEL = function() return label("UI_DOCK_TAB_UNDERCUTS", "Undercuts") end,
    AUC_CANCEL_TITLE = function() return label("AUC_UNDERCUTS_TITLE", "Undercuts") end,
    AUC_BUDGET_TIP = function()
        return label("AUC_BUDGET_TIP_UNDERCUTS", "How many more items the addon may look up on"
            .. " this visit to the auction house, counted across Shopping, Auctioning and"
            .. " Undercuts. Reopening the auction house starts a new count.")
    end,
    AHCANCEL_DISABLED = function()
        return label("AHCANCEL_DISABLED_UNDERCUTS", "the Undercuts check is switched off")
    end,
    CMD_CANCELSCAN_CLOSED = function()
        return label("CMD_CANCELSCAN_CLOSED_UNDERCUTS", "Open the auction house first. Undercuts"
            .. " checks the listings in front of you.")
    end,
    CMD_CANCELSCAN_UNAVAILABLE = function()
        return label("CMD_CANCELSCAN_UNAVAILABLE_UNDERCUTS", "The Undercuts check did not start,"
            .. " and the reason could not be read.")
    end,
    UI_DASH_STATUS_APP_ON = function()
        return label("UI_DASH_STATUS_APP_CONNECTED", "Connected")
    end,
    SCANMSG_CHAT_SAVE = function()
        return label("SCANMSG_CHAT_SAVE_LOGOUT", "/reload or log out to save.")
    end,
    SCANMSG_CAPTURE_ITEMS_UNREAD = function()
        return label("SCANMSG_CAPTURE_ITEMS_UNLOADED", "Scan read %s; %s the game did not load. %s")
    end,
    -- The Scan tab's press says what it does first; its hover then repeats none of it.
    UI_DOCK_SCAN_SAVE = function()
        return label("UI_DOCK_SCAN_SAVE_NOW", "Save now (reload)")
    end,
    -- A scan the close cut short is over: the advice under it is for the next one.
    UI_DOCK_SCAN_CUT_SHORT = function()
        return label("UI_DOCK_SCAN_CUT_SHORT_NEXT_TIME", "The auction house closed after %s of"
            .. " %s were read, so this scan priced nothing. Next time, keep it open.")
    end,
    -- The last line under a readout of several (/bbb characters, /bbb bmah) where nothing
    -- syncs: "to keep it" pointed at nothing there.
    SCANMSG_SAVE_HINT_STANDALONE = function()
        return label("SCANMSG_SAVE_HINT_JUST_READ", "/reload or log out to save.")
    end,
}

local L = BBB.L
if type(L) == "table" then
    for key, resolve in pairs(REWORDED) do
        local ok, value = pcall(resolve)
        if ok and type(value) == "string" then L[key] = value end
    end
end

-- ── Chat ────────────────────────────────────────────────────────────────────
-- Every line the addon prints opens on its name in the accent gold the tooltip and the
-- panel title wear, where AceConsole would print it in the green most addons share. A
-- report of several lines names the addon once (BBB:PrintReport).

function BBB.ChatPrefix()
    return BBB.PaletteText("token", "accent", "e8b04b", "BootyBayBroker") .. ": "
end

local function joined(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    return table.concat(parts, " ")
end

-- AceConsole's Print where no chat frame answers (a client still loading its UI).
local acePrint = BBB.Print

local function chatFrame(first)
    if type(first) == "table" and type(first.AddMessage) == "function" then return first, true end
    local frame = rawget(_G, "DEFAULT_CHAT_FRAME")
    if type(frame) == "table" and type(frame.AddMessage) == "function" then return frame, false end
    return nil, false
end

local function say(self, prefixed, ...)
    local frame, given = chatFrame((...))
    if frame == nil then
        if type(acePrint) == "function" then return acePrint(self, ...) end
        return
    end
    local text = given and joined(select(2, ...)) or joined(...)
    pcall(frame.AddMessage, frame, prefixed and (BBB.ChatPrefix() .. text) or text)
end

function BBB:Print(...)
    return say(self, true, ...)
end

-- A line under the one that named the addon: the same chat frame, no name.
function BBB:PrintMore(...)
    return say(self, false, ...)
end
