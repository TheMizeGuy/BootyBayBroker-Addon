-- AlertSounds.lua — which of the addon's alerts make a sound, on Retail and WoW Forever: one line of
-- Settings, General, Sound with a tick for each, Watch's among them (Preferences.lua declares it and
-- AHWatch.lua plays it). PriceAlerts.lua asks for the sound of an alert the player set on an item's
-- page, SaleNotices.lua for a sale's, each whether or not its note or its chat line is switched on.

local _, BBB = ...

-- Each alert's tick and its key in the kit (UI/Material.lua). None but Watch's, which runs only at the
-- auction house, is the ready check's: anywhere else that one sounds like a queue.
local ALERTS = {
    watch = { tick = "watch.sound", key = "alert" },
    price = { tick = "alerts.sound", key = "alarm" },
    sale = { tick = "sales.sound", key = "sale" },
}
-- Several alerts within this many seconds make one sound.
local MOMENT = 1

local heardAt

local function callable(value) return type(value) == "function" end

--- Play alert `id`'s sound ("watch", "price" or "sale") where its tick and the interface sounds are
--- on. `ticked`: as its box is ticked, whatever sounded a moment ago. Answers whether it was asked for.
function BBB:AlertSound(id, ticked)
    local alert, UI = ALERTS[id], BBB.UI
    if alert == nil or self:Preference(alert.tick) ~= true or type(UI) ~= "table" or not callable(UI.Sound) then
        return false
    end
    local now = tonumber(BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime"))))
    if not ticked and now ~= nil and heardAt ~= nil and now >= heardAt and now - heardAt < MOMENT then
        return false
    end
    if UI.Sound(alert.key) ~= true then return false end
    heardAt = now
    return true
end

-- A tick kept in the profile's `alerts` section, beside the note's own switch and made on the first
-- write: `default` until the player says otherwise, and again once the page's defaults are restored.
local function tick(id, field, default, def)
    def.id, def.page, def.group, def.kind, def.default = id, "general", "sound", "toggle", default
    def.needs = "sound"
    function def.read(self)
        local db = self.db
        local ok, section = pcall(function() return db.profile.alerts end)
        if not ok or (section ~= nil and type(section) ~= "table") then return nil end
        if section == nil or type(section[field]) ~= "boolean" then return self:PreferenceDefault(id) end
        return section[field]
    end
    function def.write(self, on)
        local db = self.db
        return (pcall(function()
            if db.profile.alerts == nil then db.profile.alerts = {} end
            db.profile.alerts[field] = on and true or false
        end))
    end
    function def.reset(self)
        local db = self.db
        return (pcall(function() db.profile.alerts[field] = nil end))
    end
    function def.label() return BBB.LocaleLabel("PREF_GROUP_ALERTS", "Alerts") end
    BBB:RegisterPreference(def)
end

if callable(BBB.RegisterPreference) then
    -- On WoW Forever both stand on the line of Watch's tick, elsewhere the sales' on the prices'.
    local watch = callable(BBB.WatchState) and "watch.sound" or nil
    -- The prices' goes with their note's switch: a player who put the note away hears no alarm.
    tick("alerts.sound", "sound", function(self) return self:Preference("alerts") ~= false end, {
        beside = watch,
        offered = function(self) return self:PreferenceOffered("alerts") end,
        apply = function(self, on, was) if on and was == false then self:AlertSound("price", true) end end,
        text = function() return BBB.LocaleLabel("PREF_ALERTS_LABEL", "Price alerts") end,
        caption = function()
            return BBB.LocaleLabel("PREF_ALERTS_SOUND", "Play a sound when an item reaches an alert you set")
        end,
        hint = function()
            return BBB.LocaleLabel("PREF_ALERTS_SOUND_HINT", "A max price on a list makes no sound.")
        end,
    })
    tick("sales.sound", "sales", false, {
        beside = watch or "alerts.sound",
        offered = function(self) return self:PreferenceOffered("chat.sales") end,
        apply = function(self, on, was) if on and was == false then self:AlertSound("sale", true) end end,
        text = function() return BBB.LocaleLabel("PREF_CHAT_SALES_LABEL", "Sales") end,
        hint = function()
            return BBB.LocaleLabel("PREF_SALES_SOUND_HINT", "Play a sound when one of your auctions sells.")
        end,
    })
end
