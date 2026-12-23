-- Collectors.lua — shared helpers for the character-data collectors: the character key
-- and identity upsert every collector writes through, the shared stamp and eviction
-- rules, the AUCTION_HOUSE_SHOW event fan-out, and the /bbb characters and /bbb bmah
-- printers. Loaded in every TOC; the gating lives in the predicates it calls.
--
-- Character records land in db.global.characters keyed
-- "<regionToken>/<normalizedRealm>/<charName>"; every part is fail-closed and never a
-- display placeholder. BMAH snapshots land in db.global.bmah.

local _, BBB = ...

-- AGGREGATE BUDGET. Every cap here and in the sibling stores shares three all-or-nothing
-- ceilings on what the addon leaves on disk: PUC 5.1's 262,143-slot constant table per
-- SavedVariables file, the helper parser's node budget, and the file's bytes.
-- test_savedvars_budget.lua bills all three; docs/addon-design.md decision 19 says why.
-- Treat the caps as ONE budget and change any of them against the sum.

-- Distinct characters retained in db.global.characters; beyond the cap the
-- least-recently-captured alts are pruned, never the current character.
BBB.CHARACTERS_MAX = BBB.CHARACTERS_MAX or 120

-- Distinct market keys retained in db.global.bmah, pruned oldest snapshot first.
BBB.BMAH_MAX_KEYS = BBB.BMAH_MAX_KEYS or 200

-- Market lines /bbb bmah prints before it summarises the rest: a bound on one chat
-- burst, not a storage cap.
BBB.BMAH_STATUS_MAX_LINES = BBB.BMAH_STATUS_MAX_LINES or 10

-- The same bound for /bbb characters.
BBB.CHARACTERS_STATUS_MAX_LINES = BBB.CHARACTERS_STATUS_MAX_LINES or 10

-- Fail-closed: a key ending in a placeholder name would upload as a real character and
-- make every unnameable character share one RAM-state owner key.
local function playerName()
    local name = BBB:GetPlayerName()
    if type(name) ~= "string" or name == "" then return nil end
    return name
end

-- Display realm name (with spaces), falling back to the normalized spelling. Composes
-- over Constants.lua's hardened GetDisplayRealmName rather than reading the global.
function BBB:GetRealmDisplayName()
    local r = self.GetDisplayRealmName and self:GetDisplayRealmName()
    return r or self:GetRealmName()
end

-- "<regionToken>/<normalizedRealm>/<charName>", or nil when any part is unresolved. The
-- parts come from GetUploadRegionKey and GetUploadRealmName, never their display twins,
-- whose placeholders must not authorize a capture. `name` is a pre-resolved name for a
-- caller that also stores it: two reads can disagree, and the helper drops a record whose
-- name is empty.
function BBB:GetCharacterKey(region, name)
    region = region or self:GetUploadRegionKey()
    if not region then return nil end
    local realm = self:GetUploadRealmName()
    if not realm then return nil end
    name = name or playerName()
    if not name then return nil end
    return region .. "/" .. realm .. "/" .. name
end

-- Whether a stored record belongs to a character deleted and recreated under the same
-- name: its stored level is above the live `level`, as WoW has no de-levelling, or its
-- stored class token is not the live `class`, as no class changes. Shared so
-- Locations.lua applies the same test. Each half is inert where either side is absent.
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

-- Upsert the identity block for the current character, stamp capturedAt, and return the
-- entry for the collector's own fields. `allowLocalOnly` (Gold.lua, Mail.lua) creates it
-- under the local-only gold tier too, as a minimal row: identity, gold and timestamp.
function BBB:EnsureCharacterEntry(allowLocalOnly)
    local region = self:GetUploadRegionKey()
    -- The WoW Forever ruleset re-check (Bridge.lua ConfirmRulesetKey) catches a session
    -- keyed under an earlier reading. It runs ahead of the consent gate because a
    -- Hardcore region opens no character lane, so a later check would never see the flip.
    if region and type(self.ConfirmRulesetKey) == "function"
        and not self:ConfirmRulesetKey(region) then
        return nil
    end
    local fullCollection = self:CharacterCollectionAllowed(region)
    local allowed = fullCollection
        or (allowLocalOnly and self:LocalGoldCaptureAllowed(region))
    if not region or not allowed then return nil end
    -- The name is read ONCE for both the key and the stored field: two reads can
    -- disagree, and the helper drops a keyed record whose name is empty.
    local name = playerName()
    if not name then return nil end
    local key = self:GetCharacterKey(region, name)
    if not key then return nil end
    local realm = self:GetUploadRealmName()
    -- GlobalTable rather than `or {}`: AceDB leaves a truthy non-table scalar in place,
    -- and a write into it would throw inside a handler that swallows the error.
    local chars = self:GlobalTable("characters")
    if not chars then return nil end
    local entry = chars[key]
    local generation = self:CollectionGeneration()
    -- Read once, before the replace decision, and reused by the stamps below.
    local level = tonumber(BBB.PlainValue(BBB.ClientCall(_G.UnitLevel, "player")))
    -- UnitClass answers (localized, token, id); only the token is portable.
    local _, _, class = BBB.ClientCallAll(_G.UnitClass, "player")
    class = BBB.PlainValue(class)
    -- A character deleted and RECREATED under the same name lands on the dead one's record
    -- and would inherit its bank rows (seedBankCacheFromStored keys only on
    -- `includesBank`). A level that went down or another class proves a different
    -- character without storing an account-linked id. The reset replaces the WHOLE record
    -- on purpose: every field belongs to the dead character, and each collector refills its
    -- own. A level squish would trip it; a recreation of the same class at the dead one's
    -- level or above is not caught.
    local recreated = BBB.CharacterRecordRecreated(entry, level, class)
    -- A truthy scalar under the key is healed too: indexing it would throw.
    if type(entry) ~= "table" or entry.collectionGeneration ~= generation or recreated then
        -- The location record under this key is the dead character's too, and a login
        -- sweep carries it forward without a live read. Contained: a raise here would
        -- cost the capture.
        if recreated and type(self.DropInheritedLocationRecord) == "function" then
            pcall(self.DropInheritedLocationRecord, self, key)
        end
        -- A generation is the helper's account/consent boundary: replace the record so
        -- fields captured under an older grant cannot be relabelled and uploaded.
        entry = {}
        chars[key] = entry
    end
    entry.region = region
    entry.realm = self:GetRealmDisplayName()
    entry.normalizedRealm = realm
    entry.name = name
    -- The upload accessor answers nil where the key accessor says "Neutral". Written only
    -- when the client answered: assigning nil would delete a faction the record already
    -- has, and the helper drops a record with no faction.
    local faction = self:GetUploadFaction()
    if faction then entry.faction = faction end
    entry.gameVersion = self:GetGameVersion()
    entry.collectionGeneration = generation
    -- On-disk shape version: the tuples inside are read by an exact-length parser, so
    -- without it an arity change would drop every row silently.
    entry.svSchema = BBB.SV_SCHEMA
    -- The addon build, stamped under both tiers like gameVersion.
    entry.addonVersion = BBB.version

    -- Level, class and the inventory, auction and mail-item payloads are full-collection
    -- fields, cleared here under the local-only tier: this is the one funnel every
    -- collector goes through, so the minimal row is minimal whether or not Core's startup
    -- policy pass ran. The mail-gold trio stays: mail gold is gold.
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

    -- nil, never 0 or the previous stamp, when the clock cannot answer: the helper skips
    -- a record whose capturedAt is not positive.
    entry.capturedAt = self:ServerNow()

    self:PruneCharacters(key)
    return entry
end

-- Withdraw this character's `characters` and `locations` records under the NORMAL WoW
-- Forever key once the client positively reports Hardcore. The whole record is this
-- character's: a Forever name is unique in its region across rulesets and a character
-- never moves INTO Hardcore. For Core's ResetRulesetIdentity.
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

-- A record's stamp as an ORDERABLE number, every non-finite value read as 0 (oldest). A
-- hand-edited file can hold `0/0` or `1/0`, which tonumber returns as is: NaN compares
-- false both ways (a non-transitive sort comparator) and an infinity would pin its slot
-- against eviction. Shared so the pruners, the printers and the scan and realm stores
-- order an undatable record the same way.
local function normalizeStamp(record, field)
    local at = tonumber(type(record) == "table" and record[field])
    if not at or at ~= at or at >= math.huge or at <= -math.huge then return 0 end
    return at
end
BBB.NormalizeStamp = normalizeStamp

-- Evict `map`'s entries oldest first, by `field` read through normalizeStamp, until at
-- most `cap` remain, and NEVER `keepKey`: the entry just written is the one about to be
-- read. Stops early when only `keepKey` is left.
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

-- Bound db.global.characters to BBB.CHARACTERS_MAX, never evicting the current character.
function BBB:PruneCharacters(keepKey)
    local chars = self:GlobalTable("characters")
    if not chars then return end
    -- Through StoredBound: `n > nan` is false, so a NaN cap would stop eviction.
    evictOldest(chars, BBB.StoredBound(BBB.CHARACTERS_MAX, 120), "capturedAt", keepKey)
end

-- Bound db.global.bmah to BBB.BMAH_MAX_KEYS, never evicting the key just written.
function BBB:PruneBmahKeys(keepKey)
    local bmah = self:GlobalTable("bmah")
    if not bmah then return end
    evictOldest(bmah, BBB.StoredBound(BBB.BMAH_MAX_KEYS, 200), "scannedAt", keepKey)
end

-- ── AUCTION_HOUSE_SHOW event fan-out ────────────────────────────────────────
-- AceEvent stores one callback per (addon, event), and several modules need the same
-- events, so Collectors owns the AceEvent registration and dispatches to a listener list.
BBB._eventListeners = BBB._eventListeners or {}

-- `priority` (default 0) makes dispatch order contractual: lower runs first, equal
-- priorities keep registration order. On a Classic auction-house visit the scanner must
-- reach CanSendAuctionQuery before anything spends the visit's first query slot, so
-- OwnedAuctions registers at 10.
function BBB:AddEventListener(event, method, priority)
    local list = self._eventListeners[event]
    if not list then
        list = {}
        self._eventListeners[event] = list
        -- The modern-auction-house cue is seeded when the list is created, so every
        -- AddEventListener call re-asserts its registration (a registration made once at
        -- file load would not survive AceAddon's :Disable()). Priority 30 runs it after
        -- AuctionTab's 20. It says nothing on Retail or where no scanner is loaded.
        if event == "AUCTION_HOUSE_SHOW" then
            list[1] = { method = "OnAuctionHouseModernCue", priority = 30 }
        end
    end
    -- Deduped by method, so a repeated Init* cannot run a handler twice per event. A
    -- repeat with a DIFFERENT priority is a remove and a fresh sorted insert, so order
    -- never depends on which call site ran first.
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
    -- Re-asserted unconditionally: AceAddon's :Disable() unregisters every event while
    -- these lists survive, so a cached "already registered" would leave the whole
    -- fan-out dead after an enable cycle. AceEvent stores one callback per event, so a
    -- repeat registration is idempotent.
    self:RegisterEvent(event, "DispatchEvent")
end

-- One report per (event, method), not one per dispatch.
BBB._eventListenerFaults = BBB._eventListenerFaults or {}

-- The events whose fan-out is running, by depth: Core.lua's realm edge leaves a loading
-- screen's captures to that screen's own listeners.
BBB._eventDispatching = BBB._eventDispatching or {}

-- Each listener runs in its own pcall: AceEvent's safecall wraps only the outer
-- dispatch, so one throw would skip every later listener, which on PLAYER_LOGOUT has no
-- retry.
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
            -- A listener name the addon does not define is reported like a throw, or a
            -- logout flush would silently never run.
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

-- Whether `event`'s fan-out is running now.
function BBB:EventDispatching(event)
    local depth = BBB._eventDispatching[event]
    return type(depth) == "number" and depth > 0
end

-- A Classic realm running the MODERN auction house, said once per session: AuctionTab
-- stands down there (no legacy AuctionFrame), and silence would read as a broken addon.
-- A message only; it attaches to no frame and touches no scanner.
function BBB:OnAuctionHouseModernCue()
    if self._modernAuctionCueSaid then return end
    -- No scanner predicate means this client loaded no scanner: nothing to say.
    if not self.IsAuctionHouseScannable then return end
    -- Retail's house is modern by design and has no legacy panel to miss; a shut scan
    -- there is /bbb status's and the Scan tab's to say.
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

-- An account section, or nil when this client cannot read one. pcall'd because AceDB
-- raises while evaluating a corrupt `db.global`, and AceConsole does not wrap a slash
-- handler: an unguarded read would print nothing on the install that most needs a
-- diagnostic.
local function globalSection(self, name)
    if not self.GlobalTable then return nil end
    local ok, section = pcall(self.GlobalTable, self, name)
    if ok and type(section) == "table" then return section end
    return nil
end

-- One age cell, through Core's ScanAgeText, pcall'd: its ladder reads the client clock,
-- whose globals another addon can replace, and a raise would end the slash handler
-- mid-command. A non-string answer reads as "unknown" too.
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

-- Why the inventory and owned-auction lanes are not collected on this client, or nil
-- when they are. Consent first, capability as the qualifier, the order the no-record
-- ladder below uses.
local function payloadLanesClosedText(self)
    if self:CharacterCollectionAllowed() then
        -- Consent and capability are open, so only a build that loaded neither
        -- collector reaches this.
        if self.InitInventory or self.InitOwnedAuctions then return nil end
        return BBB.LocaleLabel("CMD_CHAR_NO_PAYLOAD_COLLECTORS",
            "Only gold is collected on this game version.")
    end
    -- A standalone install (Bridge.lua IsStandalone) is waiting for nothing and has no
    -- switch to turn on, so the sentence asks for nothing. It scopes this list only: the
    -- Dashboard keeps each character's bags and listings on this computer either way.
    if self:IsStandalone() then
        return BBB.LocaleLabel("CMD_CHAR_STANDALONE_GOLD",
            "This list keeps each character's gold on this computer; bags and auctions"
            .. " join it only while the desktop app is in use.")
    end
    local region = self:GetUploadRegionKey()
    local localOnly = ""
    if region and not self:IsCharacterUploadSupported(region) then
        -- Capability is version x REGION, and every game version a manifest loads
        -- uploads in some region, so the region is the axis to name. Whether gold is
        -- still kept locally is LocalGoldCaptureAllowed's answer, which a helper that
        -- never wrote `localGoldCaptureEnabled` reads as off.
        local localOpen = self:LocalGoldCaptureAllowed(region)
        localOnly = localOpen
            and BBB.LocaleLabel("CMD_CHAR_LOCAL_ONLY_REGION",
                " In this region, only gold is tracked, and it stays on this computer.")
            or BBB.LocaleLabel("CMD_CHAR_LOCAL_SHUT_REGION",
                " In this region, not even gold is tracked while \"Track gold on this computer\""
                .. " is off in the desktop app.")
    end
    -- Rung 1: capability closed over a consent the player GRANTED. Read through the raw
    -- consent bit: CharacterCollectionAllowed folds capability in, so it would blame a
    -- switch the player turned on. Standing alone the qualifier loses its leading space.
    if localOnly ~= "" and self:CharacterCollectionConsented() then
        return (localOnly:gsub("^%s+", ""))
    end
    -- Rungs 2 and 3: a missing policy (an overwritten AppData.lua, or a desktop app never
    -- signed in, which waits on its sign-in) is told apart from a switch that is off. The
    -- capability qualifier rides either.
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

-- How much of a character's own auction ledger this record represents, or nil for an
-- unreadable payload. Shared by /bbb characters, the alt roster and the auction panel,
-- and the rule the desktop applies to the same record (`holdings::auction_completeness`).
-- Keyed on the SHORTFALL (`listingsTotal > stored`), not on `truncated`: every row-drop
-- path leaves `truncated` false while the total still counts the row. "At least" only
-- when no usable total exists, since both readers set `truncated` at exactly the cap.
function BBB:AuctionCompletenessText(auctions)
    if type(auctions) ~= "table" or type(auctions.entries) ~= "table" then return nil end
    local stored = #auctions.entries
    -- Off disk, so bounded and integral: %d saturates a 1e300 and truncates a 7.5 into a
    -- confident wrong count.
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

-- The auctions cell of /bbb characters and its roster, with the reading's own age: the
-- record's capturedAt is re-stamped by every collector, so it dates nothing here.
local function auctionsCell(self, auctions)
    local text = self:AuctionCompletenessText(auctions)
    if text == nil then return "—" end
    if type(auctions.at) ~= "number" then return text end
    return text .. BBB.FormatLabel("CMD_CHAR_AUCTIONS_SEEN", ", seen at the auction house %s",
        ageText(self, auctions.at))
end

-- The stored inventory count, or nil for an unreadable payload. Singular at one, like
-- the auctions cell on the same line.
function BBB:InventoryCountText(inventory)
    if type(inventory) ~= "table" or type(inventory.items) ~= "table" then return nil end
    local items = #inventory.items
    local text = items == 1
        and BBB.FormatLabel("CMD_CHAR_ITEMS_ONE", "%d item", items)
        or BBB.FormatLabel("CMD_CHAR_ITEMS_MANY", "%d items", items)
    -- Tracks the COVERAGE claim: a capture INVENTORY_MAX_ITEMS cut short withholds
    -- includesBank even over rows that hold some bank stock, so this understates rather
    -- than overstates.
    if inventory.includesBank then
        text = text .. BBB.LocaleLabel("CMD_CHAR_ITEMS_BANK", " (+bank)")
    end
    return text
end

-- The mailbox's item reading (Mail.lua's `entry.mail`) as one cell with its age, or nil.
-- A mailbox is read only when the player opens one, so its count is often days older
-- than the record; a reading that missed mails says so, since it is then a floor.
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

-- WoW flushes SavedVariables only on /reload, logout and quit, so a count just printed
-- is not on disk yet and the desktop app cannot see it.
function BBB:PrintSyncHint()
    if not self.SyncHintText then return end
    self:Print(self:SyncHintText())
end

-- A record's own string field, or nil for an absent, non-string or blank one.
local function spelled(value)
    if type(value) ~= "string" or value:match("^%s*$") then return nil end
    return value
end

-- Where a stored character stands (OwnCharacters.lua, Retail and WoW Forever): whether its
-- realm is a WoW Forever world, its side and the side's words.
local function sideOf(self, key, faction)
    if type(self.CharacterSide) ~= "function" then return false end
    local ok, ruled, side, words = pcall(self.CharacterSide, self, key, faction)
    if not ok then return false end
    return ruled, side, words
end

-- A roster row's label: the realm as the game spells it ("Area 52"), then the character's
-- name, each from the record, falling back to the stored key's own segments (the key carries
-- the space-stripped realm). The region prefix is the same on every row, so it is left out. On
-- WoW Forever the name alone, with its side where the roster spans more than one (`several`):
-- the inner realm name tells a player nothing.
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

-- The other characters, newest capture first, bounded to a chat burst with a "… and N
-- more" tail and a key tiebreak, the shape /bbb bmah uses. Counts and ages only, no
-- gold: chat is what a streaming player has on camera. A character the player forgot is not
-- among them. Answers whether it printed.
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
    -- max(0, …) so a negative cap prints nothing. The cap comes through StoredBound
    -- because a NaN behaves differently on PUC-Rio, which then printed every row.
    local shown = math.max(0, math.min(#rows,
        math.floor(BBB.StoredBound(BBB.CHARACTERS_STATUS_MAX_LINES, 10))))
    for i = 1, shown do
        local row = rows[i]
        local cells = { rosterLabel(self, row, several) }
        -- Spelled, not omitted: a nil cell would drop the column on a gold-only alt.
        cells[#cells + 1] = self:InventoryCountText(row.entry.inventory) or "—"
        local mailCell = self:MailboxCountText(row.entry.mail)
        if mailCell then cells[#cells + 1] = mailCell end
        cells[#cells + 1] = auctionsCell(self, row.entry.auctions)
        -- 0 folds back to nil ("never") here, unlike the BMAH printer: a character record
        -- legitimately has no capturedAt when the client publishes no clock.
        cells[#cells + 1] = ageText(self, row.at ~= 0 and row.at or nil)
        self:Print("  " .. table.concat(cells, BBB.JoinSeparator()))
    end
    if #rows > shown then
        local rest = #rows - shown
        -- The indent stays outside the translated value: translators' tooling strips it.
        self:Print("  " .. (rest == 1
            and BBB.FormatLabel("CMD_CHAR_MORE_ONE", "… and %d more character", rest)
            or BBB.FormatLabel("CMD_CHAR_MORE_MANY", "… and %d more characters", rest)))
    end
    return true
end

function BBB:PrintCharacterStatus()
    -- Core's CharacterSummaryText, the cell the auction panel renders too, so one state
    -- has one spelling; the fallback renders the same locale key.
    local chars = globalSection(self, "characters") or {}
    local n = 0
    for _ in pairs(chars) do n = n + 1 end
    self:Print((self.CharacterSummaryText and self:CharacterSummaryText())
        or BBB.FormatLabel("STATUS_CHARACTERS_TRACKED", "characters tracked: %d", n))
    local key = self:GetCharacterKey()
    local me = key and type(chars[key]) == "table" and chars[key] or nil
    if me then
        -- Each payload is type-guarded to its own depth: `#` on a scalar would throw out
        -- of a slash handler AceConsole does not wrap.
        local inv = self:InventoryCountText(me.inventory) or "—"
        local auc = auctionsCell(self, me.auctions)
        -- The age is owed: Gold.lua and Inventory.lua keep a stale value rather than trust
        -- a suspicious read, so the cell can be hours old. Handed over raw, so the ladder
        -- applies its own rules to it.
        local age = ageText(self, me.capturedAt)
        self:Print("  " .. BBB.FormatLabel("CMD_CHAR_THIS_CHARACTER",
            "this character: inventory %s · auctions %s · updated %s", inv, auc, age))
        -- The mailbox on its own line with its own age, and "not counted yet" while the
        -- inventory lane is open, so the inventory cell is not read as the whole of it.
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
        -- Keyed on the state OwnedAuctions recorded at Init rather than a second probe;
        -- nil means the collector never ran, which is not a client defect.
        if self._ownedApi == "none" then
            self:Print("  " .. BBB.LocaleLabel("CMD_CHAR_NO_OWNED_API",
                "The game does not report your auctions here. They are not captured."))
        end
        self:PrintCharacterRoster(chars, key)
        self:PrintSyncHint()
        return
    end
    -- No row for this character: name the axis that is actually closed, probing the same
    -- predicates the collectors do. Identity first. The local gold lane is
    -- flavor-agnostic, so once region and realm resolve the game version is never the
    -- answer; upload capability rides the consent sentence as its qualifier.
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
        -- Bag changes record only where Inventory.lua loaded and full collection is on.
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
    -- The alts on this path too; the sync hint only when there is something stored.
    if self:PrintCharacterRoster(chars, key) then self:PrintSyncHint() end
end

function BBB:PrintBmahStatus()
    -- BlackMarket.lua loads only on the flavors that have a Black Market.
    if not self.InitBlackMarket then
        self:Print(BBB.LocaleLabel("CMD_BMAH_NO_VERSION",
            "The Black Market auction house does not exist on this game version."))
        return
    end
    local bmah = globalSection(self, "bmah") or {}
    local n = 0
    for _ in pairs(bmah) do n = n + 1 end
    if n == 0 then
        -- The file shipping proves nothing about capture, which is version AND region AND
        -- consent: name the axis that is closed, region first.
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
            -- The shared value carries no period; chat sentences add their own.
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
    -- Bounded, newest first, with a key tiebreak, so the snapshot the player is checking
    -- leads the list.
    local rows = {}
    for key, snap in pairs(bmah) do
        local listings = type(snap) == "table" and type(snap.listings) == "table"
            and #snap.listings or nil
        -- Through normalizeStamp: a NaN or infinite stamp off disk would otherwise sort
        -- anywhere or first and spend one of the bounded lines.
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
    -- max(0, …) so a negative cap prints nothing; see the roster bound above.
    local shown = math.max(0, math.min(#rows,
        math.floor(BBB.StoredBound(BBB.BMAH_STATUS_MAX_LINES, 10))))
    -- The market the player is standing in, marked so a failed capture is not read as
    -- another realm's success. Built as BlackMarket.lua builds the key it writes, and
    -- fail-closed: an unresolved region or realm marks nothing.
    local here = nil
    local region, realm = self:GetUploadRegionKey(), self:GetUploadRealmName()
    if region and realm then here = region .. "/" .. realm end
    -- Until the next auctioneer visit runs BlackMarket.lua's migrateLegacyRealmKey, this
    -- realm's snapshot can still sit under its display-name key, which marks it too.
    -- `not bmah[here]` keeps it to one marked row and lets the migrated record win.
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
        -- A non-table listings cell came off disk corrupt: "unreadable", never a 0.
        local listings = row.listings
            and (row.listings == 1
                and BBB.FormatLabel("CMD_BMAH_LISTINGS_ONE", "%d listing", row.listings)
                or BBB.FormatLabel("CMD_BMAH_LISTINGS_MANY", "%d listings", row.listings))
            or BBB.LocaleLabel("CMD_BMAH_UNREADABLE", "unreadable")
        -- The age matters on this lane: an emptied market cannot overwrite a stocked
        -- snapshot until two separated empty reads and an hour have passed, so a stale
        -- count is the designed state. The normalized 0 is passed through (ScanAgeText
        -- answers "unknown"): a stored snapshot was captured at some moment, since
        -- BlackMarket.lua refuses a write without a server clock.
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
    -- The current market absent from the table, which differs from "nothing is stored";
    -- a key pushed past the bound or not yet migrated is still stored.
    if here and not marked and not bmah[here]
        and not (hereLegacy and bmah[hereLegacy]) then
        self:Print("  " .. BBB.LocaleLabel("CMD_BMAH_NOT_HERE",
            "Nothing stored for this realm's Black Market yet."))
    end
    self:PrintSyncHint()
end
