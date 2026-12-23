-- What the character collectors share: the character key and record, eviction, the event fan-out,
-- and the `/bbb characters` and `/bbb bmah` printers. Characters are keyed
-- "region/normalizedRealm/name", and a part that cannot be read means no key, never a placeholder.

local _, BBB = ...

-- Every cap here and in the other stores shares one budget: Lua 5.1 loads at most 262,143 constants
-- from a SavedVariables file, and the desktop app bounds the nodes and bytes it parses. Passing any
-- of these loses the whole file. test_savedvars_budget.lua adds them up; change a cap only against
-- that sum.

-- Beyond this the characters captured longest ago go, never the current one.
BBB.CHARACTERS_MAX = BBB.CHARACTERS_MAX or 120

-- Beyond this the oldest snapshot goes.
BBB.BMAH_MAX_KEYS = BBB.BMAH_MAX_KEYS or 200

-- Lines in one chat burst.
BBB.BMAH_STATUS_MAX_LINES = BBB.BMAH_STATUS_MAX_LINES or 10

BBB.CHARACTERS_STATUS_MAX_LINES = BBB.CHARACTERS_STATUS_MAX_LINES or 10

-- Nil, never a placeholder: that would upload as a real character and be shared by every unnamed
-- one.
local function playerName()
    local name = BBB:GetPlayerName()
    if type(name) ~= "string" or name == "" then return nil end
    return name
end

-- The realm name as the game shows it, with its spaces, else the normalized one.
function BBB:GetRealmDisplayName()
    local r = self.GetDisplayRealmName and self:GetDisplayRealmName()
    return r or self:GetRealmName()
end

-- Nil when a part cannot be read. Uses the upload accessors, because the display ones answer
-- placeholders. A caller that also stores the name passes it in: two reads can disagree.
function BBB:GetCharacterKey(region, name)
    region = region or self:GetUploadRegionKey()
    if not region then return nil end
    local realm = self:GetUploadRealmName()
    if not realm then return nil end
    name = name or playerName()
    if not name then return nil end
    return region .. "/" .. realm .. "/" .. name
end

-- Whether the record belongs to a deleted character of the same name: a level never goes down and a
-- class never changes. A missing value on either side proves nothing.
function BBB.CharacterRecordRecreated(entry, level, class)
    if type(entry) ~= "table" then return false end
    local storedLevel = tonumber(entry.level)
    level = tonumber(BBB.PlainValue(level))
    if storedLevel and level and level > 0 and level < storedLevel then return true end
    local storedClass = BBB.PlainValue(entry.class)
    class = BBB.PlainValue(class)
    return type(storedClass) == "string" and storedClass ~= "" and type(class) == "string"
        and class ~= "" and class ~= storedClass
end

-- Creates or updates the current character's record and stamps it. `allowLocalOnly`: also while
-- only gold is kept on this computer; the record then holds identity, gold and time alone.
function BBB:EnsureCharacterEntry(allowLocalOnly)
    local region = self:GetUploadRegionKey()
    -- The WoW Forever ruleset may have been read differently at login. This comes before the
    -- consent check, because no character may be collected in a Hardcore region and a later check
    -- would never run.
    if region and type(self.ConfirmRulesetKey) == "function"
        and not self:ConfirmRulesetKey(region) then
        return nil
    end
    local fullCollection = self:CharacterCollectionAllowed(region)
    local allowed = fullCollection
        or (allowLocalOnly and self:LocalGoldCaptureAllowed(region))
    if not region or not allowed then return nil end
    -- Read once for the key and the field: two reads can disagree, and the desktop app drops a
    -- record with an empty name.
    local name = playerName()
    if not name then return nil end
    local key = self:GetCharacterKey(region, name)
    if not key then return nil end
    local realm = self:GetUploadRealmName()
    -- `GlobalTable`, because AceDB keeps a corrupt value that is not a table, and writing into it
    -- would raise.
    local chars = self:GlobalTable("characters")
    if not chars then return nil end
    local entry = chars[key]
    local generation = self:CollectionGeneration()
    local level = tonumber(BBB.PlainValue(BBB.ClientCall(_G.UnitLevel, "player")))
    -- Only the token is the same in every language.
    local _, _, class = BBB.ClientCallAll(_G.UnitClass, "player")
    class = BBB.PlainValue(class)
    -- Without this a character made again under the same name would inherit the dead one's bank
    -- rows. The whole record goes, and each collector refills its part. One of the same class at
    -- the same or a higher level is not noticed.
    local recreated = BBB.CharacterRecordRecreated(entry, level, class)
    -- A corrupt value under the key is replaced as well.
    if type(entry) ~= "table" or entry.collectionGeneration ~= generation or recreated then
        -- The location record is the dead character's too. Contained, so that a raise does not cost
        -- the capture.
        if recreated and type(self.DropInheritedLocationRecord) == "function" then
            pcall(self.DropInheritedLocationRecord, self, key)
        end
        -- A new generation means another account or a new consent: data captured under the old one
        -- must not be uploaded under it.
        entry = {}
        chars[key] = entry
    end
    entry.region = region
    entry.realm = self:GetRealmDisplayName()
    entry.normalizedRealm = realm
    entry.name = name
    -- Written only when the client answers: nil would erase a known faction, and the desktop app
    -- drops a record without one.
    local faction = self:GetUploadFaction()
    if faction then entry.faction = faction end
    entry.gameVersion = self:GetGameVersion()
    entry.collectionGeneration = generation
    -- The desktop app parses the rows by exact length, so a changed row shape needs a new version
    -- here.
    entry.svSchema = BBB.SV_SCHEMA
    entry.addonVersion = BBB.version

    -- With gold only, everything else is cleared here, because every collector passes through this
    -- function. The mail gold stays.
    if fullCollection then
        if level and level > 0 then entry.level = level end
        if type(class) == "string" then entry.class = class end
    else
        entry.level = nil
        entry.class = nil
        entry.inventory = nil
        entry.auctions = nil
        entry.mail = nil
    end

    -- Nil without a clock; the desktop app skips such a record.
    entry.capturedAt = self:ServerNow()

    self:PruneCharacters(key)
    return entry
end

-- Removes this character's records from the normal WoW Forever key once the client says that the
-- realm is Hardcore. A name is unique in its region across rulesets and no character moves into
-- Hardcore, so both records are this one's.
function BBB:RetractRulesetCharacter()
    if type(self.ForeverRulesetHardcore) ~= "function" or not self:ForeverRulesetHardcore() then
        return
    end
    local region = self:GetUploadRegionKey()
    local base = type(region) == "string" and region:match("^HC%-(%u%u)$") or nil
    if not base then return end
    local key = self:GetCharacterKey(base)
    if not key then return end
    local g = self.db and self.db.global
    if type(g) ~= "table" then return end
    if type(g.characters) == "table" then g.characters[key] = nil end
    if type(g.locations) == "table" then g.locations[key] = nil end
end

-- A stamp that can be sorted: anything unusable is 0, the oldest. A hand-edited file can hold NaN,
-- which breaks a sort, or infinity, which would never be evicted.
local function normalizeStamp(record, field)
    local at = tonumber(type(record) == "table" and record[field])
    if not at or at ~= at or at >= math.huge or at <= -math.huge then return 0 end
    return at
end
BBB.NormalizeStamp = normalizeStamp

-- Drops the oldest entries until `cap` remain, never `keepKey`.
local function evictOldest(map, cap, field, keepKey)
    local n = 0
    for _ in pairs(map) do n = n + 1 end
    while n > cap do
        local oldestKey, oldestAt
        for k, v in pairs(map) do
            if k ~= keepKey then
                local at = normalizeStamp(v, field)
                if not oldestKey or at < oldestAt then
                    oldestKey, oldestAt = k, at
                end
            end
        end
        if not oldestKey then break end
        map[oldestKey] = nil
        n = n - 1
    end
end
BBB.EvictOldest = evictOldest

function BBB:PruneCharacters(keepKey)
    local chars = self:GlobalTable("characters")
    if not chars then return end
    -- `StoredBound`, because a NaN cap would stop eviction.
    evictOldest(chars, BBB.StoredBound(BBB.CHARACTERS_MAX, 120), "capturedAt", keepKey)
end

function BBB:PruneBmahKeys(keepKey)
    local bmah = self:GlobalTable("bmah")
    if not bmah then return end
    evictOldest(bmah, BBB.StoredBound(BBB.BMAH_MAX_KEYS, 200), "scannedAt", keepKey)
end

-- ── AUCTION_HOUSE_SHOW event fan-out ────────────────────────────────────────
--
-- AceEvent keeps one callback per addon and event, so this file holds it and passes the event on to
-- a list of listeners.
BBB._eventListeners = BBB._eventListeners or {}

-- Lower `priority` runs first; equal ones keep their order. On Classic the scanner (0) must reach
-- `CanSendAuctionQuery` before anything else spends the visit's first query.
function BBB:AddEventListener(event, method, priority)
    local list = self._eventListeners[event]
    if not list then
        list = {}
        self._eventListeners[event] = list
        -- Seeded here, so that it comes back after AceAddon's `:Disable()` with every other
        -- listener. 30 puts it after AuctionTab (20).
        if event == "AUCTION_HOUSE_SHOW" then
            list[1] = { method = "OnAuctionHouseModernCue", priority = 30 }
        end
    end
    -- One entry per method. A repeat with another priority moves it, so the order never depends on
    -- which call came first.
    local wanted = tonumber(priority) or 0
    local listed = nil
    for i, listener in ipairs(list) do
        if listener.method == method then
            listed = i
            break
        end
    end
    if listed and list[listed].priority ~= wanted then
        table.remove(list, listed)
        listed = nil
    end
    if not listed then
        local entry = { method = method, priority = wanted }
        local at = #list + 1
        for i = 1, #list do
            if list[i].priority > entry.priority then
                at = i
                break
            end
        end
        table.insert(list, at, entry)
    end
    -- Always registered again: AceAddon's `:Disable()` drops every event but leaves these lists.
    self:RegisterEvent(event, "DispatchEvent")
end

-- One report for each event and method.
BBB._eventListenerFaults = BBB._eventListenerFaults or {}

-- Which events are being passed on, by depth: during a loading screen Core.lua leaves the captures
-- to that event's own listeners.
BBB._eventDispatching = BBB._eventDispatching or {}

-- One pcall each, because AceEvent guards only the whole dispatch: one raise would skip the rest,
-- and `PLAYER_LOGOUT` has no second try.
local function runListeners(self, list, event, ...)
    for _, listener in ipairs(list) do
        local method = listener.method
        local fn = self[method]
        if fn then
            local ok, err = pcall(fn, self, event, ...)
            if not ok then
                local faultKey = event .. "/" .. method
                if BBB.NoteFault then BBB.NoteFault("event", err, faultKey) end
                if not self._eventListenerFaults[faultKey] then
                    self._eventListenerFaults[faultKey] = true
                    self:Print(BBB.FormatLabel("CMD_FAULT_LISTENER",
                        "%s listener %s failed: %s",
                        event, method, tostring(err))
                        .. BBB.LocaleLabel("CMD_FAULT_REPORT",
                            " — please report it at bootybaybroker.com."))
                end
            end
        else
            -- A missing method is reported too, or a flush at logout could silently never run.
            local faultKey = event .. "/" .. method
            if not self._eventListenerFaults[faultKey] then
                self._eventListenerFaults[faultKey] = true
                self:Print(BBB.FormatLabel("CMD_FAULT_LISTENER_MISSING",
                    "%s listener %s is not defined", event, method)
                    .. BBB.LocaleLabel("CMD_FAULT_REPORT",
                        " — please report it at bootybaybroker.com."))
            end
        end
    end
end

function BBB:DispatchEvent(event, ...)
    local list = self._eventListeners and self._eventListeners[event]
    if not list then return end
    local dispatching = BBB._eventDispatching
    dispatching[event] = (dispatching[event] or 0) + 1
    local ok, err = pcall(runListeners, self, list, event, ...)
    dispatching[event] = dispatching[event] - 1
    if not ok then error(err, 0) end
end

function BBB:EventDispatching(event)
    local depth = BBB._eventDispatching[event]
    return type(depth) == "number" and depth > 0
end

-- On a Classic realm with the modern auction house the auction tab stays away, which would look
-- like a broken addon. Said once a session, as a message only.
function BBB:OnAuctionHouseModernCue()
    if self._modernAuctionCueSaid then return end
    -- No scanner is loaded on this client, so there is nothing to say.
    if not self.IsAuctionHouseScannable then return end
    -- Retail never had the old auction window.
    local okVersion, version = pcall(self.GetGameVersion, self)
    if okVersion and version == "retail" then return end
    local ok, scannable = pcall(self.IsAuctionHouseScannable, self)
    if not ok or scannable then return end
    self._modernAuctionCueSaid = true
    local state = (self.NotScannableText and self:NotScannableText())
        or BBB.LocaleLabel("STATUS_NOT_SCANNABLE",
            "This realm's auction house is not scannable by this addon version")
    self:Print(state .. BBB.LocaleLabel("CMD_AH_MODERN_CUE", ". See /bbb status."))
end

-- ── /bbb subcommand status printers ─────────────────────────────────────────

-- Guarded, because AceDB raises on a corrupt `db.global` and AceConsole does not catch a raise in a
-- slash command.
local function globalSection(self, name)
    if not self.GlobalTable then return nil end
    local ok, section = pcall(self.GlobalTable, self, name)
    if ok and type(section) == "table" then return section end
    return nil
end

-- Guarded, because another addon can replace the client's clock functions, and a raise would end
-- the command.
local function ageText(self, at)
    if not self.ScanAgeText then
        return BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
    end
    local ok, text = pcall(self.ScanAgeText, self, at)
    if not ok or type(text) ~= "string" then
        return BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
    end
    return text
end

-- Why bags and auctions are not collected here, or nil when they are. Consent comes first, then
-- what the region allows.
local function payloadLanesClosedText(self)
    if self:CharacterCollectionAllowed() then
        -- Only a build with neither collector gets past this.
        if self.InitInventory or self.InitOwnedAuctions then return nil end
        return BBB.LocaleLabel("CMD_CHAR_NO_PAYLOAD_COLLECTORS",
            "Only gold is collected on this game version.")
    end
    -- An install without the desktop app has nothing to switch on. This is about this list only:
    -- the Dashboard keeps bags and listings either way.
    if self:IsStandalone() then
        return BBB.LocaleLabel("CMD_CHAR_STANDALONE_GOLD",
            "This list keeps each character's gold on this computer; bags and auctions"
            .. " join it only while the desktop app is in use.")
    end
    local region = self:GetUploadRegionKey()
    local localOnly = ""
    if region and not self:IsCharacterUploadSupported(region) then
        -- Every game version uploads in some region, so name the region.
        local localOpen = self:LocalGoldCaptureAllowed(region)
        localOnly = localOpen
            and BBB.LocaleLabel("CMD_CHAR_LOCAL_ONLY_REGION",
                " In this region, only gold is tracked, and it stays on this computer.")
            or BBB.LocaleLabel("CMD_CHAR_LOCAL_SHUT_REGION",
                " In this region, not even gold is tracked while \"Track gold on this computer\""
                .. " is off in the desktop app.")
    end
    -- The player did consent, so do not blame the switch: `CharacterCollectionAllowed` mixes the
    -- region in. Alone, the sentence loses its leading space.
    if localOnly ~= "" and self:CharacterCollectionConsented() then
        return (localOnly:gsub("^%s+", ""))
    end
    -- A desktop app that has written no settings yet is not a switch that is off.
    local closed
    if not self:CollectionPolicyUnwritten() then
        closed = BBB.LocaleLabel("CMD_CHAR_SYNC_OFF",
            "Character sync is off. Enable it in the BootyBayBroker desktop app, then /reload.")
    elseif type(self.AppNotSignedIn) == "function" and self:AppNotSignedIn() then
        closed = self:PolicyUnwrittenText() .. "."
    else
        closed = BBB.LocaleLabel("CMD_CHAR_POLICY_UNWRITTEN",
            "The desktop app has not written its settings to this install yet (an addon manager"
            .. " may have replaced AppData.lua). /reload after the desktop app's next sync.")
    end
    return closed .. localOnly
end

-- How much of a character's listings this record holds, or nil where it is unreadable. The desktop
-- app's `holdings::auction_completeness` follows the same rule. It compares the total with the
-- rows, because dropped rows do not set `truncated`.
function BBB:AuctionCompletenessText(auctions)
    if type(auctions) ~= "table" or type(auctions.entries) ~= "table" then return nil end
    local stored = #auctions.entries
    -- Bounded and whole, because the saved value can be anything and `%d` would print a wrong
    -- count.
    local total = tonumber(auctions.listingsTotal)
    local cap = BBB.StoredBound(BBB.SCAN_SHARE_MAX_COUNT, 1e9)
    local usable = total and total == total and total >= 0 and total <= cap
        and total == math.floor(total)
    if usable and total > stored then
        return BBB.FormatLabel("CMD_CHAR_LISTINGS_OF", "%d of %d listings",
            stored, math.floor(total))
    end
    if auctions.truncated and not usable then
        return BBB.FormatLabel("CMD_CHAR_LISTINGS_AT_LEAST", "%d+ listings", stored)
    end
    if stored == 1 then
        return BBB.FormatLabel("CMD_CHAR_LISTINGS_ONE", "%d listing", stored)
    end
    return BBB.FormatLabel("CMD_CHAR_LISTINGS_MANY", "%d listings", stored)
end

-- Shows the reading's own age: every collector stamps the record's `capturedAt` again.
local function auctionsCell(self, auctions)
    local text = self:AuctionCompletenessText(auctions)
    if text == nil then return "—" end
    if type(auctions.at) ~= "number" then return text end
    return text .. BBB.FormatLabel("CMD_CHAR_AUCTIONS_SEEN", ", seen at the auction house %s",
        ageText(self, auctions.at))
end

function BBB:InventoryCountText(inventory)
    if type(inventory) ~= "table" or type(inventory.items) ~= "table" then return nil end
    local items = #inventory.items
    local text = items == 1
        and BBB.FormatLabel("CMD_CHAR_ITEMS_ONE", "%d item", items)
        or BBB.FormatLabel("CMD_CHAR_ITEMS_MANY", "%d items", items)
    -- A capture cut short does not claim the bank, even if it holds some of it.
    if inventory.includesBank then
        text = text .. BBB.LocaleLabel("CMD_CHAR_ITEMS_BANK", " (+bank)")
    end
    return text
end

-- The mailbox is read only when the player opens one, so it has an age of its own, and a partial
-- reading says so.
function BBB:MailboxCountText(mail)
    if type(mail) ~= "table" or type(mail.items) ~= "table" then return nil end
    local items = #mail.items
    local text = items == 1
        and BBB.FormatLabel("CMD_CHAR_MAIL_ITEMS_ONE", "%d item in the mail", items)
        or BBB.FormatLabel("CMD_CHAR_MAIL_ITEMS_MANY", "%d items in the mail", items)
    if mail.truncated == true then
        text = text .. BBB.LocaleLabel("CMD_CHAR_MAIL_PARTIAL", " (not every mail was read)")
    end
    return text .. BBB.FormatLabel("CMD_CHAR_MAIL_SEEN", ", seen at the mailbox %s",
        ageText(self, mail.at))
end

-- The game writes SavedVariables only on `/reload`, logout and quit, so the desktop app cannot see
-- a new count before that.
function BBB:PrintSyncHint()
    if not self.SyncHintText then return end
    self:Print(self:SyncHintText())
end

local function spelled(value)
    if type(value) ~= "string" or value:match("^%s*$") then return nil end
    return value
end

-- Whether the character's realm is a WoW Forever world, then its side and the words for that side.
local function sideOf(self, key, faction)
    if type(self.CharacterSide) ~= "function" then return false end
    local ok, ruled, side, words = pcall(self.CharacterSide, self, key, faction)
    if not ok then return false end
    return ruled, side, words
end

-- The realm as the game spells it, then the name; the stored key fills a gap. On WoW Forever the
-- name alone, with its side where the list has several: the realm name there means nothing to a
-- player.
local function rosterLabel(self, row, several)
    local entry = row.entry
    local keyRealm, keyName = row.key:match("^[^/]*/(.+)/([^/]+)$")
    local realm = spelled(entry.realm) or spelled(entry.normalizedRealm) or keyRealm
    local name = spelled(entry.name) or keyName
    local ruled, _, words = sideOf(self, row.key, entry.faction)
    if ruled and name then
        return (several and words) and (name .. BBB.JoinSeparator() .. words) or name
    end
    if realm and name then return realm .. "/" .. name end
    return row.key:match("^[^/]*/(.+)$") or row.key
end

-- The other characters, newest capture first, without those the player forgot. No gold: a streaming
-- player shows the chat. Answers whether it printed.
function BBB:PrintCharacterRoster(chars, currentKey)
    if type(chars) ~= "table" then return false end
    local rows, several = {}, false
    local first = select(2, sideOf(self, currentKey, self:GetUploadFaction()))
    for key, entry in pairs(chars) do
        if key ~= currentKey and type(entry) == "table"
            and not (self.CharacterForgotten and self:CharacterForgotten(key)) then
            local side = select(2, sideOf(self, key, entry.faction))
            first = first or side
            several = several or (side ~= nil and side ~= first)
            rows[#rows + 1] = {
                key = tostring(key),
                at = normalizeStamp(entry, "capturedAt"),
                entry = entry,
            }
        end
    end
    if #rows == 0 then return false end
    table.sort(rows, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return a.key < b.key
    end)
    -- A NaN limit prints every row on one Lua build and none on another, hence `StoredBound`.
    local shown = math.max(0, math.min(#rows,
        math.floor(BBB.StoredBound(BBB.CHARACTERS_STATUS_MAX_LINES, 10))))
    for i = 1, shown do
        local row = rows[i]
        local cells = { rosterLabel(self, row, several) }
        -- A dash, because a nil cell would drop the column.
        cells[#cells + 1] = self:InventoryCountText(row.entry.inventory) or "—"
        local mailCell = self:MailboxCountText(row.entry.mail)
        if mailCell then cells[#cells + 1] = mailCell end
        cells[#cells + 1] = auctionsCell(self, row.entry.auctions)
        -- 0 becomes nil ("never"): a client without a clock leaves no stamp.
        cells[#cells + 1] = ageText(self, row.at ~= 0 and row.at or nil)
        self:Print("  " .. table.concat(cells, BBB.JoinSeparator()))
    end
    if #rows > shown then
        local rest = #rows - shown
        -- The indent stays outside the text, because translation tools strip it.
        self:Print("  " .. (rest == 1
            and BBB.FormatLabel("CMD_CHAR_MORE_ONE", "… and %d more character", rest)
            or BBB.FormatLabel("CMD_CHAR_MORE_MANY", "… and %d more characters", rest)))
    end
    return true
end

function BBB:PrintCharacterStatus()
    -- The auction panel shows the same text.
    local chars = globalSection(self, "characters") or {}
    local n = 0
    for _ in pairs(chars) do n = n + 1 end
    self:Print((self.CharacterSummaryText and self:CharacterSummaryText())
        or BBB.FormatLabel("STATUS_CHARACTERS_TRACKED", "characters tracked: %d", n))
    local key = self:GetCharacterKey()
    local me = key and type(chars[key]) == "table" and chars[key] or nil
    if me then
        -- Each part is checked down to its own table: a raise would escape the slash command.
        local inv = self:InventoryCountText(me.inventory) or "—"
        local auc = auctionsCell(self, me.auctions)
        -- Gold.lua and Inventory.lua keep an old value over a suspicious read, so the record can be
        -- hours old.
        local age = ageText(self, me.capturedAt)
        self:Print("  " .. BBB.FormatLabel("CMD_CHAR_THIS_CHARACTER",
            "this character: inventory %s · auctions %s · updated %s", inv, auc, age))
        -- Mail has its own line and age, so that nobody takes the inventory count for everything.
        local mail = self:MailboxCountText(me.mail)
        if mail then
            self:Print("  " .. mail)
        elseif self.CharacterCollectionAllowed
            and self:CharacterCollectionAllowed(self:GetUploadRegionKey()) then
            self:Print("  " .. BBB.LocaleLabel("CMD_CHAR_MAIL_UNREAD",
                "The mail is not counted yet. Open a mailbox on this character to count it."))
        end
        local closed = payloadLanesClosedText(self)
        if closed then self:Print("  " .. closed) end
        -- "none" is what OwnedAuctions.lua recorded at startup; nil means that it never ran.
        if self._ownedApi == "none" then
            self:Print("  " .. BBB.LocaleLabel("CMD_CHAR_NO_OWNED_API",
                "The game does not report your auctions here. They are not captured."))
        end
        self:PrintCharacterRoster(chars, key)
        self:PrintSyncHint()
        return
    end
    -- No record for this character: name what is really closed, region and realm first. The game
    -- version is never the reason, because gold is kept on every one.
    local region = self:GetUploadRegionKey()
    local rulesetUnreadable = not region
        and type(self.ForeverRulesetUnreadable) == "function" and self:ForeverRulesetUnreadable()
    if rulesetUnreadable then
        self:Print(BBB.LocaleLabel("STATUS_COLLECTION_FOREVER_RULESET_UNREADABLE",
            "Collection is off because the game does not say whether this WoW Forever realm"
            .. " is hardcore") .. ".")
    elseif not region then
        self:Print(BBB.LocaleLabel("CMD_CHAR_REGION_UNKNOWN",
            "Couldn't tell this realm's region, so no character data can be collected."))
    elseif not self:GetUploadRealmName() then
        self:Print(BBB.LocaleLabel("CMD_CHAR_REALM_UNKNOWN",
            "Couldn't tell which realm this is, so no character data can be collected."))
    elseif not (self:CharacterCollectionAllowed(region) or self:LocalGoldCaptureAllowed(region)) then
        self:Print(payloadLanesClosedText(self))
    else
        if self.InitInventory and self:CharacterCollectionAllowed(region) then
            self:Print(BBB.LocaleLabel("CMD_CHAR_EMPTY_FULL",
                "Nothing recorded for this character yet. Recording starts when"
                .. " your gold or bags change."))
        else
            self:Print(BBB.LocaleLabel("CMD_CHAR_EMPTY_GOLD",
                "Nothing recorded for this character yet. Recording starts"
                .. " when your gold changes."))
        end
    end
    if self:PrintCharacterRoster(chars, key) then self:PrintSyncHint() end
end

function BBB:PrintBmahStatus()
    -- BlackMarket.lua loads only on game versions with a Black Market.
    if not self.InitBlackMarket then
        self:Print(BBB.LocaleLabel("CMD_BMAH_NO_VERSION",
            "The Black Market auction house does not exist on this game version."))
        return
    end
    local bmah = globalSection(self, "bmah") or {}
    local n = 0
    for _ in pairs(bmah) do n = n + 1 end
    if n == 0 then
        -- Capture needs the region and the player's consent as well: name the one that is missing,
        -- the region first.
        if not self:GetUploadRegionKey() then
            self:Print(BBB.LocaleLabel("CMD_BMAH_REGION_UNKNOWN",
                "Couldn't tell this realm's region, so no Black Market data can be collected."))
        elseif not self:IsBmahUploadSupported() then
            self:Print(BBB.LocaleLabel("CMD_BMAH_REGION_CLOSED",
                "The Black Market is not collected for this realm's region."))
        elseif not self:MarketCollectionConsented() and self:IsStandalone() then
            self:Print(BBB.LocaleLabel("CMD_BMAH_STANDALONE",
                "Black Market data is recorded only when the desktop app is in use, and"
                .. " this install runs without it."))
        elseif not self:MarketCollectionConsented() and self:CollectionPolicyUnwritten() then
            self:Print(self:PolicyUnwrittenText() .. ".")
        elseif not self:MarketCollectionConsented() then
            -- The shared text has no full stop of its own.
            self:Print(BBB.LocaleLabel("STATUS_SCAN_SHARING_OFF",
                "Auction scans are not collected; open the BootyBayBroker"
                .. " desktop app and follow its prompts, then /reload") .. ".")
        else
            self:Print(BBB.LocaleLabel("CMD_BMAH_EMPTY",
                "No Black Market data captured yet. Visit the Black Market auctioneer."))
        end
        return
    end
    self:Print(BBB.FormatLabel("CMD_BMAH_SNAPSHOTS", "Black Market snapshots: %d", n))
    local rows = {}
    for key, snap in pairs(bmah) do
        local listings = type(snap) == "table" and type(snap.listings) == "table"
            and #snap.listings or nil
        rows[#rows + 1] = {
            key = tostring(key),
            listings = listings,
            at = normalizeStamp(snap, "scannedAt"),
        }
    end
    table.sort(rows, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return a.key < b.key
    end)
    local shown = math.max(0, math.min(#rows,
        math.floor(BBB.StoredBound(BBB.BMAH_STATUS_MAX_LINES, 10))))
    -- Marks the realm the player is on, so that another realm's snapshot is not taken for this
    -- one's. The key must match the one BlackMarket.lua writes.
    local here = nil
    local region, realm = self:GetUploadRegionKey(), self:GetUploadRealmName()
    if region and realm then here = region .. "/" .. realm end
    -- The snapshot may still be under the realm's display name until the next visit moves it
    -- (`migrateLegacyRealmKey` in BlackMarket.lua). A moved record wins, so only one row is marked.
    local hereLegacy = nil
    if here and not bmah[here] then
        local display = self:GetRealmDisplayName()
        if display and display ~= realm then hereLegacy = region .. "/" .. display end
    end
    local marked = false
    for i = 1, shown do
        local row = rows[i]
        local label = row.key
        if here and (row.key == here or row.key == hereLegacy) then
            marked = true
            label = label .. BBB.LocaleLabel("CMD_BMAH_THIS_REALM", " (this realm)")
        end
        -- A corrupt snapshot reads "unreadable", never 0.
        local listings = row.listings
            and (row.listings == 1
                and BBB.FormatLabel("CMD_BMAH_LISTINGS_ONE", "%d listing", row.listings)
                or BBB.FormatLabel("CMD_BMAH_LISTINGS_MANY", "%d listings", row.listings))
            or BBB.LocaleLabel("CMD_BMAH_UNREADABLE", "unreadable")
        -- An empty market replaces a stocked snapshot only after two separate empty reads and an
        -- hour, so an old count is normal here. 0 reads as "unknown".
        local age = ageText(self, row.at)
        self:Print("  " .. BBB.FormatLabel("CMD_BMAH_ROW", "%s · %s · %s",
            label, listings, age))
    end
    if #rows > shown then
        local rest = #rows - shown
        self:Print("  " .. (rest == 1
            and BBB.FormatLabel("CMD_BMAH_MORE_ONE", "… and %d more market", rest)
            or BBB.FormatLabel("CMD_BMAH_MORE_MANY", "… and %d more markets", rest)))
    end
    -- Nothing stored for this realm, which is not the same as a row left out by the limit.
    if here and not marked and not bmah[here]
        and not (hereLegacy and bmah[hereLegacy]) then
        self:Print("  " .. BBB.LocaleLabel("CMD_BMAH_NOT_HERE",
            "Nothing stored for this realm's Black Market yet."))
    end
    self:PrintSyncHint()
end
