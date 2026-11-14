-- FirstOpen.lua — what a first-time player meets on Retail and WoW Forever: one word for
-- the cheapest listing, the undercut list named for what it holds, and the addon's name in
-- its own gold in chat. `_Mainline.toc` alone lists this file, after every locale file, so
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
    TOOLTIP_LABEL = function()
        return label("TOOLTIP_LABEL_LOWEST", "BootyBayBroker · lowest buyout each")
    end,
    TOOLTIP_LABEL_ANY_VARIANT = function()
        return label("TOOLTIP_LABEL_LOWEST_ANY_VARIANT",
            "BootyBayBroker · lowest buyout each, any variant")
    end,
    UI_SOURCE_MIN_BUYOUT = function() return label("UI_SOURCE_LOWEST_BUYOUT", "lowest buyout") end,
    CMD_HELP_MEANING_TOOLTIP_TERMS = function()
        return label("CMD_HELP_MEANING_TOOLTIP_LOWEST", "show or hide the prices on item tooltips"
            .. " (lowest buyout: the cheapest buyout listed when the auction house was last"
            .. " read; market value: a typical price, steadier than one listing); /bbb tooltip"
            .. " on or off sets it")
    end,
    MARKET_COL_BUYOUT = function() return label("MARKET_COL_LOWEST", "Lowest buyout") end,
    SHOP_LOWEST_BUYOUT = function() return label("SHOP_LOWEST_BUYOUT_WORD", "Lowest buyout") end,
    SHOP_CAP_BASIS_BUYOUT = function()
        return label("SHOP_CAP_BASIS_LOWEST", "from lowest buyout")
    end,
    SHOP_USE_BUYOUT = function() return label("SHOP_USE_LOWEST", "Use lowest buyout") end,
    AUC_SOURCE_BUYOUT = function()
        return label("AUC_SOURCE_LOWEST", "undercut lowest buyout · %s")
    end,
    AUC_RULES_NOTE = function()
        return label("AUC_RULES_NOTE_LOWEST", "An item's value is its market value, else its"
            .. " lowest buyout, else what you last posted it at. A price you type on an item"
            .. " replaces these rules for it.")
    end,
    AUC_SOURCE_MAX_BUYOUT = function()
        return label("AUC_SOURCE_MAX_LOWEST", "your max price %s · from lowest buyout · %s")
    end,
    AH_BUY_CAP_OVER_HELD = function()
        return label("AH_BUY_CAP_OVER_HELD_LOWEST", "your max price is over %d times your"
            .. " in-game market value or lowest buyout for this item; check it before you buy")
    end,
    SHOP_ACK_CAP_OVER_BUYOUT_WHY = function()
        return label("SHOP_ACK_CAP_OVER_LOWEST_WHY",
            "your max price is over %d times your in-game lowest buyout:")
    end,
    VENDOR_VALUES_SOURCE = function()
        return label("VENDOR_VALUES_SOURCE_LOWEST",
            "Auction now: lowest buyout, else market value · %s")
    end,
    VENDOR_VALUES_OLDEST = function()
        return label("VENDOR_VALUES_OLDEST_LOWEST", "Auction now: lowest buyout, else market"
            .. " value · several readings (oldest: %s)")
    end,
    VENDOR_DOCK_SOURCE = function()
        return label("VENDOR_DOCK_SOURCE_LOWEST",
            "Auction values: lowest buyout, else market value · %s")
    end,
    VENDOR_DOCK_SOURCE_OLDEST = function()
        return label("VENDOR_DOCK_SOURCE_OLDEST_LOWEST", "Auction values: lowest buyout, else"
            .. " market value · several readings (oldest: %s)")
    end,
    WAREHOUSE_VALUES_SOURCE = function()
        return label("WAREHOUSE_VALUES_SOURCE_LOWEST",
            "Value: what you hold at lowest buyout, else market value · %s")
    end,
    WAREHOUSE_VALUES_OLDEST = function()
        return label("WAREHOUSE_VALUES_OLDEST_LOWEST", "Value: what you hold at lowest buyout,"
            .. " else market value · several readings (oldest: %s)")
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
