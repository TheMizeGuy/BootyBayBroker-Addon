-- Preferences.lua — the player's settings as one registry: what each one is, where it is
-- kept, whether this install offers it, and the one write path the Settings page and the
-- `/bbb` commands share. The page (UI/Window.lua) draws a control per entry and the
-- window's own settings register there; every other entry is declared below.
--
-- A DISPLAY SWITCH ONLY HIDES. Each price surface asks its switch after the kill switch
-- and its sources, never instead of them, so "on" shows nothing those would not, and an
-- entry is offered only where its surface can draw. This file reads no price.
--
--   BBB:RegisterPreference(def)        declare one (below, or UI/Window.lua at load)
--   BBB:PreferenceIds(page)            ids in page order; every page when nil
--   BBB:PreferenceInfo(id)             the declaration, read-only
--   BBB:PreferenceOffered(id)          whether this install has the thing it sets
--   BBB:PreferenceUsable(id)           offered, and the switch it depends on is on
--   BBB:Preference(id)                 the value in force, nil where unreadable
--   BBB:PreferenceAtDefault(id)
--   BBB:PreferenceResets(id)           whether Restore defaults puts this one back
--   BBB:SetPreference(id, value)       true, or false and why
--   BBB:ResetPreferences(page)         how many changed, and { id, reason } per refusal
--   BBB:OnPreferenceChanged(fn)        fn(id) after any change, by any route
--   BBB:PreferenceChanged(id)          for a module that wrote its own cell
--
-- A declaration: `id`, `page` ("general", "game", "auction", "locks", "sections"), `group`,
-- `kind` ("toggle", "choice", "number", "money", or "order": a list holding each of its
-- `choices` ids once, which needs `atDefault` and `reset`), `default` (a value, or a
-- function for one the install decides), `read(self)` and `write(self, value)`, and optionally
-- `offered(self)`, `needs` (the id of the toggle it depends on), `beside` (the id of an entry whose line
-- the page draws this toggle on, after its words or choices, where that line has room), `choices(self)`
-- for a choice, `apply(self, value)` run after a write, `reset(self)` where putting the
-- default back is not writing it, `atDefault(self)`, `command`, and the resolvers `label`,
-- `text`, `hint`, `caption` (a switch's hover title where it is not its words) and `status`
-- (a line the page draws under a switch while it answers one, and as its second answer the
-- server instant it next reads differently, which the page reads it again at).
-- `account = true` marks a cell kept for the whole account rather than the character:
-- a page's Restore defaults leaves it as it is, so a reset on one character never turns
-- a switch the player turned off back on for every other.

local _, BBB = ...

local label = BBB.LocaleLabel

local registry = { order = {}, byId = {}, listeners = {} }

local PAGES = { general = 1, game = 2, auction = 3, locks = 4, sections = 5 }
local KINDS = { toggle = true, choice = true, number = true, money = true, order = true }

local function callable(value) return type(value) == "function" end

-- What BagAddons.lua says of the bag addons loaded (Retail and WoW Forever); false elsewhere.
local function bagAddonsSay(question, id)
    local reach = BBB.BagAddons
    if type(reach) ~= "table" or not callable(reach[question]) then return false end
    local ok, yes = pcall(reach[question], id)
    return ok and yes == true
end

function BBB:RegisterPreference(def)
    if type(def) ~= "table" or type(def.id) ~= "string" or def.id == ""
        or registry.byId[def.id] ~= nil then
        return false
    end
    if PAGES[def.page] == nil or type(def.group) ~= "string" or not KINDS[def.kind]
        or not callable(def.read) or not callable(def.write) then
        return false
    end
    -- A list is never `==` its default, so an order says itself whether it is at its default.
    if def.kind == "order" and not (callable(def.atDefault) and callable(def.reset)) then
        return false
    end
    registry.byId[def.id] = def
    registry.order[#registry.order + 1] = def.id
    return true
end

function BBB:PreferenceIds(page)
    local ids = {}
    for _, id in ipairs(registry.order) do
        if page == nil or registry.byId[id].page == page then ids[#ids + 1] = id end
    end
    return ids
end

function BBB:PreferenceInfo(id)
    return registry.byId[id]
end

function BBB:PreferenceOffered(id)
    local def = registry.byId[id]
    if def == nil then return false end
    if not callable(def.offered) then return true end
    local ok, offered = pcall(def.offered, self)
    return ok and offered == true
end

function BBB:Preference(id)
    local def = registry.byId[id]
    if def == nil then return nil end
    local ok, value = pcall(def.read, self)
    if not ok then return nil end
    return value
end

function BBB:PreferenceUsable(id)
    local def = registry.byId[id]
    if def == nil or not self:PreferenceOffered(id) then return false end
    if def.needs == nil then return true end
    return self:PreferenceUsable(def.needs) and self:Preference(def.needs) == true
end

function BBB:PreferenceDefault(id)
    local def = registry.byId[id]
    if def == nil then return nil end
    if not callable(def.default) then return def.default end
    local ok, value = pcall(def.default, self)
    if not ok then return nil end
    return value
end

function BBB:PreferenceAtDefault(id)
    local def = registry.byId[id]
    if def == nil then return true end
    if callable(def.atDefault) then
        local ok, at = pcall(def.atDefault, self)
        return ok and at == true
    end
    local value = self:Preference(id)
    return value == nil or value == self:PreferenceDefault(id)
end

function BBB:OnPreferenceChanged(fn)
    if not callable(fn) then return false end
    registry.listeners[#registry.listeners + 1] = fn
    return true
end

function BBB:PreferenceChanged(id)
    for _, fn in ipairs(registry.listeners) do pcall(fn, id) end
end

local function accepts(self, def, value)
    if def.kind == "toggle" then return type(value) == "boolean" end
    if def.kind == "choice" or def.kind == "order" then
        if not callable(def.choices) then return false end
        local ok, choices = pcall(def.choices, self)
        if not ok or type(choices) ~= "table" then return false end
        if def.kind == "order" then
            if type(value) ~= "table" then return false end
            local want, n, count = {}, 0, 0
            for _, choice in ipairs(choices) do
                if type(choice) ~= "table" or type(choice.id) ~= "string" then return false end
                want[choice.id], n = true, n + 1
            end
            for _ in pairs(value) do count = count + 1 end
            if count ~= n then return false end
            for i = 1, n do
                if value[i] == nil or not want[value[i]] then return false end
                want[value[i]] = nil
            end
            return true
        end
        for _, choice in ipairs(choices) do
            if type(choice) == "table" and choice.id == value then return true end
        end
        return false
    end
    return type(value) == "number" and value == value
end

local function refused()
    return label("PREF_REFUSED", "That setting could not be changed here.")
end

function BBB:SetPreference(id, value)
    local def = registry.byId[id]
    if def == nil or not self:PreferenceOffered(id) or not accepts(self, def, value) then
        return false, refused()
    end
    local ok, done, why = pcall(def.write, self, value)
    if not ok or done ~= true then
        return false, ok and type(why) == "string" and why or refused()
    end
    if callable(def.apply) then pcall(def.apply, self, value) end
    self:PreferenceChanged(id)
    return true
end

function BBB:PreferenceResets(id)
    local def = registry.byId[id]
    return def ~= nil and def.account ~= true
end

function BBB:ResetPreferences(page)
    local changed, refusals = 0, {}
    for _, id in ipairs(self:PreferenceIds(page)) do
        local def = registry.byId[id]
        if self:PreferenceResets(id) and self:PreferenceOffered(id)
            and not self:PreferenceAtDefault(id) then
            local done, why
            if callable(def.reset) then
                local ok, answer, reason = pcall(def.reset, self)
                done = ok and answer == true
                if done then
                    if callable(def.apply) then pcall(def.apply, self, self:Preference(id)) end
                    self:PreferenceChanged(id)
                elseif ok and type(reason) == "string" then
                    why = reason
                end
            else
                done, why = self:SetPreference(id, self:PreferenceDefault(id))
            end
            if done then
                changed = changed + 1
            else
                refusals[#refusals + 1] = { id = id,
                    reason = type(why) == "string" and why or refused() }
            end
        end
    end
    return changed, refusals
end

-- ── Declarations ────────────────────────────────────────────────────────────

-- One boolean cell of a profile section. `closed` reads an unreadable section as nil and
-- an unset cell as off, as a price line does; without it an unset cell is on.
local function cell(section, field, closed)
    return function(self)
        local t = self:ProfileTable(section)
        if not t then return nil end
        if closed then return t[field] and true or false end
        return t[field] ~= false
    end, function(self, on)
        local t = self:ProfileTable(section)
        if not t then return false end
        t[field] = on and true or false
        return true
    end
end

local function answers(self, method, ...)
    local fn = self[method]
    if not callable(fn) then return false end
    local ok, answer = pcall(fn, self, ...)
    return ok and answer == true
end

local function priceLines(self) return answers(self, "PriceLinesReachable") end

-- Retail and WoW Forever, the clients FirstOpen.lua loads on: where the panel beside a
-- vendor has the list to sell. Asked at call time.
local function sellListClient() return BBB.FIRST_OPEN == true end

-- A pinned item window already on screen follows a tooltip switch at once.
local function refillPinned(self)
    if callable(self.RefreshPinnedItemWindow) then self:RefreshPinnedItemWindow() end
end

-- So does what the addon draws on the game's own profession and trainer windows.
local function overlayRepaint(self)
    if callable(self.CraftOverlayRepaint) then self:CraftOverlayRepaint() end
end

local function declare(def, read, write)
    def.read, def.write = def.read or read, def.write or write
    BBB:RegisterPreference(def)
end

-- General: sound and chat. The window's own settings register from UI/Window.lua.

-- Every money field the player types in (UI.MoneyInput) is gold, silver and copper boxes
-- on Retail and WoW Forever, where FirstOpen.lua loads; on, each is one box read as
-- before. The page draws it in its Display group; every built field follows at once.
declare({
    id = "money.copper", page = "general", group = "display", kind = "toggle", default = false,
    offered = function(self)
        return self.FIRST_OPEN == true and self:ProfileTable("moneyEntry") ~= nil
    end,
    apply = function(self)
        local UI = self.UI
        if type(UI) == "table" and callable(UI.MoneyEntryChanged) then UI.MoneyEntryChanged() end
    end,
    label = function() return label("PREF_MONEY_COPPER_LABEL", "Price entry") end,
    text = function() return label("PREF_MONEY_COPPER", "One box, in copper") end,
}, cell("moneyEntry", "copper", true))

declare({
    id = "sound", page = "general", group = "sound", kind = "toggle", default = true,
    label = function() return label("PREF_SOUND_LABEL", "Sounds") end,
    text = function() return label("PREF_SOUND", "Play sounds for presses, tabs and windows") end,
    hint = function()
        return label("PREF_SOUND_HINT",
            "These are the game's own interface sounds, at the volume the game's sound"
            .. " settings give them.")
    end,
}, cell("sound", "enabled"))

-- Watch's alert (AHWatch.lua, WoW Forever only), under the interface sounds' own switch.
declare({
    id = "watch.sound", page = "general", group = "sound", kind = "toggle", default = true,
    needs = "sound",
    offered = function(self) return callable(self.WatchState) end,
    label = function() return label("PREF_WATCH_SOUND_LABEL", "Watch") end,
    text = function()
        return label("PREF_WATCH_SOUND", "Play a sound when Watch finds a listing")
    end,
    hint = function()
        return label("PREF_WATCH_SOUND_HINT",
            "Watch also flashes the game's icon when it finds a listing.")
    end,
}, cell("watch", "sound"))

declare({
    id = "chat.scan", page = "general", group = "chat", kind = "toggle", default = true,
    offered = function(self)
        return callable(self.StartScan) and answers(self, "HasSweepLane")
    end,
    label = function() return label("PREF_CHAT_SCAN_LABEL", "Scans") end,
    text = function()
        return label("PREF_CHAT_SCAN", "Say in chat when an automatic scan has finished")
    end,
    hint = function()
        return label("PREF_CHAT_SCAN_HINT", "A scan you start yourself always reports in chat.")
    end,
}, cell("chat", "scan"))

declare({
    id = "chat.peers", page = "general", group = "chat", kind = "toggle", default = true,
    offered = function(self) return answers(self, "PeerLaneAvailable") end,
    label = function() return label("PREF_CHAT_PEERS_LABEL", "Shared scans") end,
    text = function()
        return label("PREF_CHAT_PEERS", "Say in chat when a scan is shared or arrives")
    end,
}, cell("chat", "peers"))

declare({
    id = "chat.vendor", page = "general", group = "chat", kind = "toggle", default = true,
    offered = function(self) return callable(self.VendorSaleWarning) end,
    label = function() return label("PREF_CHAT_VENDOR_LABEL", "Vendor") end,
    text = function()
        return label("PREF_CHAT_VENDOR",
            "Warn in chat when an item is worth more at auction")
    end,
    hint = function()
        return label("PREF_CHAT_VENDOR_HINT",
            "Only while the panel beside the vendor is not on screen.")
    end,
}, cell("chat", "vendor"))

declare({
    id = "chat.watch", page = "general", group = "chat", kind = "toggle", default = true,
    offered = function(self) return callable(self.WatchState) end,
    label = function() return label("PREF_CHAT_WATCH_LABEL", "Watch") end,
    text = function()
        return label("PREF_CHAT_WATCH", "Say in chat when Watch finds a listing")
    end,
}, cell("chat", "watch"))

-- The line after an update (Notices.lua, Retail and WoW Forever), on the one line of the group
-- with room for it in every language, so the tab keeps its height.
declare({
    id = "chat.news", page = "general", group = "chat", kind = "toggle", default = true,
    beside = "chat.vendor",
    offered = function(self) return callable(self.WhatsNewSeen) end,
    label = function() return label("PREF_CHAT_NEWS_LABEL", "Updates") end,
    text = function() return label("PREF_CHAT_NEWS", "Addon updates") end,
    hint = function() return label("PREF_CHAT_NEWS_HINT", "One line in chat after an update.") end,
}, cell("chat", "news"))

-- Farming, WoW Forever only, on the General tab. First the travel planner's own switch
-- (FerrymanLink.lua), kept by the addon that plans the trips: drawn only where that addon
-- answers both its calls, and Restore defaults leaves it as that addon has it.
declare({
    id = "travel", page = "general", group = "farming", kind = "toggle", default = true,
    offered = function(self) return answers(self, "TravelPlannerOffered") end,
    read = function(self) return self:TravelPlanner() end,
    write = function(self, on) return self:SetTravelPlanner(on) == true end,
    atDefault = function() return true end,
    label = function() return label("PREF_TRAVEL_LABEL", "Travel planner") end,
    text = function() return label("PREF_TRAVEL", "Plan trips anywhere") end,
})

-- Farms: the Farm routes page and the chest marks (FarmsView.lua, ChestMarks.lua), on until
-- switched off. Off, at once the chest button leaves the map, the marks are taken back and a
-- ride or a farm's trip the addon started stops (each file hears the change); the page's
-- sidebar row is decided when the sidebar is built. Farms.lua's BBB:FarmsOn reads it.
declare({
    id = "farms", page = "general", group = "farming", kind = "toggle", default = true,
    command = "/bbb farms",
    offered = function(self)
        return self:ProfileTable("farms") ~= nil
            and (answers(self, "FarmsPageOffered") or answers(self, "ChestMarksOffered"))
    end,
    label = function() return label("PREF_FARMS_LABEL", "Farms") end,
    text = function() return label("PREF_FARMS", "Routes and chests") end,
}, cell("farms", "enabled"))

-- Where chests have been found, as marks on the map (ChestMarks.lua: WoW Forever, where the
-- addon that draws them is installed), drawn only while Farms is on, and under it, offered
-- only while that is on, the kinds that take lockpicking. A change is handed over at once.
-- The world map's chest menu writes the same two cells.
local function chestsOffered(self)
    return answers(self, "ChestMarksOffered") and self:ProfileTable("chests") ~= nil
        and answers(self, "FarmsOn")
end

local function chestsApply(self)
    if callable(self.ChestMarksRefresh) then self:ChestMarksRefresh() end
end

-- The kinds hidden one by one from the world map's chest menu (ChestMapButton.lua) belong to
-- this switch: Restore defaults shows every kind again with the marks on.
local function chestsHidden(self) return answers(self, "ChestKindsHidden") end

declare({
    id = "chests", page = "general", group = "farming", kind = "toggle", default = true,
    needs = "farms", offered = chestsOffered, apply = chestsApply,
    atDefault = function(self) return self:Preference("chests") ~= false and not chestsHidden(self) end,
    reset = function(self)
        local t = self:ProfileTable("chests")
        if not t then return false end
        t.marks, t.hidden = true, nil
        return true
    end,
    label = function() return label("PREF_CHESTS_LABEL", "Chests") end,
    text = function() return label("PREF_CHESTS", "On the map") end,
    hint = function()
        return label("PREF_CHESTS_HINT",
            "Places where players have found chests; one is not always there.")
    end,
}, cell("chests", "marks"))

declare({
    id = "chests.locked", page = "general", group = "farming", kind = "toggle", default = false,
    needs = "chests", apply = chestsApply,
    offered = function(self) return chestsOffered(self) and self:Preference("chests") == true end,
    label = function() return label("PREF_CHESTS_LOCKED_LABEL", "Locked chests") end,
    text = function() return label("PREF_CHESTS_LOCKED", "Show them too") end,
}, cell("chests", "locked", true))

-- In the game: what the addon draws on the game's own windows.

-- Whether a price source here can carry a figure the prices need not have: the desktop app's
-- deliveries do, whether or not one is in, and elsewhere the prices in hand say so (`held`, a
-- Bridge.lua answer). A switch over a row that can never draw is not offered.
local function carried(self, held)
    return not answers(self, "IsStandalone") or answers(self, held)
end

declare({
    id = "tooltip", page = "game", group = "tooltip", kind = "toggle", default = true,
    command = "/bbb tooltip",
    apply = function(self)
        refillPinned(self)
        overlayRepaint(self)
    end,
    offered = function(self)
        return priceLines(self) and self:ProfileTable("tooltip") ~= nil
    end,
    label = function() return label("PREF_TOOLTIP_LABEL", "Prices") end,
    text = function() return label("PREF_TOOLTIP", "Show prices on item tooltips") end,
    hint = function()
        return label("PREF_TOOLTIP_HINT",
            "Each figure says where it came from and how old it is.")
    end,
}, cell("tooltip", "enabled", true))

-- When the price lines show (Tooltip.lua TooltipKeyHeld; offered on Retail and WoW Forever,
-- TooltipKeyOffered): always until the player picks Shift, Ctrl or Alt, then only while that
-- key is held. Under Prices, the switch it qualifies, as a row of its own. Always stores
-- nothing, so an unset cell reads it and Restore defaults clears the cell.
local TOOLTIP_KEYS = { "shift", "ctrl", "alt" }

declare({
    id = "tooltip.key", page = "game", group = "tooltip", kind = "choice", default = "always",
    needs = "tooltip", apply = refillPinned,
    offered = function(self)
        return self:PreferenceOffered("tooltip") and answers(self, "TooltipKeyOffered")
    end,
    read = function(self)
        local t = self:ProfileTable("tooltip")
        if not t then return nil end
        for _, key in ipairs(TOOLTIP_KEYS) do
            if t.key == key then return key end
        end
        return "always"
    end,
    write = function(self, key)
        local t = self:ProfileTable("tooltip")
        if not t then return false end
        t.key = key ~= "always" and key or nil
        return true
    end,
    choices = function()
        return {
            { id = "always", text = label("PREF_TOOLTIP_KEY_ALWAYS", "Always") },
            { id = "shift", text = label("PREF_TOOLTIP_KEY_SHIFT", "With Shift") },
            { id = "ctrl", text = label("PREF_TOOLTIP_KEY_CTRL", "With Ctrl") },
            { id = "alt", text = label("PREF_TOOLTIP_KEY_ALT", "With Alt") },
        }
    end,
    -- The tick beside it goes back with it: with Always there is none to put back.
    atDefault = function(self)
        local t = self:ProfileTable("tooltip")
        return t == nil or (self:Preference("tooltip.key") == "always" and t.keep ~= true)
    end,
    reset = function(self)
        local t = self:ProfileTable("tooltip")
        if not t then return false end
        t.key, t.keep = nil, nil
        return true
    end,
    label = function() return label("PREF_TOOLTIP_KEY_LABEL", "Show") end,
})

-- With a key chosen, whether the min buyout with its age stays on the tooltip while the key is up
-- (Tooltip.lua `switch.kept`). On the choice's own line, and off until asked for.
declare({
    id = "tooltip.keep", page = "game", group = "tooltip", kind = "toggle", default = false,
    needs = "tooltip.buyout", beside = "tooltip.key", apply = refillPinned,
    offered = function(self)
        return self:PreferenceOffered("tooltip.key") and self:Preference("tooltip.key") ~= "always"
    end,
    label = function() return label("PREF_TOOLTIP_KEEP_LABEL", "Key not held") end,
    text = function() return label("PREF_TOOLTIP_KEEP", "Keep the min buyout") end,
    hint = function()
        return label("PREF_TOOLTIP_KEEP_HINT", "The min buyout and its age show without the key.")
    end,
}, cell("tooltip", "keep", true))

-- The min buyout row (Tooltip.lua TooltipBuyoutOffered: Retail and WoW Forever), on until
-- switched off; the market value switch stands on its line.
declare({
    id = "tooltip.buyout", page = "game", group = "tooltip", kind = "toggle", default = true,
    needs = "tooltip", apply = refillPinned,
    offered = function(self)
        return self:PreferenceOffered("tooltip") and answers(self, "TooltipBuyoutOffered")
    end,
    label = function() return label("PREF_TOOLTIP_BUYOUT_LABEL", "Min buyout") end,
    text = function() return label("PREF_TOOLTIP_BUYOUT", "Show the min buyout") end,
}, cell("tooltip", "buyout"))

-- The tooltip's row for what the auction house showed the player this session or a
-- page-by-page scan read (Tooltip.lua TooltipSeenOffered: Retail and WoW Forever), on until
-- switched off. A row of its own right under the min buyout's, on every install: the row is a min
-- buyout and hides with it. The cell declares no AceDB default, so Restore defaults clears it
-- rather than writing one.
declare({
    id = "tooltip.seen", page = "game", group = "tooltip", kind = "toggle", default = true,
    needs = "tooltip.buyout", apply = refillPinned,
    offered = function(self)
        return self:PreferenceOffered("tooltip.buyout") and answers(self, "TooltipSeenOffered")
    end,
    reset = function(self)
        local t = self:ProfileTable("tooltip")
        if not t then return false end
        t.seen = nil
        return true
    end,
    label = function() return label("PREF_TOOLTIP_SEEN_LABEL", "Seen prices") end,
    text = function() return label("PREF_TOOLTIP_SEEN", "Seen at the house") end,
    hint = function()
        return label("PREF_TOOLTIP_SEEN_HINT",
            "Listings you looked at in the auction house this session, and your page-by-page"
            .. " scans. Never uploaded.")
    end,
}, cell("tooltip", "seen"))

-- The tooltip's row for a merchant who asks less than the min buyout (Tooltip.lua, Retail and WoW
-- Forever), beside Seen prices. On, but off for a player who had switched another of the tooltip's
-- lines off when it came (BBB:TooltipNewLineOn).
declare({
    id = "tooltip.merchant", page = "game", group = "tooltip", kind = "toggle", default = true,
    needs = "tooltip.buyout", beside = "tooltip.seen", apply = refillPinned,
    offered = function(self)
        return self:PreferenceOffered("tooltip.buyout") and answers(self, "TooltipMerchantOffered")
    end,
    read = function(self) return self:TooltipNewLineOn("merchant") end,
    write = function(self, value)
        local t = self:ProfileTable("tooltip")
        if not t then return false end
        t.merchant = value and true or false
        return true
    end,
    label = function() return label("PREF_TOOLTIP_MERCHANT_LABEL", "Merchants") end,
    text = function() return label("PREF_TOOLTIP_MERCHANT", "Show a merchant's price") end,
    hint = function()
        return label("PREF_TOOLTIP_MERCHANT_HINT", "Shown where a merchant asks less than the min buyout.")
    end,
})

declare({
    id = "tooltip.stack", page = "game", group = "tooltip", kind = "toggle", default = true,
    needs = "tooltip", apply = refillPinned,
    offered = function(self) return self:PreferenceOffered("tooltip") end,
    label = function() return label("PREF_TOOLTIP_STACK_LABEL", "Stack") end,
    text = function()
        return label("PREF_TOOLTIP_STACK", "Add the total for the whole stack")
    end,
}, cell("tooltip", "stack"))

-- The market value row, on until switched off: where the min buyout has its own switch
-- (Retail and WoW Forever) a plain show or hide drawn on that switch's line, elsewhere the
-- row under a buyout. Declared after Stack so the clients without the min buyout switch
-- keep it on its own row there. The cell declares no AceDB default, so Restore defaults
-- clears it rather than writing one.
declare({
    id = "tooltip.market", page = "game", group = "tooltip", kind = "toggle", default = true,
    needs = "tooltip", beside = "tooltip.buyout", apply = refillPinned,
    offered = function(self) return self:PreferenceOffered("tooltip") end,
    read = function(self)
        local t = self:ProfileTable("tooltip")
        if not t then return nil end
        return t.market ~= false
    end,
    reset = function(self)
        local t = self:ProfileTable("tooltip")
        if not t then return false end
        t.market = nil
        return true
    end,
    label = function() return label("PREF_TOOLTIP_MARKET_LABEL", "Market value") end,
    text = function()
        if answers(BBB, "TooltipBuyoutOffered") then
            return label("PREF_TOOLTIP_MARKET_SHOW", "Show the market value")
        end
        return label("PREF_TOOLTIP_MARKET", "Show the market value under the min buyout")
    end,
    hint = function()
        if answers(BBB, "TooltipBuyoutOffered") then return nil end
        return label("PREF_TOOLTIP_MARKET_HINT",
            "An item with no buyout to show still shows its market value.")
    end,
}, cell("tooltip", "market"))

-- The list of a weapon's or armor piece's variants, each at its own delivered figure
-- (Tooltip.lua), WoW Forever only, off until asked for. Declared before sales and trend,
-- whose span switch follows them, so it never reads as part of that pair. Drawn on Stack's
-- line.
declare({
    id = "tooltip.variants", page = "game", group = "tooltip", kind = "toggle", default = false,
    needs = "tooltip", beside = "tooltip.stack", apply = refillPinned,
    offered = function(self)
        return self:PreferenceOffered("tooltip") and answers(self, "TooltipVariantsOffered")
            and carried(self, "PriceVariantsHeld")
    end,
    label = function() return label("PREF_TOOLTIP_VARIANTS_LABEL", "Variants") end,
    text = function() return label("PREF_TOOLTIP_VARIANTS", "List each variant's price") end,
    hint = function()
        return label("PREF_TOOLTIP_VARIANTS_HINT",
            "Weapons and armor such as \"of the Bear\", each variant with its own price.")
    end,
}, cell("tooltip", "variants", true))

-- The delivered row's estimated units sold per day (Tooltip.lua), where this client's
-- prices carry it: a row without one draws nothing either way. Its cell is `sold`; while
-- unset it follows `trend`, which switched this row and the price change together before
-- each had its own switch.
declare({
    id = "tooltip.sold", page = "game", group = "tooltip", kind = "toggle", default = true,
    needs = "tooltip", apply = refillPinned,
    offered = function(self)
        return self:PreferenceOffered("tooltip") and answers(self, "TooltipTrendOffered")
            and carried(self, "SalesEstimatesHeld")
    end,
    read = function(self)
        local t = self:ProfileTable("tooltip")
        if not t then return nil end
        if t.sold == nil then return t.trend ~= false end
        return t.sold == true
    end,
    write = function(self, on)
        local t = self:ProfileTable("tooltip")
        if not t then return false end
        t.sold = on and true or false
        return true
    end,
    label = function() return label("PREF_TOOLTIP_SOLD_LABEL", "Sold per day") end,
    text = function() return label("PREF_TOOLTIP_SOLD", "Show est. sold per day") end,
    hint = function()
        return label("PREF_TOOLTIP_SOLD_HINT",
            "An estimate that comes with the prices the desktop app delivers.")
    end,
})

-- How sure an estimate must be for the sold per day row to draw it: one switch a
-- confidence, all on until switched off, the three on one line under that row's switch,
-- offered where a delivery names a confidence (Tooltip.lua TooltipSoldTiersOffered: WoW
-- Forever).
local SOLD_TIERS = {
    { id = "high", field = "soldHigh",
        text = function() return label("PREF_TOOLTIP_SOLD_HIGH", "High") end },
    { id = "medium", field = "soldMedium",
        text = function() return label("PREF_TOOLTIP_SOLD_MEDIUM", "Medium") end },
    { id = "low", field = "soldLow",
        text = function() return label("PREF_TOOLTIP_SOLD_LOW", "Low") end },
}

for index, tier in ipairs(SOLD_TIERS) do
    declare({
        id = "tooltip.sold." .. tier.id, page = "game", group = "tooltip", kind = "toggle",
        default = true, needs = "tooltip.sold", apply = refillPinned,
        beside = index > 1 and "tooltip.sold." .. SOLD_TIERS[1].id or nil,
        offered = function(self)
            return self:PreferenceOffered("tooltip.sold") and answers(self, "TooltipSoldTiersOffered")
        end,
        label = function() return label("PREF_TOOLTIP_SOLD_TIER_LABEL", "Confidence") end,
        text = tier.text,
        hint = function()
            return label("PREF_TOOLTIP_SOLD_TIER_HINT", "How sure the estimate is.")
        end,
    }, cell("tooltip", tier.field))
end

-- The estimate's range beside it ("120 (80-200)"), off until asked for, on the sold per day
-- switch's line, so that line holds the estimate's switches alone.
declare({
    id = "tooltip.sold.range", page = "game", group = "tooltip", kind = "toggle",
    default = false, needs = "tooltip.sold", beside = "tooltip.sold",
    apply = refillPinned,
    offered = function(self) return self:PreferenceOffered("tooltip.sold") end,
    label = function() return label("PREF_TOOLTIP_SOLD_RANGE_LABEL", "Range") end,
    text = function() return label("PREF_TOOLTIP_SOLD_RANGE", "Show the range") end,
    hint = function()
        return label("PREF_TOOLTIP_SOLD_RANGE_HINT", "The low and high ends of the estimate.")
    end,
}, cell("tooltip", "soldRange", true))

-- The delivered row's price change, a row of its own right above Change over, the period it
-- is measured over. A write first settles a `sold` cell still following this one, so the two
-- part for good.
declare({
    id = "tooltip.trend", page = "game", group = "tooltip", kind = "toggle", default = true,
    needs = "tooltip", apply = refillPinned,
    offered = function(self)
        return self:PreferenceOffered("tooltip") and answers(self, "TooltipTrendOffered")
            and carried(self, "PriceChangesHeld")
    end,
    read = function(self)
        local t = self:ProfileTable("tooltip")
        if not t then return nil end
        return t.trend ~= false
    end,
    write = function(self, on)
        local t = self:ProfileTable("tooltip")
        if not t then return false end
        if t.sold == nil then t.sold = t.trend ~= false end
        t.trend = on and true or false
        return true
    end,
    label = function() return label("PREF_TOOLTIP_PRICE_CHANGE_LABEL", "Price change") end,
    text = function() return label("PREF_TOOLTIP_PRICE_CHANGE", "Show the price change") end,
    hint = function()
        return label("PREF_TOOLTIP_PRICE_CHANGE_HINT",
            "Comes with the prices the desktop app delivers.")
    end,
})

local TREND_SPANS = { "1d", "3d", "7d" }

declare({
    id = "tooltip.change", page = "game", group = "tooltip", kind = "choice", default = "3d",
    needs = "tooltip.trend", apply = refillPinned,
    offered = function(self) return self:PreferenceOffered("tooltip.trend") end,
    read = function(self)
        local t = self:ProfileTable("tooltip")
        if not t then return nil end
        for _, span in ipairs(TREND_SPANS) do
            if t.change == span then return span end
        end
        return "3d"
    end,
    write = function(self, span)
        local t = self:ProfileTable("tooltip")
        if not t then return false end
        t.change = span
        return true
    end,
    choices = function()
        return {
            { id = "1d", text = label("PREF_TOOLTIP_CHANGE_1D", "24 hours") },
            { id = "3d", text = label("PREF_TOOLTIP_CHANGE_3D", "3 days") },
            { id = "7d", text = label("PREF_TOOLTIP_CHANGE_7D", "7 days") },
        }
    end,
    label = function() return label("PREF_TOOLTIP_CHANGE_LABEL", "Change over") end,
})

-- The tooltip's auction count and, over a stack in the bags, whether to auction or vendor
-- it (Tooltip.lua TooltipSellOffered: Retail and WoW Forever), on until switched off. Drawn
-- on the Prices line. The cell declares no AceDB default, so Restore defaults clears it rather
-- than writing one.
declare({
    id = "tooltip.sell", page = "game", group = "tooltip", kind = "toggle", default = true,
    needs = "tooltip", beside = "tooltip", apply = refillPinned,
    offered = function(self)
        return self:PreferenceOffered("tooltip") and answers(self, "TooltipSellOffered")
    end,
    reset = function(self)
        local t = self:ProfileTable("tooltip")
        if not t then return false end
        t.sell = nil
        return true
    end,
    label = function() return label("PREF_TOOLTIP_SELL_LABEL", "Where to sell") end,
    text = function() return label("PREF_TOOLTIP_SELL", "Show where to sell") end,
    hint = function()
        return BBB.FormatLabel("PREF_TOOLTIP_SELL_HINT",
            "Tooltips of items in your bags say \"Auction it\" or \"Vendor it\", and how many"
            .. " auctions are listed. \"Auction it\" uses your Bag highlight rule from the"
            .. " Auction house tab. Hold %s for the sums, the cost to make and what you paid.",
            BBB:TooltipLongFormKeys())
    end,
}, cell("tooltip", "sell"))

-- The tooltip's line for the player's other characters and bank (WhoHasIt.lua, Retail and WoW
-- Forever), beside Price change. On, off by default where a loaded addon shows the same, and off for
-- a player who had switched another of the tooltip's lines off when it came (BBB:TooltipNewLineOn).
declare({
    id = "tooltip.who", page = "game", group = "tooltip", kind = "toggle",
    default = function() return not bagAddonsSay("tellsHolders") end,
    needs = "tooltip", beside = "tooltip.trend",
    offered = function(self)
        return self:PreferenceOffered("tooltip") and answers(self, "TooltipWhoOffered")
    end,
    read = function(self) return self:TooltipNewLineOn("who") end,
    write = function(self, value)
        local t = self:ProfileTable("tooltip")
        if not t then return false end
        t.who = value and true or false
        return true
    end,
    label = function() return label("PREF_TOOLTIP_WHO_LABEL", "Who has it") end,
    text = function() return label("PREF_TOOLTIP_WHO", "Show who else has it") end,
    hint = function()
        return BBB.FormatLabel("PREF_TOOLTIP_WHO_HINT", "Your bank and your other characters on this side,"
            .. " as they last logged out. Hold %s to see where each one keeps it.", BBB:TooltipLongFormKeys())
    end,
})

-- A recipe item's tooltip rows for the craft it teaches (CraftLearn.lua) and the same at a trainer
-- (CraftOverlayTrainer.lua), WoW Forever only, on until switched off: a row of its own after the
-- prices' own, as the rows hang under the price block. The cell declares no AceDB default, so Restore
-- defaults clears it rather than writing one.
declare({
    id = "tooltip.recipe", page = "game", group = "tooltip", kind = "toggle",
    default = true, needs = "tooltip", apply = overlayRepaint,
    offered = function(self)
        return self:PreferenceOffered("craft.rows") and self:PreferenceOffered("tooltip")
            and answers(self, "RecipeTooltipOffered")
    end,
    reset = function(self)
        local t = self:ProfileTable("tooltip")
        if not t then return false end
        t.recipe = nil
        return true
    end,
    label = function() return label("PREF_TOOLTIP_RECIPE_LABEL", "Recipe items") end,
    text = function() return label("PREF_TOOLTIP_RECIPE", "On recipe items") end,
    hint = function()
        return label("PREF_TOOLTIP_RECIPE_HINT",
            "Shows the profit per craft and how many crafts pay for the recipe, also at a trainer,"
            .. " and which of your characters can learn it.")
    end,
}, cell("tooltip", "recipe"))

-- The crate and writ block on item tooltips (WaylaidTooltip.lua, WoW Forever), on until
-- switched off: the group's last row, as the block draws under the price block. The cell
-- declares no AceDB default, so Restore defaults clears it rather than writing one.
declare({
    id = "tooltip.crates", page = "game", group = "tooltip", kind = "toggle", default = true,
    needs = "tooltip", apply = refillPinned,
    offered = function(self)
        return self:PreferenceOffered("tooltip") and answers(self, "WaylaidTooltipOffered")
    end,
    reset = function(self)
        local t = self:ProfileTable("tooltip")
        if not t then return false end
        t.crates = nil
        return true
    end,
    label = function() return label("PREF_TOOLTIP_CRATES_LABEL", "Crates") end,
    text = function() return label("PREF_TOOLTIP_CRATES", "Crates and writs") end,
    hint = function()
        return label("PREF_TOOLTIP_CRATES_HINT",
            "On a Waylaid Crate: what each bundle that fills it costs, the cheapest marked, and"
            .. " the cost per Merchant's Favor. On a Craftsman's Writ: the ordered item and the"
            .. " cost per reputation point.")
    end,
}, cell("tooltip", "crates"))

declare({
    id = "bags", page = "game", group = "bags", kind = "toggle", default = true,
    command = "/bbb bags",
    offered = function(self)
        return priceLines(self) and self:ProfileTable("bags") ~= nil
    end,
    apply = function(self)
        if callable(self.RefreshBagValue) then self:RefreshBagValue() end
    end,
    label = function() return label("PREF_BAGS_LABEL", "Value") end,
    text = function() return label("PREF_BAGS", "Show the bag value line") end,
    hint = function()
        local hint = label("PREF_BAGS_HINT",
            "One line on the bag window: what the items in your bags would sell for.")
        local okBank, bank = pcall(BBB.BankValueOffered, BBB)
        if okBank and bank == true then
            hint = hint .. " " .. label("PREF_BAGS_HINT_BANK",
                "Another under the bank window: what the items in your bank would sell for.")
        end
        local ok, notice = pcall(BBB.BagLineNoticeText, BBB)
        if ok and type(notice) == "string" then return hint .. " " .. notice end
        return hint
    end,
}, cell("bags", "enabled", true))

-- The marks on carried items worth auctioning (BagHighlight.lua): the same cell as the
-- tickbox beside the bag value line. The rules themselves are edited in their own group.
declare({
    id = "bags.highlight", page = "game", group = "bags", kind = "toggle",
    offered = function(self)
        return priceLines(self) and callable(self.SetBagHighlightEnabled)
            and self:ProfileTable("bags") ~= nil
    end,
    read = function(self) return self:BagHighlightEnabled() end,
    write = function(self, on) return self:SetBagHighlightEnabled(on) == true end,
    -- Unset, the edition decides (BagHighlight.lua BagHighlightDefault), and putting the
    -- default back clears the player's choice rather than storing one.
    default = function(self) return self:BagHighlightDefault() end,
    reset = function(self)
        local t = self:ProfileTable("bags")
        if not t then return false end
        t.highlight = nil
        return true
    end,
    label = function() return label("PREF_BAGS_HIGHLIGHT_LABEL", "Highlight") end,
    text = function()
        return label("PREF_BAGS_HIGHLIGHT", "Mark items worth selling on the auction house")
    end,
    hint = function()
        local text = label("PREF_BAGS_HIGHLIGHT_HINT",
            "The same switch as the tickbox beside the bag value. Choose what is marked under"
            .. " Bag highlight, on the Auction house tab.")
        if bagAddonsSay("notReached", "mark") then
            text = text .. " " .. label("BAG_HIGHLIGHT_NOT_REACHED",
                "Your bag addon shows no marks.")
        end
        return text
    end,
})

-- Whether a full-bags error while looting brings the bag space list up
-- (UI/BagSpaceFrame.lua); `/bbb space` opens it either way.
declare({
    id = "bags.space", page = "game", group = "bags", kind = "toggle", default = true,
    offered = function(self)
        return callable(self.SetBagSpaceAutoShown) and self:ProfileTable("bags") ~= nil
    end,
    read = function(self) return self:BagSpaceAutoShown() end,
    write = function(self, on) return self:SetBagSpaceAutoShown(on) == true end,
    label = function() return label("PREF_BAGS_SPACE_LABEL", "Bag space") end,
    text = function() return label("PREF_BAGS_SPACE", "Bags full: show what to give up") end,
    hint = function()
        return label("PREF_BAGS_SPACE_HINT",
            "Lists what costs least to give up. Nothing is deleted unless you press Delete.")
    end,
})

local function overlayOffered(self)
    return self.CRAFT_OVERLAY_ENABLED ~= false and callable(self.CraftOverlayPaint)
        and priceLines(self) and self:ProfileTable("craftOverlay") ~= nil
end

declare({
    id = "craft.rows", page = "game", group = "professions", kind = "toggle", default = true,
    offered = overlayOffered, apply = overlayRepaint,
    label = function() return label("PREF_CRAFT_ROWS_LABEL", "Recipe list") end,
    text = function()
        return label("PREF_CRAFT_ROWS", "Show the profit beside each recipe")
    end,
}, cell("craftOverlay", "rows", true))

declare({
    id = "craft.detail", page = "game", group = "professions", kind = "toggle",
    default = true, offered = overlayOffered, apply = overlayRepaint,
    label = function() return label("PREF_CRAFT_DETAIL_LABEL", "Selected recipe") end,
    text = function()
        return label("PREF_CRAFT_DETAIL", "Show the cost and profit table")
    end,
}, cell("craftOverlay", "detail", true))

-- Whether the profession window and the Crafting menu price by market value rather than
-- min buyout (CraftOverlay.lua's basis), on the clients whose window draws the choice:
-- Retail and WoW Forever. The window's own switch writes this cell through SetPreference.
-- On the table's line.
declare({
    id = "craft.market", page = "game", group = "professions", kind = "toggle",
    beside = "craft.detail", apply = overlayRepaint,
    offered = function(self) return BBB.FIRST_OPEN == true and overlayOffered(self) end,
    -- Unset, both price by market value, and putting the default back clears the player's
    -- choice rather than storing one.
    default = function(self) return self.FIRST_OPEN == true end,
    read = function(self)
        local t = self:ProfileTable("craftOverlay")
        if not t then return nil end
        if callable(self.CraftOverlayBasis) then return self:CraftOverlayBasis() == "market" end
        return t.basis == "market"
    end,
    write = function(self, on)
        local t = self:ProfileTable("craftOverlay")
        if not t then return false end
        t.basis = on and "market" or "buyout"
        return true
    end,
    reset = function(self)
        local t = self:ProfileTable("craftOverlay")
        if not t then return false end
        t.basis = nil
        return true
    end,
    label = function() return label("CRAFT_OVERLAY_BASIS", "Priced by") end,
    text = function() return label("PREF_CRAFT_MARKET", "By market value") end,
    hint = function()
        return label("PREF_CRAFT_MARKET_HINT",
            "Prices the profession window and the Crafting menu by market value, where an"
            .. " item has one, instead of min buyout.")
    end,
})

-- The best recipes under the profession window's table (CraftOverlay.lua), on the clients
-- whose window draws them: Retail and WoW Forever. It goes with the table, and stands on
-- the table's line. Unset reads on, and Restore defaults clears the cell rather than writing
-- one.
declare({
    id = "craft.best", page = "game", group = "professions", kind = "toggle",
    default = true, needs = "craft.detail", beside = "craft.detail", apply = overlayRepaint,
    offered = function(self) return BBB.FIRST_OPEN == true and overlayOffered(self) end,
    reset = function(self)
        local t = self:ProfileTable("craftOverlay")
        if not t then return false end
        t.best = nil
        return true
    end,
    label = function() return label("CRAFT_OVERLAY_BEST_TITLE", "Best now") end,
    text = function() return label("PREF_CRAFT_BEST", "Best recipes") end,
    hint = function()
        return label("PREF_CRAFT_BEST_HINT",
            "What to craft next and which recipes pay most, under the selected recipe's table.")
    end,
}, cell("craftOverlay", "best"))

-- The panels beside a vendor and the bank (UI/AHDock.lua). Off takes the panel and its
-- tab away; on brings them back at once where that window is open.
-- On Retail and WoW Forever they stand on the Sections tab, with the vendor's minimum profit
-- (UI/Window.lua), so the In game tab holds every tooltip switch; on the Classic manifests on
-- In game. Read once at load.
local PANELS_PAGE = (function()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end)() and "sections" or "game"
local PANELS = {
    merchant = { id = "merchant", section = "merchantdock",
      label = function() return label("PREF_PANEL_VENDOR_LABEL", "Vendor") end,
      text = function() return label("PREF_PANEL_VENDOR", "Show the panel beside a vendor") end,
      children = {
        -- Which of that panel's two tabs it opens on (VendorHistory.lua), where it has them.
        { id = "worthMore", field = "worthMore",
          offered = function(self)
              return sellListClient() and callable(self.VendorDockListsWorthMore)
          end,
          label = function() return label("PREF_PANEL_VENDOR_LIST_LABEL", "Vendor list") end,
          text = function()
              return label("PREF_PANEL_VENDOR_OPEN_WORTH", "Open on Worth more")
          end },
        -- Whether its list to sell offers outgrown soulbound gear (BoundGear.lua): with no choice
        -- stored, on for WoW Forever and off on Retail. On the list switch's line. Where it takes
        -- a row of its own it wears the list switch's label, so the tab's label column is as wide
        -- as it was in every language.
        { id = "boundGear", field = "boundGear", beside = "panel.merchant.worthMore",
          default = function(self) return answers(self, "VendorBoundGearDefault") end,
          read = function(self)
              local t = self:ProfileTable("merchantdock")
              if not t then return nil end
              if t.boundGear == nil then return answers(self, "VendorBoundGearDefault") end
              return t.boundGear == true
          end,
          reset = function(self)
              local t = self:ProfileTable("merchantdock")
              if not t then return false end
              t.boundGear = nil
              return true
          end,
          offered = function(self)
              return sellListClient() and callable(self.BoundGearOffer)
          end,
          label = function() return label("PREF_PANEL_VENDOR_LIST_LABEL", "Vendor list") end,
          text = function() return label("PREF_PANEL_VENDOR_BOUND", "Offer bound gear") end,
          hint = function()
              return label("PREF_PANEL_VENDOR_BOUND_HINT",
                  "Lists soulbound white and green weapons and armor below the item level you"
                  .. " wear in that slot, at vendor price. Never lists gear with a Use effect, gear"
                  .. " in an equipment set, or profession tools.")
          end } } },
    bank = { id = "bank", section = "bankdock",
      label = function() return label("PREF_PANEL_BANK_LABEL", "Bank") end,
      text = function() return label("PREF_PANEL_BANK", "Show the panel beside the bank") end },
}

local function declarePanel(panel)
    local dock = panel.id
    declare({
        id = "panel." .. dock, page = PANELS_PAGE, group = "panels", kind = "toggle",
        default = true, command = panel.command, label = panel.label, text = panel.text,
        offered = function(self)
            local UI = self.UI
            if type(UI) ~= "table" or not callable(UI.DockOffered) then return false end
            return UI.DockOffered(dock) == true and self:ProfileTable(panel.section) ~= nil
        end,
        apply = function(self, on)
            local UI = self.UI
            if type(UI) == "table" and callable(UI.DockSwitched) then UI.DockSwitched(dock, on) end
        end,
    }, cell(panel.section, "enabled"))
    for _, child in ipairs(panel.children or {}) do
        declare({
            id = "panel." .. dock .. "." .. child.id, page = PANELS_PAGE, group = "panels",
            kind = "toggle", default = child.default or false, needs = "panel." .. dock,
            beside = child.beside, read = child.read, reset = child.reset,
            label = child.label, text = child.text, hint = child.hint,
            offered = function(self)
                return self:PreferenceOffered("panel." .. dock) and child.offered(self) == true
            end,
        }, cell(panel.section, child.field, true))
    end
end

declarePanel(PANELS.merchant)

-- Whether what the character still needs (its leveling routes, craft queue and open quests) is
-- kept off every list that sells (Needs.lua, Retail and WoW Forever), on until switched off. On
-- the Vendor panel's line, beside the list to sell's own switches, and offered with it; on a row
-- of its own it wears that list's label and stands with those switches, so it is declared before
-- the Bank panel's. The cell declares no AceDB default, so Restore defaults clears it.
declare({
    id = "leveling.keep", page = PANELS_PAGE, group = "panels", kind = "toggle", default = true,
    beside = "panel.merchant",
    offered = function(self)
        return callable(self.NeedCount) and self:ProfileTable("bags") ~= nil
            and self:PreferenceOffered("panel.merchant")
    end,
    apply = function(self)
        if callable(self.NeedsChanged) then self:NeedsChanged() end
    end,
    reset = function(self)
        local t = self:ProfileTable("bags")
        if not t then return false end
        t.keepLeveling = nil
        return true
    end,
    label = function() return label("PREF_PANEL_VENDOR_LIST_LABEL", "Vendor list") end,
    text = function() return label("PREF_LEVELING_KEEP", "Keep needed items") end,
    hint = function()
        if not callable(BBB.LevelingRouteNeeds) then
            return label("PREF_NEEDS_KEEP_HINT",
                "Only extras are offered for sale, never what your craft queue or quests need.")
        end
        return label("PREF_LEVELING_KEEP_HINT",
            "Only extras are offered for sale, never what your leveling routes, craft queue, quests or crates"
            .. " need.")
    end,
}, cell("bags", "keepLeveling"))

declarePanel(PANELS.bank)

-- The auction house: scanning and sharing. The dock's place registers from UI/Window.lua.

declare({
    id = "autoscan", page = "auction", group = "scan", kind = "toggle",
    command = "/bbb autoscan",
    offered = function(self)
        return callable(self.StartScan) and answers(self, "HasSweepLane")
            and self:ProfileTable("scanner") ~= nil
    end,
    read = function(self)
        local on = self:AutoscanEnabled()
        return on
    end,
    write = function(self, on)
        local sc = self:ProfileTable("scanner")
        if not sc then return false end
        sc.enabled = on and true or false
        return true
    end,
    -- Unset, the install decides (Bridge.lua AutoscanDefault), and putting the default
    -- back clears the player's choice rather than storing one.
    default = function(self) return self:AutoscanDefault() end,
    atDefault = function(self)
        local sc = self:ProfileTable("scanner")
        return sc == nil or sc.enabled == nil
    end,
    reset = function(self)
        local sc = self:ProfileTable("scanner")
        if not sc then return false end
        sc.enabled = nil
        return true
    end,
    label = function() return label("PREF_AUTOSCAN_LABEL", "Automatic scan") end,
    text = function() return label("PREF_AUTOSCAN", "Scan when the auction house opens") end,
    hint = function()
        return label("PREF_AUTOSCAN_HINT",
            "When this is off, the auction house is scanned only when you press Scan now.")
    end,
})

declare({
    id = "pace", page = "auction", group = "scan", kind = "choice", default = "balanced",
    command = "/bbb pace",
    offered = function(self) return answers(self, "ScanPaceOffered") end,
    read = function(self) return self:GetScanPace() end,
    write = function(self, name) return self:SetScanPace(name) == true end,
    choices = function(self)
        local names = self:GetScanPaceNames()
        local words = {
            background = label("PREF_PACE_BACKGROUND", "Background"),
            balanced = label("PREF_PACE_BALANCED", "Balanced"),
            fast = label("PREF_PACE_FAST", "Fast"),
        }
        local choices = {}
        for i, name in ipairs(names) do
            choices[i] = { id = name, text = words[name] or name }
        end
        return choices
    end,
    label = function() return label("PREF_PACE_LABEL", "Scan pace") end,
    -- What the tier in force means, in Scanner.lua's own words.
    hint = function()
        local ok, current = pcall(BBB.GetScanPace, BBB)
        local okOptions, options = pcall(BBB.GetScanPaceOptions, BBB)
        if ok and okOptions and type(options) == "table" then
            for _, option in ipairs(options) do
                if type(option) == "table" and option[1] == current
                    and type(option[2]) == "string" then
                    return option[2]
                end
            end
        end
        return nil
    end,
})

declare({
    id = "peers", page = "auction", group = "share", kind = "toggle", default = true,
    command = "/bbb peers", account = true,
    offered = function(self)
        return self.IN_GAME_PRICE_DELIVERY_ENABLED == true
            and answers(self, "PeerLaneAvailable") and callable(self.SetPeerLaneEnabled)
    end,
    read = function(self) return self:PeerLaneEnabled() end,
    write = function(self, on) return self:SetPeerLaneEnabled(on) == true end,
    label = function() return label("PREF_PEERS_LABEL", "Guild and group") end,
    -- Named by the prices it brings, with whose scan is in use under it, on WoW Forever alone
    -- (PeerPrices.lua PeerLoginOffered); elsewhere the row stands as it did.
    text = function()
        if answers(BBB, "PeerLoginOffered") then
            return label("PREF_PEERS_PRICES", "Prices from your guild's scans")
        end
        return label("PREF_PEERS", "Share auction scans with your guild and group")
    end,
    caption = function()
        return label("PREF_PEERS", "Share auction scans with your guild and group")
    end,
    status = function()
        if not answers(BBB, "PeerLoginOffered") then return nil end
        return BBB:PeerHoldingText()
    end,
    hint = function()
        return label("PREF_PEERS_HINT",
            "Sends your newest scan to guildmates and party or raid members who ask for it, and you"
            .. " can use the scans they share. When this is off, scans are neither sent nor received.")
    end,
})

-- The price the game's own Sell slot takes for a variant of gear (AHSellSlot.lua, WoW
-- Forever only), and its line under the box. Off, the game's own price stays.
declare({
    id = "sell.slot", page = "auction", group = "sell", kind = "toggle", default = true,
    offered = function(self)
        return answers(self, "AHSellSlotOffered") and self:ProfileTable("sellSlot") ~= nil
    end,
    label = function() return label("PREF_SELL_SLOT_LABEL", "Sell price") end,
    text = function()
        return label("PREF_SELL_SLOT", "Price gear at its variant's min buyout")
    end,
    hint = function()
        return label("PREF_SELL_SLOT_HINT",
            "In the auction house's own Sell tab. Also warns when any item's price nets less"
            .. " than a vendor pays. A price you type or pick is kept.")
    end,
}, cell("sellSlot", "price"))

-- A bait listing, a few cheap units far under a price that holds many times as many, is
-- passed when the game's Sell tab and Post next price, and is no undercut of a listing
-- (BaitListing.lua, Retail and WoW Forever). Off, the cheapest listing prices as before.
declare({
    id = "sell.bait", page = "auction", group = "sell", kind = "toggle", default = true,
    offered = function(self)
        return answers(self, "BaitOffered") and self:ProfileTable("bait") ~= nil
    end,
    label = function() return label("PREF_SELL_BAIT_LABEL", "Bait listings") end,
    text = function()
        return label("PREF_SELL_BAIT", "Skip a few units far under the next price")
    end,
    hint = function()
        return label("PREF_SELL_BAIT_HINT",
            "Where the next price holds ten times as many, the Sell tab and Post both price"
            .. " by it. A price you type or pick is kept.")
    end,
}, cell("bait", "skip"))

local BAIT_PERCENTS = { "10", "15", "20", "25", "30", "40", "50" }

declare({
    id = "sell.bait.percent", page = "auction", group = "sell", kind = "choice", default = "20",
    needs = "sell.bait",
    offered = function(self) return self:PreferenceOffered("sell.bait") end,
    read = function(self)
        local t = self:ProfileTable("bait")
        if not t then return nil end
        for _, percent in ipairs(BAIT_PERCENTS) do
            if t.percent == percent then return percent end
        end
        return "20"
    end,
    write = function(self, percent)
        local t = self:ProfileTable("bait")
        if not t then return false end
        t.percent = percent
        return true
    end,
    choices = function()
        local choices = {}
        for i, percent in ipairs(BAIT_PERCENTS) do
            choices[i] = { id = percent, text = percent .. "%" }
        end
        return choices
    end,
    label = function() return label("PREF_SELL_BAIT_PERCENT_LABEL", "How far under") end,
})

-- Whether the item lock has any effect (ItemLock.lua, which reads the cell the same way: the
-- player's own choice, BBB.ITEM_LOCK_DEFAULT where they never made one). Off, every lock is
-- kept and still followed. The switch is the Locked items tab's first row, and every other row
-- of the tab hangs under it.
declare({
    id = "bags.lockEnabled", page = "locks", group = "locks", kind = "toggle",
    default = function(self) return self.ITEM_LOCK_DEFAULT == true end,
    offered = function(self)
        return type(self.ItemLock) == "table" and self:ProfileTable("bags") ~= nil
    end,
    label = function() return label("UI_SETTINGS_ITEM_LOCK", "Locked items") end,
    text = function() return label("PREF_BAGS_LOCK_ENABLED", "Lock items in your bags") end,
    -- On hover: what a lock does, what the bag addon loaded does to it, then whose switch it
    -- is and what off does.
    hint = function()
        local text = label("ITEM_LOCK_MODE_HINT", "They keep their slot after Clean Up. A mouse"
            .. " click won't sell them, and the addon never sells, posts or mails them.")
        if bagAddonsSay("sortMoves") then
            text = text .. " " .. label("ITEM_LOCK_SORT_FOREIGN",
                "Your bag addon's own sort can move them, still locked.")
        end
        if bagAddonsSay("notReached", "lock") then
            text = text .. " " .. label("ITEM_LOCK_HOVER_ONLY",
                "Your bag addon shows the padlock only under the pointer.")
        end
        return text .. "\n"
            .. label("PREF_BAGS_LOCK_ENABLED_HINT", "Applies to all your characters. While off, "
                .. "locked items are treated like any other. Your locks are kept.")
    end,
    -- Restore defaults clears the choice, so the switch follows the shipped default again.
    reset = function(self)
        local t = self:ProfileTable("bags")
        if not t then return false end
        t.lockEnabled = nil
        return true
    end,
}, function(self)
    local t = self:ProfileTable("bags")
    if not t then return nil end
    if type(t.lockEnabled) == "boolean" then return t.lockEnabled end
    return self.ITEM_LOCK_DEFAULT == true
end, function(self, on)
    local t = self:ProfileTable("bags")
    if not t then return false end
    t.lockEnabled = on and true or false
    return true
end)

-- Whether a locked stack goes back to its slot after the game's sort (ItemLockSort.lua,
-- which reads the cell with unset as on). The switch stands under the list of locks on the
-- Locked items tab, whose word names it.
declare({
    id = "bags.lockReturn", page = "locks", group = "locks", kind = "toggle", default = true,
    needs = "bags.lockEnabled",
    offered = function(self)
        return type(self.ItemLock) == "table" and self:ProfileTable("bags") ~= nil
    end,
    label = function() return label("UI_SETTINGS_ITEM_LOCK", "Locked items") end,
    text = function()
        return label("PREF_BAGS_LOCK_RETURN", "Return locked items to their slots after Clean Up")
    end,
}, cell("bags", "lockReturn"))
