-- Startup, saved-data defaults, the collection policy and the `/bbb` command. Every startup step
-- runs through `step()`, so a failure costs only itself. AceEvent holds one callback per addon and
-- event, so a shared event goes through `AddEventListener` (Collectors.lua), never a second
-- `RegisterEvent`. `RegisterEvent` raises on an event the client does not publish, so optional
-- events are registered under `pcall`.

local ADDON_NAME, BBB = ...

local AceAddon = LibStub and LibStub("AceAddon-3.0", true)
if not AceAddon then
    -- A raw repository build has no libraries.
    print(BBB.LIBS_MISSING_MESSAGE)
    return
end

AceAddon:NewAddon(BBB, ADDON_NAME, "AceConsole-3.0", "AceEvent-3.0")

local DB_DEFAULTS = {
    profile = {
        -- `market` and `variants` have no default on purpose. AceDB strips a stored value equal to
        -- its default at logout, so a player's choice would be lost if that default ever moved. The
        -- settings marked "no default" below follow the same rule; Preferences.lua says how each
        -- reads when unset.
        tooltip = { enabled = true, stack = true, trend = true, change = "3d" },
        -- A table for each surface, so a corrupt value in one surface's settings cannot close
        -- another.
        bags = { enabled = true },
        -- No default: `basis`.
        merchantdock = { enabled = true },
        bankdock = { enabled = true },
        craftOverlay = { rows = true, detail = true },
        sound = { enabled = true },
        chat = { scan = true, peers = true, vendor = true, watch = true },
        -- WoW Forever's Watch alert.
        watch = { sound = true },
        -- The price in the game's own Sell slot (WoW Forever).
        sellSlot = { price = true },
        -- No default: `copper`, which makes every money field one box in copper instead of three
        -- coin boxes.
        moneyEntry = {},
        -- Whether a bait listing is passed when pricing. No default: `skip` and `percent`.
        bait = {},
        -- Chest marks on the map (WoW Forever). No default: `marks` and `locked`, the kinds that
        -- take lockpicking.
        chests = {},
        -- Farm routes and chest marks together (WoW Forever). No default: `enabled`.
        farms = {},
        -- No default: `enabled` (`/bbb autoscan`); unset, `AutoscanEnabled` in Bridge.lua decides.
        -- `getAll` has no setting. Scanner.lua owns the names `pace` takes and reads an unknown one
        -- as "balanced".
        scanner = { getAll = true, pace = "balanced" },
        -- AHPost.lua's `AuctioningDefaults` validates these and falls back to the same values. No
        -- default: the two undercuts, which `AuctioningDefaults` answers per client.
        auctioning = {
            durationCode = "medium",
            floorPercent = 50, buyoutPercent = 95, ceilingPercent = 300, vendorFloor = true,
        },
    },
    global = {
        -- Scans the desktop app reads. The game writes them to disk only at a `/reload` or logout.
        exports = {},
        -- The player's own scan prices that the desktop app never reads or uploads (ScanStore.lua).
        -- Without the desktop app they may still be offered to guild and group members
        -- (PeerPrices.lua). Declared here so AceDB's logout sweep manages the table, and kept when
        -- sharing market data is withdrawn.
        localScanPrices = {},
        -- The Scan tab's page-by-page readings, for the item tooltip alone. They never leave this
        -- computer and are kept when sharing is withdrawn.
        pageScan = {},
        -- The markets this account plays in, which tells the desktop app which prices to fetch.
        realms = {},
        -- Keyed by `<region>/<normalized realm>/<character>`.
        characters = {},
        -- Where each character's items are, keyed as `characters`. Declared here because AceDB's
        -- logout sweep strips only declared tables, and an undeclared one keeps `sv.global` linked
        -- forever.
        locations = {},
        -- Keyed by `<region>/<normalized realm>`.
        bmah = {},
        -- Item names and vendor prices, one table per client language. Public game data, so
        -- withdrawing consent does not clear it.
        itemNames = {},
    },
}

function BBB:ApplyCollectionPolicy()
    if not (self.db and self.db.global) then return end
    -- Only what the desktop app uploads goes. It never reads `localScanPrices` and `pageScan`, so
    -- they stay.
    if type(self.appInfo) ~= "table" then return end
    if self.appInfo.marketCollectionEnabled == false then
        -- Only what the desktop app uploads goes: `localScanPrices` and `pageScan` never leave this
        -- computer.
        self.db.global.exports = {}
        self.db.global.bmah = {}
        self.db.global.realms = {}
        -- `lastVisit` and `lastEviction` name the market. The stamps for whole-market requests
        -- stay, because the server still enforces that wait. A read still running began under this
        -- policy and keeps its record.
        local scanner = self.db.global.scanner
        if type(scanner) == "table" then
            if not (type(self.ReplicateVisitRuns) == "function"
                and self:ReplicateVisitRuns(scanner.lastVisit)) then
                scanner.lastVisit = nil
            end
            scanner.lastEviction = nil
            scanner.houses = nil
        else
            self.db.global.scanner = nil
        end
        -- What the last scan's goods stood at (ScanPrices.lua) goes with an export dropped here.
        local goods, own = self.db.global.scanLevels, self.db.global.localScanPrices
        own = type(goods) == "table" and type(own) == "table" and own[goods.key or ""] or nil
        if type(own) ~= "table" or own.scannedAt ~= goods.at then self.db.global.scanLevels = nil end
    end
    if self.appInfo.characterCollectionEnabled == false then
        -- `GlobalTable` replaces a corrupt scalar before `pairs` can raise on it.
        self:GlobalTable("characters")
        -- Locations are cleared in both branches below: keeping gold alone does not cover them.
        self:GlobalTable("locations")
        self.db.global.locations = {}
        -- The generation is checked here too, so a policy the addon rejects cannot take the branch
        -- that keeps data.
        if self.appInfo.localGoldCaptureEnabled == true and self:CollectionGeneration() then
            -- Gold alone is still allowed, so everything but identity, gold and its time is
            -- dropped. The mail gold fields stay, since mail gold is gold.
            for _, entry in pairs(self.db.global.characters) do
                if type(entry) == "table" then
                    entry.inventory = nil
                    entry.auctions = nil
                    entry.mail = nil
                    entry.level = nil
                    entry.class = nil
                end
            end
        else
            self.db.global.characters = {}
        end
    end
    if self.appInfo.professionsSyncEnabled == false and type(BBB.CharacterDb) == "function" then
        local db = BBB.CharacterDb()
        if type(db) == "table" then db.professions = nil end
    end
    if self.appInfo.sightingsSyncEnabled == false and type(BBB.CharacterDb) == "function" then
        local db = BBB.CharacterDb()
        if type(db) == "table" then db.sightings = nil end
    end
    if self.appInfo.worldFactsSyncEnabled == false and type(BBB.CharacterDb) == "function" then
        local db = BBB.CharacterDb()
        if type(db) == "table" then db.worldFacts = nil end
    end
end

-- AceAddon runs OnInitialize and OnEnable under a safecall, so one error would silently end the
-- rest of the startup. AceDB:New and RegisterChatCommand stay unwrapped, because the addon cannot
-- run without them.
local function step(self, name, fn, ...)
    if not fn then return end
    local ok, err = pcall(fn, self, ...)
    if ok then return end
    -- Chat names only the first failure, because one cause usually fails several steps. `/bbb
    -- status` has the rest.
    local faults = rawget(self, "_startupFaults")
    if type(faults) ~= "table" then
        faults = {}
        self._startupFaults = faults
    end
    local fault = ("startup step %s failed: %s"):format(name, tostring(err))
    if #faults < 20 then faults[#faults + 1] = fault end
    if type(BBB.NoteFault) == "function" then BBB.NoteFault("startup", fault) end
    local get = rawget(_G, "geterrorhandler")
    if type(get) == "function" then
        local okGet, handler = pcall(get)
        if okGet and type(handler) == "function" then pcall(handler, fault) end
    end
    if #faults == 1 and self.Print then
        self:Print(BBB.FormatLabel("CMD_FAULT_STARTUP", "Startup step %s failed. See /bbb status.",
            name))
    end
end

-- ── Steps that depend on the game version ───────────────────────────────────
--
-- When GetBuildInfo cannot be read at load, the version falls back to classic-era and these steps
-- wire nothing. OnIdentitySettled runs them again once the client answers. `wiredSeams` keeps that
-- repair from running a collector's Init twice, which in InitInventory would take back a bank
-- window the player has open. OnEnable clears it.
local wiredSeams = {}

-- Never cleared: a repair while the addon is disabled runs only steps that are safe to repeat.
local identityWiringReady = false

-- The client's late answer comes at most once per load, so one that arrives before OnEnable has
-- finished is held here.
local identityHealPending = false

-- Marked before the call: a step that raised is not tried again.
local function wireOnce(self, key, name, fn)
    if wiredSeams[key] then return end
    wiredSeams[key] = true
    step(self, name, fn)
end

-- Keeps `db.global` from being empty. AceDB's logout handler runs before every collector's flush
-- and unlinks `sv.global` when nothing remains, so what the flush writes afterwards would be lost.
-- Do not move the stamp into DB_DEFAULTS: AceDB deletes a value equal to its default.
function BBB:StampSchema()
    local g = self.db and self.db.global
    if type(g) ~= "table" then return end
    g.svSchema = BBB.SV_SCHEMA   -- DB-ROOT shape stamp (per-envelope svSchema is separate)
    -- Nothing reads this old table; AceDB would keep it in the file.
    g.mailtrace = nil
end

-- Set when the client says it did not load our saved data because it was too large. It cannot be
-- kept in the saved data, which is what failed to load.
local savedVariablesTooLarge = false

-- May run at any point after ADDON_LOADED, and fires for every addon.
function BBB:OnSavedVariablesTooLarge(_, addonName)
    if addonName ~= ADDON_NAME then return end
    savedVariablesTooLarge = true
end

function BBB:SavedVariablesWasTooLarge()
    return savedVariablesTooLarge
end

-- The one chat line at a first login (OnLoginNote). `fresh`: this load created the account file, or
-- an earlier load did and saved before the line was said.
local loginNote = { delay = 8, stamp = "loginNoteSaid", owed = "loginNoteOwed" }

-- Each realm's `lastSeen` as this load found it on disk. The desktop app works from these until the
-- game next saves.
local realmSeenOnDisk = {}

local function noteRealmsOnDisk(self)
    realmSeenOnDisk = {}
    local realms = self.db.global.realms
    if type(realms) ~= "table" then return end
    for key, row in pairs(realms) do
        if type(key) == "string" and type(row) == "table" and type(row.lastSeen) == "number" then
            realmSeenOnDisk[key] = row.lastSeen
        end
    end
end

function BBB:OnInitialize()
    self.db = LibStub("AceDB-3.0"):New("BootyBayBrokerDB", DB_DEFAULTS, true)
    -- Read before StampSchema, which runs on every load: only a new account file has no stamp.
    local okFresh, fresh = pcall(function()
        local g = self.db.global
        return rawget(g, "svSchema") == nil or rawget(g, loginNote.owed) == true
    end)
    loginNote.fresh = okFresh and fresh == true
    -- Through `step()`, because reading `self.db.global` raises when a hand-edited file holds a
    -- scalar there.
    step(self, "schema stamp", self.StampSchema)
    -- Registered early: the client fires it around this addon's ADDON_LOADED.
    pcall(self.RegisterEvent, self, "SAVED_VARIABLES_TOO_LARGE",
        "OnSavedVariablesTooLarge")
    -- AppData.lua runs before the saved data opens, so its policy is resolved here, before
    -- ApplyCollectionPolicy decides what to keep.
    step(self, "app info policy", self.ResolveAppInfoPolicy)
    -- After the policy, because a plan's `accountGeneration` is compared with the policy's.
    step(self, "workflow plans", self.ResolveWorkflowPlans)
    -- After the plans, so refused and expired ones get their receipts.
    step(self, "workflow receipts", self.CaptureWorkflowPlanReceipts)
    -- An explicit `false` deletes what was stored; a missing key only stops new collection.
    step(self, "collection policy", self.ApplyCollectionPolicy)
    -- After the policy, which may empty the registry, and before OnEnable's RecordRealm restamps
    -- it.
    step(self, "registry on disk", noteRealmsOnDisk)
    -- After the policy, because it also drops what the policy withdrew. It counts at logout, behind
    -- every other writer.
    step(self, "saved data budget", self.InitSavedVarsBudget)
    step(self, "vendor panel tab", self.SettleVendorDockOpening)  -- VendorHistory.lua
    self:RegisterChatCommand("bbb", "OnSlashCommand")
    self:RegisterChatCommand("bootybay", "OnSlashCommand")
    step(self, "tooltip", self.InitTooltip)      -- Tooltip.lua
    step(self, "crate tooltip", self.InitWaylaidTooltip)  -- WaylaidTooltip.lua (WoW Forever alone loads it)
    -- These draw prices and collect nothing, so they never wait for a consent.
    step(self, "bags", self.InitBags)            -- Bags.lua
    step(self, "craft overlay", self.InitCraftOverlay)  -- CraftOverlay.lua
    step(self, "sell slot", self.InitAHSellSlot)  -- AHSellSlot.lua
    step(self, "sell bait", self.InitAHSellBait)  -- AHSellBait.lua
    -- The client's realm and faction are reliable only from PLAYER_LOGIN.
    self:RegisterEvent("PLAYER_LOGIN", "RecordRealm")  -- Bridge.lua
    -- A Pandaren on the Wandering Isle is neutral at PLAYER_LOGIN, and prices and the realm
    -- registry refuse a neutral key. Picking a faction is the only event that resolves it.
    step(self, "faction watch", self.WireNeutralFactionWatch)
end

-- Only these versions have Pandaren. Safe to call again, because AceEvent replaces the earlier
-- registration.
function BBB:WireNeutralFactionWatch()
    local version = self:GetGameVersion()
    if version ~= "mists" and version ~= "retail" then return end
    pcall(self.RegisterEvent, self, "NEUTRAL_FACTION_SELECT_RESULT",
        "OnNeutralFactionSelected")
end

-- One handler for both, since AceEvent holds one callback per event.
function BBB:OnNeutralFactionSelected()
    step(self, "realm registry", self.RecordRealm)  -- Bridge.lua
    step(self, "prices", self.SettlePrices)         -- Bridge.lua
    -- This faction's prices are open now, so what is already on screen has to redraw.
    step(self, "price surfaces", self.NotifyPriceSourcesChanged)  -- Bridge.lua
end

-- Runs from OnEnable and again from OnIdentitySettled. A client that could not name its build may
-- first get gold and mail alone, and the rest later.
function BBB:WireVersionGatedCollectors()
    -- On every install: the Dashboard and the cancel list read its answers without the character
    -- consent.
    wireOnce(self, "owned asker", "owned auction asker", self.InitOwnedAuctionAsker)
    -- With gold alone allowed, only Gold and Mail are wired: from mail they keep an amount and a
    -- time, no item, sender or subject.
    if self:CharacterCollectionAllowed() then
        wireOnce(self, "gold", "gold", self.InitGold)                    -- Gold.lua
        wireOnce(self, "mail", "mail gold", self.InitMail)               -- Mail.lua
        wireOnce(self, "inventory", "inventory", self.InitInventory)     -- Inventory.lua
        wireOnce(self, "auctions", "owned auctions", self.InitOwnedAuctions)
        -- After Inventory and Mail: Locations takes over their event handlers, and their own
        -- RegisterEvent would undo an earlier takeover.
        wireOnce(self, "locations", "locations", self.InitLocations)     -- Locations.lua
    elseif self:LocalGoldCaptureAllowed() then
        wireOnce(self, "gold", "gold", self.InitGold)                    -- Gold.lua
        wireOnce(self, "mail", "mail gold", self.InitMail)  -- gold, so it rides here too
    end
    if self:BmahCollectionAllowed() then
        wireOnce(self, "bmah", "black market", self.InitBlackMarket)
    end
    if self:ScanSweepAllowed() then
        -- InitScanner also rebuilds the player's own scan prices from the scan on disk.
        wireOnce(self, "scanner", "scanner", self.InitScanner)
    elseif self:AppInfoRefusal() ~= nil then
        -- A refused policy stops scanning, not the prices this install already has on disk.
        wireOnce(self, "scan prices", "kept scan prices", self.RebuildScanSnapshotFromDisk)
    end
end

-- `realm` is the realm the steps last ran for, `settling` how many runs are under way. `owed` marks
-- a realm named during a run: its steps already ran with that realm, so only the hook below is
-- still due.
local realmEdge = { realm = nil, settling = 0, owed = false }

-- What the login's loading screen records, recorded again once the realm is named. Inventory and
-- Locations get an event name of their own, so that a bank or mailbox standing open is still taken
-- as open.
realmEdge.captures = {
    { seam = "gold", handler = "OnGoldEvent",                     -- Gold.lua
      event = "PLAYER_ENTERING_WORLD" },
    { seam = "inventory", handler = "OnInventoryEnteringWorld",   -- Inventory.lua
      event = "BBB_REALM_SETTLED" },
    { seam = "locations", handler = "OnLocationsEnteringWorld",   -- Locations.lua
      event = "BBB_REALM_SETTLED" },
}

local function realmSettledHook()
    -- During the loading screen's own event the listeners record under the new realm themselves.
    local inScreen = type(BBB.EventDispatching) == "function"
        and BBB:EventDispatching("PLAYER_ENTERING_WORLD")
    for _, capture in ipairs(realmEdge.captures) do
        local run = BBB[capture.handler]
        if not inScreen and wiredSeams[capture.seam] and type(run) == "function" then
            pcall(run, BBB, capture.event)
        end
    end
    -- Recorded without a message, because this runs inside whatever call first read the realm.
    if type(BBB.CheckIdentity) == "function" then pcall(BBB.CheckIdentity, BBB, false) end
    local settled = BBB.OnRealmSettled
    if type(settled) == "function" then pcall(settled, BBB) end
end

local function settleClosed()
    realmEdge.settling = realmEdge.settling - 1
    if realmEdge.settling == 0 and realmEdge.owed then
        realmEdge.owed = false
        realmSettledHook()
    end
end

function BBB:OnIdentitySettled()
    if not identityWiringReady then
        identityHealPending = true
        return
    end
    realmEdge.settling = realmEdge.settling + 1
    step(self, "realm registry", self.RecordRealm)     -- Bridge.lua
    -- OnEnable's price step held every price until the client named its build. The memos are reset
    -- first, because a WoW Forever client that answers MAINLINE read as Retail until now.
    if type(self.ResetPriceIdentity) == "function" then pcall(self.ResetPriceIdentity, self) end
    step(self, "prices", self.SettlePrices)            -- Bridge.lua
    step(self, "price surfaces", self.NotifyPriceSourcesChanged)  -- Bridge.lua
    step(self, "faction watch", self.WireNeutralFactionWatch)
    step(self, "hardcore watch", self.WireRulesetWatch)
    step(self, "collectors", self.WireVersionGatedCollectors)
    settleClosed()
end

-- ── A realm named late ──────────────────────────────────────────────────────
--
-- Identity.lua (Retail and WoW Forever) calls this when the upload realm is named late or changes.
-- The startup steps run again for a realm they have not run for, and a change first clears what was
-- memoized under the old one. `regained` means the same realm was named again after a gap: then
-- only the money records kept meanwhile are recovered.
local function uploadRealm(self)
    local ok, realm = pcall(self.GetUploadRealmName, self)
    if ok then return realm end
    return nil
end

local REALM_MOVE_RESETS = { "ResetPriceIdentity", "ResetScanIdentity", "ResetReplicateVisitRegion" }

function BBB:OnRealmEdge(regained)
    if not identityWiringReady or type(self.RecordIdentityWitness) ~= "function" then return end
    local settledFor = realmEdge.realm
    -- This read can itself announce the realm, which then settles before the comparison below.
    local realm = uploadRealm(self)
    if realm == nil then return end
    if realm == realmEdge.realm then
        -- Counted as a run, so that a realm announced by its own reads starts no second one.
        if regained == true and realm == settledFor and realmEdge.settling == 0
            and type(self.RecoverKeptObservations) == "function" then
            realmEdge.settling = realmEdge.settling + 1
            pcall(self.RecoverKeptObservations, self)
            settleClosed()
        end
        return
    end
    local moved = realmEdge.realm ~= nil
    realmEdge.realm = realm
    if realmEdge.settling > 0 then
        realmEdge.owed = true
        return
    end
    if moved then
        for _, name in ipairs(REALM_MOVE_RESETS) do
            local run = self[name]
            if type(run) == "function" then pcall(run, self) end
        end
    end
    self:OnIdentitySettled()
    realmSettledHook()
end

-- ── An identity that cannot key an upload ───────────────────────────────────
local identityWords = {}

function identityWords.health(self)
    if type(self.IdentityHealth) ~= "function" then return nil end
    local ok, health = pcall(self.IdentityHealth, self)
    if ok and type(health) == "table" then return health end
    return nil
end

-- Whether a sentence would have to name the realm with a placeholder.
function identityWords.realmUnknown(self)
    if BBB.FIRST_OPEN ~= true then return false end
    local ok, realm = pcall(self.GetKnownRealmName, self)
    return ok and realm == nil
end

-- Whether the player's own scan has a place to be kept although no realm is known. A price sentence
-- then says "this realm".
function identityWords.scanKeyed(self)
    if type(self.OwnScanRealm) ~= "function" or type(self.OwnScanKey) ~= "function" then
        return false
    end
    local ok, key = pcall(self.OwnScanKey, self)
    return ok and type(key) == "string"
end

-- `row` picks the wording for a status row, where the realm stands first ("in-game prices: %s
-- ..."), over the one that follows "for".
function identityWords.unknownRealm(self, row)
    if identityWords.scanKeyed(self) then
        if row then return BBB.LocaleLabel("STATUS_REALM_HERE_ROW", "this realm") end
        return BBB.LocaleLabel("STATUS_REALM_HERE", "this realm")
    end
    return BBB.LocaleLabel("STATUS_REALM_UNKNOWN", "realm unknown")
end

local IDENTITY_PARTS = {
    realm = function() return BBB.LocaleLabel("IDENTITY_PART_REALM", "realm") end,
    region = function() return BBB.LocaleLabel("IDENTITY_PART_REGION", "region") end,
    faction = function() return BBB.LocaleLabel("IDENTITY_PART_FACTION", "faction") end,
    name = function() return BBB.LocaleLabel("IDENTITY_PART_NAME", "name") end,
}

function BBB:IdentityPartsText(missing)
    local words = {}
    for _, part in ipairs(type(missing) == "table" and missing or {}) do
        local word = IDENTITY_PARTS[part]
        if word then words[#words + 1] = word() end
    end
    return table.concat(words, ", ")
end

-- ── A WoW Forever ruleset that changed ──────────────────────────────────────
--
-- A Hardcore character's region key carries `HC-`, and the session memoizes its keys, so a changed
-- reading would file Hardcore listings under the normal market. This clears the memos, takes back
-- what was written under the normal market once the client says Hardcore, and repeats the startup
-- steps. One run at a time, because those steps reach writes that call this again.
local rulesetResetting = false

local RULESET_RESETS = { "ResetPriceIdentity", "ResetScanIdentity", "ResetReplicateVisitRegion" }

local RULESET_RETRACTIONS = {
    "RetractRulesetRealms",               -- Bridge.lua
    "RetractRulesetExports",              -- ScanStore.lua
    "RetractRulesetCharacter",            -- Collectors.lua
    "RetractRulesetDashboard",            -- Dashboard.lua
    "ReleaseRulesetLedgerBinding",        -- Ledger.lua
    "ReleaseRulesetItemFlowBinding",      -- Ledger.lua
    "ReleaseRulesetProfessionsIdentity",  -- Professions.lua
    "RetractRulesetSightings",            -- Sightings.lua
    "RetractRulesetWorldFacts",           -- WorldFacts.lua
    "RetractRulesetFarms",                -- Farms.lua: the page, its routes and marks
}

function BBB:ResetRulesetIdentity()
    if rulesetResetting then return end
    rulesetResetting = true
    realmEdge.settling = realmEdge.settling + 1
    for _, list in ipairs({ RULESET_RESETS, RULESET_RETRACTIONS }) do
        for _, name in ipairs(list) do
            local run = self[name]
            if type(run) == "function" then pcall(run, self) end
        end
    end
    if identityWiringReady then
        -- These steps also serve a realm named since the last run, so its hook is due once after
        -- them.
        local realm = uploadRealm(self)
        if realm ~= nil and realm ~= realmEdge.realm then
            realmEdge.realm, realmEdge.owed = realm, true
        end
        step(self, "realm registry", self.RecordRealm)     -- Bridge.lua
        step(self, "prices", self.SettlePrices)            -- Bridge.lua
        step(self, "price surfaces", self.NotifyPriceSourcesChanged)  -- Bridge.lua
        step(self, "collectors", self.WireVersionGatedCollectors)
    end
    rulesetResetting = false
    settleClosed()
end

-- The ruleset can be read again after a time when it could not. Steps that refused meanwhile run
-- now, or after OnEnable.
local rulesetReadablePending = false

function BBB:OnRulesetReadable()
    if not identityWiringReady then
        rulesetReadablePending = true
        return
    end
    self:ResetRulesetIdentity()
end

-- Era's Hardcore is handled in Constants.lua.
function BBB:OnGameRulesChanged()
    if self:GetGameVersion() ~= "forever" then return end
    self:ResetRulesetIdentity()
end

-- At priority -10, ahead of the collectors' own PLAYER_ENTERING_WORLD handlers, so none records
-- under a key that is about to change.
function BBB:OnRulesetCheckpoint()
    if self:GetGameVersion() ~= "forever" then return end
    if type(self.ConfirmRulesetKey) == "function" then self:ConfirmRulesetKey() end
end

-- The last chance to take back data filed under the normal market, for a reading that turned
-- Hardcore with no event and no write to notice it. Runs after every logout writer and before
-- SavedVarsBudget.lua counts.
function BBB:OnRulesetLogout()
    if self:GetGameVersion() ~= "forever" then return end
    for _, name in ipairs(RULESET_RETRACTIONS) do
        local run = self[name]
        if type(run) == "function" then pcall(run, self) end
    end
end

-- The loading-screen check is added on every client, so that a late WoW Forever answer never puts a
-- new entry at the front of a list that is being run. GAME_RULES_CHANGED is only an extra trigger:
-- the client's own interface registers it on character select.
function BBB:WireRulesetWatch()
    if type(self.AddEventListener) == "function" then
        pcall(self.AddEventListener, self, "PLAYER_ENTERING_WORLD", "OnRulesetCheckpoint", -10)
    end
    if self:GetGameVersion() ~= "forever" then return end
    if type(self.AddEventListener) == "function" then
        pcall(self.AddEventListener, self, "PLAYER_LOGOUT", "OnRulesetLogout", 80)
    end
    local utils = _G.C_EventUtils
    if type(utils) == "table" then
        local read, isValid = pcall(function() return utils.IsEventValid end)
        if read and type(isValid) == "function" then
            local ok, valid = pcall(isValid, "GAME_RULES_CHANGED")
            if not ok or valid ~= true then return end
        end
    end
    pcall(self.RegisterEvent, self, "GAME_RULES_CHANGED", "OnGameRulesChanged")
end

function BBB:OnEnable()
    -- Disabling the addon unregisters every event, so everything is wired again.
    for key in pairs(wiredSeams) do wiredSeams[key] = nil end
    -- If the realm is unknown here, OnRealmEdge runs these steps again once it is named.
    realmEdge.realm = uploadRealm(self)
    -- Also registered on PLAYER_LOGIN; this call covers an addon enabled after that.
    step(self, "realm registry", self.RecordRealm)
    -- Not before OnEnable: only here does the client name its realm the way the price keys spell
    -- it.
    step(self, "prices", self.SettlePrices)
    step(self, "collectors", self.WireVersionGatedCollectors)
    -- Not behind the scan consent: the panel says what is switched off.
    if BBB.IS_CLASSIC then
        step(self, "auction tab", self.InitAuctionTab)  -- AuctionTab.lua
    end
    step(self, "ui", self.InitUIWindow)             -- UI/Window.lua
    -- Before the dock: both listen for AUCTION_HOUSE_SHOW at priority 40, where the first
    -- registered runs first, and the post queue must reset before the dock draws it.
    step(self, "ah post", self.InitAHPost)          -- AHPost.lua
    -- After the window it registers in and the post queue above.
    step(self, "ahdock", self.InitAHDock)           -- UI/AHDock.lua
    step(self, "host skin", self.InitHostSkin)      -- UI/HostSkin.lua
    step(self, "ah coordinator", self.InitAHCoordinator)  -- AHCoordinator.lua
    -- Not behind its consent: the listener also says when recording is off. Each capture asks for
    -- consent itself.
    step(self, "professions", self.InitProfessions)  -- Professions.lua
    -- Once a session, because the game saves only at a reload, logout or quit. Verify.lua's version
    -- also remembers a rewrite for `/bbb tasks support`.
    step(self, "workflow support", self.DeclareWorkflowSupport or self.PublishWorkflowSupport)
    -- Here because it needs Actions.lua's version map, which loads after Constants.lua.
    step(self, "craft cast ceiling", self.ApplyCraftCastCeiling)  -- Constants.lua
    -- After the coordinator, which its searches go through.
    step(self, "ah cancel", self.InitAHCancel)            -- AHCancel.lua
    -- A buyer's invoice is the only confirmation the legacy auction house gives of a purchase. Not
    -- with the character collectors, because it serves tasks and the ledger, which have consents of
    -- their own. Through `wireOnce`, so a repair cannot build a second frame.
    wireOnce(self, "ah buy invoices", "ah buy invoices", self.InitAHBuyInvoices)
    -- Separate from Mail.lua for the same consent reason.
    wireOnce(self, "mail invoices", "mail invoices", self.InitMailInvoices)
    step(self, "craft adapter", self.InitCraftAdapter)    -- CraftAdapter.lua
    -- Does nothing on Retail or on a client without addon messages.
    step(self, "peer prices", self.InitPeerLane)          -- PeerPrices.lua
    -- After the price step, because the login counts as the session's first loaded slot. Its
    -- auction-house listener is at 38, ahead of the dock.
    step(self, "live slots", self.InitLiveSlots)          -- LiveSlots.lua
    -- Again here, because OnInitialize does not run again after the addon was disabled. The report
    -- waits until login, when chat can be read.
    step(self, "saved data budget", self.InitSavedVarsBudget)  -- SavedVarsBudget.lua
    step(self, "saved data report", self.ReportSavedVarsBudget)
    if type(self.AddEventListener) == "function" then
        pcall(self.AddEventListener, self, "PLAYER_ENTERING_WORLD", "OnLoginNote")
    end
    step(self, "notices", self.InitNotices)
    -- Last: OnIdentitySettled and the realm check do nothing until this is set. The two watches are
    -- repeated for an addon that was disabled and enabled again.
    identityWiringReady = true
    step(self, "faction watch", self.WireNeutralFactionWatch)
    step(self, "hardcore watch", self.WireRulesetWatch)
    if identityHealPending then
        identityHealPending = false
        self:OnIdentitySettled()
    end
    if rulesetReadablePending then
        rulesetReadablePending = false
        self:ResetRulesetIdentity()
    end
    -- A realm named while OnEnable ran was ignored then, so it is checked once here.
    self:OnRealmEdge()
end

function BBB:ScanAgeText(at)
    if at == nil then return BBB.LocaleLabel("STATUS_AGE_NEVER", "never") end
    -- The value comes from disk. NaN has to be refused by name, because it passes every comparison.
    at = tonumber(at)
    if not at or at ~= at or at <= 0 then
        return BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
    end
    local now = self:ServerNow()
    if not now then return BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown") end
    local delta = now - at
    if delta < 0 then return BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown") end
    return BBB.AgeAgoText(delta) or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
end

-- The next instant at which ScanAgeText(at) reads differently, or nil when it never will.
function BBB:ScanAgeChangesAt(at)
    at = tonumber(at)
    if not at or at ~= at or at <= 0 or at >= math.huge then return nil end
    local now = self:ServerNow()
    if not now then return nil end
    local delta = now - at
    if delta < 0 then return at end
    local rung = 86400
    if delta < 3600 then rung = 60 elseif delta < 86400 then rung = 3600 end
    return at + rung * (math.floor(delta / rung) + 1)
end

-- A reload is the only way an addon can make the game save. Under `pcall`, because a raise would
-- come out of a button's OnClick.
local function reloadUi()
    local c = _G.C_UI
    if type(c) == "table" and type(c.Reload) == "function" then return (pcall(c.Reload)) end
    if type(_G.ReloadUI) == "function" then return (pcall(_G.ReloadUI)) end
    return false
end

-- A reload needs the player's own key press or click and fails silently outside one, so never defer
-- this behind a timer, a countdown or a dialog.
function BBB:RequestSync()
    -- "open": when combat cannot be read, go ahead, since the refusal names combat as its reason.
    if BBB.ActionKit.inCombat("open") then
        self:Print(BBB.LocaleLabel("CMD_SYNC_COMBAT", "Not while you're in combat."))
        return
    end
    -- Said before the call, because a successful reload never returns. A finished scan is already
    -- stored.
    local announcement = BBB.LocaleLabel("CMD_SYNC_SAVING",
        "Saving your collected data now. The UI will reload.")
    if self.GetScanProgress then
        local ok, progress = pcall(self.GetScanProgress, self)
        if ok and type(progress) == "table" and progress.running then
            announcement = announcement .. BBB.LocaleLabel("CMD_SYNC_MID_SCAN",
                " The running scan stops unsaved.")
        end
    end
    self:Print(announcement)
    if not reloadUi() then
        self:Print(BBB.LocaleLabel("CMD_SYNC_NO_RELOAD",
            "The game could not reload the UI. Type /reload to save."))
    end
end

-- Whether this client is a WoW Forever Hardcore character (Constants.lua
-- IsForeverHardcore): every lane that shares is shut because the wire has no such market.
local function foreverHardcore(self)
    if type(self.IsForeverHardcore) ~= "function" then return false end
    local ok, hardcore = pcall(self.IsForeverHardcore, self)
    return ok and hardcore == true
end

-- A WoW Forever client that does not say its ruleset. Everything closes as for an unknown region,
-- but the player is told this cause.
local function foreverRulesetUnreadable(self)
    if type(self.ForeverRulesetUnreadable) ~= "function" then return false end
    local ok, unreadable = pcall(self.ForeverRulesetUnreadable, self)
    return ok and unreadable == true
end

-- No prices are delivered to this market, and the player's own scans still price it.
local function localSweepOnly(self)
    if type(self.LocalSweepOnlyMarket) ~= "function" then return false end
    local ok, only = pcall(self.LocalSweepOnlyMarket, self)
    return ok and only == true
end

local function foreverClient(self)
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "forever"
end

local function ownSweepPrices(self)
    return type(self.StartScan) == "function" and localSweepOnly(self)
end

-- Whether a price line can be drawn here at all. The tooltip and bag switches, their help rows and
-- their refusals all ask this.
local function priceLinesReachable(self)
    if self:CanReceivePriceDelivery() then return true end
    return BBB.IN_GAME_PRICE_DELIVERY_ENABLED and ownSweepPrices(self) or false
end

function BBB:PriceLinesReachable()
    return priceLinesReachable(self) and true or false
end

-- The sentence a closed price lane gets, shared by the /bbb status segment and the
-- two closed display commands so they cannot disagree about one client. A WoW Forever
-- Hardcore realm is served in no region, so its own scan is named before any region is; a
-- client in a region with no delivery is told which regions have one: the served-list
-- sentence would name WoW Forever as served while this realm is not. The second return
-- names the arm for the status verdict (slash.verdictFor).
local function noPriceLaneText(self)
    if foreverHardcore(self) then
        if ownSweepPrices(self) then
            return BBB.LocaleLabel("CMD_STATUS_PRICES_OWN_SCANS", "in-game prices: only from"
                .. " your own scans on this realm. Scan here to get them right away"), "SCAN"
        end
        return BBB.LocaleLabel("CMD_STATUS_PRICES_FOREVER_HARDCORE",
            "in-game prices: not available on WoW Forever hardcore realms yet"),
            "FOREVER_HARDCORE"
    end
    if localSweepOnly(self) and foreverClient(self) then
        return BBB.LocaleLabel("CMD_STATUS_PRICES_OWN_SCANS_FOREVER_REGION",
            "in-game prices: from your own scans only — WoW Forever prices are delivered"
            .. " in the Americas and Europe"), "FOREVER_REGION"
    end
    if foreverRulesetUnreadable(self) then
        return BBB.LocaleLabel("CMD_STATUS_PRICES_FOREVER_RULESET_UNREADABLE",
            "in-game prices: none until the game says whether this WoW Forever realm"
            .. " is hardcore"), "RULESET"
    end
    return BBB.LocaleLabel("CMD_STATUS_PRICES_NO_LANE",
        "in-game prices: delivered on supported Retail, TBC,"
        .. " MoP Classic, SoD and WoW Forever realms, not this one"), "NO_LANE"
end

-- "unreadable" when the saved setting is damaged (the surface then draws nothing), "hidden" when
-- the player switched it off, nil when the line is drawn.
local function priceDisplayState(preference)
    if not preference then return "unreadable" end
    if not preference.enabled then return "hidden" end
    return nil
end

-- What `/bbb status` adds to its price row when the tooltip line, the bag line or both are not
-- drawn. Each case is a whole clause for translators, short enough for a row of 150 characters.
local function priceDisplaysDarkText(tooltipPref, bagsPref)
    local tooltip, bags = priceDisplayState(tooltipPref), priceDisplayState(bagsPref)
    if tooltip == "unreadable" then
        if bags == "unreadable" then
            return BBB.LocaleLabel("CMD_STATUS_PRICES_BOTH_UNREADABLE",
                " — this install's tooltip and bag preferences are unreadable")
        elseif bags == "hidden" then
            return BBB.LocaleLabel("CMD_STATUS_PRICES_UNREADABLE_BAGS_HIDDEN",
                " — tooltip preference unreadable, bag value line hidden — /bbb bags")
        end
        return BBB.LocaleLabel("CMD_STATUS_PRICES_UNREADABLE",
            " — this install's tooltip preference is unreadable")
    elseif tooltip == "hidden" then
        if bags == "unreadable" then
            return BBB.LocaleLabel("CMD_STATUS_PRICES_HIDDEN_BAGS_UNREADABLE",
                " — bag preference unreadable, tooltip price line hidden — /bbb tooltip")
        elseif bags == "hidden" then
            return BBB.LocaleLabel("CMD_STATUS_PRICES_BOTH_HIDDEN",
                " — the tooltip price and bag value lines are hidden — /bbb tooltip, /bbb bags")
        end
        return BBB.LocaleLabel("CMD_STATUS_PRICES_HIDDEN",
            " — the tooltip price line is hidden — /bbb tooltip")
    elseif bags == "unreadable" then
        return BBB.LocaleLabel("CMD_STATUS_PRICES_BAGS_UNREADABLE",
            " — this install's bag preference is unreadable")
    elseif bags == "hidden" then
        return BBB.LocaleLabel("CMD_STATUS_PRICES_BAGS_HIDDEN",
            " — the bag value line is hidden — /bbb bags")
    end
    return nil
end

-- Whether newly written prices can still load without a `/reload`.
local function liveSlotsLoad(self)
    if type(self.LiveSlotState) ~= "function" then return false end
    local ok, live = pcall(self.LiveSlotState, self)
    return ok and type(live) == "table" and not live.exhausted and not live.reloadNeeded
end

function BBB:LiveSlotsCanLoad()
    return liveSlotsLoad(self) == true
end

-- Whether the app on this computer was never signed in. It brings no prices then, so nothing may
-- say they are coming.
local function appNeverSignedIn(self)
    local ok, unsigned = pcall(self.AppNotSignedIn, self)
    return ok and unsigned == true
end

local function emptyDeliveryText(self)
    if liveSlotsLoad(self) then
        return BBB.LocaleLabel("CMD_STATUS_PRICES_EMPTY_LIVE",
            " — none loaded yet. They load within minutes, or at once on /reload")
    end
    return BBB.LocaleLabel("CMD_STATUS_PRICES_EMPTY", " — none loaded until your next /reload")
end

-- The one reason nothing is collected, or nil. The first match wins. The second value names the
-- reason, for callers that must not match the words.
function BBB:CollectionStatusText()
    local uploadRegion = self:GetUploadRegionKey()
    if not uploadRegion and foreverRulesetUnreadable(self) then
        -- Before the test-client check: the WoW Forever beta is a test client that does collect, so
        -- that check would name the wrong reason.
        return BBB.LocaleLabel("STATUS_COLLECTION_FOREVER_RULESET_UNREADABLE",
            "Collection is off because the game does not say whether this WoW Forever realm is"
            .. " hardcore"), "ruleset"
    end
    if self:IsPublicTestClient() and not uploadRegion then
        -- Asks for a missing region too, because the WoW Forever beta is a test client that does
        -- collect.
        return BBB.LocaleLabel("STATUS_COLLECTION_TEST_REALM",
            "Test realm: nothing is collected"), "test_client"
    end
    if not uploadRegion then
        return BBB.LocaleLabel("STATUS_COLLECTION_REGION_UNKNOWN",
            "Couldn't tell this realm's region: nothing is collected"), "no_region"
    end
    -- Consent comes before the game version: plain Era and Hardcore can still record gold, so
    -- blaming the version would hide the switch the player can change.
    if not (self:MarketCollectionConsented() or self:CharacterCollectionAllowed()
        or self:LocalGoldCaptureAllowed()) then
        -- An install without the desktop app waits for nothing, so it gets nil and callers show
        -- StandaloneStatusText. An AppData.lua without a policy, as an addon manager installs it,
        -- is a wait and no reason to say "sign in".
        if self:IsStandalone() then return nil end
        if self:CollectionPolicyUnwritten() then return self:PolicyUnwrittenText(), "policy_unwritten" end
        -- Market sharing has no switch of its own. It is off while the app is signed out and while
        -- the app waits on its first-run screen, and this instruction is true for both.
        return BBB.LocaleLabel("STATUS_COLLECTION_SHARING_OFF",
            "Collection is off; open the BootyBayBroker desktop"
                .. " app and follow its prompts, then /reload"),
            "sharing_off"
    end
    -- Without a readable identity nothing can be uploaded, whatever the consent says.
    local health = identityWords.health(self)
    if health and not self:IsStandalone() and not localSweepOnly(self) then
        if health.fault == "unresolved" then
            return BBB.LocaleLabel("STATUS_COLLECTION_REALM_UNREADABLE",
                "Realm not read yet: sync is paused"), "identity"
        elseif health.fault ~= "partial" then
            return BBB.LocaleLabel("STATUS_COLLECTION_REALM_UNCONFIRMED",
                "Realm not confirmed: sync is paused"), "identity"
        end
        return BBB.LocaleLabel("STATUS_COLLECTION_IDENTITY",
            "Character details not read yet: sync is paused"), "identity"
    end
    if foreverHardcore(self) then
        -- Neither the game version nor the region is the reason here: the website has no Hardcore
        -- market.
        return BBB.LocaleLabel("STATUS_COLLECTION_FOREVER_HARDCORE",
            "Uploads: not available on WoW Forever hardcore realms yet"), "forever_hardcore"
    end
    if not (self:IsScanUploadSupported() or self:IsCharacterUploadSupported()) then
        -- Worded like STATUS_SCAN_UNSUPPORTED, which the auction panel shows beneath this line.
        return BBB.LocaleLabel("STATUS_COLLECTION_REGION_UNSUPPORTED",
            "Uploads: not available for this game version or region"), "unsupported"
    end
    return nil
end

-- The status line of an install without the desktop app, or nil. Each sentence claims only what
-- this client can do: Retail's needs an auction house that can be scanned, and the last says
-- nothing about prices.
function BBB:StandaloneStatusText()
    if not (self.IsStandalone and self:IsStandalone()) then return nil end
    if self.StartScan and type(self.RetailOwnScanMarket) == "function" then
        local ok, ownScan = pcall(self.RetailOwnScanMarket, self)
        local unscannable = false
        if type(self.IsAuctionHouseScannable) == "function" then
            local okHouse, scannable = pcall(self.IsAuctionHouseScannable, self)
            unscannable = okHouse and not scannable
        end
        if ok and ownScan == true and not unscannable then
            return BBB.LocaleLabel("STATUS_STANDALONE_RETAIL",
                "Running without the desktop app: prices come from your own scans,"
                .. " and nothing is shared")
        end
    end
    if self:IsScanUploadSupported() then
        if loginNote.packagedOpen(self) then
            return BBB.LocaleLabel("STATUS_STANDALONE_PACKAGED",
                "Running without the desktop app: prices come from BootyBayBroker Data, your"
                .. " scans and your guild's, and nothing is uploaded")
        end
        return BBB.LocaleLabel("STATUS_STANDALONE",
            "Running without the desktop app: prices come from"
            .. " your scans and your guild's, and nothing is uploaded")
    end
    return BBB.LocaleLabel("STATUS_STANDALONE_NO_SCAN",
        "Running without the desktop app: nothing is shared")
end

-- ── The first-login note ────────────────────────────────────────────────────
--
-- One chat line, once per account: the first step that makes the addon useful here. Where
-- FirstOpen.lua is loaded, an account the desktop app writes gets one too. An account that existed
-- before is marked as told without a word.

local function loginNoteStore(self)
    local ok, g = pcall(function() return self.db.global end)
    if ok and type(g) == "table" then return g end
    return nil
end

local function loginNoteDue(self)
    local g = loginNoteStore(self)
    if not g or g[loginNote.stamp] ~= nil then return nil end
    local ok, alone = pcall(self.IsStandalone, self)
    if not ok then return nil end
    if alone == true or BBB.FIRST_OPEN == true then return g end
    return nil
end

-- An account file older than the schema stamp can hold a scan, so one with a scan is not new.
-- Neither is a file the client refused as too large, which opens empty.
local function loginNoteFresh(self)
    if not loginNote.fresh or savedVariablesTooLarge then return false end
    local ok, at = pcall(function() return self:GetLastScanAt() end)
    return not (ok and type(at) == "number")
end

-- How the player's own scan would price tooltips here: "opens" when the auction house is scanned on
-- opening, "press" when it waits for Scan now, nil when no scan would change a tooltip or
-- BootyBayBroker Data already prices them.
local function loginNoteScan(self)
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED or type(self.GetLastScanAt) ~= "function" then
        return nil
    end
    local function answer(name)
        if type(self[name]) ~= "function" then return nil end
        local ok, value = pcall(self[name], self)
        return ok and value or nil
    end
    if answer("PackagedPricesOpen") == true then return nil end
    if answer("HasSweepLane") ~= true or answer("ScanSweepAllowed") ~= true
        or answer("IsAuctionHouseScannable") ~= true then
        return nil
    end
    local tooltipPref = type(self.ProfileTable) == "function" and self:ProfileTable("tooltip")
    if priceDisplayState(tooltipPref or nil) ~= nil then return nil end
    return answer("AutoscanEnabled") == true and "opens" or "press"
end

function loginNote.scanText(self)
    local scan = loginNoteScan(self)
    if scan == "opens" then
        return BBB.LocaleLabel("LOGIN_NOTE_SCAN_OPENS", "Open the auction house once to price"
            .. " your tooltips; /bbb opens the window.")
    elseif scan == "press" then
        return BBB.LocaleLabel("LOGIN_NOTE_SCAN_PRESS", "Press Scan now at the auction house to"
            .. " price your tooltips; /bbb opens the window.")
    end
    return BBB.LocaleLabel("LOGIN_NOTE_WINDOW", "Type /bbb to open the window.")
end

local function loginNoteText(self)
    local okAlone, alone = pcall(self.IsStandalone, self)
    -- When prices are already in, a line that sends the player to scan for them would be untrue.
    if not (okAlone and alone == true) or (BBB.FIRST_OPEN == true and loginNote.priced(self)) then
        return loginNote.appText(self)
    end
    return loginNote.scanText(self)
end

--- Whether this load made the account file. Such a player is told of no update.
function BBB:IsNewAccount()
    return loginNoteFresh(self)
end

function loginNote.speak(self)
    local g = loginNoteDue(self)
    -- An unreadable identity has its own line at this login (Notices.lua), so the note waits for a
    -- later one.
    if not g or identityWords.health(self) then return nil end
    g[loginNote.stamp] = true
    g[loginNote.owed] = nil
    if not loginNoteFresh(self) then return nil end
    return loginNoteText(self)
end

function BBB:OnLoginNote()
    if loginNote.armed then return end
    local due = loginNoteDue(self)
    if not due then return end
    -- If the game saves before the timer fires, the file already has its schema stamp, and the next
    -- load would take the account for an old one. This mark prevents that.
    if loginNote.fresh then due[loginNote.owed] = true end
    loginNote.armed = true
    local armed
    if type(self.SayAtLogin) == "function" then
        armed = self:SayAtLogin("first", function() return loginNote.speak(self) end)
    else
        armed = BBB.ClientAfter(loginNote.delay, function()
            pcall(function()
                local text = loginNote.speak(self)
                if text ~= nil then self:Print(text) end
            end)
        end)
    end
    if not armed then loginNote.armed = false end
end

-- An unreadable store says "unknown", never 0. A closed consent is named beside the count, because
-- withdrawing it can leave old rows behind. Reading `db.global` can raise when a recovered file
-- holds a scalar there.
function BBB:CharacterSummaryText()
    -- Without the desktop app there are no character records, only each character's gold in its own
    -- history, so those are counted.
    if self.IsStandalone and self:IsStandalone() and self.DashboardCharacters then
        local okList, list = pcall(self.DashboardCharacters, self)
        if okList and type(list) == "table" then
            local n = 0
            for _, c in ipairs(list) do
                if type(c) == "table" and type(c.gold) == "number" then n = n + 1 end
            end
            return n == 1
                and BBB.LocaleLabel("STATUS_CHARACTERS_GOLD_RECORDED_ONE",
                    "gold recorded on this computer for 1 character on this game version")
                or BBB.FormatLabel("STATUS_CHARACTERS_GOLD_RECORDED",
                    "gold recorded on this computer for %d characters on this game version", n)
        end
    end
    local chars
    if self.GlobalTable then
        local ok, section = pcall(self.GlobalTable, self, "characters")
        if ok then chars = section end
    end
    if type(chars) ~= "table" then
        return BBB.LocaleLabel("STATUS_CHARACTERS_UNKNOWN", "characters tracked: unknown")
    end
    local n = 0
    for stored in pairs(chars) do
        if not (self.CharacterForgotten and self:CharacterForgotten(stored)) then n = n + 1 end
    end
    local line = BBB.FormatLabel("STATUS_CHARACTERS_TRACKED", "characters tracked: %d", n)
    local key = self.GetCharacterKey and self:GetCharacterKey()
    local me = key and type(chars[key]) == "table" and chars[key] or nil
    if me then
        -- FormatChatMoney answers nil for anything that is no plausible amount.
        local gold = (self.FormatChatMoney and self:FormatChatMoney(me.gold)) or "—"
        line = line .. BBB.FormatLabel("STATUS_CHARACTERS_GOLD", " · this character: %s", gold)
    end
    if not (self:CharacterCollectionAllowed() or self:LocalGoldCaptureAllowed()) then
        -- Nothing to add before the app's first settings: the status verdict names that wait.
        if self:CollectionPolicyUnwritten() then return line end
        local region = self:GetUploadRegionKey()
        if not region then
            -- The verdict names the region; naming consent here would be wrong.
            return line
        end
        if not self:IsCharacterUploadSupported(region) then
            -- No character uploads here, so recording gold is the switch to name.
            return line .. BBB.LocaleLabel("STATUS_CHARACTERS_GOLD_TRACKING_OFF",
                " · Track gold on this computer is off in the desktop app")
        end
        if self:CharacterCollectionConsented() then return line end
        -- `/bbb characters` prints the same (Collectors.lua).
        line = line .. BBB.LocaleLabel("STATUS_CHARACTERS_CLOSED",
            " · character sync is off in the desktop app")
    end
    return line
end

-- The caller has already read the setting. When it cannot be read, print nothing instead of calling
-- this.
function BBB:AutoscanStateText(enabled)
    if enabled then
        return BBB.LocaleLabel("AH_TAB_AUTOSCAN_ON", "automatic auction scanning: on")
    end
    return BBB.LocaleLabel("AH_TAB_AUTOSCAN_OFF", "automatic auction scanning: off")
end

-- Whose choice the state is. A default is explained by the desktop app only where the app decides
-- it: Retail's is the same with and without the app, and an install that scans although an app
-- writes it gets the plain word.
function BBB:AutoscanOriginText(enabled, origin)
    if origin == "player" then
        return BBB.LocaleLabel("CMD_AUTOSCAN_SET_BY_YOU", ", as you set it")
    end
    if origin ~= "default" then return "" end
    local okRetail, retail = pcall(self.RetailOwnScanMarket, self)
    if okRetail and retail == true then
        return BBB.LocaleLabel("CMD_AUTOSCAN_DEFAULT", ", the default")
    end
    if not enabled then
        return BBB.LocaleLabel("CMD_AUTOSCAN_DEFAULT_APP", ", the default with the desktop app")
    end
    local ok, alone = pcall(self.IsStandalone, self)
    if ok and alone == true then
        return BBB.LocaleLabel("CMD_AUTOSCAN_DEFAULT_ALONE",
            ", the default without the desktop app")
    end
    return BBB.LocaleLabel("CMD_AUTOSCAN_DEFAULT", ", the default")
end

-- Why no scan runs here, or nil. CollectionStatusText answers nil as soon as anything at all is
-- collected, so the panel needs this as well. The order goes by what the player can do about it.
function BBB:ScanStatusText()
    if self.IsAuctionHouseScannable then
        local ok, scannable = pcall(self.IsAuctionHouseScannable, self)
        if ok and not scannable then return self:NotScannableText() end
    end
    if not self:IsScanUploadSupported() then
        -- Here only the desktop app's own settings can stop the scan, and its prompts turn it on
        -- again.
        if self:HasSweepLane() and not self:ScanSweepAllowed() then
            return BBB.LocaleLabel("STATUS_SCAN_SHARING_OFF",
                "Auction scans are not collected; open the BootyBayBroker"
                .. " desktop app and follow its prompts, then /reload")
        end
        return BBB.LocaleLabel("STATUS_SCAN_UNSUPPORTED",
            "Auction scan sharing is not available for this game version or region")
    end
    -- An install without the app scans for its own prices.
    if not self:MarketCollectionConsented() and not self:IsStandalone() then
        -- Under an addon manager's placeholder AppData.lua sharing may still be on in the app, so
        -- "turn it on" would be wrong advice.
        if self:CollectionPolicyUnwritten() then return self:PolicyUnwrittenText() end
        return BBB.LocaleLabel("STATUS_SCAN_SHARING_OFF",
            "Auction scans are not collected; open the BootyBayBroker"
            .. " desktop app and follow its prompts, then /reload")
    end
    -- Only the player's own "off" counts as a reason. An unreadable setting says nothing, because
    -- `/bbb scan` still works.
    if self.AutoscanEnabled then
        local enabled, origin = self:AutoscanEnabled()
        if enabled == false and origin == "player" then
            return self:AutoscanStateText(false)
        end
    end
    return nil
end

-- A count that could belong to a real auction house; anything else is damaged data. AuctionTab.lua
-- reads the same limit, so its figures agree with these.
BBB.SCAN_SHARE_MAX_COUNT = BBB.SCAN_SHARE_MAX_COUNT or 1e9
local function shareCount(v)
    v = tonumber(v)
    local cap = BBB.StoredBound(BBB.SCAN_SHARE_MAX_COUNT, 1e9)
    if not v or v ~= v or v < 0 or v > cap then return nil end
    return math.floor(v)
end

-- How much of a running scan is done, 0 to 100, or nil when no true figure exists: 0% would read as
-- a stalled scan. Rounded down, so 2,899 of 2,900 is not 100%.
function BBB:ScanSharePercent(progress)
    if type(progress) ~= "table" then return nil end
    -- Both phases sit at 0 for a while and would look stalled, so the callers show the rows read
    -- instead.
    if progress.sprinting or progress.waiting == "download" then return nil end
    local total = shareCount(progress.total)
    if not total or total <= 0 then return nil end
    -- Where the row limit is below the listing total, compare kept rows with that limit. `seen`
    -- counts raw listings, which the filter thins out, so against the limit it would reach 100%
    -- half way.
    local cap
    if type(BBB.ScanRowCap) == "function" then
        cap = shareCount(BBB:ScanRowCap())
    else
        cap = shareCount(BBB.StoredBound(BBB.SCAN_MAX_ROWS,
            BBB:GetGameVersion() == "forever" and 200000 or 40000))
    end
    local capped = cap and cap > 0 and cap < total
    if capped then total = cap end
    -- Written out, because `capped and progress.rows or progress.seen` falls back to `seen` when
    -- `rows` is nil.
    local seen
    if capped then
        seen = shareCount(progress.rows)
    else
        seen = shareCount(progress.seen)
    end
    if not seen then return nil end
    if seen <= 0 then return nil end
    -- A scan can store a page counted before the server revised its total.
    if seen > total then seen = total end
    return math.floor(100 * seen / total)
end

local function groupDigits(n)
    -- `tostring` turns to scientific notation at 1e14, which the grouping would pass through.
    return BBB.GroupDigits(("%.0f"):format(n))
end

-- nil for a count `shareCount` refuses; the caller then drops the part.
function BBB:ListingPhrase(n)
    local count = shareCount(n)
    if not count then return nil end
    local grouped = groupDigits(count)
    if count == 1 then
        return BBB.FormatLabel("STATUS_LISTING_ONE", "%s listing", grouped)
    end
    return BBB.FormatLabel("STATUS_LISTING_MANY", "%s listings", grouped)
end

function BBB:ItemCountPhrase(n)
    local count = shareCount(n)
    if not count then return nil end
    local grouped = groupDigits(count)
    if count == 1 then
        return BBB.FormatLabel("ITEM_COUNT_ONE", "%s item", grouped)
    end
    return BBB.FormatLabel("ITEM_COUNT", "%s items", grouped)
end

-- ── The last auction-house visit ────────────────────────────────────────────
--
-- One line from Scanner.lua's `scanner.lastVisit`. The record comes from disk, so every figure is
-- checked, and an unreadable one costs only its own part of the line. Stamps are times and can
-- exceed SCAN_SHARE_MAX_COUNT, so they are only checked for being finite.
local function visitStamp(v)
    v = tonumber(v)
    if not v or v ~= v or v < 0 or v >= math.huge then return nil end
    return math.floor(v)
end

-- When this realm's saved scan was stored, if that was during the visit.
local function savedInside(self, started, ended)
    if not started or type(self.LastScanSavedAt) ~= "function" then return nil end
    local ok, saved = pcall(self.LastScanSavedAt, self)
    if ok and type(saved) == "number" and saved >= started and (ended == nil or saved <= ended) then
        return saved
    end
    return nil
end

-- Prefers the saved scan's time over the visit's start, so the visit row and the saved-scan row
-- name one age.
local function visitAge(self, started, ended)
    if not started then return nil end
    local ok, aged = pcall(self.ScanAgeText, self, savedInside(self, started, ended) or started)
    return ok and type(aged) == "string" and aged or nil
end

local function visitRunning(self, visit)
    if visit.stopReason ~= nil then return false end
    local runs, ok, live = self.ReplicateVisitRuns, false, nil
    if type(runs) == "function" then ok, live = pcall(runs, self, visit) end
    return ok and live == true
end

-- What the visit row already says about the saved scan, so that `/bbb status` says it once: whether
-- it gives the scan's age, and how many listings it counts when it read all of them.
local function visitRowSays(self, visit)
    if BBB.FIRST_OPEN ~= true or type(visit) ~= "table" or visit.lane ~= "replicate"
        or visitRunning(self, visit) then
        return false, nil
    end
    local started, ended = visitStamp(visit.visitStartedAt), visitStamp(visit.ahClosedAt)
    if ended and started and ended < started then ended = nil end
    local read = shareCount(visit.listingsRead)
    return savedInside(self, started, ended) ~= nil,
        visit.priced == "whole" and read and self:ListingPhrase(read) and read or nil
end

local function replicateVisitText(self, visit)
    local reason = visit.stopReason
    -- The reasons `settle` in ReplicateScan.lua writes. An unknown one leaves the line without a
    -- word for it.
    local word
    local running = false
    if reason == nil then
        -- A record without an ending is running only in this session. Any other was cut off by a
        -- logout or a reload.
        if visitRunning(self, visit) then
            running = true
            word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_RUNNING", "in progress")
        elseif (shareCount(visit.listingsSeen) or 0) > 0 then
            word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_INCOMPLETE", "incomplete")
        else
            word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_NO_ANSWER", "not answered")
        end
    elseif visit.priced == "whole"
        and (visit.withheldItems == nil or shareCount(visit.withheldItems) == 0) then
        -- Complete once every listing is read and every item priced, however few rows are uploaded.
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_COMPLETE", "complete")
    elseif visit.priced == "whole" then
        -- Items were left out, or their count cannot be read.
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_INCOMPLETE", "incomplete")
    elseif reason == "replicate-complete" then
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_COMPLETE", "complete")
    elseif reason == "replicate-row-cap" or reason == "replicate-unresolved" then
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_INCOMPLETE", "incomplete")
    elseif reason == "replicate-timeout" or reason == "throttle-dropped" then
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_NO_ANSWER", "not answered")
    elseif reason == "replicate-empty" then
        -- The auction house answered with no listings.
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_EMPTY", "empty answer")
    elseif reason == "replicate-refused" or reason == "no-replicate-api"
        or reason == "no-consent" or reason == "neutral-house" or reason == "ah-closed"
        or reason == "allowance-spent" or reason == "unidentified-house"
        or reason == "identity" or reason == "lane-moved" then
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_NOT_SENT", "not sent")
    elseif reason == "ruleset" or reason == "replicate-list-gone"
        or reason == "replicate-cut-short" or reason == "unidentified-answer" then
        -- The ruleset changed or could not be read when saving, or a price-only read stopped before
        -- its last listing: part of one makes no price.
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_NOT_SAVED", "not saved")
    end
    local segments = {}
    if word then
        segments[1] = BBB.FormatLabel("CMD_STATUS_REPLICATE_LAST", "last scan: %s", word)
    else
        segments[1] = BBB.LocaleLabel("CMD_STATUS_REPLICATE_LAST_UNNAMED", "last scan")
    end
    -- A whole read counts the listings read, and the rows in the desktop app's copy when those are
    -- fewer. Any other read counts the rows stored, of the listings the client announced where that
    -- is known.
    local banked, seen = shareCount(visit.rowsBanked), shareCount(visit.listingsSeen)
    local read, shared = shareCount(visit.listingsRead), shareCount(visit.sharedRows)
    if visit.priced == "whole" and read and self:ListingPhrase(read) then
        segments[#segments + 1] = BBB.FormatLabel("CMD_STATUS_REPLICATE_READ", "%s read",
            self:ListingPhrase(read))
        if shared and shared < read then
            segments[#segments + 1] = BBB.FormatLabel("CMD_STATUS_REPLICATE_SHARED",
                "%s in the shared copy", groupDigits(shared))
        end
    elseif banked and seen then
        segments[#segments + 1] = BBB.FormatLabel("CMD_STATUS_REPLICATE_ROWS_OF",
            "%s of %s listings", groupDigits(banked), groupDigits(seen))
    elseif banked then
        segments[#segments + 1] = self:ListingPhrase(banked)
    end
    -- A few item ids, so that a slow item cache can be told from a listing the client will never
    -- read. An id is not grouped with separators.
    local unresolved = shareCount(visit.unresolved)
    if unresolved and unresolved > 0 then
        local ids, named = {}, 0
        if type(visit.unresolvedItemIds) == "table" then
            for i = 1, #visit.unresolvedItemIds do
                local id = shareCount(visit.unresolvedItemIds[i])
                if id then
                    named = named + 1
                    if #ids < 3 then ids[#ids + 1] = ("%.0f"):format(id) end
                end
            end
        end
        if named > #ids then
            segments[#segments + 1] = BBB.FormatLabel("CMD_STATUS_REPLICATE_UNRESOLVED_MORE",
                "%s unresolved (items %s and %d more)", groupDigits(unresolved),
                table.concat(ids, ", "), named - #ids)
        elseif #ids > 0 then
            segments[#segments + 1] = BBB.FormatLabel("CMD_STATUS_REPLICATE_UNRESOLVED_ITEMS",
                "%s unresolved (items %s)", groupDigits(unresolved), table.concat(ids, ", "))
        else
            segments[#segments + 1] = BBB.FormatLabel("CMD_STATUS_REPLICATE_UNRESOLVED",
                "%s unresolved", groupDigits(unresolved))
        end
    end
    local started, ended = visitStamp(visit.visitStartedAt), visitStamp(visit.ahClosedAt)
    if ended and started and ended < started then ended = nil end
    if BBB.FIRST_OPEN == true then
        -- When the scan was, never how long the auction house stayed open: players read "320 s" as
        -- an age.
        local aged = not running and visitAge(self, started, ended) or nil
        if aged then segments[#segments + 1] = aged end
    elseif started and ended then
        segments[#segments + 1] =
            BBB.FormatLabel("CMD_STATUS_VISIT_SECONDS", "last visit: %d s", ended - started)
    end
    return table.concat(segments, BBB.JoinSeparator())
end

function BBB:LastVisitText(visit)
    if type(visit) ~= "table" then return nil end
    if visit.lane == "replicate" then return replicateVisitText(self, visit) end
    local started, ended = visitStamp(visit.visitStartedAt), visitStamp(visit.ahClosedAt)
    if not started then return nil end
    -- Without a close time (a `/reload` at the auctioneer) it gives no duration, which would keep
    -- growing. The counts are still true.
    local segments = {}
    if ended then
        if ended < started then return nil end
        segments[#segments + 1] =
            BBB.FormatLabel("CMD_STATUS_VISIT_SECONDS", "last visit: %d s", ended - started)
    else
        segments[#segments + 1] =
            BBB.LocaleLabel("CMD_STATUS_VISIT_OPEN", "this visit so far:")
    end
    local pages = shareCount(visit.pagesSeen)
    if pages then
        segments[#segments + 1] = pages == 1
            and BBB.FormatLabel("CMD_STATUS_VISIT_PAGE", "%d page", pages)
            or BBB.FormatLabel("CMD_STATUS_VISIT_PAGES", "%d pages", pages)
    end
    local banked = self:ListingPhrase(visit.rowsBanked)
    if banked then segments[#segments + 1] = banked end
    -- Scanner.lua's outcomes; an unknown one is dropped. Not a lookup table, because the locale
    -- check needs each key directly followed by its fallback.
    local outcome = visit.getAllOutcome
    local told
    if outcome == "pending" then
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_WAITING", "waiting")
    elseif outcome == "landed" then
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_LANDED", "landed")
    elseif outcome == "no-answer" then
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_NO_ANSWER", "not answered")
    elseif outcome == "unchanged-frame" then
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_UNCHANGED", "not answered")
    elseif outcome == "invalidated" then
        -- Somebody else's search filled the list; nothing is wrong.
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_INTERRUPTED", "interrupted")
    elseif outcome == "late-refused" then
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_LATE", "arrived too late")
    elseif outcome == "not-sanctioned" then
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_NOT_OFFERED", "not offered")
    elseif outcome == "pref-off" then
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_OFF", "off")
    end
    if told then
        segments[#segments + 1] = BBB.FormatLabel("CMD_STATUS_VISIT_DOWNLOAD",
            "download: %s", told)
    end
    return table.concat(segments, BBB.JoinSeparator())
end

-- ── Saved data: what the last logout read and dropped ───────────────────────

-- What the last logout dropped, as one phrase, or nil. Counts come from the record's totals,
-- because it names at most eight drops.
local function droppedPhrase(self, record)
    local evicted = type(record) == "table" and record.evicted or nil
    if type(evicted) ~= "table" or #evicted == 0 then return nil end
    local scans, lists, mails, caches, namedScan = 0, 0, 0, 0, nil
    for _, drop in ipairs(evicted) do
        if type(drop) == "table" then
            if drop.kind == "export" then
                scans = scans + 1
                namedScan = drop
            elseif drop.kind == "itemNames" then
                lists = lists + 1
            elseif drop.kind == "mail" then
                mails = mails + 1
            elseif drop.kind == "cache" then
                caches = caches + 1
            end
        end
    end
    scans = shareCount(record.evictedScans) or scans
    lists = shareCount(record.evictedNameLists) or lists
    mails = shareCount(record.evictedMail) or mails
    caches = shareCount(record.evictedCaches) or caches
    local parts = {}
    if scans == 1 then
        local onlyScan = namedScan or {}
        local key = type(onlyScan.key) == "string" and BBB.SafeEcho and BBB.SafeEcho(onlyScan.key, 48)
            or (type(onlyScan.key) == "string" and onlyScan.key or nil)
        local rows = self:ListingPhrase(onlyScan.rows)
        if key and rows then
            parts[#parts + 1] = BBB.FormatLabel("SV_DROPPED_SCAN", "1 scan (%s, %s)", key, rows)
        else
            parts[#parts + 1] = BBB.LocaleLabel("SV_DROPPED_SCAN_BARE", "1 scan")
        end
    elseif scans > 1 then
        parts[#parts + 1] = BBB.FormatLabel("SV_DROPPED_SCANS", "%d scans", scans)
    end
    if lists == 1 then
        parts[#parts + 1] = BBB.LocaleLabel("SV_DROPPED_NAME_LIST", "1 item-name list")
    elseif lists > 1 then
        parts[#parts + 1] = BBB.FormatLabel("SV_DROPPED_NAME_LISTS", "%d item-name lists", lists)
    end
    -- Dropped last; the next visit to that character's mailbox reads it again.
    if mails == 1 then
        parts[#parts + 1] = BBB.LocaleLabel("SV_DROPPED_MAIL", "1 mailbox reading")
    elseif mails > 1 then
        parts[#parts + 1] = BBB.FormatLabel("SV_DROPPED_MAILS", "%d mailbox readings", mails)
    end
    -- Each is rebuilt when next used.
    if caches == 1 then
        parts[#parts + 1] = BBB.LocaleLabel("SV_DROPPED_CACHE", "1 menu cache")
    elseif caches > 1 then
        parts[#parts + 1] = BBB.FormatLabel("SV_DROPPED_CACHES", "%d menu caches", caches)
    end
    if #parts == 0 then return nil end
    return table.concat(parts, BBB.LocaleLabel("SV_DROPPED_AND", " and ")), scans > 0
end

-- A reason this does not know gets a general sentence and is never printed itself.
local function policyRefusalReason(word)
    if word == "unreadable" then
        return BBB.LocaleLabel("CMD_STATUS_POLICY_REFUSED_UNREADABLE", "they could not be read")
    elseif word == "sequence_unreadable" then
        return BBB.LocaleLabel("CMD_STATUS_POLICY_REFUSED_STAMP_UNREADABLE",
            "their version stamp could not be read")
    elseif word == "floor_unreadable" then
        return BBB.LocaleLabel("CMD_STATUS_POLICY_REFUSED_RECORD_DAMAGED",
            "the saved record of earlier settings is damaged")
    elseif word == "unsequenced" then
        return BBB.LocaleLabel("CMD_STATUS_POLICY_REFUSED_UNSTAMPED",
            "they carry no version stamp, and earlier ones did")
    elseif word == "sequence_regression" then
        return BBB.LocaleLabel("CMD_STATUS_POLICY_REFUSED_OLDER",
            "they are older than settings already accepted")
    elseif word == "sequence_conflict" then
        return BBB.LocaleLabel("CMD_STATUS_POLICY_REFUSED_CONFLICT",
            "they differ from settings already accepted with the same stamp")
    end
    return BBB.LocaleLabel("CMD_STATUS_POLICY_REFUSED_UNNAMED",
        "for a reason this addon cannot name")
end

-- Only Bridge.lua's own word for the reason is used, so nothing the desktop app wrote reaches chat.
local function policyRefusalText(self)
    if type(self.AppInfoRefusal) ~= "function" then return nil end
    local ok, word = pcall(self.AppInfoRefusal, self)
    if not ok or word == nil then return nil end
    return BBB.FormatLabel("CMD_STATUS_POLICY_REFUSED", "desktop app settings refused: %s",
        policyRefusalReason(word))
end

-- Below this share of the safe size the figure is nothing a player can act on.
local SV_NEAR_PERCENT = 80

local function savedDataSegments(self)
    local file, logout, retention = {}, {}, {}
    if self.SavedVarsBudgetRecord then
        local ok, record = pcall(self.SavedVarsBudgetRecord, self)
        if ok and type(record) == "table" then
            local literals, safe = shareCount(record.literals), shareCount(record.safe)
            local near = false
            if literals and safe and safe > 0 then
                local percent = math.floor(literals * 100 / safe)
                near = percent >= SV_NEAR_PERCENT
                file[#file + 1] = BBB.FormatLabel("CMD_STATUS_SV_BUDGET",
                    "saved data at logout: %d%% of the size the game can safely load",
                    percent)
                if self.SavedVarsCharacterReading then
                    local okChar, own, line = pcall(self.SavedVarsCharacterReading, self)
                    own, line = okChar and shareCount(own), okChar and shareCount(line)
                    if own and line and line > 0 then
                        local ownPercent = math.floor(own * 100 / line)
                        near = near or ownPercent >= SV_NEAR_PERCENT
                        file[#file + 1] = BBB.FormatLabel("CMD_STATUS_SV_CHAR_FILE",
                            "this character's file: %d%%", ownPercent)
                    end
                end
            end
            local dropped = droppedPhrase(self, record)
            if dropped then
                logout[#logout + 1] = BBB.FormatLabel("CMD_STATUS_SV_EVICTED",
                    "last logout dropped %s", dropped)
            end
            if record.breach and literals and safe then
                logout[#logout + 1] = BBB.FormatLabel("CMD_STATUS_SV_BREACH",
                    "still over the safe line (%s of %s)", groupDigits(literals),
                    groupDigits(safe))
            end
            if record.fault ~= nil then
                -- The error text belongs in this row; the login line leaves it out.
                local fault = tostring(record.fault)
                logout[#logout + 1] = BBB.LocaleLabel("CMD_STATUS_SV_FAULT",
                    "the saved-data check failed at last logout") .. ": "
                    .. (BBB.SafeEcho and BBB.SafeEcho(fault, 120) or fault)
            end
            -- The size is shown only near the limit, or when the last logout had to act on it.
            if not near and #logout == 0 then file = {} end
        end
    end
    -- A scan dropped to make room for a newer one.
    if self.GetLastScanEviction then
        local ok, eviction = pcall(self.GetLastScanEviction, self)
        if ok and type(eviction) == "table" and type(eviction.key) == "string" then
            local key = BBB.SafeEcho and BBB.SafeEcho(eviction.key, 48) or eviction.key
            local rows = self:ListingPhrase(eviction.rows)
            local okAge, age = pcall(self.ScanAgeText, self, eviction.evictedAt)
            age = okAge and age or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
            local count = shareCount(eviction.count) or 1
            if rows and count > 1 then
                retention[#retention + 1] = BBB.FormatLabel("CMD_STATUS_LAST_EVICTIONS",
                    "%d scans dropped for room, last %s, %s, %s", count, key, rows, age)
            elseif rows then
                retention[#retention + 1] = BBB.FormatLabel("CMD_STATUS_LAST_EVICTION",
                    "scan dropped for room: %s, %s, %s", key, rows, age)
            end
        end
    end
    return file, logout, retention
end

-- Said once, at the login after the logout it happened at.
function BBB:ReportSavedVarsBudget()
    if not self.SavedVarsBudgetRecord then return end
    local record = self:SavedVarsBudgetRecord()
    if type(record) ~= "table" or record.reportedAt ~= nil then return end
    local line
    if record.fault ~= nil then
        -- Chat does not carry the error text, so the client's error handler gets it.
        local get = rawget(_G, "geterrorhandler")
        if type(get) == "function" then
            local okGet, handler = pcall(get)
            if okGet and type(handler) == "function" then
                pcall(handler, "saved-data check failed at last logout: "
                    .. tostring(record.fault))
            end
        end
        line = BBB.LocaleLabel("SV_BUDGET_LOGIN_FAULT",
            "The saved-data check failed at your last logout. See /bbb status.")
    elseif record.breach and shareCount(record.literals) and shareCount(record.safe) then
        line = BBB.LocaleLabel("SV_BUDGET_LOGIN_BREACH",
            "Saved data is still too large after trimming. See /bbb status.")
    elseif droppedPhrase(self, record) then
        line = BBB.LocaleLabel("SV_BUDGET_LOGIN_EVICTED",
            "Saved data was trimmed at your last logout. See /bbb status.")
    end
    if line == nil then return end
    local function speak()
        if self.MarkSavedVarsBudgetReported then self:MarkSavedVarsBudgetReported() end
        return line
    end
    if type(self.SayAtLogin) == "function" and self:SayAtLogin("budget", speak) then return end
    self:Print(speak())
end

-- No period at the end: some callers join it into a longer line.
function BBB:NotScannableText()
    return BBB.LocaleLabel("STATUS_NOT_SCANNABLE",
        "This realm's auction house is not scannable by this addon version")
end

-- A scan whose saving was refused captured nothing, however complete it was.
local function capturedEverything(outcome)
    return (outcome.complete and outcome.stored) and true or false
end

function BBB:ScanOutcomeText(outcome)
    if type(outcome) ~= "table" then return nil end
    -- Reasons from ScanStore.lua and Scanner.lua. An unknown one falls through to the general
    -- sentences below.
    local reason = outcome.reason
    if reason == "sweep-failed" and not outcome.stored then
        -- A failed scan that still stored something falls through as well.
        return BBB.LocaleLabel("OUTCOME_SWEEP_FAILED", "scan failed: nothing was saved")
    elseif reason == "kept-better" then
        return BBB.LocaleLabel("OUTCOME_KEPT_BETTER",
            "scan not saved: your larger recent scan is kept")
    elseif reason == "no-clock" then
        return BBB.LocaleLabel("OUTCOME_NO_SERVER_TIME",
            "scan finished but not saved: the game did not report the server time")
    elseif reason == "identity" then
        return BBB.LocaleLabel("OUTCOME_IDENTITY",
            "scan not saved: your realm or faction could not be read")
    elseif reason == "ruleset" then
        -- WoW Forever stopped confirming the ruleset the scan was filed under, so nothing was
        -- written.
        return BBB.LocaleLabel("OUTCOME_RULESET",
            "scan finished but not saved: could not tell if the realm is hardcore")
    elseif reason == "no-consent" and not outcome.stored then
        return BBB.LocaleLabel("OUTCOME_SWEEP_FAILED", "scan failed: nothing was saved")
    end
    -- A whole-market read: complete when all it read was priced, however few rows are uploaded.
    local read = outcome.stored and outcome.priced == "whole" and shareCount(outcome.read)
    if read and read > 0 then
        local withheld = shareCount(outcome.withheld) or 0
        if withheld == 0 then
            return BBB.FormatLabel("OUTCOME_COMPLETE", "scan complete: %s captured",
                self:ListingPhrase(read))
        end
        return BBB.FormatLabel("OUTCOME_ITEMS_UNREAD",
            "scan read %s, priced all but %s the game did not load", self:ListingPhrase(read),
            self:ItemCountPhrase(withheld))
    end
    local rows = shareCount(outcome.rows)
    -- A count that cannot be real means a damaged record, so say nothing.
    if not rows then return nil end
    if rows == 0 then
        -- Listings that were read but could not be used are not "no listings were read".
        local seen = shareCount(outcome.seen)
        if seen and seen > 0 then
            return BBB.FormatLabel("OUTCOME_NOTHING_USABLE",
                "scan stopped: %s read, none usable", self:ListingPhrase(seen))
        end
        return BBB.LocaleLabel("OUTCOME_NO_ROWS", "scan stopped: no listings were read")
    end
    local captured = self:ListingPhrase(rows)
    if capturedEverything(outcome) then
        return BBB.FormatLabel("OUTCOME_COMPLETE", "scan complete: %s captured", captured)
    end
    -- A resumed scan starts with the rows of the one before, so `rows` alone would call an empty
    -- visit a capture. This comes after the check for completeness, because a resumed scan that
    -- finished did capture everything.
    local banked = shareCount(outcome.banked)
    if banked == 0 then
        if outcome.resumable and outcome.parked then
            return BBB.LocaleLabel("OUTCOME_NOTHING_NEW_RESUMABLE",
                "scan stopped early: nothing new captured; it carries on next visit")
        end
        return BBB.LocaleLabel("OUTCOME_NOTHING_NEW",
            "scan stopped early: nothing new captured")
    end
    -- `parked` means the place to resume was really saved; `resumable` only that it was asked for.
    if outcome.resumable and outcome.parked then
        return BBB.FormatLabel("OUTCOME_STOPPED_RESUMABLE",
            "scan stopped early: %s captured; it carries on next visit", captured)
    end
    return BBB.FormatLabel("OUTCOME_STOPPED", "scan stopped early: %s captured", captured)
end

-- Whether scans are kept here because the desktop app does not take them. Other data may still
-- sync.
local function sweepKept(self)
    if type(self.SweepKeptHere) ~= "function" then return false end
    local ok, kept = pcall(self.SweepKeptHere, self)
    return ok and kept == true
end

-- Whether nothing collected here is synced.
local function keptLocally(self)
    for _, name in ipairs({ "IsStandalone", "LocalSweepOnlyMarket" }) do
        local fn = self[name]
        if type(fn) == "function" then
            local ok, kept = pcall(fn, self)
            if ok and kept == true then return true end
        end
    end
    return false
end

-- The game saves only at a `/reload`, a logout or a quit.
function BBB:SyncHintText()
    if keptLocally(self) then
        return BBB.LocaleLabel("SCANMSG_SAVE_HINT_STANDALONE",
            "/reload or log out to keep it.")
    end
    return BBB.LocaleLabel("SCANMSG_SYNC_HINT", "/reload or log out to sync.")
end

function BBB:ScanSyncHintText()
    return BBB.LocaleLabel("SCANMSG_CHAT_SAVE", "/reload to save."), false
end

-- The chat line on Retail and WoW Forever for a whole scan that nothing uploads: a logout saves it,
-- so no instruction follows. The scan that brings the realm its first prices says that instead.
function loginNote.keptScan(self, outcome)
    if BBB.FIRST_OPEN ~= true or outcome.uploads == true then return nil end
    local read = outcome.priced == "whole" and shareCount(outcome.read) or nil
    if read == nil and capturedEverything(outcome) then read = shareCount(outcome.rows) end
    if not read or read == 0 then return nil end
    -- Under `pcall`, because this runs while the scan is being stored.
    local okTip, draws = pcall(loginNote.tooltipDraws, self)
    if outcome.first == true and okTip and draws and loginNote.priced(self) then
        return BBB.LocaleLabel("SCANMSG_CAPTURE_PRICED",
            "Scan complete: item tooltips now show prices.")
    end
    local withheld = shareCount(outcome.withheld) or 0
    if withheld > 0 then
        return BBB.FormatLabel("SCANMSG_CAPTURE_ITEMS_KEPT", "Scan read %s; the game did not load"
            .. " %s.", self:ListingPhrase(read), self:ItemCountPhrase(withheld))
    end
    return BBB.FormatLabel("SCANMSG_CAPTURE_KEPT", "Scan complete: %s.", self:ListingPhrase(read))
end

-- The chat line for a scan that captured something, else nil: ScanStore.lua and Scanner.lua have
-- sentences of their own for the rest.
function BBB:ScanCaptureText(outcome)
    -- A raise here would come out of a bare timer.
    if type(outcome) ~= "table" then return nil end
    if not outcome.stored then return nil end
    local kept = loginNote.keptScan(self, outcome)
    if kept ~= nil then return kept end
    local hint = self:ScanSyncHintText()
    local read = outcome.priced == "whole" and shareCount(outcome.read)
    if read and read > 0 then
        local withheld = shareCount(outcome.withheld) or 0
        if withheld == 0 then
            return BBB.FormatLabel("SCANMSG_CAPTURE_COMPLETE", "Scan complete: %s. %s",
                self:ListingPhrase(read), hint)
        end
        return BBB.FormatLabel("SCANMSG_CAPTURE_ITEMS_UNREAD",
            "Scan read %s, priced all but %s the game did not load. %s",
            self:ListingPhrase(read), self:ItemCountPhrase(withheld), hint)
    end
    local rows = shareCount(outcome.rows)
    if not rows or rows == 0 then return nil end
    local captured = self:ListingPhrase(rows)
    if capturedEverything(outcome) then
        return BBB.FormatLabel("SCANMSG_CAPTURE_COMPLETE", "Scan complete: %s. %s", captured, hint)
    end
    -- How much of the auction house a stopped scan read, where the total is known.
    local percent = outcome.total and self:ScanSharePercent({
        total = outcome.total, seen = outcome.seen, rows = rows })
    if percent and percent >= 100 then percent = nil end
    if percent and percent >= 1 then
        return BBB.FormatLabel("SCANMSG_CAPTURE_STOPPED_SHARE",
            "Scan stopped early: %s, %d%% of this house. %s", captured, percent, hint)
    elseif percent then
        return BBB.FormatLabel("SCANMSG_CAPTURE_STOPPED_SHARE_SMALL",
            "Scan stopped early: %s, under 1%% of this house. %s", captured, hint)
    end
    return BBB.FormatLabel("SCANMSG_CAPTURE_STOPPED", "Scan stopped early: %s. %s", captured, hint)
end

local echoable = BBB.SafeEcho

local EMPTY_PACE_OPTIONS = {}

local function listedPace(names, token)
    for _, name in ipairs(names) do
        if name == token then return true end
    end
    return false
end

-- Setting the pace is itself the test of the name. A raise counts as a refusal, since no pace was
-- set either way.
local function acceptedPace(self, name)
    local ok, accepted = pcall(self.SetScanPace, self, name)
    return ok and accepted
end

-- Whether a scan here is one request for the whole auction house, which no pace applies to. WoW
-- Forever and Retail never read page by page, whatever ReplicateLaneSupported answers at the
-- moment.
local function sweepIsOneRequest(self)
    local okVersion, version = pcall(self.GetGameVersion, self)
    if okVersion and (version == "forever" or version == "retail") then return true end
    if type(self.ReplicateLaneSupported) ~= "function" then return false end
    local ok, supported = pcall(self.ReplicateLaneSupported, self)
    return ok and supported == true
end

-- Words that only open a section of the window. They fall through to the command list when it
-- cannot open.
local SECTION_WORDS = {
    shop = true, shopping = true, logistics = true, warehouse = true, mail = true,
    vendor = true, destroy = true, crafting = true, settings = true, options = true,
    config = true, cancel = true, market = true,
}
-- The sidebar's names on Retail and WoW Forever: Undercuts, My auctions.
local FIRST_OPEN_SECTION_WORDS = { undercuts = true, my = true, myauctions = true }

-- These are real commands, so none may be answered with "isn't a command".
local function closedSectionText(self, ctx)
    local input, arm = ctx.token, ctx.arm
    if input == "locations" and self.LocationsState and not ctx.locationsReadable then
        return BBB.LocaleLabel("CMD_CLOSED_LOCATIONS_UNREADABLE",
            "This install's saved item locations are unreadable, so the locations"
            .. " command is unavailable.")
    end
    local logisticsWord = arm == "logistics" or arm == "warehouse" or arm == "mail"
        or arm == "vendor" or arm == "destroy"
    if logisticsWord and not ctx.logisticsReadable then
        return BBB.LocaleLabel("CMD_CLOSED_LOGISTICS_UNREADABLE",
            "This install's saved warehouse, mail, vendor and destroy lists are"
            .. " unreadable, so the logistics commands are unavailable.")
    end
    if (arm == "shop" or arm == "shopping") and input == arm and not ctx.shoppingReadable then
        return BBB.LocaleLabel("CMD_CLOSED_SHOP_UNREADABLE",
            "This install's saved shopping lists are unreadable, so the shop command is"
            .. " unavailable.")
    end
    -- A bare section word while the window cannot open. `/bbb market` counts with any words after
    -- it, because they go into its search.
    local bare = input == arm or (arm == "cancel" and input == "cancelscan") or arm == "market"
        or (arm == "my" and input == "myauctions")
    local sections = self.LOGISTICS_SECTIONS
    if arm == "logistics" and not bare and type(sections) == "table" then
        local word = input:sub(#"logistics" + 1)
        if word == "moves" then word = "warehouse" end
        for i = 1, #sections do
            if sections[i] == word then bare = true end
        end
    end
    local sectionWord = SECTION_WORDS[arm]
        or (BBB.FIRST_OPEN == true and FIRST_OPEN_SECTION_WORDS[arm])
    if arm and sectionWord and bare then
        local enabled = BBB.UI and BBB.UI.ShellEnabled
        local okShell, open = false, false
        if type(enabled) == "function" then okShell, open = pcall(enabled) end
        if not (okShell and open == true) then
            return BBB.LocaleLabel("CMD_CLOSED_WINDOW",
                "The BootyBayBroker window cannot open here, so this command has nothing"
                .. " to show.")
        end
    end
    return nil
end

-- A Retail client in a region without scans, or one that cannot be read. The refusal says nothing
-- about sharing, because a Retail scan is never shared.
local function retailWithoutLane(self)
    local okVersion, version = pcall(self.GetGameVersion, self)
    return okVersion and version == "retail" and not self:HasSweepLane()
end

-- Why a real command is not available here, or nil. It only explains: nothing here scans or writes.
local function closedSubcommandText(self, ctx)
    local input, readable = ctx.token, ctx.recordReadable
    -- The scan commands go by the arm that refused them, so a run-together word such as
    -- `autoscanoff` still counts as unknown. Only `pace` takes its argument attached.
    local paceArg = ctx.arm == "pace" and input:sub(#"pace" + 1):match("^(%a*)$") or nil
    local scanCommand = ctx.arm == "scan" or ctx.arm == "autoscan" or paceArg ~= nil
    if scanCommand then
        if not self.StartScan then
            return BBB.LocaleLabel("CMD_CLOSED_NO_SCANNER",
                "This addon has no auction scanner for this game version.")
        end
        if not (self.ProfileTable and self:ProfileTable("scanner")) then
            -- AceDB leaves a stored scalar in place of the `scanner` table.
            return BBB.LocaleLabel("CMD_CLOSED_SCANNER_UNREADABLE",
                "This install's scanner preference is unreadable, so the scan"
                .. " commands are unavailable.")
        end
        if retailWithoutLane(self) then
            return BBB.LocaleLabel("CMD_CLOSED_SCAN_REGION",
                "This addon does not scan the auction house in this region.")
        end
        if ctx.arm ~= "scan" and not self:HasSweepLane() then
            return BBB.LocaleLabel("STATUS_SCAN_UNSUPPORTED",
                "Auction scan sharing is not available for this game version or region")
                .. "."
        end
        if paceArg and sweepIsOneRequest(self) then
            return BBB.LocaleLabel("CMD_CLOSED_PACE_ONE_REQUEST",
                "This auction house is read whole in one request, so there is no pace"
                .. " to set.")
        end
        if paceArg and paceArg ~= "" and self.GetScanPaceNames then
            -- A mistyped pace gets the list of names. Not when the name is on the list, because the
            -- refusal then had another reason. `table.concat` raises on a non-string.
            local ok, names = pcall(self.GetScanPaceNames, self)
            if ok and type(names) == "table" and not listedPace(names, paceArg) then
                local okJoined, joined = pcall(table.concat, names, ", ")
                if okJoined then
                    return BBB.FormatLabel("CMD_CLOSED_PACE_TIER",
                        "There is no '%s' auction scan pace. The tiers are %s.",
                        echoable(paceArg), joined)
                end
            end
        end
        return nil
    end
    if input == "paste" then
        if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then
            return BBB.LocaleLabel("CMD_CLOSED_PASTE_OFF",
                "Prices are switched off in the addon, so there is nothing to paste.")
        end
        -- What is pasted is the desktop app's copy.
        if ctx.standalone then
            return BBB.LocaleLabel("CMD_CLOSED_PASTE_STANDALONE",
                "Paste needs prices copied from the desktop app, which this install does not"
                .. " use.")
        end
        if not self:HasPricePool() then return noPriceLaneText(self) .. "." end
        return nil
    end
    -- Only where the game has a Black Market; elsewhere the arm says so itself.
    if input == "bmah" and ctx.standalone and self.InitBlackMarket then
        return BBB.LocaleLabel("CMD_BMAH_STANDALONE",
            "Black Market data is recorded only when the desktop app is"
            .. " in use, and this install runs without it.")
    end
    if input == "tooltipon" or input == "tooltipoff" then input = "tooltip" end
    if input == "bagson" or input == "bagsoff" then input = "bags" end
    if input == "tooltip" then
        if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then
            return BBB.LocaleLabel("CMD_CLOSED_TOOLTIP_OFF",
                "Prices are switched off in the addon, so there is nothing to show or hide.")
        end
        -- The two checks together are `not priceLinesReachable()`, split so the player learns which
        -- one applies.
        if not (self:HasPricePool() or ownSweepPrices(self)) then
            return noPriceLaneText(self) .. "."
        end
        if not (self.ProfileTable and self:ProfileTable("tooltip")) then
            -- AceDB leaves a stored scalar in place of the `tooltip` table.
            return BBB.LocaleLabel("CMD_CLOSED_TOOLTIP_UNREADABLE",
                "This install's tooltip preference is unreadable, so the"
                .. " tooltip command is unavailable.")
        end
    end
    if input == "bags" then
        if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then
            return BBB.LocaleLabel("CMD_CLOSED_BAGS_OFF",
                "No in-game price line is drawn, so there is no bag value to show or hide.")
        end
        if not (self:HasPricePool() or ownSweepPrices(self)) then
            return noPriceLaneText(self) .. "."
        end
        if not (self.ProfileTable and self:ProfileTable("bags")) then
            return BBB.LocaleLabel("CMD_CLOSED_BAGS_UNREADABLE",
                "This install's bag preference is unreadable, so the"
                .. " bags command is unavailable.")
        end
    end
    -- Every edition ships Locations.lua, so this answers a damaged install.
    if input == "locations" and not self.LocationsState then
        return BBB.LocaleLabel("CMD_CLOSED_NO_LOCATIONS",
            "Item locations didn't load. Reinstall the addon.")
    end
    -- From `profileSectionReadable`, so a command that fell through for another reason gets no
    -- wrong answer here.
    if input == "ledger" and readable and readable.ledger == false then
        return BBB.LocaleLabel("CMD_CLOSED_LEDGER_UNREADABLE",
            "The ledger's settings are unreadable, so /bbb ledger cannot run. Its records are"
            .. " untouched.")
    end
    if input == "dashboard" and readable and readable.dashboard == false then
        return BBB.LocaleLabel("CMD_CLOSED_DASHBOARD_UNREADABLE",
            "This install's saved dashboard view is unreadable, so the"
            .. " dashboard command is unavailable.")
    end
    return closedSectionText(self, ctx)
end

-- The realm in the player's spelling ("Twisting Nether"), for sentences. Keys use GetRealmKey's
-- ("TwistingNether"). nil when the client does not name one.
local function displayRealmName(self)
    if type(self.GetDisplayRealmName) == "function" then
        local ok, name = pcall(self.GetDisplayRealmName, self)
        if not ok or type(name) ~= "string" or name:match("^%s*$") then return nil end
        return name
    end
    local get = _G.GetRealmName
    if type(get) ~= "function" then return nil end
    local ok, name = pcall(get)
    if not ok or type(name) ~= "string" or name:match("^%s*$") then return nil end
    return name
end

local function displayRealmKey(self)
    local name = displayRealmName(self)
    if not name and identityWords.realmUnknown(self) then
        return identityWords.unknownRealm(self, true)
    end
    if not name then return self:GetRealmKey() end
    -- Spelled as the verdict above it spells the realm: Retail and WoW Forever leave the faction
    -- out.
    if not self.IS_CLASSIC or BBB.FIRST_OPEN == true then return name end
    return name .. "-" .. self:GetFactionKey()
end

-- The age of this realm's newest price, and the word for it: "newest" when the time of the reading
-- is known, "delivered" when only the time of arrival is.
loginNote.fetchedQuote = { source = "delivered" }

function loginNote.newestAge(self)
    local age = loginNote.observedAge(self)
    if age then return age, "newest" end
    if type(self.DeliveredFetchedAt) ~= "function" or type(self.PriceAgeText) ~= "function" then
        return nil
    end
    local okAt, at = pcall(self.DeliveredFetchedAt, self)
    if not okAt or type(at) ~= "number" then return nil end
    local quote = loginNote.fetchedQuote
    quote.fetchedAt = at
    local okText, text = pcall(self.PriceAgeText, self, quote)
    quote.fetchedAt = nil
    if okText and type(text) == "string" then return text, "delivered" end
    return nil
end

function loginNote.observedAge(self)
    local newest = loginNote.observedAt(self)
    if newest == nil then return nil end
    local ok, age = pcall(self.AgeSinceText, self, newest)
    return ok and type(age) == "string" and age or nil
end

-- Also names the source: "delivered", "packaged" (BootyBayBroker Data) or "scan".
function loginNote.observedAt(self)
    local newest, source
    if type(self.DeliveredObservedAt) == "function" then
        local ok, at = pcall(self.DeliveredObservedAt, self)
        if ok and type(at) == "number" then newest, source = at, "delivered" end
    end
    if newest == nil then
        local open, at = loginNote.packagedOpen(self)
        if open and at ~= nil then newest, source = at, "packaged" end
    end
    if type(self.ScanPriceWindowText) == "function" and type(self.GetLastScanAt) == "function" then
        local okOpen, window, _, continuous = pcall(self.ScanPriceWindowText, self)
        if okOpen and (window ~= nil or continuous == true) then
            local okAt, at = pcall(self.GetLastScanAt, self)
            if okAt and type(at) == "number" and (newest == nil or at > newest) then
                newest, source = at, "scan"
            end
        end
    end
    return newest, source
end

--- A quote for BBB:PriceAgeText that carries only a time, never a price.
function BBB:NewestPriceQuote()
    if not loginNote.priced(self) then return nil end
    local at = loginNote.observedAt(self)
    if at ~= nil then return { source = "delivered", asOf = at } end
    if type(self.DeliveredFetchedAt) ~= "function" then return nil end
    local ok, fetched = pcall(self.DeliveredFetchedAt, self)
    if ok and type(fetched) == "number" then return { source = "delivered", fetchedAt = fetched } end
    return nil
end

-- Whether BootyBayBroker Data prices this realm now, and when its newest reading was made.
function loginNote.packagedOpen(self)
    if type(self.PackagedPricesOpen) ~= "function" then return false end
    local ok, open, at = pcall(self.PackagedPricesOpen, self)
    if not (ok and open == true) then return false end
    return true, type(at) == "number" and at or nil
end

function loginNote.priced(self)
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return false end
    local ok, priced = pcall(self.HasPrices, self)
    return ok and priced == true
end

-- The realm in the player's spelling, without the faction.
function loginNote.realm(self)
    local name = displayRealmName(self)
    if not name and identityWords.realmUnknown(self) then
        return identityWords.unknownRealm(self)
    end
    return name or self:GetRealmKey()
end

function loginNote.tooltipDraws(self)
    local tooltipPref = type(self.ProfileTable) == "function" and self:ProfileTable("tooltip")
    return priceDisplayState(tooltipPref or nil) == nil
end

function loginNote.appText(self)
    if loginNote.priced(self) then
        if not loginNote.tooltipDraws(self) then
            return BBB.LocaleLabel("LOGIN_NOTE_WINDOW", "Type /bbb to open the window.")
        end
        return BBB.LocaleLabel("LOGIN_NOTE_PRICED",
            "Hover over any item to see its price. /bbb opens the window.")
    end
    local okLane, lane = pcall(self.CanReceivePriceDelivery, self)
    if not (BBB.IN_GAME_PRICE_DELIVERY_ENABLED and okLane and lane == true) then
        return BBB.LocaleLabel("LOGIN_NOTE_WINDOW", "Type /bbb to open the window.")
    end
    if appNeverSignedIn(self) then return loginNote.scanText(self) end
    if liveSlotsLoad(self) then
        return BBB.LocaleLabel("LOGIN_NOTE_APP_LIVE", "Prices load within minutes while the"
            .. " desktop app runs. /bbb opens the window.")
    end
    return BBB.LocaleLabel("LOGIN_NOTE_APP_RELOAD", "Prices load at your next /reload. /bbb"
        .. " opens the window.")
end

-- WoW Forever's prices have no window that runs out, so the row gives their age. The second value
-- says whether it does.
local function continuousDeliveryText(self)
    local okAt, at = false, nil
    if type(self.DeliveredObservedAt) == "function" then
        okAt, at = pcall(self.DeliveredObservedAt, self)
    end
    local okAge, age = false, nil
    if okAt and type(at) == "number" then okAge, age = pcall(self.AgeSinceText, self, at) end
    if okAge and type(age) == "string" then
        return BBB.FormatLabel("CMD_STATUS_PRICES_CONTINUOUS_AGED",
            "in-game prices: %s, delivered, newest %s", displayRealmKey(self), age), true
    end
    return BBB.FormatLabel("CMD_STATUS_PRICES_CONTINUOUS", "in-game prices: %s, delivered",
        displayRealmKey(self)), false
end

-- BootyBayBroker Data's prices, which are never called delivered. The second value says whether the
-- row gives their age.
local function packagedStatusText(self, at)
    local okAge, age = false, nil
    if type(at) == "number" then okAge, age = pcall(self.AgeSinceText, self, at) end
    if okAge and type(age) == "string" then
        return BBB.FormatLabel("CMD_STATUS_PRICES_PACKAGED_AGED",
            "in-game prices: %s, from BootyBayBroker Data, newest %s", displayRealmKey(self), age),
            true
    end
    return BBB.FormatLabel("CMD_STATUS_PRICES_PACKAGED",
        "in-game prices: %s, from BootyBayBroker Data", displayRealmKey(self)), false
end

-- Must match RETAIL_FETCH_LAST_SEEN_MAX_AGE_SECS in the desktop app's sync/plan.rs.
local RETAIL_REGISTRY_FETCH_MAX_AGE = 60 * 24 * 60 * 60

-- Whether the desktop app has stopped fetching this realm because the row on disk is too old. The
-- second value says whether this login renewed it, so that the next save carries the new date;
-- RecordRealm writes nothing without market consent.
local function registryRowAgedOut(self)
    local okKey, key = pcall(self.GetDataKey, self)
    if not okKey or type(key) ~= "string" then return false, false end
    local seen = realmSeenOnDisk[key]
    local now = self:ServerNow()
    if not (type(seen) == "number" and type(now) == "number"
        and now - seen > RETAIL_REGISTRY_FETCH_MAX_AGE) then
        return false, false
    end
    local realms = type(self.GlobalTable) == "function" and self:GlobalTable("realms") or nil
    local row = type(realms) == "table" and realms[key] or nil
    return true, type(row) == "table" and type(row.lastSeen) == "number"
        and row.lastSeen > seen
end

-- Whether the desktop app has yet to plan this realm: one it delivers with no scan
-- on TBC, MoP Classic or Season of Discovery, whose realm had no registry row on disk at
-- load and has one now for the next flush to carry (a game folder names no faction, so
-- only the registry plans a Classic realm). Never Retail or WoW Forever, which the app
-- plans from the game's folders. Promises no time.
local function realmAwaitsFlush(self)
    local okVersion, version = pcall(self.GetGameVersion, self)
    if not okVersion or (version ~= "tbc" and version ~= "mists" and version ~= "classic-era") then
        return false
    end
    local okPool, pool = pcall(self.HasPricePool, self)
    local okDelivered, delivered = pcall(self.PricesDeliveredWithoutScan, self)
    if not (okPool and pool == true and okDelivered and delivered == true) then return false end
    local okKey, key = pcall(self.GetDataKey, self)
    if not okKey or type(key) ~= "string" or realmSeenOnDisk[key] ~= nil then return false end
    local okRealms, realms = pcall(self.GlobalTable, self, "realms")
    return okRealms and type(realms) == "table" and type(realms[key]) == "table"
end

function BBB:RealmAwaitsFlush()
    return realmAwaitsFlush(self) == true
end

-- The price row of a market that only the player's own scans price; nil on every other client. The
-- second value is an arm, as in `noPriceLaneText`.
local function localSweepStatusText(self, displaysDark)
    if not localSweepOnly(self) then return nil end
    local ok, window, _, continuous = pcall(self.ScanPriceWindowText, self)
    if ok and continuous then
        return BBB.FormatLabel("CMD_STATUS_PRICES_SCAN_CONTINUOUS",
            "in-game prices: %s from your own scan", displayRealmKey(self))
            .. (displaysDark or "")
    end
    if ok and window then
        return BBB.FormatLabel("CMD_STATUS_PRICES_SCAN",
            "in-game prices: %s from your own scan for another %s", displayRealmKey(self),
            window) .. (displaysDark or "")
    end
    if foreverClient(self) then return noPriceLaneText(self) end
    -- The desktop app's settings stop the scan here, and the verdict says why.
    if not self:ScanSweepAllowed() then
        return BBB.LocaleLabel("CMD_STATUS_PRICES_NONE_SHUT", "in-game prices: none right now"),
            "SHUT"
    end
    return BBB.LocaleLabel("CMD_STATUS_PRICES_OWN_SCANS",
        "in-game prices: only from your own scans on this realm. Scan here to get them right away")
end

-- For stores kept per market (realm and faction), such as the mail allowlist, so a read-out never
-- names more than the store covers.
local function displayMarketKey(self)
    if type(self.KnownMarketKey) == "function" then
        local okMarket, knownMarket = pcall(self.KnownMarketKey, self)
        if okMarket and knownMarket == nil then
            local okRealm, knownRealm = pcall(self.GetKnownRealmName, self)
            if okRealm and knownRealm ~= nil then return displayRealmName(self) or knownRealm end
            return BBB.LocaleLabel("STATUS_REALM_UNKNOWN", "realm unknown")
        end
    end
    local name = displayRealmName(self)
    if not name then return self:GetMarketKey() end
    return name .. "-" .. self:GetFactionKey()
end

-- A shared function, so that a call builds no closure.
local function rawProfileSection(db, name)
    return db.profile[name]
end

-- A missing section is fine, because it is created on first write. A stored scalar, or a
-- `db.profile` that raises, is not.
local function profileSectionReadable(self, name)
    if self.ProfileTable and self:ProfileTable(name) ~= nil then return true end
    local db = self.db
    if not db then return false end
    local ok, value = pcall(rawProfileSection, db, name)
    if not ok then return false end
    return value == nil
end

-- Asks for the outcome: ShowUIWindow exists even when the window is switched off, and answers false
-- then.
local function openedShell(self)
    if type(self.ShowUIWindow) ~= "function" then return false end
    local ok, shown = pcall(self.ShowUIWindow, self)
    return ok and shown == true
end

local function pasteOpened(self)
    if type(self.OpenPasteImport) ~= "function" then return false end
    local ok, shown = pcall(self.OpenPasteImport, self)
    return ok and shown == true
end

-- Who may have a sentence for a cancel-scan refusal, in the order UI/CancelScan.lua asks them.
local CANCEL_SCAN_REFUSAL_RESOLVERS = {
    "AHCancelRefusalText", "AHReadyText", "ActionReasonText", "ActionArmRefusalText",
}

-- "This install only": AceDB's default profile is shared, so the switch holds for every character
-- of the account.
local function autoscanLine(self, enabled, origin)
    -- Whole sentences, because translators need the clause and not a "%s" for on and off.
    local line = (enabled
        and BBB.LocaleLabel("CMD_AUTOSCAN_ON", "Automatic auction scanning on")
        or BBB.LocaleLabel("CMD_AUTOSCAN_OFF", "Automatic auction scanning off"))
        .. BBB.LocaleLabel("CMD_AUTOSCAN_SCOPE", " (this install only)")
    if origin then line = line .. self:AutoscanOriginText(enabled, origin) end
    -- Asks ScanSweepAllowed and not the consent: an install without the app scans without one.
    if enabled and not self:ScanSweepAllowed() then
        -- The switch alone starts no scan here, so say what is missing.
        if self:AppNotSignedIn() then
            line = line .. ". " .. self:PolicyUnwrittenText()
        elseif self:CollectionPolicyUnwritten() then
            line = line .. BBB.LocaleLabel("CMD_AUTOSCAN_POLICY_UNWRITTEN",
                " — nothing is scanned until you /reload after the desktop app's next sync")
        else
            line = line .. BBB.LocaleLabel("CMD_AUTOSCAN_NO_CONSENT",
                " — nothing is scanned until you open the"
                .. " BootyBayBroker desktop app and follow its prompts, then /reload")
        end
    end
    return line
end

-- ── /bbb ledger and /bbb dashboard ──────────────────────────────────────────
--
-- Both read what the window reads and compute nothing, so chat and window cannot disagree. Their
-- texts are shorter, because a chat row has less room.

-- Layout, so it has no locale key.
local RECORD_NO_FIGURE = "—"

-- FormatChatMoney refuses a negative amount, so a loss gets the ledger's word after the number.
local function moneyText(self, copper)
    local amount = tonumber(copper)
    if amount == nil or amount ~= amount then return RECORD_NO_FIGURE end
    if type(self.FormatChatMoney) ~= "function" then return RECORD_NO_FIGURE end
    if amount < 0 then
        local ok, text = pcall(self.FormatChatMoney, self, -amount)
        if not ok or type(text) ~= "string" then return RECORD_NO_FIGURE end
        return text .. " " .. BBB.LocaleLabel("UI_LEDGER_NET_DOWN", "down")
    end
    local ok, text = pcall(self.FormatChatMoney, self, amount)
    if not ok or type(text) ~= "string" then return RECORD_NO_FIGURE end
    return text
end

-- Always a number, because FormatLabel would print a raw `%d` for nil.
local function countOf(value)
    local n = tonumber(value)
    -- `%d` of a non-finite number depends on the processor.
    if n == nil or n ~= n or n < 0 or n >= math.huge then return 0 end
    return math.floor(n)
end

local function readTable(self, name, argument)
    if type(self[name]) ~= "function" then return nil end
    local ok, answer = pcall(self[name], self, argument)
    if ok and type(answer) == "table" then return answer end
    return nil
end

-- `true` marks the player's own choice, so the window remembers the section.
local function selectedSection(self, id)
    if not openedShell(self) then return false end
    local frame = BBB.UI and BBB.UI.WindowFrame and BBB.UI.WindowFrame()
    if type(frame) ~= "table" or type(frame.Select) ~= "function" then return false end
    local ok, landed = pcall(frame.Select, frame, id, true)
    return ok and landed == id
end

local function ledgerUnreadableText()
    return BBB.LocaleLabel("CMD_LEDGER_UNREADABLE",
        "This character's ledger could not be read.")
end

local function dashboardUnbuiltText()
    return BBB.LocaleLabel("CMD_DASHBOARD_UNBUILT",
        "The dashboard could not be built here, so there is nothing to read.")
end

-- Over everything kept: without a filter, LedgerSummary needs no clock.
local function ledgerLines(self)
    local lines = {}
    local state = readTable(self, "LedgerState")
    if state == nil then
        lines[1] = ledgerUnreadableText()
        return lines
    end

    local summary = readTable(self, "LedgerSummary")
    if summary == nil then
        lines[#lines + 1] = ledgerUnreadableText()
    else
        lines[#lines + 1] = BBB.FormatLabel("CMD_LEDGER_FIGURES",
            "everything kept — sales %s · purchases %s · fees %s · net %s",
            moneyText(self, summary.sales), moneyText(self, summary.purchases),
            moneyText(self, summary.fees), moneyText(self, summary.net))
    end

    -- The rows are then in a store on this computer that is never uploaded and never drops rows for
    -- room, so the ledger footer's own sentences apply.
    local localOnly = state.localOnly == true
    local rows, days = countOf(state.rows), countOf(state.retainDays)
    if localOnly then
        local capacity = countOf(state.localCapacity or state.capacity)
        lines[#lines + 1] = rows == 1
            and BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_RETAINED_ONE",
                "%d row of %d kept on this computer. Rows older than %d days are removed.",
                rows, capacity, days)
            or BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_RETAINED_MANY",
                "%d rows of %d kept on this computer. Rows older than %d days are removed.",
                rows, capacity, days)
        -- Rows recorded while the app was connected. The figures above include them.
        local history = countOf(state.priorRows)
        if history > 0 then
            lines[#lines + 1] = BBB.FormatLabel("UI_LEDGER_FOOTER_APP_HISTORY",
                "Rows recorded while the desktop app was connected also stay on this computer: %d.",
                history)
        end
        -- A full local store refuses new rows.
        local refused = countOf(state.localRefused)
        if refused > 0 then
            lines[#lines + 1] = refused == 1
                and BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_ONE",
                    "The Ledger is full: %d entry was not recorded.", refused)
                or BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_MANY",
                    "The Ledger is full: %d entries were not recorded.", refused)
        end
    else
        lines[#lines + 1] = BBB.FormatLabel("CMD_LEDGER_ROWS",
            "%s kept (limit %d), each for up to %s",
            rows == 1 and BBB.FormatLabel("CMD_LEDGER_ROW_ONE", "%d row", rows)
                or BBB.FormatLabel("CMD_LEDGER_ROW_MANY", "%d rows", rows),
            countOf(state.capacity),
            days == 1 and BBB.FormatLabel("CMD_LEDGER_DAY_ONE", "%d day", days)
                or BBB.FormatLabel("CMD_LEDGER_DAY_MANY", "%d days", days))
        -- Rows from before an app was connected. The figures above include them, the count does
        -- not.
        local history = countOf(state.localRows)
        if history > 0 then
            lines[#lines + 1] = history == 1
                and BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_HISTORY_ONE",
                    "%d row recorded before the desktop app was connected stays on this"
                    .. " computer.", history)
                or BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_HISTORY_MANY",
                    "%d rows recorded before the desktop app was connected stay on this"
                    .. " computer.", history)
        end

        -- Both counts, so the player can tell rows the website has from rows it will never get.
        local sent, lost = countOf(state.overflowSent), countOf(state.overflowLost)
        if sent > 0 or lost > 0 then
            lines[#lines + 1] = BBB.FormatLabel("CMD_LEDGER_OVERFLOW",
                "The oldest end was dropped to make room: %d already uploaded, %d never sent.",
                sent, lost)
        else
            lines[#lines + 1] = BBB.LocaleLabel("CMD_LEDGER_OVERFLOW_NONE",
                "Nothing has been dropped to make room.")
        end
    end

    -- "unread" until a mailbox has been read. A zero before that would claim nothing was found.
    local mail = readTable(self, "MailInvoiceState")
    local faults = 0
    local noClock = countOf(state.unkeyable)
    if noClock > 0 then
        faults = faults + 1
        lines[#lines + 1] = noClock == 1
            and BBB.FormatLabel("CMD_LEDGER_FAULT_NO_CLOCK_ONE",
                "%d invoice went unrecorded because the server clock did not answer",
                noClock)
            or BBB.FormatLabel("CMD_LEDGER_FAULT_NO_CLOCK",
                "%d invoices went unrecorded because the server clock did not answer",
                noClock)
    end
    local looked = mail ~= nil and mail.api ~= "unread"
    if looked then
        -- Without invoices the player's sales are missing from the ledger.
        if mail.api ~= "present" then
            faults = faults + 1
            lines[#lines + 1] = BBB.LocaleLabel("CMD_LEDGER_INVOICE_CLOSED",
                "The game does not report sale invoices, so no sale is booked from mail.")
        end
        local arity = countOf(mail.arityFaults)
        if arity > 0 then
            faults = faults + 1
            lines[#lines + 1] = arity == 1
                and BBB.FormatLabel("CMD_LEDGER_FAULT_ARITY_ONE",
                    "%d mail reported an invoice that cannot be read — /bbb probe has the"
                    .. " detail", arity)
                or BBB.FormatLabel("CMD_LEDGER_FAULT_ARITY",
                    "%d mails reported an invoice that cannot be read — /bbb probe has the"
                    .. " detail", arity)
        end
        local temp = countOf(mail.tempInvoicesSeen)
        if temp > 0 then
            faults = faults + 1
            lines[#lines + 1] = temp == 1
                and BBB.FormatLabel("CMD_LEDGER_FAULT_TEMP_ONE",
                    "%d Sale Pending mail was skipped so its sale is not recorded twice", temp)
                or BBB.FormatLabel("CMD_LEDGER_FAULT_TEMP",
                    "Sale Pending mails were skipped %d times this session. Sales are still"
                    .. " recorded when the gold arrives.", temp)
        end
        -- A sale that could not be recorded is lost once its mail is taken. A refused invoice is
        -- read again on every pass, so this counts attempts.
        local refusedSales = countOf(mail.refused)
        if refusedSales > 0 then
            faults = faults + 1
            lines[#lines + 1] = refusedSales == 1
                and BBB.FormatLabel("CMD_LEDGER_FAULT_REFUSED_ONE",
                    "%d attempt to record a sale invoice failed this session", refusedSales)
                or BBB.FormatLabel("CMD_LEDGER_FAULT_REFUSED",
                    "%d attempts to record a sale invoice failed this session", refusedSales)
        end
    end
    if faults == 0 then
        lines[#lines + 1] = looked
            and BBB.LocaleLabel("CMD_LEDGER_FAULTS_NONE",
                "Nothing the game reported went unrecorded.")
            or BBB.LocaleLabel("CMD_LEDGER_FAULTS_UNREAD",
                "No mailbox has been read yet, so nothing is known about sale invoices.")
    end

    if state.enabled ~= true then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_LEDGER_LANE_OFF",
            "Transaction recording is switched off, so nothing new is written.")
    end

    if localOnly then
        if state.standalone == true and state.enabled == true then
            lines[#lines + 1] = BBB.LocaleLabel("UI_LEDGER_FOOTER_STANDALONE",
                "Running without the desktop app: nothing is shared.")
        end
        return lines
    end

    -- An app that has said nothing about this is not the same as a switch turned off.
    local consent
    if type(self.LedgerSyncAllowed) == "function" then
        local ok, allowed = pcall(self.LedgerSyncAllowed, self)
        if ok then consent = allowed == true end
    end
    if consent == nil then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_LEDGER_SHARING_UNKNOWN",
            "The desktop app has not said whether Your own sales and purchases is on, so"
            .. " nothing leaves this computer.")
    elseif consent then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_LEDGER_SHARING_ON",
            "Your own sales and purchases is on in the desktop app.")
    else
        lines[#lines + 1] = BBB.LocaleLabel("CMD_LEDGER_SHARING_OFF",
            "These entries stay on this computer. Your own sales and purchases is off in"
            .. " the desktop app's Settings, under Characters and gold.")
    end
    return lines
end

-- At the range and scope the player last chose, so chat and the window agree.
local function dashboardLines(self)
    if type(self.DashboardModel) ~= "function" then return { dashboardUnbuiltText() } end
    local stored = readTable(self, "DashboardStoredView") or {}
    local ok, model = pcall(self.DashboardModel, self, stored.range, stored.scope)
    if not ok or type(model) ~= "table" then return { dashboardUnbuiltText() } end
    local lines = {}

    local gold = type(model.gold) == "table" and model.gold or {}
    -- A character whose balance was never read is listed but not summed.
    local listed = type(model.characters) == "table" and #model.characters or 0
    local characters = type(gold.now) == "number" and tonumber(gold.characters) or listed
    if type(gold.now) == "number" and listed > characters then
        lines[#lines + 1] = BBB.FormatLabel("CMD_DASHBOARD_GOLD_OF",
            "gold: %s across %d of %d characters on this game version",
            moneyText(self, gold.now), characters, listed)
    elseif type(gold.now) == "number" then
        lines[#lines + 1] = characters == 1
            and BBB.FormatLabel("CMD_DASHBOARD_GOLD_ONE",
                "gold: %s for %d character on this game version",
                moneyText(self, gold.now), characters)
            or BBB.FormatLabel("CMD_DASHBOARD_GOLD",
                "gold: %s across %d characters on this game version",
                moneyText(self, gold.now), characters)
    elseif gold.state == "error" then
        -- "Could not be read" is not "nothing recorded".
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_GOLD_UNREADABLE",
            "Gold: could not be read.")
    elseif listed > 0 then
        lines[#lines + 1] = listed == 1
            and BBB.FormatLabel("CMD_DASHBOARD_GOLD_UNREAD_ONE",
                "Gold: no balance read yet for %d character on this game version.", listed)
            or BBB.FormatLabel("CMD_DASHBOARD_GOLD_UNREAD",
                "Gold: no balance read yet for %d characters.",
                listed)
    else
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_GOLD_NONE",
            "Gold: no character has been recorded on this computer yet.")
    end

    local range = type(model.range) == "table" and model.range or {}
    local rangeText = nil
    if type(self.DashboardRangeText) == "function" then
        local fine, text = pcall(self.DashboardRangeText, self, range.id)
        if fine and type(text) == "string" then rangeText = text end
    end
    -- A ledger that records nothing shows no figures: four zeros would read as "nothing sold".
    local ledger = type(model.ledger) == "table" and model.ledger or {}
    -- "full" still has true figures; the line after them counts the rows that did not fit.
    local recorded = ledger.state ~= "error" and (ledger.status == nil or ledger.status == "ok"
        or ledger.status == "full")
    local function ledgerMoney(copper)
        if not recorded then return RECORD_NO_FIGURE end
        return moneyText(self, copper)
    end
    -- Without a change figure the clause is dropped, since "change —" would run into the separator.
    local change = type(gold.change) == "number" and moneyText(self, gold.change) or nil
    if change and change ~= RECORD_NO_FIGURE then
        lines[#lines + 1] = BBB.FormatLabel("CMD_DASHBOARD_RANGE_NET",
            "%s: change %s · net %s (sold %s, spent %s, fees %s)",
            rangeText or tostring(range.id or "—"), change,
            ledgerMoney(ledger.net), ledgerMoney(ledger.sales),
            ledgerMoney(ledger.purchases), ledgerMoney(ledger.fees))
    else
        lines[#lines + 1] = BBB.FormatLabel("CMD_DASHBOARD_RANGE_NET_ONLY",
            "%s: net %s (sold %s, spent %s, fees %s)",
            rangeText or tostring(range.id or "—"),
            ledgerMoney(ledger.net), ledgerMoney(ledger.sales),
            ledgerMoney(ledger.purchases), ledgerMoney(ledger.fees))
    end
    local refused = ledger.status == "full" and countOf(ledger.refused) or 0
    if recorded and refused > 0 then
        lines[#lines + 1] = refused == 1
            and BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_ONE",
                "The Ledger is full: %d entry was not recorded.", refused)
            or BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_MANY",
                "The Ledger is full: %d entries were not recorded.", refused)
    end
    if not recorded then
        if ledger.status == "off" then
            lines[#lines + 1] = BBB.LocaleLabel("CMD_LEDGER_LANE_OFF",
                "Transaction recording is switched off, so nothing new is written.")
        elseif ledger.status == "unrecorded" then
            lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_PROFIT_UNRECORDED",
                "Profit: sales and purchases are recorded once the desktop app is connected.")
        elseif ledger.status == "unplayed" then
            lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_PROFIT_UNPLAYED",
                "Profit: shown after you next play this character.")
        else
            lines[#lines + 1] = BBB.LocaleLabel("CMD_LEDGER_UNREADABLE",
                "This character's ledger could not be read.")
        end
    end

    -- The age is that of the oldest price, as in the window.
    local items = type(model.items) == "table" and model.items or {}
    if items.state == "ok" and type(items.total) == "number" then
        local age = nil
        if type(self.PriceAgeText) == "function" and type(items.quote) == "table" then
            local fine, text = pcall(self.PriceAgeText, self, items.quote)
            if fine and type(text) == "string" then age = text end
        end
        if age and items.mixed then
            age = BBB.FormatLabel("UI_DASH_VALUE_MIXED", "mixed sources · oldest price: %s", age)
        elseif age and items.spread then
            age = BBB.FormatLabel("UI_DASH_VALUE_OLDEST", "oldest price: %s", age)
        end
        lines[#lines + 1] = BBB.FormatLabel("CMD_DASHBOARD_ITEMS", "items: %s (%s)",
            moneyText(self, items.total), age or RECORD_NO_FIGURE)
    elseif items.state == "off" then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_ITEMS_OFF", "Items: prices are switched"
            .. " off in the addon.")
    elseif items.state == "closed" and items.pool == false then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_ITEMS_NO_POOL",
            "Items: there are no prices for this realm.")
    elseif items.state == "closed" then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_ITEMS_CLOSED",
            "Items: no prices right now.")
    elseif items.state == "elsewhere" then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_ITEMS_NOT_HERE",
            "Items: not priced at this auction house.")
    elseif items.state == "error" then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_ITEMS_UNREADABLE",
            "Items: could not be read.")
    else
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_ITEMS_NONE",
            "Items: nothing counted yet.")
    end

    -- Never 0 for a list that was not read: it would claim the player has no auctions.
    local auctions = type(model.auctions) == "table" and model.auctions or {}
    if auctions.state == "client" then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_AUCTIONS_CLIENT",
            "Your auctions: not tracked here.")
    elseif auctions.state ~= "numbers" then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_AUCTIONS_PENDING",
            "Your auctions: nothing has been read from your auction house yet. Open it once.")
    else
        local line = BBB.FormatLabel("CMD_DASHBOARD_AUCTIONS",
            "your auctions: %d listed, %s asked in total",
            countOf(auctions.count), moneyText(self, auctions.asked))
        if auctions.partial then
            line = line .. BBB.LocaleLabel("CMD_DASHBOARD_AUCTIONS_PARTIAL",
                " (at least: the list may be longer)")
        end
        if type(auctions.at) == "number" and type(self.ScanAgeText) == "function" then
            local fine, age = pcall(self.ScanAgeText, self, auctions.at)
            if fine and type(age) == "string" then
                line = line .. BBB.FormatLabel("CMD_DASHBOARD_AUCTIONS_READ", ", read %s", age)
            end
        end
        lines[#lines + 1] = line
    end

    local todo = type(model.todo) == "table" and type(model.todo.rows) == "table"
        and model.todo.rows or {}
    local parts = {}
    for _, row in ipairs(todo) do
        local name = BBB.UI and type(BBB.UI.SectionLabel) == "function"
            and BBB.UI.SectionLabel(row.section) or nil
        if type(name) == "string" then
            local count = tonumber(row.count)
            parts[#parts + 1] = count and (name .. " " .. countOf(count)) or name
        end
    end
    if #parts > 0 then
        lines[#lines + 1] = BBB.FormatLabel("CMD_DASHBOARD_TODO", "to do: %s",
            table.concat(parts, ", "))
    else
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_TODO_NONE",
            "To do: nothing is waiting.")
    end
    return lines
end

-- A builder that raises gets its own refusal sentence.
local function printRecordLines(self, build, refuse)
    local ok, lines = pcall(build, self)
    if not ok or type(lines) ~= "table" or #lines == 0 then
        self:Print(refuse())
        return false
    end
    for i = 1, #lines do
        self:Print("  " .. lines[i])
    end
    return true
end

-- ── Logistics helpers ───────────────────────────────────────────────────────

-- `moves` also opens the warehouse section.
local function logisticsSectionFor(self, word)
    local sections = self.LOGISTICS_SECTIONS
    if type(sections) ~= "table" or sections[1] == nil then return nil end
    if word == "" then return sections[1] end
    if word == "moves" then word = "warehouse" end
    for i = 1, #sections do
        if sections[i] == word then return sections[i] end
    end
    return nil
end

-- ── What recent releases added (Settings' Help tab, /bbb new) ───────────────
--
-- Newest first, and the first entry is always this package's version, without lines when it only
-- fixes. `forever`: only WoW Forever has the feature. `moved`: something players use moved or left,
-- which the line after an update says at once. `settings` = { tab, group } makes the line a button
-- that opens that group. An entry past the ten lines the page draws can go.
BBB.WHATS_NEW = {
    { version = "0.99.1", lines = {} },
    { version = "0.99.0", lines = {
        { text = function()
            return BBB.LocaleLabel("WHATS_NEW_DEALS_TAB",
                "The auction house has a Deals tab: Buy next buys one deal after another.")
        end },
        { forever = true, text = function()
            return BBB.LocaleLabel("WHATS_NEW_UPGRADES_TAB",
                "The auction house has an Upgrades tab: gear for sale that beats yours.")
        end },
        { moved = true, text = function()
            return BBB.LocaleLabel("WHATS_NEW_DASHBOARD_NOW",
                "The Dashboard opens on what earns you gold: click a line to go there.")
        end },
        { text = function()
            return BBB.LocaleLabel("WHATS_NEW_TYPED_LIST",
                "Shopping: type 40 Linen Cloth and press Enter, or paste a whole list.")
        end },
        { text = function()
            return BBB.LocaleLabel("WHATS_NEW_CAP_ALERT",
                "Type a max price on a list, and a note tells you when it is reached.")
        end },
        { forever = true, settings = { "game", "bags" }, text = function()
            return BBB.LocaleLabel("WHATS_NEW_LOOT_WINDOW",
                "The loot window says your gold an hour: Shift-click the minimap button.")
        end },
        { moved = true, text = function()
            return BBB.LocaleLabel("WHATS_NEW_HOLDINGS_ALL",
                "The Ledger's Holdings covers all your characters' bags, banks and mail.")
        end },
        { forever = true, text = function()
            return BBB.LocaleLabel("WHATS_NEW_MAIL_NEEDS",
                "Mail: To send starts with what your other characters' crafts lack.")
        end },
    } },
    { version = "0.98.0", lines = {
        { text = function()
            return BBB.LocaleLabel("WHATS_NEW_FIRST_PICKED",
                "The auction house opens with your first Ready item picked: press Post.")
        end },
        { text = function()
            return BBB.LocaleLabel("WHATS_NEW_BUY_ONE_PRESS",
                "Shopping: one press of Buy next now buys goods that stack.")
        end },
        { settings = { "sections", "panels" }, text = function()
            return BBB.LocaleLabel("WHATS_NEW_KEEP_NEEDED",
                "What your craft queue and quests need is kept from being sold.")
        end },
        { text = function()
            return BBB.LocaleLabel("WHATS_NEW_UNDERCUTS_CHECK",
                "Undercuts checks your auctions by itself; Cancel next needs one press.")
        end },
        { settings = { "game", "tooltip" }, text = function()
            return BBB.FormatLabel("WHATS_NEW_SHIFT_SUMS",
                "Hold %s over an item to see what it sells for and costs to make.", BBB:TooltipLongFormKeys())
        end },
    } },
}

--- For this client: the newest version with a line, the lines (at most `most`), the version of
--- each, whether anything moved, and the `settings` by line number; nil when there is no line. This
--- package's version says "Fixes only." when it added nothing here. With `after`, only releases
--- newer than that.
function BBB:WhatsNew(most, after)
    if BBB.FIRST_OPEN ~= true or type(BBB.WHATS_NEW) ~= "table" then return nil end
    most = most or 10
    local okVersion, game = pcall(self.GetGameVersion, self)
    local forever = okVersion and game == "forever"
    local lines, versions, moved, doors = {}, {}, false, {}
    local function add(version, text)
        lines[#lines + 1], versions[#versions + 1] = text, tostring(version)
    end
    for _, release in ipairs(BBB.WHATS_NEW) do
        if after ~= nil and not BBB.VersionBelow(after, release.version) then break end
        for _, line in ipairs(type(release.lines) == "table" and release.lines or {}) do
            if #lines >= most then break end
            if forever or not line.forever then
                local ok, text = pcall(line.text)
                if ok and type(text) == "string" and text ~= "" then
                    add(release.version, text)
                    moved = moved or line.moved == true
                    doors[#lines] = line.settings
                end
            end
        end
        if after == nil and #lines == 0 and release.version == BBB.PACKAGE_VERSION then
            add(release.version, BBB.LocaleLabel("WHATS_NEW_FIXES", "Fixes only."))
        end
        if #lines >= most then break end
    end
    if lines[1] == nil then return nil end
    return versions[1], lines, versions, moved, doors
end

--- Line `i` as `/bbb new` prints it, with its version.
function BBB:WhatsNewLine(i)
    local _, lines, versions = self:WhatsNew()
    if lines == nil or lines[i] == nil then return nil end
    return BBB.FormatLabel("WHATS_NEW_LINE", "%s: %s", versions[i], lines[i])
end

-- One table instead of a local each, because a Lua chunk may hold only 200 locals.
local slash = { arms = {} }

-- `/bbb perf` counts its per-minute figure from here.
slash.loadedAt = tonumber(BBB.ClientCall(rawget(_G, "GetTime")))

-- What may follow `allow` without being a name. Spaces are removed first, so `allowed` and `allow
-- list` would otherwise put a stranger on the mail allowlist. A character really called Ed or List
-- needs the `Name-Realm` spelling.
slash.ALLOW_RESERVED = {
    s = true, ed = true, ing = true, list = true, listed = true,
}

-- Makes a sentence that others append after a title stand alone in chat.
function slash.chatSentence(text)
    if type(text) ~= "string" or text == "" then return text end
    local capital = BBB.UI and BBB.UI.OpenOnCapital
    local ok, opened = false, nil
    if type(capital) == "function" then ok, opened = pcall(capital, text) end
    text = (ok and type(opened) == "string") and opened or (text:gsub("^%l", string.upper))
    if not text:find("[%.!?]%s*$") then text = text .. "." end
    return text
end

-- The prices of a guild or group member's scan: whose, and for how long. nil when none price this
-- realm.
function slash.peerPricesText(self)
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED or type(self.PeerSourceStatus) ~= "function" then
        return nil
    end
    local ok, from, remaining = pcall(self.PeerSourceStatus, self)
    if not ok or type(from) ~= "string" or from == "" then return nil end
    from = echoable(from, 48)
    if type(remaining) == "string" and remaining ~= "" then
        return BBB.FormatLabel("CMD_STATUS_PRICES_PEER",
            "in-game prices: %s from %s's scan for another %s", displayRealmKey(self), from,
            remaining)
    end
    return BBB.FormatLabel("CMD_STATUS_PRICES_PEER_OPEN", "in-game prices: %s from %s's scan",
        displayRealmKey(self), from)
end

-- Asked in the section's own order. ActionArmRefusalText's general sentence is left out, because it
-- says nothing about the cause.
function slash.cancelScanRefusal(self, word)
    if word == "neutral_house" and type(self.WorkflowNeutralHouseText) == "function" then
        local ok, text = pcall(self.WorkflowNeutralHouseText, self)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    local catchAll
    if type(self.ActionArmRefusalText) == "function" then
        local ok, text = pcall(self.ActionArmRefusalText, self, "\1")
        if ok then catchAll = text end
    end
    for _, resolver in ipairs(CANCEL_SCAN_REFUSAL_RESOLVERS) do
        if type(self[resolver]) == "function" then
            local ok, text = pcall(self[resolver], self, word)
            if ok and type(text) == "string" and text ~= "" and text ~= catchAll then
                return text
            end
        end
    end
    return nil
end

-- The handler lower-cases what was typed; this restores capitals for display only. It works after a
-- hyphen, a space or a punctuation mark (`Name-Realm`, `Aggra (Português)`).
function slash.displayName(name)
    if type(name) ~= "string" then return nil end
    return (name:gsub("[^%-%s]+", function(part)
        return (part:gsub("^(%p*)(.)", function(lead, first) return lead .. first:upper() end))
    end))
end

-- `/bbb probe` and the auction panel print the raw version word instead, which bug reports compare.
slash.GAME_VERSION_NAMES = {
    retail = function() return BBB.LocaleLabel("GAME_VERSION_RETAIL", "Retail") end,
    ["classic-era"] = function()
        return BBB.LocaleLabel("GAME_VERSION_CLASSIC_ERA", "Classic Era")
    end,
    tbc = function() return BBB.LocaleLabel("GAME_VERSION_TBC", "TBC Anniversary") end,
    wrath = function() return BBB.LocaleLabel("GAME_VERSION_WRATH", "Wrath Classic") end,
    cata = function() return BBB.LocaleLabel("GAME_VERSION_CATA", "Cataclysm Classic") end,
    mists = function() return BBB.LocaleLabel("GAME_VERSION_MISTS", "MoP Classic") end,
    forever = function() return BBB.LocaleLabel("GAME_VERSION_FOREVER", "WoW Forever") end,
}

-- A build the version map does not know reads as classic-era, so its interface number is added.
function slash.gameVersionName(self)
    local slug = self:GetGameVersion()
    local named = slash.GAME_VERSION_NAMES[slug]
    local name = named and named() or tostring(slug)
    local iface = self.UnmappedInterface and self:UnmappedInterface()
    if not iface then return name end
    return BBB.FormatLabel("GAME_VERSION_UNMAPPED", "%s (interface %s)", name, iface)
end

-- Rows by subject, because one long line wraps into something unreadable. The scan row must stay
-- last: test_scan_outcome and test_auction_tab read the last printed line for it. A row with
-- nothing to say is dropped.
function slash.statusReport(self)
    local scannerPref = self.ProfileTable and self:ProfileTable("scanner")
    local tooltipPref = self.ProfileTable and self:ProfileTable("tooltip")
    local bagsPref = self.ProfileTable and self:ProfileTable("bags")

    local said = {}
    local function report(segments)
        if #segments > 0 then said[#said + 1] = table.concat(segments, BBB.JoinSeparator()) end
    end

    -- The product name and the realm in the player's spelling; `/bbb probe` prints the raw key. A
    -- version on disk newer than the one this session loaded shares this row, so that no test on
    -- the row count moves.
    local realmShown = displayRealmKey(self)
    if BBB.FIRST_OPEN ~= true then realmShown = self:GetRegionKey() .. "/" .. realmShown end
    local identity = { BBB.FormatLabel("CMD_STATUS_IDENTITY", "v%s · %s · realm %s",
        BBB.version, slash.gameVersionName(self), realmShown) }
    if identityWords.realmUnknown(self) then
        identity[1] = BBB.FormatLabel("CMD_STATUS_IDENTITY_NO_REALM", "v%s · %s · realm unknown",
            BBB.version, slash.gameVersionName(self))
    end
    local newer = BBB.FilesNewerThanManifest and BBB.FilesNewerThanManifest()
    if newer then
        local loaded = BBB.LoadedManifestVersion and BBB.LoadedManifestVersion() or "?"
        identity[2] = BBB.FormatLabel("CMD_STATUS_FILES_NEWER",
            "Files on disk v%s; this session read v%s", newer, loaded)
    end
    report(identity)

    -- Action families the website switched off for this release: the first thing to check when a
    -- button is grey.
    if type(self.ActionFamiliesReleaseOff) == "function" then
        local okOff, off = pcall(self.ActionFamiliesReleaseOff, self)
        if okOff and type(off) == "table" and #off > 0 then
            report({ BBB.FormatLabel("CMD_STATUS_RELEASE_OFF",
                "switched off for this addon release: %s", table.concat(off, ", ")) })
        end
    end

    -- An unanswered check counts as scannable.
    local scannable = true
    if self.IsAuctionHouseScannable then
        local ok, answer = pcall(self.IsAuctionHouseScannable, self)
        if ok and not answer then scannable = false end
    end

    local collection = {}
    local closed, closedRung = self:CollectionStatusText()
    -- CollectionStatusText answers nil as soon as anything at all is collected, so a scan that
    -- cannot run must turn the verdict orange here. Only on Classic: a Retail scan is never shared.
    -- A switched-off automatic scan does not count, because `/bbb scan` still runs.
    local standaloneWithoutLane = self.IsStandalone and self:IsStandalone()
        and not self:IsScanUploadSupported()
    local saidNotScannable = false
    if not closed and BBB.IS_CLASSIC and self.StartScan and not standaloneWithoutLane then
        local laneShut = not scannable
        -- Asks ScanSweepAllowed, so an install without the app is not called shut.
        if not laneShut and self.ScanSweepAllowed
            and not self:ScanSweepAllowed() then
            laneShut = true
        end
        -- Scans kept for the player's own prices are not collected.
        if not laneShut and sweepKept(self) then laneShut = true end
        if laneShut then
            closed = self:ScanStatusText()
            -- So the scan row does not say it again.
            saidNotScannable = not scannable
        end
    end
    -- Names the scans' sharing only where scans can be shared, else the collection. The colour
    -- codes are fallbacks for the window's palette.
    local scanLaneAsked = BBB.IS_CLASSIC and self.StartScan and not standaloneWithoutLane
    local verdict = closed or self:StandaloneStatusText()
        or (scanLaneAsked and BBB.LocaleLabel("AH_TAB_STATE_SCANS_ON",
            "Auction scan sharing: on for this realm"))
        or BBB.LocaleLabel("AH_TAB_STATE_OK", "Collection is on for this realm")
    local verdictRow = closed and BBB.PaletteText("state", "warn", "ff8000", verdict)
        or BBB.PaletteText("state", "ok", "20ff20", verdict)
    -- A game version, region or ruleset with no upload lane (plain Classic Era, a WoW Forever
    -- Hardcore realm whose own scan prices it) is how that install works, not a fault the
    -- player can clear: stated plainly, never in orange.
    if (closedRung == "unsupported" or (closedRung == "forever_hardcore" and ownSweepPrices(self)))
        and verdict == closed then
        verdictRow = verdict
    end
    -- A verdict that ends in a period gets its own row. Read off the text, so translations work.
    if tostring(verdict):find("[%.!?]%s*$") then
        report({ verdictRow })
    else
        collection[#collection + 1] = verdictRow
    end

    -- Counts and ages only. Every line prints at the end, so a raise here would lose the whole
    -- report.
    local tracked, newest = nil, nil
    local chars
    if self.GlobalTable then
        local ok, section = pcall(self.GlobalTable, self, "characters")
        if ok then chars = section end
    end
    if type(chars) == "table" then
        tracked = 0
        for stored, entry in pairs(chars) do
            -- Counted as CharacterSummaryText counts; the age may come from any row.
            if not (self.CharacterForgotten and self:CharacterForgotten(stored)) then
                tracked = tracked + 1
            end
            -- From disk, so NaN and infinity are refused.
            local at = tonumber(type(entry) == "table" and entry.capturedAt)
            if at and at == at and at < math.huge
                and (not newest or at > newest) then
                newest = at
            end
        end
    end
    -- Without the desktop app there are no records, so the characters with recorded gold are
    -- counted.
    local goldCell
    if tracked == 0 and slash.standalone(self) then
        local okCell, cell = pcall(self.CharacterSummaryText, self)
        if okCell and type(cell) == "string" then goldCell = cell end
    end
    if goldCell then
        collection[#collection + 1] = goldCell
        tracked = nil
    elseif tracked then
        collection[#collection + 1] = BBB.FormatLabel("STATUS_CHARACTERS_TRACKED",
            "characters tracked: %d", tracked)
    else
        collection[#collection + 1] = BBB.LocaleLabel("STATUS_CHARACTERS_UNKNOWN",
            "characters tracked: unknown")
    end
    if tracked then
        -- The age shows when collectors have kept an old value because a new reading looked wrong.
        local okAge, aged = pcall(self.ScanAgeText, self, newest)
        collection[#collection + 1] = BBB.FormatLabel("CMD_STATUS_LAST_CAPTURE",
            "gold and bags read: %s",
            okAge and aged or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown"))
    end
    -- InitBlackMarket exists only where BlackMarket.lua is loaded; every edition has
    -- PrintBmahStatus.
    if self.InitBlackMarket then
        local bmah
        if self.GlobalTable then
            local ok, section = pcall(self.GlobalTable, self, "bmah")
            if ok then bmah = section end
        end
        if type(bmah) == "table" then
            local markets = 0
            for _ in pairs(bmah) do markets = markets + 1 end
            if markets > 0 then
                collection[#collection + 1] = markets == 1
                    and BBB.FormatLabel("CMD_STATUS_BMAH_ONE",
                        "Black Market: %d market", markets)
                    or BBB.FormatLabel("CMD_STATUS_BMAH_MANY",
                        "Black Market: %d markets", markets)
            end
        end
    end
    -- Only while the player's own auctions still have to be read or confirmed.
    if type(self.OwnedAuctionsStatusText) == "function" then
        local okOwned, ownedLine = pcall(self.OwnedAuctionsStatusText, self)
        if okOwned and type(ownedLine) == "string" then
            collection[#collection + 1] = ownedLine
        end
    end
    report(collection)

    -- A refused policy changes nothing that was switched on or off, so it gets a row of its own.
    local okRefusal, refusal = pcall(policyRefusalText, self)
    if okRefusal and refusal then
        report({ BBB.PaletteText("state", "warn", "ff8000", refusal) })
    end

    -- Read here so the scan row does not repeat its scan. It prints before that row.
    local visitLine, visitDates, visitCounts = nil, false, nil
    if scannable and self.GlobalTable then
        local okVisit, visit = pcall(self.GlobalTable, self, "scanner")
        visit = okVisit and type(visit) == "table" and visit.lastVisit or nil
        if type(visit) == "table" then
            local okLine, line = pcall(self.LastVisitText, self, visit)
            if okLine and type(line) == "string" then
                visitLine = line
                visitDates, visitCounts = visitRowSays(self, visit)
            end
        end
    end
    -- The price sources whose age a row already says.
    local dated = { scan = visitDates or nil }

    local scan = {}

    -- Only where a scan may run: "never" elsewhere would suggest one ran and found nothing.
    if self.GetLastScanAt and self:ScanSweepAllowed() then
        if not scannable then
            if not saidNotScannable then
                scan[#scan + 1] = self:NotScannableText()
            end
        elseif self.SavedVariablesWasTooLarge and self:SavedVariablesWasTooLarge() then
            -- The client threw the saved data away at load, so "never" would be untrue.
            scan[#scan + 1] = BBB.LocaleLabel("CMD_STATUS_SCAN_TOO_LARGE",
                "last saved scan was too large to reload — scan again")
        else
            -- A scan the desktop app has already taken is not "never".
            local ok, at = pcall(self.LastScanSavedAt or self.GetLastScanAt, self)
            -- "Saved" and not "last", because another scan may be running.
            local okAge, aged
            if ok then okAge, aged = pcall(self.ScanAgeText, self, at) end
            -- Retail and WoW Forever leave this out when no scan was ever tried, or when the visit
            -- row already gives the scan's age.
            if not (BBB.FIRST_OPEN == true and ok and at == nil and not slash.visitRecorded(self))
                and not visitDates then
                scan[#scan + 1] = BBB.FormatLabel("CMD_STATUS_LAST_SCAN",
                    "last saved scan: %s", (okAge and aged)
                        or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown"))
                if ok and at ~= nil and okAge and aged then dated.scan = true end
            end
        end
    end
    -- The verdict above speaks of collection, and a Retail scan is never shared, so a stopped one
    -- is said here.
    if scannable and self.StartScan and not self:ScanSweepAllowed() then
        local okRetail, retail = pcall(self.RetailOwnScanMarket, self)
        if okRetail and retail == true then
            scan[#scan + 1] = BBB.LocaleLabel("CMD_STATUS_SCAN_OFF",
                "scans are off on this install: open the BootyBayBroker desktop app"
                .. " and follow its prompts, then /reload")
        end
    end
    -- Shown where `/bbb autoscan` works. An unreadable setting says nothing, never "off".
    if scannable and self.StartScan
        and self:HasSweepLane()
        and scannerPref then
        local enabled, origin = self:AutoscanEnabled()
        if enabled ~= nil then
            scan[#scan + 1] = self:AutoscanStateText(enabled)
                .. self:AutoscanOriginText(enabled, origin)
        end
    end
    -- A neutral auction house (Booty Bay, Gadgetzan, Everlook) is a market of its own. It is
    -- scanned only where NeutralHouseKeyed can file it, and said only when the game confirms it is
    -- neutral.
    if self.IsNeutralAuctionHouse then
        local okNeutral, neutral = pcall(self.IsNeutralAuctionHouse, self)
        if okNeutral and neutral == true then
            local okKeyed, keyed = false, false
            if self.NeutralHouseKeyed then
                okKeyed, keyed = pcall(self.NeutralHouseKeyed, self)
            end
            if okKeyed and keyed == true then
                scan[#scan + 1] = BBB.LocaleLabel("CMD_STATUS_NEUTRAL_HOUSE_KEYED",
                    "neutral auction house — scanned as its own market")
            else
                scan[#scan + 1] = BBB.LocaleLabel("CMD_STATUS_NEUTRAL_HOUSE",
                    "neutral auction house — not scanned")
            end
        end
    end
    -- A WoW Forever auction house that cannot be told apart is not scanned.
    if self.IsUnidentifiedAuctionHouse then
        local okUnnamed, unnamed = pcall(self.IsUnidentifiedAuctionHouse, self)
        if okUnnamed and unnamed == true then
            scan[#scan + 1] = BBB.LocaleLabel("CMD_STATUS_UNIDENTIFIED_HOUSE",
                "auction house not identified — not scanned")
        end
    end
    -- A running scan is shown even when the last saved one reads "never".
    if self.GetScanProgress then
        local ok, progress = pcall(self.GetScanProgress, self)
        if ok and type(progress) == "table" and progress.running then
            local percent = self:ScanSharePercent(progress)
            scan[#scan + 1] = percent
                and BBB.FormatLabel("CMD_STATUS_SCANNING_SHARE",
                    "scanning now — %d%%", percent)
                or BBB.LocaleLabel("CMD_STATUS_SCANNING", "scanning now")
            -- The scan waits for a search it did not send. Never say whose: the scanner can only
            -- guess.
            if progress.yielded then
                scan[#scan + 1] = BBB.LocaleLabel("CMD_STATUS_YIELDED",
                    "another search is running")
            end
        elseif self.GetLastScanOutcome then
            -- The scan that just ended, unless the visit row already counts it.
            local settled, outcome = pcall(self.GetLastScanOutcome, self)
            local counted = settled and type(outcome) == "table" and visitCounts ~= nil
                and outcome.stored and outcome.priced == "whole"
                and (shareCount(outcome.withheld) or 0) == 0 and shareCount(outcome.read) == visitCounts
            local scanVerdict = settled and not counted and self:ScanOutcomeText(outcome)
            if scanVerdict then scan[#scan + 1] = scanVerdict end
        end
    end
    -- How often other searches got in the way, by the scanner's own guess: `player` uses up the
    -- scan's allowance for waiting, `addon` only slows it.
    if self.GetScanYieldStats then
        local okYields, yields = pcall(self.GetScanYieldStats, self)
        if okYields and type(yields) == "table" then
            -- Unreadable reads 0.
            local function counted(value)
                local n = tonumber(value)
                if not n or n ~= n or n < 0 or n >= math.huge then return 0 end
                return math.floor(n)
            end
            local person, other = counted(yields.player), counted(yields.addon)
            if person > 0 or other > 0 then
                scan[#scan + 1] = BBB.FormatLabel("CMD_STATUS_YIELD_STATS",
                    "other searches seen: %d read as a person, %d as an addon",
                    person, other)
            end
        end
    end
    -- Says where prices come from and for how long, or why none show. Never a price, a market value
    -- or a count of priced items.
    local prices = {}
    -- Why no price shows, for the verdict (`slash.VERDICTS`).
    local priceArm = not BBB.IN_GAME_PRICE_DELIVERY_ENABLED and "OFF" or nil
    if BBB.IN_GAME_PRICE_DELIVERY_ENABLED then
        if not self:CanReceivePriceDelivery() then
            -- The sentence names the game versions that are served, not this client's, so it cannot
            -- read as a promise. A market priced only by the player's own scans names that scan
            -- instead.
            local text, arm = localSweepStatusText(self, priceDisplaysDarkText(tooltipPref, bagsPref))
            if text == nil then text, arm = noPriceLaneText(self) end
            prices[#prices + 1], priceArm = text, arm
        else
            -- Both answers from one read, so prices that expire in between cannot be called open
            -- and missing at once. If it raises, there are none.
            local okWindow, window, windowHasRows, continuousDelivery =
                pcall(self.PriceWindowText, self)
            if not okWindow then window, windowHasRows, continuousDelivery = nil, nil, nil end
            -- BootyBayBroker Data answers like prices that never run out, but gets a row of its
            -- own.
            local packaged, packagedAt = false, nil
            if continuousDelivery and windowHasRows then
                packaged, packagedAt = loginNote.packagedOpen(self)
            end
            -- Asked only when nothing delivered is held, or this would say "none right now" over
            -- tooltips that the player's own scan fills.
            local scanWindow, continuousScan
            if packaged or not ((window or continuousDelivery) and windowHasRows) then
                local okScan, text, _, continuous = pcall(self.ScanPriceWindowText, self)
                if okScan then
                    scanWindow, continuousScan = text, continuous
                end
            end
            -- A tooltip or bag line that is not drawn matters whatever the source.
            local displaysDark = priceDisplaysDarkText(tooltipPref, bagsPref)
            local function preferenceQualifier(text)
                if displaysDark then return text .. displaysDark end
                return text
            end
            -- Asked last: only when neither delivered prices nor the player's own scan has any.
            local peerText
            if not window and not continuousDelivery and not scanWindow and not continuousScan then
                peerText = slash.peerPricesText(self)
            end
            if packaged then
                local line, aged = packagedStatusText(self, packagedAt)
                prices[#prices + 1] = preferenceQualifier(line)
                dated.packaged = aged or nil
                if continuousScan then
                    prices[#prices + 1] = BBB.FormatLabel("CMD_STATUS_PRICES_SCAN_CONTINUOUS",
                        "in-game prices: %s from your own scan", displayRealmKey(self))
                elseif scanWindow then
                    prices[#prices + 1] = BBB.FormatLabel("CMD_STATUS_PRICES_SCAN",
                        "in-game prices: %s from your own scan for another %s",
                        displayRealmKey(self), scanWindow)
                end
            elseif continuousDelivery and windowHasRows then
                local line, aged = continuousDeliveryText(self)
                prices[#prices + 1] = preferenceQualifier(line)
                dated.delivered = aged or nil
            elseif continuousScan then
                prices[#prices + 1] = preferenceQualifier(
                    BBB.FormatLabel("CMD_STATUS_PRICES_SCAN_CONTINUOUS",
                        "in-game prices: %s from your own scan", displayRealmKey(self)))
            elseif scanWindow then
                prices[#prices + 1] = preferenceQualifier(
                    BBB.FormatLabel("CMD_STATUS_PRICES_SCAN",
                        "in-game prices: %s from your own scan for another %s",
                        displayRealmKey(self), scanWindow))
            elseif peerText then
                prices[#prices + 1] = preferenceQualifier(peerText)
            elseif not window and not continuousDelivery then
                -- Why there are none, and what brings them. An app that delivers without a scan
                -- needs a `/reload`, because AppData.lua is read only at load. Elsewhere the
                -- player's own scan prices the realm at once, and is named only where it may run;
                -- otherwise the verdict above has the fix. On Retail the app delivers whatever the
                -- scan does, unless there is no app or it was never signed in.
                local scanner = self.StartScan and self:GetGameVersion() ~= "retail"
                local alone = slash.standalone(self)
                local unsigned = not scanner and appNeverSignedIn(self)
                local earnable = scannable and self.StartScan and (scanner or alone or unsigned)
                    and self.ScanSweepAllowed and self:ScanSweepAllowed()
                local delivers = scanner and self:PricesDeliveredWithoutScan()
                local agedOut, restamped = false, false
                if not scanner and not alone and not unsigned then
                    agedOut, restamped = registryRowAgedOut(self)
                end
                local none
                if earnable and not delivers then
                    none = BBB.LocaleLabel("CMD_STATUS_PRICES_NONE",
                        "in-game prices: none yet. Scan this auction house to get them right away")
                    priceArm = "SCAN"
                elseif agedOut and restamped then
                    -- A returning player's realm: the app fetches it again once the next save
                    -- carries this login's date.
                    none = BBB.LocaleLabel("CMD_STATUS_PRICES_NONE_AFTER_RELOAD",
                        "in-game prices: none yet; the desktop app delivers this realm's"
                        .. " prices within the hour after your next /reload or logout")
                    priceArm = "AFTER_RELOAD"
                elseif agedOut then
                    -- This login did not renew the row, so no `/reload` helps.
                    none = BBB.LocaleLabel("CMD_STATUS_PRICES_NONE_SHUT",
                        "in-game prices: none right now")
                    priceArm = "SHUT"
                elseif delivers and realmAwaitsFlush(self) then
                    -- A Classic realm the app learns of at the next save.
                    none = BBB.LocaleLabel("CMD_STATUS_PRICES_NONE_AFTER_FLUSH",
                        "in-game prices: none yet; the desktop app delivers this realm's"
                        .. " prices after your next /reload or logout")
                    priceArm = "AFTER_FLUSH"
                elseif (delivers or (not scanner and not unsigned)) and liveSlotsLoad(self) then
                    none = BBB.LocaleLabel("CMD_STATUS_PRICES_NONE_DELIVERED_LIVE",
                        "in-game prices: none right now; the desktop app delivers them,"
                        .. " and they load on their own within minutes, or at once on /reload")
                    priceArm = "LIVE"
                elseif delivers or (not scanner and not alone and not unsigned) then
                    none = BBB.LocaleLabel("CMD_STATUS_PRICES_NONE_DELIVERED",
                        "in-game prices: none right now — the desktop app delivers"
                        .. " them; /reload picks them up")
                    priceArm = "RELOAD"
                else
                    none = BBB.LocaleLabel("CMD_STATUS_PRICES_NONE_SHUT",
                        "in-game prices: none right now")
                    priceArm = "SHUT"
                end
                prices[#prices + 1] = none
            elseif window then
                local text = BBB.FormatLabel("CMD_STATUS_PRICES_OPEN",
                    "in-game prices: %s for another %s", displayRealmKey(self), window)
                -- One addition only, the most important first: nothing loaded, a line switched off,
                -- then prices that outlived the consent.
                if not windowHasRows then
                    text = text .. emptyDeliveryText(self)
                elseif displaysDark then
                    text = preferenceQualifier(text)
                elseif self:IsScanUploadSupported()
                    and not self:MarketCollectionConsented() then
                    -- Prices stay open after consent is withdrawn until the desktop app next writes
                    -- its settings. Not on Retail, where having no market consent is normal.
                    text = text .. BBB.LocaleLabel("CMD_STATUS_PRICES_REVOKED",
                        " — delivered while you were signed in")
                end
                prices[#prices + 1] = text
            else
                prices[#prices + 1] = preferenceQualifier(
                    BBB.FormatLabel("CMD_STATUS_PRICES_CONTINUOUS",
                        "in-game prices: %s, delivered", displayRealmKey(self))
                    .. emptyDeliveryText(self))
            end
        end
    end
    if visitLine ~= nil then report({ visitLine }) end
    local okSaved, fileRow, logoutRow, retentionRow = pcall(savedDataSegments, self)
    if okSaved then
        report(fileRow)
        report(logoutRow)
        report(retentionRow)
    end
    -- Chat named only the first of these.
    local startupFaults = rawget(self, "_startupFaults")
    if type(startupFaults) == "table" then
        for i = 1, math.min(#startupFaults, 5) do
            local fault = tostring(startupFaults[i])
            fault = BBB.SafeEcho and BBB.SafeEcho(fault, 200) or fault
            report({ i == 1 and (fault .. BBB.LocaleLabel("CMD_FAULT_REPORT",
                " — please report it at bootybaybroker.com.")) or fault })
        end
    end
    local priceRow = #prices > 0 and #said + 1 or nil
    report(prices)
    if self.BagLineNoticeText then
        local okBags, bagsLine = pcall(self.BagLineNoticeText, self)
        if okBags and type(bagsLine) == "string" then report({ bagsLine }) end
    end
    if self.LiveStatusText then
        local okLive, liveLine = pcall(self.LiveStatusText, self)
        if okLive and type(liveLine) == "string" then report({ liveLine }) end
    end
    if self.HostSkinStatusText then
        local okHost, hostLine = pcall(self.HostSkinStatusText, self)
        if okHost and type(hostLine) == "string" then report({ hostLine }) end
    end
    -- Only when one of the page's checks of the game failed or changed.
    if self.FarmsCheckText and type(self.FarmsPageOffered) == "function" and self:FarmsPageOffered() then
        local okFarms, farmsLine = pcall(self.FarmsCheckText, self)
        if okFarms and type(farmsLine) == "string" then report({ farmsLine }) end
    end
    if self.FarmDocumentsStatusRows then
        local okDocs, docRows = pcall(self.FarmDocumentsStatusRows, self)
        if okDocs and type(docRows) == "table" then
            for _, row in ipairs(docRows) do report({ row }) end
        end
    end
    -- What the client would not load of the window's look, such as its font.
    local look = BBB.FIRST_OPEN == true and type(BBB.UI) == "table" and BBB.UI.Theme or nil
    if type(look) == "table" and type(look.diagnostics) == "function" then
        local okLook, notes = pcall(look.diagnostics)
        for _, note in ipairs(okLook and type(notes) == "table" and notes or {}) do
            if type(note.text) == "string" then report({ note.text }) end
        end
    end
    report(scan)
    if BBB.FIRST_OPEN == true then slash.leadWithVerdict(self, said, priceRow, priceArm, dated) end
    self:PrintReport(said)
end

-- Answers "is it working" first: prices for which realm and how fresh, else why there are none and
-- what brings them. That sentence replaces the price row; a reason without a sentence keeps its
-- row.
function slash.leadWithVerdict(self, said, priceRow, priceArm, dated)
    -- An unreadable identity leads. Where it also closes the prices, and the price row would only
    -- say that this realm is not served, no price row or verdict follows.
    local health = identityWords.health(self)
    if health and (identityWords.realmUnknown(self)
        or (health.prices ~= nil and (priceArm == nil or priceArm == "NO_LANE"))) then
        if priceRow ~= nil and said[priceRow] ~= nil then table.remove(said, priceRow) end
        table.insert(said, 1, slash.identityVerdict(self, health))
        return
    end
    slash.priceVerdict(self, said, priceRow, priceArm, dated)
    if health then table.insert(said, 1, slash.identityVerdict(self, health)) end
end

-- An install that syncs nothing hears about prices alone. With a partial fault the realm is known,
-- so only the parts not read are listed.
function slash.identityVerdict(self, health)
    local alone = keptLocally(self)
    if alone and (health.fault == "unresolved" or health.prices == "realm") then
        return BBB.LocaleLabel("CMD_STATUS_VERDICT_IDENTITY_STANDALONE", "Prices are paused"
            .. " until the game names your realm.")
    elseif health.fault == "unresolved" then
        return BBB.LocaleLabel("CMD_STATUS_VERDICT_IDENTITY", "Prices and sync are paused"
            .. " until the game names your realm.")
    elseif health.fault ~= "partial" then
        return BBB.LocaleLabel("CMD_STATUS_VERDICT_IDENTITY_UNCONFIRMED", "Your realm cannot"
            .. " be confirmed, so sync is paused until it is confirmed.")
    end
    local unread = {}
    for _, part in ipairs(type(health.missing) == "table" and health.missing or {}) do
        if part ~= "realm" then unread[#unread + 1] = part end
    end
    local parts = self:IdentityPartsText(unread)
    if health.prices ~= nil and alone then
        return BBB.FormatLabel("CMD_STATUS_VERDICT_IDENTITY_PARTIAL_PRICES_STANDALONE", "Prices are"
            .. " paused until the game gives the rest of your character's details (%s).",
            parts)
    elseif health.prices ~= nil then
        return BBB.FormatLabel("CMD_STATUS_VERDICT_IDENTITY_PARTIAL_PRICES", "Prices and sync are"
            .. " paused until the game gives the rest of your character's details (%s).",
            parts)
    end
    return BBB.FormatLabel("CMD_STATUS_VERDICT_IDENTITY_PARTIAL", "Sync is paused until the game"
        .. " gives the rest of your character's details (%s).", parts)
end

-- The age is said only where no row below gives it (`dated`, by source).
function slash.priceVerdict(self, said, priceRow, priceArm, dated)
    local realm = loginNote.realm(self)
    if loginNote.priced(self) then
        local age, words = loginNote.newestAge(self)
        local _, source = loginNote.observedAt(self)
        if words == "newest" and type(dated) == "table" and source ~= nil and dated[source] then
            words = nil
        end
        local verdict
        if words == "newest" then
            verdict = BBB.FormatLabel("CMD_STATUS_VERDICT_PRICED",
                "Prices for %s are loaded, newest %s.", realm, age)
        elseif words == "delivered" then
            verdict = BBB.FormatLabel("CMD_STATUS_VERDICT_PRICED_DELIVERED",
                "Prices for %s are loaded, %s.", realm, age)
        else
            verdict = BBB.FormatLabel("CMD_STATUS_VERDICT_PRICED_NO_AGE",
                "Prices for %s are loaded.", realm)
        end
        table.insert(said, 1, verdict)
        return
    end
    local sentence = priceArm ~= nil and slash.VERDICTS[priceArm] or nil
    if sentence ~= nil and priceRow ~= nil and said[priceRow] ~= nil then
        table.remove(said, priceRow)
    end
    if sentence == nil then sentence = slash.VERDICTS.NONE end
    table.insert(said, 1, sentence(realm))
end

slash.VERDICTS = {
    OFF = function()
        return BBB.LocaleLabel("CMD_STATUS_VERDICT_OFF", "Prices are switched off in this"
            .. " version of the addon, so none show in the game.")
    end,
    NONE = function(realm)
        return BBB.FormatLabel("CMD_STATUS_VERDICT_NONE", "No prices for %s right now.", realm)
    end,
    -- Where no scan starts by itself, name the press that starts one.
    SCAN = function(realm)
        local okAuto, auto = pcall(BBB.AutoscanEnabled, BBB)
        if not (okAuto and auto == true) then
            return BBB.FormatLabel("CMD_STATUS_VERDICT_SCAN_PRESS", "No prices for %s yet. Visit"
                .. " an auctioneer and press \"Scan now\".", realm)
        end
        return BBB.FormatLabel("CMD_STATUS_VERDICT_SCAN", "No prices for %s yet. A scan of the"
            .. " auction house here prices it at once.", realm)
    end,
    LIVE = function(realm)
        return BBB.FormatLabel("CMD_STATUS_VERDICT_LIVE", "No prices for %s yet. They load on"
            .. " their own within minutes while the desktop app is running, or at once on"
            .. " /reload.", realm)
    end,
    RELOAD = function(realm)
        return BBB.FormatLabel("CMD_STATUS_VERDICT_RELOAD", "No prices for %s yet. They load at"
            .. " your next /reload once the desktop app has written them.", realm)
    end,
    AFTER_RELOAD = function(realm)
        return BBB.FormatLabel("CMD_STATUS_VERDICT_AFTER_RELOAD", "No prices for %s yet. The"
            .. " desktop app delivers them within the hour after your next /reload or logout.",
            realm)
    end,
    AFTER_FLUSH = function(realm)
        return BBB.FormatLabel("CMD_STATUS_VERDICT_AFTER_FLUSH", "No prices for %s yet. The"
            .. " desktop app delivers them after your next /reload or logout.", realm)
    end,
    FOREVER_REGION = function(realm)
        return BBB.FormatLabel("CMD_STATUS_VERDICT_FOREVER_REGION", "No prices for %s yet. WoW"
            .. " Forever prices are delivered in the Americas and Europe, so here they come"
            .. " only from your own scans.", realm)
    end,
    FOREVER_HARDCORE = function()
        return BBB.LocaleLabel("CMD_STATUS_VERDICT_FOREVER_HARDCORE",
            "WoW Forever hardcore realms have no prices yet.")
    end,
    RULESET = function()
        return BBB.LocaleLabel("CMD_STATUS_VERDICT_RULESET", "The game does not say whether this"
            .. " WoW Forever realm is hardcore, so no prices load here.")
    end,
    NO_LANE = function(realm)
        return BBB.FormatLabel("CMD_STATUS_VERDICT_NO_LANE", "Prices are not delivered to %s."
            .. " They reach supported Retail, TBC, MoP Classic, Season of Discovery and WoW"
            .. " Forever realms.", realm)
    end,
}
slash.VERDICTS.SHUT = slash.VERDICTS.NONE

-- Only the first line carries the addon's name, where FirstOpen.lua has PrintMore.
function BBB:PrintReport(lines)
    for i, text in ipairs(lines) do
        if i > 1 and type(self.PrintMore) == "function" then
            self:PrintMore(text)
        else
            self:Print(text)
        end
    end
end

function slash.standalone(self)
    if type(self.IsStandalone) ~= "function" then return false end
    local ok, standalone = pcall(self.IsStandalone, self)
    return ok and standalone == true
end

function slash.visitRecorded(self)
    if type(self.GlobalTable) ~= "function" then return false end
    local ok, scanner = pcall(self.GlobalTable, self, "scanner")
    return ok and type(scanner) == "table" and type(scanner.lastVisit) == "table"
end

-- The rows a plain `/bbb help` keeps where FirstOpen.lua is loaded.
slash.HELP_SHORT = { status = true, market = true, scan = true, autoscan = true,
    tooltip = true, loot = true, settings = true, help = true }

-- `/bbb help`, and the answer to anything no arm took. `all` is `/bbb help all`.
function slash.helpBlock(self, ctx, all)
    -- ShellEnabled asks without opening the window, as the arms do.
    local shellOffered = false
    if type(BBB.UI) == "table" and type(BBB.UI.ShellEnabled) == "function" then
        local okShell, enabled = pcall(BBB.UI.ShellEnabled)
        shellOffered = okShell and enabled == true
    end
    -- An unknown or closed command gets its reason and one line, never the whole list, which would
    -- fill the chat on every typo.
    local refused = ctx.token ~= "" and ctx.token ~= "help" and ctx.token ~= "?" and not all
    local standalone = ctx.standalone
    if refused then
        local reason = closedSubcommandText(self, ctx)
            or BBB.FormatLabel("CMD_UNKNOWN",
                "'%s' isn't a BootyBayBroker command.", echoable(ctx.typed))
        -- Some reasons are written in lower case to fit into longer lines.
        self:PrintReport({ (reason:gsub("^%l", string.upper)), shellOffered
            and BBB.LocaleLabel("CMD_HELP_WINDOW",
                "Type /bbb help for the commands, or /bbb alone to open the BootyBayBroker"
                .. " window.")
            or BBB.LocaleLabel("CMD_HELP_REFUSED_HINT", "Type /bbb help for the commands.") })
        return
    end
    -- Every row has the same condition as its arm, so help never offers a command that would fall
    -- through.
    local commands = {
        { "status", BBB.LocaleLabel("CMD_HELP_MEANING_STATUS",
            "whether this realm has prices yet, and anything switched off") },
    }
    -- The live part is named only where the desktop app offers live updates.
    local liveOffered = false
    if self.LiveSlotState then
        local okLive, live = pcall(self.LiveSlotState, self)
        liveOffered = okLive and type(live) == "table"
    end
    commands[#commands + 1] = { "sync", liveOffered
        and BBB.LocaleLabel("CMD_HELP_MEANING_SYNC_LIVE",
            "load the desktop app's newest data if a live update is due, then write"
            .. " your collected data to disk; the UI reloads")
        or BBB.LocaleLabel("CMD_HELP_MEANING_SYNC",
            "write your collected data to disk now; the UI reloads") }
    if self.PrintCharacterStatus then
        -- Gold is recorded on every edition; bags and auctions need their files and the character
        -- consent.
        local lanes = { BBB.LocaleLabel("CMD_HELP_LANE_GOLD", "gold") }
        if self.CharacterCollectionAllowed and self:CharacterCollectionAllowed() then
            if self.InitInventory then
                lanes[#lanes + 1] =
                    BBB.LocaleLabel("CMD_HELP_LANE_INVENTORY", "inventory")
            end
            if self.InitOwnedAuctions then
                lanes[#lanes + 1] =
                    BBB.LocaleLabel("CMD_HELP_LANE_AUCTIONS", "auctions")
            end
        end
        local list = lanes[1]
        for i = 2, #lanes do
            list = list .. (i == #lanes
                and BBB.FormatLabel("CMD_HELP_LANE_LAST", " and %s", lanes[i])
                or BBB.FormatLabel("CMD_HELP_LANE_NEXT", ", %s", lanes[i]))
        end
        commands[#commands + 1] = { "characters", BBB.FormatLabel("CMD_HELP_CHARACTERS",
            "%s stored for your characters", list) }
    end
    -- InitBlackMarket exists only where BlackMarket.lua is loaded; every edition has
    -- PrintBmahStatus.
    if self.InitBlackMarket and not standalone then
        commands[#commands + 1] = { "bmah", BBB.LocaleLabel("CMD_HELP_MEANING_BMAH",
            "Black Market snapshots this account has stored") }
    end
    if self.PrintWorkflowTasks then
        commands[#commands + 1] = { "tasks", standalone
            and BBB.LocaleLabel("CMD_HELP_MEANING_TASKS_STANDALONE",
                "task lists need the desktop app; your own lists are in Shopping, Auctioning"
                .. " and Crafting")
            or BBB.LocaleLabel("CMD_HELP_MEANING_TASKS",
                "your task list; /bbb tasks ack <number> acknowledges a note") }
    end
    if ctx.shoppingReadable and self.ShoppingRefresh and shellOffered then
        commands[#commands + 1] = { "shop", BBB.LocaleLabel("CMD_HELP_MEANING_SHOP",
            "work your shopping list at the auction house, one confirmed buy"
            .. " at a time; /bbb shop add <item> [quantity] [max price] adds a line") }
    end
    if type(self.WatchState) == "function" then
        commands[#commands + 1] = { "watch", BBB.LocaleLabel("CMD_HELP_MEANING_WATCH",
            "what Watch is doing and how fast the auction house answers it; /bbb watch stop"
            .. " ends it") }
    end
    if type(self.FarmsPageOffered) == "function" and self:FarmsPageOffered() then
        commands[#commands + 1] = { "route", BBB.LocaleLabel("CMD_HELP_MEANING_ROUTE",
            "the farms that pay you best an active hour; /bbb route stop ends a ride or a trip") }
    end
    -- Needs no window: both commands answer in chat without one.
    if self.AuctioningRefresh then
        commands[#commands + 1] = { "auctioning",
            BBB.LocaleLabel("CMD_HELP_MEANING_AUCTIONING",
                "your post queue, one confirmed post at a time") }
    end
    if self.CancelScanRescan then
        commands[#commands + 1] = { "cancelscan",
            BBB.LocaleLabel("CMD_HELP_MEANING_CANCELSCAN",
                "check your own listings against the market, then cancel the"
                .. " ones you choose") }
    end
    if shellOffered and type(BBB.UI) == "table" and type(BBB.UI.MarketShow) == "function" then
        commands[#commands + 1] = { "market", BBB.LocaleLabel("CMD_HELP_MEANING_MARKET",
            "every item with a price at your auction house; /bbb market <name> searches it") }
    end
    -- The find arm's own condition: Holdings.lua loaded (Retail and WoW Forever).
    if type(self.HoldingsFind) == "function" then
        commands[#commands + 1] = { "find", BBB.LocaleLabel("CMD_HELP_MEANING_FIND",
            "which of your characters hold an item: /bbb find linen") }
    end
    -- Read at call time, because CraftAdapter.lua loads later. The row names `/bbb craft reset`
    -- because it lifts a refusal without a reload.
    if type(BBB.CRAFT_SLASH_WORDS) == "table" and BBB.CRAFT_SLASH_WORDS[""] == true
        and self.CraftSlashCommand then
        commands[#commands + 1] = { "craft",
            BBB.LocaleLabel("CMD_HELP_MEANING_CRAFT",
                "your craft queue (nothing is crafted until you press Craft next); /bbb craft"
                .. " reset lets you try again after the game refuses a craft") }
    end
    -- Diagnostics such as `locations`, `probe`, `verify` and `record` are never listed. This row
    -- names `allow`, because a mail refusal tells the player to use it.
    if ctx.logisticsReadable and self.RefreshLogisticsSection and shellOffered
        and self.AllowMailRecipient and self.MailRecipientAllowlist then
        commands[#commands + 1] = { "logistics",
            BBB.LocaleLabel("CMD_HELP_MEANING_LOGISTICS",
                "your warehouse, mail, vendor and destroy lists. /bbb logistics"
                .. " allow <name> lets this addon mail a character it has never seen,"
                .. " and /bbb logistics forget <name> undoes that. /bbb logistics unskip"
                .. " <item> stops skipping it") }
    end
    if self.StartScan
        and ctx.scannerPref and not retailWithoutLane(self) then
        -- Says nothing about automatic scans, which may be off here.
        commands[#commands + 1] = { "scan", BBB.LocaleLabel("CMD_HELP_MEANING_SCAN",
            "start a scan of this auction house now") }
        -- Advertised only where a sweep lane exists, matching the handler above, with
        -- this install's default (Bridge.lua AutoscanDefault): off where the app
        -- delivers with no scan, on without the app, and on, unqualified, under an
        -- older app; Retail's is one default for every install, so it names no app.
        if self:HasSweepLane() then
            local meaning
            local okRetail, retail = pcall(self.RetailOwnScanMarket, self)
            if okRetail and retail == true and BBB.RETAIL_AUTOSCAN_DEFAULT ~= true then
                meaning = BBB.LocaleLabel("CMD_HELP_MEANING_AUTOSCAN_OFF",
                    "say whether automatic auction scanning is on (off by default), or set"
                    .. " it with autoscan on / autoscan off")
            elseif okRetail and retail == true then
                meaning = BBB.LocaleLabel("CMD_HELP_MEANING_AUTOSCAN_ON",
                    "say whether automatic auction scanning is on (on by default), or set"
                    .. " it with autoscan on / autoscan off")
            elseif not self:AutoscanDefault() then
                meaning = BBB.LocaleLabel("CMD_HELP_MEANING_AUTOSCAN",
                    "say whether automatic auction scanning is on (off by default with"
                    .. " the desktop app), or set it with autoscan on / autoscan off")
            elseif self:IsStandalone() then
                meaning = BBB.LocaleLabel("CMD_HELP_MEANING_AUTOSCAN_ALONE",
                    "say whether automatic auction scanning is on (on by default without"
                    .. " the desktop app), or set it with autoscan on / autoscan off")
            else
                meaning = BBB.LocaleLabel("CMD_HELP_MEANING_AUTOSCAN_ON",
                    "say whether automatic auction scanning is on (on by default), or set"
                    .. " it with autoscan on / autoscan off")
            end
            commands[#commands + 1] = { "autoscan", meaning }
            -- Both calls are guarded: `table.concat` raises on a non-string, and a failure may cost
            -- only this row.
            if self.GetScanPace and self.SetScanPace and self.GetScanPaceNames
                and self.GetScanPaceOptions and not sweepIsOneRequest(self) then
                local okNames, names = pcall(self.GetScanPaceNames, self)
                if okNames and type(names) == "table" then
                    local okJoined, joined = pcall(table.concat, names, ", ")
                    if okJoined then
                        commands[#commands + 1] = { "pace",
                            BBB.FormatLabel("CMD_HELP_MEANING_PACE",
                                "how quickly the auction scan finishes, against how"
                                    .. " smoothly the game runs while it does: %s",
                                joined) }
                    end
                end
            end
        end
    end
    if self.OpenPasteImport and self:CanReceivePriceDelivery() and shellOffered
        and not standalone then
        commands[#commands + 1] = { "paste", BBB.LocaleLabel("CMD_HELP_MEANING_PASTE",
            "paste the prices the desktop app copied for this game, without a reload") }
    end
    if ctx.recordReadable.ledger and self.LedgerState then
        commands[#commands + 1] = { "ledger",
            BBB.LocaleLabel("CMD_HELP_MEANING_LEDGER",
                "the sales, purchases and fees this character has recorded") }
    end
    if ctx.recordReadable.dashboard and self.DashboardBlockIds then
        commands[#commands + 1] = { "dashboard",
            BBB.LocaleLabel("CMD_HELP_MEANING_DASHBOARD",
                "your gold across characters, your daily net, and your own auctions") }
    end
    if self.PeerLaneAvailable and self:PeerLaneAvailable() then
        commands[#commands + 1] = { "peers", BBB.LocaleLabel("CMD_HELP_MEANING_PEERS",
            "share auction scans with your guild and group; /bbb peers on, off or ask") }
    end
    commands[#commands + 1] = { "website", BBB.LocaleLabel("CMD_HELP_MEANING_WEBSITE",
        "the website's address, ready to copy") }
    commands[#commands + 1] = { "perf", BBB.LocaleLabel("CMD_HELP_MEANING_PERF",
        "what this addon costs the game right now: memory, frame time, frames and saved data") }
    if slash.pressesKept() then
        commands[#commands + 1] = { "presses", BBB.LocaleLabel("CMD_HELP_MEANING_PRESSES",
            "how long Post, Buy next and Cancel next took to be ready again; /bbb presses reset"
            .. " clears the times") }
    end
    -- Last before `help`, so that a default chat frame still shows them.
    if priceLinesReachable(self)
        and ctx.tooltipPref then
        -- The full list also explains the tooltip's two figures, which nothing else in the game
        -- does.
        commands[#commands + 1] = { "tooltip", BBB.FIRST_OPEN == true and not all and ctx.token ~= ""
            and BBB.LocaleLabel("CMD_HELP_MEANING_TOOLTIP_SHORT",
                "show or hide the prices on item tooltips with /bbb tooltip on or off")
            or BBB.LocaleLabel("CMD_HELP_MEANING_TOOLTIP_TERMS",
            "show or hide the prices on item tooltips with /bbb tooltip on or off. Min buyout"
            .. " is the cheapest listing when the auction house was last read. Market value"
            .. " is a typical price, steadier than one listing") }
    end
    -- Separate from the tooltip row, so one corrupt setting hides only its own.
    if priceLinesReachable(self)
        and ctx.bagsPref then
        commands[#commands + 1] = { "bags", BBB.LocaleLabel("CMD_HELP_MEANING_BAGS",
            "show or hide the total value of your bags on the bag window; /bbb bags on or off"
                .. " sets it") }
    end
    if type(self.PreferenceOffered) == "function" and self:PreferenceOffered("farms") then
        commands[#commands + 1] = { "farms", BBB.LocaleLabel("CMD_HELP_MEANING_FARMS",
            "show or hide farm routes and chests; /bbb farms on or off sets it") }
    end
    if type(BBB.BagSpaceToggle) == "function" then
        commands[#commands + 1] = { "space", BBB.LocaleLabel("CMD_HELP_MEANING_SPACE",
            "what costs least to give up when your bags are full") }
    end
    if type(BBB.LootSessionToggle) == "function" and BBB.LOOT_SESSION_ENABLED ~= false then
        commands[#commands + 1] = { "loot", BBB.LocaleLabel("CMD_HELP_MEANING_LOOT",
            "what you looted this session, its worth and gold per hour") }
    end
    if type(BBB.ItemLockReach) == "table" and type(BBB.ItemLockReach.command) == "function" then
        commands[#commands + 1] = { "lock", BBB.LocaleLabel("CMD_HELP_MEANING_LOCK",
            "click items to lock or unlock them; type it again when done") }
    end
    if type(BBB.LevelingBannerToggle) == "function" then
        commands[#commands + 1] = { "step", BBB.LocaleLabel("CMD_HELP_MEANING_STEP",
            "your leveling route's current step on a banner") }
    end
    if BBB.FIRST_OPEN == true and self:WhatsNew() ~= nil then
        commands[#commands + 1] = { "new", BBB.LocaleLabel("CMD_HELP_MEANING_NEW",
            "what recent versions added") }
    end
    if BBB.FIRST_OPEN == true and shellOffered then
        commands[#commands + 1] = { "settings", BBB.LocaleLabel("CMD_HELP_MEANING_SETTINGS",
            "open the settings, or find one: /bbb settings minimap") }
    end
    commands[#commands + 1] = { "help", BBB.LocaleLabel("CMD_HELP_MEANING_HELP",
        "this list, and what each command is for") }
    -- A plain listing keeps the everyday rows. When bare `/bbb` could not open the window, all are
    -- listed, because chat is then the only way to them.
    if BBB.FIRST_OPEN == true and not all and ctx.token ~= "" then
        local kept = {}
        for _, command in ipairs(commands) do
            if slash.HELP_SHORT[command[1]] then kept[#kept + 1] = command end
        end
        kept[#kept][2] = BBB.LocaleLabel("CMD_HELP_MEANING_HELP_SHORT",
            "these commands; /bbb help all lists every one")
        commands = kept
    end
    local lines = { BBB.LocaleLabel("CMD_HELP_HEADER", "Type /bbb followed by one of these:") }
    for _, command in ipairs(commands) do
        lines[#lines + 1] = "  " .. BBB.FormatLabel("CMD_HELP_ROW", "%s — %s",
            command[1], command[2])
    end
    -- Bare `/bbb` has no row of its own, so it is named last, and only where the window can open.
    if shellOffered and ctx.token ~= "" then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_HELP_WINDOW_SECTIONS",
            "Type /bbb alone to open the BootyBayBroker window, or /bbb and a"
            .. " section's name (/bbb mail) to open that section.")
    end
    -- Only when bare `/bbb` could not open the window.
    if ctx.token == "" then
        local typedForms = {}
        for i, command in ipairs(commands) do typedForms[i] = "/bbb " .. command[1] end
        lines[#lines + 1] = BBB.FormatLabel("CMD_HELP_TYPED", "Commands: %s",
            table.concat(typedForms, BBB.JoinSeparator()))
    end
    self:PrintReport(lines)
end

-- ── The `/bbb` arms ─────────────────────────────────────────────────────────
--
-- One handler per verb, called as (self, arg, ctx). `arg` is what followed the verb, in lower case
-- and without spaces: `tasks ack 2` gives `ack2`. `ctx` is what `slash.context` read. A handler
-- answers true when it handled the command; anything else gets the reason from
-- `closedSubcommandText`, so an unusable command never confirms a change.

-- Counts as handled only when the window opened.
slash.arms[""] = function(self)
    if not self.ToggleUIWindow then return false end
    local opened, shown = pcall(self.ToggleUIWindow, self)
    return opened and shown
end

-- The panel's Scan now calls StartScan directly and still runs when the scanner setting is
-- unreadable; test_auction_tab checks that.
function slash.arms.scan(self, arg, ctx)
    if arg ~= "" or not (self.StartScan and ctx.scannerPref) or retailWithoutLane(self) then
        return false
    end
    self:StartScan(true) -- explicit manual boost (prints progress)
    return true
end

function slash.arms.characters(self, arg)
    if arg ~= "" or not self.PrintCharacterStatus then return false end
    self:PrintCharacterStatus()
    return true
end

-- Where the game has a Black Market, `closedSubcommandText` explains why an install without the app
-- has no data. Elsewhere PrintBmahStatus says that the version has none.
function slash.arms.bmah(self, arg, ctx)
    if arg ~= "" or not self.PrintBmahStatus then return false end
    if ctx.standalone and self.InitBlackMarket then return false end
    self:PrintBmahStatus()
    return true
end

-- Diagnostics from Verify.lua for bug reports, so not in the help list. Each checks its own method.
slash.TASK_DIAGNOSTICS = {
    adapters = "PrintWorkflowAdapters", receipts = "PrintWorkflowQueues",
    support = "PrintWorkflowSupport", search = "PrintWorkflowSearchBudget",
}

-- Without a task list, Retail and WoW Forever open the Tasks page, which says how to get one. False
-- when there is a list or the player hid the page.
function slash.tasksPage(self)
    local ui = BBB.UI
    if BBB.FIRST_OPEN ~= true or not self.WorkflowPlanState or type(ui) ~= "table"
        or type(ui.SectionHidden) ~= "function" or ui.SectionHidden("tasks")
        or self:WorkflowPlanState().status ~= "none" or not openedShell(self) then
        return false
    end
    slash.showSection("tasks")
    return true
end

-- On every edition: task lists check their own consent when read.
function slash.arms.tasks(self, arg)
    -- The number is a position in the order `/bbb tasks` prints.
    local ack = arg:match("^ack(%d*)$")
    if ack and self.AcknowledgeWorkflowTask then
        self:AcknowledgeWorkflowTask(ack)
        return true
    end
    if arg == "" and self.PrintWorkflowTasks then
        -- First, because this read is what notices an expired list.
        if self.CaptureWorkflowPlanReceipts then self:CaptureWorkflowPlanReceipts() end
        if not slash.tasksPage(self) then self:PrintWorkflowTasks() end
        return true
    end
    local diagnostic = slash.TASK_DIAGNOSTICS[arg]
    if diagnostic and self[diagnostic] then
        self[diagnostic](self)
        return true
    end
    return false
end

-- Read-only. `run`, `run on` and `run off` are its post recorder, which answers false to any other
-- word.
function slash.arms.probe(self, arg)
    local run = arg:match("^run(.*)$")
    if run ~= nil and self.ProbeRunCommand then return self:ProbeRunCommand(run) end
    if arg ~= "" or not self.RunCapabilityProbe then return false end
    self:RunCapabilityProbe()
    return true
end

function slash.arms.verify(self, arg)
    if arg ~= "" or not self.RunActionVerify then return false end
    self:RunActionVerify()
    return true
end

-- Only the first three lines, with a link to the rest in Settings.
function slash.arms.new(self, arg)
    if arg ~= "" or BBB.FIRST_OPEN ~= true then return false end
    local version, lines = self:WhatsNew(3)
    if version == nil then return false end
    -- Each line names its own version, because they come from several.
    local out = { BBB.LocaleLabel("CMD_NEW_HEADER", "New in recent versions:") }
    for i = 1, #lines do out[#out + 1] = "  " .. (self:WhatsNewLine(i) or lines[i]) end
    local _, all = self:WhatsNew()
    local link = #all > #lines and self.WhatsNewLink and self:WhatsNewLink() or nil
    if link ~= nil then out[#out + 1] = "  " .. link end
    self:PrintReport(out)
    return true
end

-- Retail and WoW Forever only; elsewhere `errors` is an unknown word.
function slash.arms.errors(self, arg)
    if BBB.FIRST_OPEN ~= true or not self.PrintErrorLog then return false end
    return self:PrintErrorLog(arg)
end

-- `true` marks the player's own choice, so the window remembers the section.
function slash.showSection(id)
    local frame = BBB.UI and BBB.UI.WindowFrame and BBB.UI.WindowFrame()
    if type(frame) == "table" and type(frame.Select) == "function" then
        frame:Select(id, true)
    end
end

-- `add` hands on the words as typed, because an item link is case-sensitive and holds spaces. The
-- bare form counts as handled only when the window opened.
function slash.arms.shop(self, arg, ctx)
    local add = ctx.rest:match("^[Aa][Dd][Dd]%f[%s%z|](.-)$")
    if add ~= nil and self.ShoppingSlashAdd then
        self:ShoppingSlashAdd(add)
        return true
    end
    if arg ~= "" or not (ctx.shoppingReadable and self.ShoppingRefresh)
        or not openedShell(self) then
        return false
    end
    slash.showSection("shopping")
    return true
end

-- WoW Forever only. Chat gets counts and times, never a price.
function slash.arms.watch(self, arg)
    if type(self.WatchState) ~= "function" then return false end
    if arg == "stop" then
        if self:WatchStop("player") then
            self:Print(self:WatchStopText("player"))
        else
            self:Print(BBB.LocaleLabel("CMD_WATCH_OFF", "Watch is not running."))
        end
        return true
    end
    if arg ~= "" then return false end
    self:PrintReport(self:WatchReadout())
    return true
end

-- The words after `market` go into its search as typed, because an item link is case-sensitive.
-- `categories` alone compares our category list with the auction house's own.
function slash.arms.market(self, arg, ctx)
    if ctx.rest:lower() == "categories" and type(self.MarketCategoriesDiff) == "function" then
        self:Print(slash.marketCategories(self))
        return true
    end
    local ui = BBB.UI
    if type(ui) ~= "table" or type(ui.MarketShow) ~= "function" then return false end
    local ok, where = pcall(ui.MarketShow, ctx.rest)
    return ok and where ~= nil
end

-- Retail and WoW Forever only.
function slash.arms.space(self, arg, ctx)
    if arg ~= "" or type(BBB.BagSpaceToggle) ~= "function" then return false end
    local ok, done = pcall(BBB.BagSpaceToggle)
    return ok and done ~= false
end

-- Retail and WoW Forever only. Bare, it switches the lock mode. `trace` is a diagnostic and not in
-- the help list.
function slash.arms.lock(self, arg, ctx)
    if arg == "" then
        local reach = BBB.ItemLockReach
        if type(reach) ~= "table" or type(reach.command) ~= "function" then return false end
        local ok, line = pcall(reach.command)
        if ok and type(line) == "string" and line ~= "" then self:Print(line) end
        return ok
    end
    local trace = BBB.ItemLockTrace
    if type(trace) ~= "table" or type(trace.command) ~= "function" then return false end
    return trace.command(arg) == true
end

-- Who of the player's characters holds an item (Holdings.lua, Retail and WoW Forever only),
-- answered in chat alone. Where its file did not load, the word is not a command.
function slash.arms.find(self, arg, ctx)
    if type(self.HoldingsFind) ~= "function" then return false end
    self:HoldingsFind(ctx.rest)
    return true
end

-- Retail and WoW Forever only.
function slash.arms.loot(self, arg, ctx)
    if arg ~= "" or type(BBB.LootSessionToggle) ~= "function" then return false end
    local ok, done = pcall(BBB.LootSessionToggle)
    return ok and done == true
end

-- WoW Forever only.
function slash.arms.step(self, arg, ctx)
    if arg ~= "" or type(BBB.LevelingBannerToggle) ~= "function" then return false end
    local ok, done = pcall(BBB.LevelingBannerToggle)
    return ok and done == true
end

-- The first difference between the two lists, in the client's own words, else why none was found.
function slash.marketCategories(self)
    local ok, difference, why, count = pcall(self.MarketCategoriesDiff, self)
    if ok and type(difference) == "string" then return echoable(difference, 240) end
    if ok and why == "match" then
        return BBB.FormatLabel("MARKET_CATEGORIES_MATCH",
            "The Market's %s categories match the auction house's.",
            BBB.GroupDigits(tostring(tonumber(count) or 0)))
    end
    if ok and why == "unloaded" then
        return BBB.LocaleLabel("MARKET_CATEGORIES_UNREAD",
            "Open the auction house first: its categories are read there.")
    end
    return BBB.LocaleLabel("MARKET_CATEGORIES_UNCOMPARED",
        "The Market's categories could not be compared with the auction house's here.")
end

-- Asks for the method alone: without a window it still answers with the queue's state.
function slash.arms.auctioning(self, arg)
    if arg ~= "" or not self.AuctioningRefresh then return false end
    if openedShell(self) then
        slash.showSection("auctioning")
        return true
    end
    -- `ready` has no sentence in the section, so chat has one. Anything unreadable claims nothing.
    local state
    local okState, answer = pcall(self.AuctioningState, self)
    if okState and type(answer) == "string" then state = answer end
    local sentence
    if state and BBB.UI and type(BBB.UI.AuctioningStateLabel) == "function" then
        local okText, text = pcall(BBB.UI.AuctioningStateLabel, state)
        -- Some are written in lower case to follow a title.
        if okText and type(text) == "string" then
            sentence = type(BBB.UI.OpenOnCapital) == "function" and BBB.UI.OpenOnCapital(text)
                or text
        end
    end
    if sentence == nil and state == "ready" then
        sentence = BBB.LocaleLabel("CMD_AUCTIONING_READY",
            "Your post queue is ready; open the auction house to work it.")
    end
    self:Print(sentence or BBB.LocaleLabel("CMD_AUCTIONING_UNAVAILABLE",
        "The post queue could not be read here."))
    return true
end

-- This only reads and proposes. Every cancel still takes its own confirmation in the section.
function slash.arms.cancelscan(self, arg)
    if arg ~= "" or not self.CancelScanRescan then return false end
    local okState, state = pcall(self.CancelScanState, self)
    -- Asked before the press, which would reduce these to a word such as `plan_stale`.
    local stateText
    if okState then
        if state == "ah_closed" then
            stateText = BBB.LocaleLabel("CMD_CANCELSCAN_CLOSED",
                "Open the auction house first. The cancel scan"
                .. " reads the listings in front of you.")
        elseif state == "no_listings" then
            stateText = BBB.LocaleLabel("AUC_CANCEL_NO_LISTINGS",
                "You have nothing listed here. Post from your"
                .. " bags on the Auctioning tab, then scan.")
        elseif state == "wrong_scope" then
            stateText = BBB.LocaleLabel("AUC_CANCEL_WRONG_SCOPE",
                "these cancel tasks belong to another character or realm.")
        end
    end
    if stateText then
        self:Print(slash.chatSentence(stateText))
        return true
    end
    local okRan, started, reason = pcall(self.CancelScanRescan, self)
    if okRan and started == true then
        self:Print(BBB.LocaleLabel("CMD_CANCELSCAN_STARTED",
            "Checking your own listings against the market."))
        return true
    end
    local sentence
    if okRan and type(reason) == "string" then sentence = slash.cancelScanRefusal(self, reason) end
    self:Print(sentence and slash.chatSentence(sentence)
        or BBB.LocaleLabel("CMD_CANCELSCAN_UNAVAILABLE",
            "The cancel scan did not start, and the reason could not be read."))
    return true
end

-- `/bbb craft` opens the Crafting section and `/bbb craft reset` lifts the session's refusal. The
-- adapter publishes its words and loads later, so they are read at call time. A mistyped word then
-- gets the command list and not "not available".
function slash.arms.craft(self, arg)
    local word = arg:match("^(%a*)$")
    local words = BBB.CRAFT_SLASH_WORDS
    if word == nil or type(words) ~= "table" or words[word] ~= true
        or not self.CraftSlashCommand then
        return false
    end
    local handled, ran = pcall(self.CraftSlashCommand, self, word)
    if not handled or ran ~= true then
        self:Print(BBB.LocaleLabel("CMD_CRAFT_UNAVAILABLE",
            "Crafting is not available here."))
    end
    return true
end

-- Prints first and opens the section second, because the printed lines are the answer. Works with
-- recording switched off, and says so.
function slash.arms.ledger(self, arg, ctx)
    if arg ~= "" or not (ctx.recordReadable.ledger and self.LedgerState) then
        return false
    end
    printRecordLines(self, ledgerLines, ledgerUnreadableText)
    if not slash.sayHidden(self, "ledger") then selectedSection(self, "ledger") end
    return true
end

-- Opens first: the section is built when first selected, and the printed lines read it.
function slash.arms.dashboard(self, arg, ctx)
    if arg ~= "" or not (ctx.recordReadable.dashboard and self.DashboardBlockIds) then
        return false
    end
    local ui = BBB.UI
    local hidden = type(ui) == "table" and type(ui.SectionHidden) == "function"
        and ui.SectionHidden("dashboard") == true
    if not hidden then selectedSection(self, "dashboard") end
    printRecordLines(self, dashboardLines, dashboardUnbuiltText)
    if hidden then slash.sayHidden(self, "dashboard") end
    return true
end

-- The address is the answer; the window to copy it from may fail silently.
function slash.arms.website(self, arg)
    if arg ~= "" then return false end
    self:Print(BBB.FormatLabel("CMD_WEBSITE", "The BootyBayBroker website is %s",
        tostring(BBB.WEBSITE_URL)))
    local shell = self.UI
    if type(shell) == "table" and type(shell.ShowWebsiteAddress) == "function" then
        pcall(shell.ShowWebsiteAddress)
    end
    return true
end

-- Read at call time, because PeerPrices.lua publishes its own words.
function slash.arms.peers(self, arg)
    local word = arg:match("^(%a*)$")
    local words = BBB.PEER_SLASH_WORDS
    if word == nil or type(words) ~= "table" or words[word] ~= true
        or not self.PeerSlashCommand then
        return false
    end
    self:PeerSlashCommand(word)
    return true
end

-- Puts a character on this market's mail allowlist or takes one off, such as a guild alt this addon
-- has never seen. `allow` never toggles: the Mail section tells the player to type it, and typing
-- it twice must not undo it.
function slash.logisticsAllow(self, verb, nameArg, ctx)
    if nameArg ~= "" then
        -- As typed, with its spaces, because a WoW Forever character has a first and a last name.
        local typedName = ctx.rest:lower():match("^" .. verb .. "%s+(.-)$")
        if typedName then typedName = typedName:gsub("%s+", " ") end
        if typedName == nil or typedName == "" then typedName = nameArg end
        local shown = slash.displayName(typedName)
        local held = {}
        local okList, listed = pcall(self.MailRecipientAllowlist, self)
        if okList and type(listed) == "table" then
            for _, name in ipairs(listed) do
                if type(name) == "string" then held[BBB.FoldCase(name)] = true end
            end
        end
        if verb == "forget" then
            -- The list shows one entry for several spellings of a realm, so the store is asked
            -- about the one typed.
            local okDrop, dropped = false, false
            if type(self.ForgetMailRecipient) == "function" then
                okDrop, dropped = pcall(self.ForgetMailRecipient, self, shown)
            end
            if okDrop and dropped then
                self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_REMOVED",
                    "%s will not be offered as a mail recipient any more.", shown))
            elseif okDrop and okList and type(listed) == "table"
                and not held[BBB.FoldCase(typedName)] then
                self:Print(BBB.FormatLabel("CMD_LOGISTICS_FORGET_ABSENT",
                    "%s is not on this realm's mail list.", shown))
            else
                self:Print(BBB.LocaleLabel("CMD_LOGISTICS_ALLOW_UNREADABLE",
                    "That list could not be changed here."))
            end
        elseif held[BBB.FoldCase(typedName)] then
            self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_ALREADY",
                "%s is already on this realm's mail list.", shown))
        else
            local okAdd, added, why = pcall(self.AllowMailRecipient, self, shown)
            if okAdd and added and why == "already" then
                self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_ALREADY",
                    "%s is already on this realm's mail list.", shown))
            elseif okAdd and added and why == "session" then
                -- Held only in memory until the realm can be read.
                self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_SESSION",
                    "%s may be offered as a mail recipient this session; it is saved once this realm can be read.",
                    shown))
            elseif okAdd and added then
                self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_ADDED",
                    "%s may now be offered as a mail recipient.", shown))
            elseif okAdd and why == "full" then
                self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_FULL",
                    "That list already holds %d names; take one off with /bbb logistics"
                    .. " forget <name> first.",
                    math.floor(tonumber(BBB.MAIL_ALLOWED_RECIPIENTS_MAX) or 24)))
            elseif okAdd and why == "markets_full" then
                -- Refused, so no other market's list is dropped to make room.
                self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_MARKETS_FULL",
                    "You can only keep %d mail lists. To make room, log in on a realm with one"
                    .. " and remove every name from its list.",
                    math.floor(tonumber(BBB.MAIL_ALLOWED_RECIPIENT_MARKETS_MAX) or 20)))
            elseif okAdd and why == "invalid_name" then
                self:Print(BBB.LocaleLabel("CMD_LOGISTICS_ALLOW_INVALID",
                    "That is not a character name this addon can mail."))
            else
                self:Print(BBB.LocaleLabel("CMD_LOGISTICS_ALLOW_UNREADABLE",
                    "That list could not be changed here."))
            end
        end
    end
    -- Printed after every change, so the player sees the result.
    local okList, listed = pcall(self.MailRecipientAllowlist, self)
    if not okList or type(listed) ~= "table" then listed = {} end
    if #listed == 0 then
        self:Print(BBB.LocaleLabel("CMD_LOGISTICS_ALLOW_EMPTY",
            "No characters are on this realm's mail list yet."))
    else
        self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_HEADER",
            "Characters on the mail list for %s:",
            displayMarketKey(self)))
        for _, name in ipairs(listed) do
            self:Print("  " .. tostring(name))
        end
    end
end

-- Prints this market's skip list. `unskip` is the only way back for an item that no row shows any
-- more.
function slash.logisticsIgnored(self, unskip)
    if unskip ~= nil then
        local okDrop, removed, why, key = pcall(self.UnskipLogistics, self, unskip)
        if okDrop and why == "invalid_key" then
            self:Print(BBB.LocaleLabel("CMD_LOGISTICS_UNSKIP_USAGE",
                "Name a skipped item as the list below shows it, or all, as in /bbb logistics unskip i:2589."))
        elseif okDrop and removed and unskip == "all" then
            self:Print(BBB.FormatLabel("CMD_LOGISTICS_UNSKIP_CLEARED",
                "Items cleared from this realm's skip list: %d.", removed))
        elseif okDrop and removed then
            self:Print(BBB.FormatLabel("CMD_LOGISTICS_UNSKIP_REMOVED",
                "%s is no longer skipped on this realm.", tostring(key)))
        elseif okDrop and why == "not_ignored" then
            -- `all` on an empty list needs no sentence, since the list below says it.
            if type(key) == "string" then
                self:Print(BBB.FormatLabel("CMD_LOGISTICS_UNSKIP_NOT_SKIPPED",
                    "%s is not skipped on this realm.", key))
            end
        else
            self:Print(BBB.LocaleLabel("CMD_LOGISTICS_ALLOW_UNREADABLE",
                "That list could not be changed here."))
        end
    end
    local ok, rows = pcall(self.LogisticsIgnoredList, self)
    if not ok or type(rows) ~= "table" then rows = {} end
    if #rows == 0 then
        self:Print(BBB.LocaleLabel("CMD_LOGISTICS_IGNORED_EMPTY",
            "Nothing is skipped on this realm."))
    else
        self:Print(BBB.FormatLabel("CMD_LOGISTICS_IGNORED_HEADER",
            "Items you asked this addon to skip on %s (%d of %d):",
            displayMarketKey(self), #rows,
            math.floor(tonumber(BBB.LOGISTICS_MAX_IGNORED) or 200)))
        for _, key in ipairs(rows) do
            self:Print("  " .. tostring(key))
        end
    end
end

-- `allow`, `forget`, `ignored` and `unskip` are letters too, so they are read before the section
-- word. A section word counts as handled only when the window opened.
function slash.arms.logistics(self, arg, ctx)
    if not ctx.logisticsReadable then return false end
    -- `%a` covers only ASCII, so bytes 128 to 255 are allowed for other names, as are a realm's
    -- digits, apostrophe and parentheses. AllowMailRecipient decides what a name may be.
    local allowArg = arg:match("^allow([%w%-'()\128-\255]*)$")
    if allowArg ~= nil and not slash.ALLOW_RESERVED[allowArg]
        and self.AllowMailRecipient and self.MailRecipientAllowlist then
        slash.logisticsAllow(self, "allow", allowArg, ctx)
        return true
    end
    -- Needs no reserved words, because removing can only narrow the list.
    local forgetArg = arg:match("^forget([%w%-'()\128-\255]*)$")
    if forgetArg ~= nil and self.ForgetMailRecipient and self.MailRecipientAllowlist then
        slash.logisticsAllow(self, "forget", forgetArg, ctx)
        return true
    end
    local unskip = arg:match("^unskip(.*)$")
    if (arg == "ignored" or unskip ~= nil) and self.LogisticsIgnoredList then
        slash.logisticsIgnored(self, unskip)
        return true
    end
    local section = arg:match("^%a*$") and logisticsSectionFor(self, arg)
    if section and self.RefreshLogisticsSection and openedShell(self) then
        slash.showSection(section)
        return true
    end
    return false
end

-- The sidebar's own words. They only open a section: `cancel` never starts a scan.
slash.arms.shopping = function(self, arg, ctx) return slash.arms.shop(self, arg, ctx) end
function slash.arms.crafting(self, arg)
    if arg == "" and self.CraftSlashCommand and openedShell(self) then
        slash.showSection("crafting")
        return true
    end
    return slash.arms.craft(self, arg)
end
for _, word in ipairs({ "warehouse", "mail", "vendor", "destroy" }) do
    slash.arms[word] = function(self, arg, ctx)
        if arg ~= "" then return false end
        return slash.arms.logistics(self, word, ctx)
    end
end
-- Opens the section; the one word `/bbb cancelscan` starts the scan.
function slash.arms.cancel(self, arg)
    if (arg ~= "" and arg ~= "scan") or not self.CancelScanRescan or not openedShell(self) then
        return false
    end
    slash.showSection("cancel")
    return true
end
-- Retail and WoW Forever call that section Undercuts. This starts no scan either.
function slash.arms.undercuts(self, arg)
    if BBB.FIRST_OPEN ~= true or arg ~= "" then return false end
    return slash.arms.cancel(self, "")
end
function slash.arms.myauctions(self, arg)
    if BBB.FIRST_OPEN ~= true or arg ~= "" or not slash.sectionHeld("myauctions")
        or not openedShell(self) then
        return false
    end
    slash.showSection("myauctions")
    return true
end
function slash.arms.my(self, arg)
    if arg ~= "auctions" then return false end
    return slash.arms.myauctions(self, "")
end
function slash.arms.settings(self, arg, ctx)
    if arg ~= "" then
        -- Searches the settings for the words as typed.
        local find = BBB.UI and BBB.UI.FindSettings
        return type(find) == "function" and find(ctx.rest) == true
    end
    if not openedShell(self) then return false end
    slash.showSection("settings")
    return true
end
slash.arms.options = slash.arms.settings
slash.arms.config = slash.arms.settings
-- Whether section `id` exists on this client.
function slash.sectionHeld(id)
    local sections = BBB.UI and BBB.UI.WINDOW_SECTIONS
    for _, held in ipairs(type(sections) == "table" and sections or {}) do
        if held == id then return true end
    end
    return false
end
-- WoW Forever only.
function slash.arms.leveling(self, arg)
    if arg ~= "" or not slash.sectionHeld("leveling") or not openedShell(self) then
        return false
    end
    slash.showSection("leveling")
    return true
end
-- WoW Forever only. `stop` ends a ride or a trip.
function slash.arms.route(self, arg)
    local page = type(self.FarmsPageOffered) == "function" and self:FarmsPageOffered()
    if arg == "" then
        if not page then return false end
        local off = slash.farmsOff(self)
        if not openedShell(self) then return false end
        -- With farms switched off, open the switch that turns them on.
        if off and type(BBB.UI.ShowSettings) == "function" then
            BBB.UI.ShowSettings("general", "farming")
        else
            slash.showSection("routes")
        end
        return true
    end
    -- A ride can still be stopped after the website took the page down.
    local withheld = type(self.FarmsWithheld) == "function" and self:FarmsWithheld()
    if not (page or withheld) or type(self.FarmRouteCommand) ~= "function" then return false end
    local line = self:FarmRouteCommand(arg)
    if line == nil then return false end
    self:Print(line)
    return true
end

-- The same page by its sidebar name, `/bbb farm routes`, or in one word. `/bbb farms` is the switch.
function slash.arms.farmroutes(self, arg)
    return arg == "" and slash.arms.route(self, "")
end
function slash.arms.farm(self, arg)
    return arg == "routes" and slash.arms.route(self, "")
end

function slash.farmsOff(self)
    return type(self.FarmsOn) == "function" and self:PreferenceOffered("farms")
        and self:FarmsOn() == false
end

function slash.arms.farms(self, arg)
    if arg ~= "" and arg ~= "on" and arg ~= "off" then return false end
    if type(self.PreferenceOffered) ~= "function" or not self:PreferenceOffered("farms") then
        return false
    end
    if arg ~= "" then self:SetPreference("farms", arg == "on") end
    self:Print(self:FarmsOn() ~= false
        and BBB.LocaleLabel("CMD_FARMS_ON", "Farms on.")
        or BBB.LocaleLabel("CMD_FARMS_OFF", "Farms off."))
    return true
end

-- The way back to a minimap button the player hid.
function slash.arms.minimap(self, arg)
    if arg ~= "" and arg ~= "on" and arg ~= "off" then return false end
    local ui = BBB.UI
    if type(ui) ~= "table" or type(ui.ShellEnabled) ~= "function" or not ui.ShellEnabled()
        or type(self.SetPreference) ~= "function" then
        return false
    end
    if type(ui.LauncherUnavailable) == "function" and ui.LauncherUnavailable() then
        self:Print(ui.LauncherUnavailableText())
        return true
    end
    local shown = arg == "on" or (arg == "" and self:Preference("window.minimap") ~= true)
    if self:SetPreference("window.minimap", shown) ~= true then return false end
    self:Print(shown and BBB.LocaleLabel("CMD_MINIMAP_ON", "Minimap button shown.")
        or BBB.LocaleLabel("CMD_MINIMAP_OFF", "Minimap button hidden."))
    return true
end

-- Where this character's items were read from, and when. A diagnostic, not in the help list: it
-- prints Locations.lua's own words untranslated, because checklists paste them.
function slash.arms.locations(self, arg, ctx)
    if arg ~= "" or not (ctx.locationsReadable and self.LocationsState) then
        return false
    end
    local okState, state = pcall(self.LocationsState, self)
    if not okState or type(state) ~= "table" then state = {} end
    if identityWords.realmUnknown(self) and identityWords.scanKeyed(self) then
        self:Print(BBB.LocaleLabel("CMD_LOCATIONS_HEADER_HERE",
            "Where this character's stock was read from on this realm:"))
    else
        self:Print(BBB.FormatLabel("CMD_LOCATIONS_HEADER",
            "Where this character's stock was read from on %s:",
            displayRealmKey(self)))
    end
    self:Print("  " .. BBB.FormatLabel("CMD_LOCATIONS_STATE",
        "bank %s, mailbox %s, settings %s",
        state.bankOpen and BBB.LocaleLabel("CMD_LOCATIONS_OPEN", "open")
            or BBB.LocaleLabel("CMD_LOCATIONS_SHUT", "shut"),
        state.mailOpen and BBB.LocaleLabel("CMD_LOCATIONS_OPEN", "open")
            or BBB.LocaleLabel("CMD_LOCATIONS_SHUT", "shut"),
        tostring(state.settingsVersion or
            BBB.LocaleLabel("CMD_LOCATIONS_NO_SETTINGS", "not delivered"))))
    local okRecord, record = pcall(self.LocationRecord, self)
    local blocks = okRecord and type(record) == "table" and record.blocks or nil
    if type(blocks) ~= "table" or blocks[1] == nil then
        self:Print("  " .. BBB.LocaleLabel("CMD_LOCATIONS_NONE",
            "No reading has been taken on this character yet."))
        return true
    end
    for _, block in ipairs(blocks) do
        if type(block) == "table" then
            local count = type(block.rows) == "table" and #block.rows or 0
            local truncated = block.trunc and BBB.LocaleLabel(
                "CMD_LOCATIONS_TRUNCATED", " (truncated)") or ""
            local age = self:ScanAgeText(tonumber(block.at))
            self:Print("  " .. (count == 1
                and BBB.FormatLabel("CMD_LOCATIONS_BLOCK_ONE",
                    "%s: %s, %d row%s, read %s",
                    tostring(block.loc), tostring(block.cov), count, truncated, age)
                or BBB.FormatLabel("CMD_LOCATIONS_BLOCK",
                    "%s: %s, %d rows%s, read %s",
                    tostring(block.loc), tostring(block.cov), count, truncated, age)))
            -- Rows whose bonus ids could not be told apart (Retail).
            local ambRows = tonumber(block.ambRows) or 0
            if ambRows > 0 or block.ambTrunc then
                self:Print("    " .. BBB.FormatLabel("CMD_LOCATIONS_AMBIGUOUS",
                    "%d ambiguous rows, %d keys%s", ambRows,
                    type(block.amb) == "table" and #block.amb or 0,
                    block.ambTrunc and BBB.LocaleLabel(
                        "CMD_LOCATIONS_TRUNCATED", " (truncated)") or ""))
            end
        end
    end
    return true
end

-- On every edition: gold is recorded everywhere, and only a reload saves it.
function slash.arms.sync(self, arg)
    if arg ~= "" then return false end
    -- Load a due live update first. If that fails, the reload still runs.
    if self.ConsumeLiveSlot then
        local okLive, landed = pcall(self.ConsumeLiveSlot, self, "sync")
        if okLive and landed == true then
            self:Print(BBB.LocaleLabel("LIVE_SYNC_LOADED",
                "Loaded the desktop app's newest data."))
        end
    end
    self:RequestSync()
    return true
end

-- Only where the desktop app delivers prices, because it is what copies them.
function slash.arms.paste(self, arg, ctx)
    if arg ~= "" or not self.OpenPasteImport or not self:CanReceivePriceDelivery()
        or ctx.standalone then
        return false
    end
    return pasteOpened(self)
end

-- `on` and `off` set the state, so a macro or a second press cannot turn it back.
function slash.setDisplay(pref, arg)
    if arg == "" then
        pref.enabled = not pref.enabled
    else
        pref.enabled = arg == "on"
    end
end

-- The Settings page shows the same switch.
function slash.changed(self, id)
    if type(self.PreferenceChanged) == "function" then self:PreferenceChanged(id) end
end

-- Offered while no prices are open too, because the switch applies to the next ones.
function slash.arms.tooltip(self, arg, ctx)
    if arg ~= "" and arg ~= "on" and arg ~= "off" then return false end
    if not priceLinesReachable(self) or not ctx.tooltipPref then
        return false
    end
    local pref = ctx.tooltipPref
    slash.setDisplay(pref, arg)
    slash.changed(self, "tooltip")
    if type(self.RefreshPinnedItemWindow) == "function" then
        pcall(self.RefreshPinnedItemWindow, self)
    end
    self:Print(pref.enabled
        and BBB.LocaleLabel("CMD_TOOLTIP_ON", "Tooltip price line on.")
        or BBB.LocaleLabel("CMD_TOOLTIP_OFF", "Tooltip price line off."))
    return true
end

function slash.arms.bags(self, arg, ctx)
    if arg ~= "" and arg ~= "on" and arg ~= "off" then return false end
    if not priceLinesReachable(self) or not ctx.bagsPref then
        return false
    end
    local pref = ctx.bagsPref
    slash.setDisplay(pref, arg)
    slash.changed(self, "bags")
    self:Print(pref.enabled
        and BBB.LocaleLabel("CMD_BAGS_ON", "Bag value line on.")
        or BBB.LocaleLabel("CMD_BAGS_OFF", "Bag value line off."))
    -- The bag line is a standing frame and does not redraw by itself.
    if self.RefreshBagValue then self:RefreshBagValue() end
    if self.BagLineNoticeText then
        local okNotice, notice = pcall(self.BagLineNoticeText, self)
        if okNotice and notice then self:Print(notice) end
    end
    return true
end

-- Asks whether a scan is possible here, not for the consent, which must not hide the switch. `on`
-- and `off` set the choice. The bare form only reports, so asking cannot turn a default into a
-- choice.
function slash.arms.autoscan(self, arg, ctx)
    if arg ~= "" and arg ~= "on" and arg ~= "off" then return false end
    if not (self.StartScan and self:HasSweepLane()
        and ctx.scannerPref) then
        return false
    end
    if arg == "" then
        local enabled, origin = self:AutoscanEnabled()
        self:Print(autoscanLine(self, enabled, origin) .. BBB.LocaleLabel("CMD_AUTOSCAN_HOW",
            ". Type /bbb autoscan on or /bbb autoscan off to change it."))
        return true
    end
    ctx.scannerPref.enabled = arg == "on"
    slash.changed(self, "autoscan")
    self:Print(autoscanLine(self, ctx.scannerPref.enabled))
    return true
end

-- Only where scans read page by page. Shared with the Settings row.
function BBB:ScanPaceOffered()
    if not (self.StartScan and self.GetScanPace and self.SetScanPace
        and self.GetScanPaceNames and self.GetScanPaceOptions) then
        return false
    end
    if sweepIsOneRequest(self) or not self:HasSweepLane() then return false end
    return self:ProfileTable("scanner") ~= nil
end

-- How much of each frame a scan may take. Scanner.lua owns the names and their meanings.
function slash.arms.pace(self, arg, ctx)
    local tier = arg:match("^(%a*)$")
    if not (tier and self:ScanPaceOffered()
        and ctx.scannerPref
        -- This sets the pace, which is also the test of the name.
        and (tier == "" or acceptedPace(self, tier))) then
        return false
    end
    local okPace, current = pcall(self.GetScanPace, self)
    -- After a raise, `current` holds the error message and must not be printed.
    if not okPace or type(current) ~= "string" then current = nil end
    local okOptions, options = pcall(self.GetScanPaceOptions, self)
    if not okOptions or type(options) ~= "table" then options = EMPTY_PACE_OPTIONS end
    if tier == "" then
        -- The current pace, then a row for each name.
        if current then
            self:Print(BBB.FormatLabel("CMD_PACE_HEADER", "Auction scan pace: %s",
                current))
        end
        -- A malformed entry costs only its own row.
        for _, option in ipairs(options) do
            local name = type(option) == "table" and option[1] or nil
            if type(name) == "string" then
                local meaning = option[2]
                if type(meaning) == "string" then
                    -- The indent is added here, because translation tools strip leading spaces.
                    self:Print("  " .. BBB.FormatLabel("CMD_HELP_ROW", "%s — %s",
                        name, meaning))
                else
                    self:Print("  " .. BBB.FormatLabel("CMD_PACE_ROW_BARE", "%s",
                        name))
                end
            end
        end
        return true
    end
    slash.changed(self, "pace")
    -- The pace is already set. If it cannot be read back, confirm nothing.
    if current then
        local meaning
        for _, option in ipairs(options) do
            if type(option) == "table" and option[1] == current
                and type(option[2]) == "string" then
                meaning = option[2]
            end
        end
        if meaning then
            self:Print(BBB.FormatLabel("CMD_PACE_SET_MEANING",
                "Auction scan pace: %s — %s (this install only)",
                current, meaning))
        else
            self:Print(BBB.FormatLabel("CMD_PACE_SET",
                "Auction scan pace: %s (this install only)", current))
        end
    end
    return true
end

-- A recorder for bug reports (Recorder.lua), not in the help list.
function slash.arms.record(self, arg)
    local word = arg:match("^(%a*)$")
    if word == nil or not self.RunActionRecorder then return false end
    self:RunActionRecorder(word)
    return true
end

function slash.arms.status(self, arg)
    if arg ~= "" then return false end
    slash.statusReport(self)
    return true
end

-- Not in the help list. Clears this character's record of its realm.
function slash.arms.realm(self, arg)
    if arg ~= "forget" or type(self.ForgetIdentityRecord) ~= "function" then return false end
    self:ForgetIdentityRecord()
    -- The player's own scan prices move to the realm the identity now gives.
    if type(self.ScanStoreRepairRealmKey) == "function" then
        pcall(self.ScanStoreRepairRealmKey, self)
    end
    self:Print(BBB.LocaleLabel("CMD_REALM_FORGOTTEN", "This character's realm record is cleared."))
    return true
end

-- ── /bbb perf: what the addon costs the game ────────────────────────────────
--
-- Only the client can say what a frame costs. Read-only: it never turns a profiler on and names no
-- price.

-- From its `C_` namespace first, then the older global.
function slash.clientApi(namespace, member)
    local ns = rawget(_G, namespace)
    if type(ns) == "table" then
        local ok, fn = pcall(function() return ns[member] end)
        if ok and type(fn) == "function" then return fn end
    end
    local legacy = rawget(_G, member)
    if type(legacy) == "function" then return legacy end
    return nil
end

-- A finite number of zero or more, or nil.
function slash.clientNumber(fn, ...)
    local value = BBB.ClientCall(fn, ...)
    value = tonumber(value)
    if value == nil or value ~= value or value < 0 or value >= math.huge then return nil end
    return value
end

function slash.perfFigure(value)
    if value >= 10 then return groupDigits(math.floor(value + 0.5)) end
    return ("%.1f"):format(value)
end

-- The addon's memory, and that of the live updates the client has loaded.
function slash.perfMemory(self)
    local get = rawget(_G, "GetAddOnMemoryUsage")
    local own
    if type(get) == "function" then
        BBB.ClientCall(rawget(_G, "UpdateAddOnMemoryUsage"))
        own = slash.clientNumber(get, "BootyBayBroker")
    end
    if not own then
        return BBB.LocaleLabel("CMD_PERF_MEMORY_UNREADABLE",
            "memory: this version of the game does not report it")
    end
    local loadedFn = slash.clientApi("C_AddOns", "IsAddOnLoaded")
    local slotsKB, slots = 0, 0
    for i = 1, math.floor(BBB.StoredBudget(BBB.LIVE_SLOT_COUNT)) do
        local name = ("BootyBayBroker_Live%02d"):format(i)
        if loadedFn and BBB.ClientCall(loadedFn, name) then
            slots = slots + 1
            slotsKB = slotsKB + (slash.clientNumber(get, name) or 0)
        end
    end
    return BBB.FormatLabel("CMD_PERF_MEMORY", "memory: %s KB, live updates %s KB (%d loaded)",
        slash.perfFigure(own), slash.perfFigure(slotsKB), slots)
end

-- From the client's own addon profiler, else from script profiling where the player turned it on.
function slash.perfTime(self)
    local profiler = rawget(_G, "C_AddOnProfiler")
    local enum = rawget(_G, "Enum")
    local metric = type(enum) == "table" and rawget(enum, "AddOnProfilerMetric") or nil
    if type(profiler) == "table" and type(metric) == "table" then
        local enabled, get = nil, nil
        pcall(function() enabled, get = profiler.IsEnabled, profiler.GetAddOnMetric end)
        if BBB.ClientCall(enabled) == true and type(get) == "function" then
            local function read(name) return slash.clientNumber(get, "BootyBayBroker", metric[name]) end
            local session, recent, peak = read("SessionAverageTime"), read("RecentAverageTime"),
                read("PeakTime")
            local over5, over50 = read("CountTimeOver5Ms"), read("CountTimeOver50Ms")
            if session and recent and peak and over5 and over50 then
                return BBB.FormatLabel("CMD_PERF_FRAME_TIME",
                    "frame time: %s ms on average, %s ms lately, %s ms at most; %d frames"
                    .. " over 5 ms, %d over 50 ms", slash.perfFigure(session),
                    slash.perfFigure(recent), slash.perfFigure(peak), over5, over50)
            end
        end
    end
    local cvar = slash.clientApi("C_CVar", "GetCVar")
    local cpu = rawget(_G, "GetAddOnCPUUsage")
    if cvar and type(cpu) == "function" and tostring(BBB.ClientCall(cvar, "scriptProfile")) == "1" then
        BBB.ClientCall(rawget(_G, "UpdateAddOnCPUUsage"))
        local spent = slash.clientNumber(cpu, "BootyBayBroker")
        local now = slash.clientNumber(rawget(_G, "GetTime"))
        if spent and now and slash.loadedAt and now > slash.loadedAt then
            return BBB.FormatLabel("CMD_PERF_SCRIPT_TIME",
                "script time: %s ms since the last reload, %s ms a minute",
                slash.perfFigure(spent), slash.perfFigure(spent / ((now - slash.loadedAt) / 60)))
        end
    end
    return BBB.LocaleLabel("CMD_PERF_SCRIPT_OFF",
        "script time: not measured; /console scriptProfile 1 then /reload measures it, and"
        .. " slows the game a little while it is on")
end

-- Marks the top frames of our docks as ours. They have no names and hang off UIParent or the game's
-- own frames, so perfFrames could not recognise them. `Pane` answers a record that holds the frame.
slash.DOCK_ROOT_METHODS = { "Content", "Panel", "ToggleHolder", "Pane" }
slash.DOCK_ROOT_FIELD = { Pane = "frame" }

function slash.perfDockRoots(owned)
    local ids = type(BBB._introspect) == "table" and BBB._introspect.DockIds or nil
    local byId = type(BBB.UI) == "table" and BBB.UI.DockById or nil
    if type(ids) ~= "function" or type(byId) ~= "function" then return end
    local okIds, list = pcall(ids)
    if not okIds or type(list) ~= "table" then return end
    for _, id in ipairs(list) do
        local okDock, dock = pcall(byId, id)
        if okDock and type(dock) == "table" then
            for _, method in ipairs(slash.DOCK_ROOT_METHODS) do
                local fn = dock[method]
                local okRoot, root = false, nil
                if type(fn) == "function" then okRoot, root = pcall(fn, dock) end
                local key = slash.DOCK_ROOT_FIELD[method]
                if okRoot and key ~= nil and type(root) == "table" then root = rawget(root, key) end
                if okRoot and type(root) == "table" then owned[root] = true end
            end
        end
    end
end

-- Counts frames with our name or a named parent of ours, and those of our docks. Private event
-- frames and BootyBayBrokerInventoryExport's frames are left out.
function slash.perfFrames(self)
    local unreadable = BBB.LocaleLabel("CMD_PERF_FRAMES_UNREADABLE",
        "frames: this version of the game does not report them")
    local enumerate = rawget(_G, "EnumerateFrames")
    if type(enumerate) ~= "function" then return unreadable end
    local owned, total, shown, ticking = {}, 0, 0, 0
    pcall(slash.perfDockRoots, owned)
    local function ours(frame)
        local node, chain = frame, 0
        while type(node) == "table" and chain < 32 do
            local known = owned[node]
            if known ~= nil then return known end
            local okName, name = pcall(node.GetName, node)
            if okName and type(name) == "string" and name:find("^BootyBayBroker") then
                local mine = not name:find("^BootyBayBrokerInventoryExport")
                owned[node] = mine
                return mine
            end
            local okParent, parent = pcall(node.GetParent, node)
            node, chain = okParent and parent or nil, chain + 1
        end
        return false
    end
    local ok = pcall(function()
        local frame = enumerate()
        while frame do
            -- A forbidden frame raises on every other method. A check that raises counts as
            -- forbidden.
            local isForbidden, forbidden = frame.IsForbidden, false
            if type(isForbidden) == "function" then
                local okCheck, answer = pcall(isForbidden, frame)
                forbidden = not okCheck or answer == true
            end
            if not forbidden then
                local okOurs, mine = pcall(ours, frame)
                owned[frame] = okOurs and mine or false
                if owned[frame] then
                    total = total + 1
                    local okShown, visible = pcall(frame.IsVisible, frame)
                    if okShown and visible then
                        shown = shown + 1
                        local okScript, script = pcall(frame.GetScript, frame, "OnUpdate")
                        if okScript and script ~= nil then ticking = ticking + 1 end
                    end
                end
            end
            frame = enumerate(frame)
        end
    end)
    if not ok then return unreadable end
    return BBB.FormatLabel("CMD_PERF_FRAMES", "frames: %d, %d shown, %d running every frame",
        total, shown, ticking)
end

-- Roughly how many bytes `value` takes on disk. Raw reads, so AceDB's defaults are not counted.
function slash.perfBytes(value, depth)
    local kind = type(value)
    if kind == "string" then return #value + 2 end
    if kind ~= "table" then return 8 end
    if depth > 24 then return 0 end
    local bytes = 4
    for key, inner in next, value do
        bytes = bytes + 6 + slash.perfBytes(key, depth + 1) + slash.perfBytes(inner, depth + 1)
    end
    return bytes
end

-- The share of what the game can safely load counts distinct saved values, as the game's limit
-- does, not bytes. The scan export's share of the account file is in bytes.
function slash.perfSaved(self)
    local budget = BBB.SavedVarsBudget
    local estimate = type(budget) == "table" and budget.Estimate or nil
    local account = rawget(_G, "BootyBayBrokerDB")
    local character = rawget(_G, "BootyBayBrokerCharDB")
    if type(estimate) ~= "function" or type(account) ~= "table" or type(character) ~= "table"
        or type(self.SavedVarsCharacterReading) ~= "function" then
        return nil
    end
    local _, safe = self:SavedVarsCharacterReading()
    local accountLiterals = estimate(account, "BootyBayBrokerDB")
    local characterLiterals = estimate(character, "BootyBayBrokerCharDB")
    if type(safe) ~= "number" or safe <= 0 or type(accountLiterals) ~= "number"
        or type(characterLiterals) ~= "number" then
        return nil
    end
    local accountBytes = slash.perfBytes(account, 0)
    local global = rawget(account, "global")
    local exports = type(global) == "table" and rawget(global, "exports") or nil
    local share = type(exports) == "table"
        and math.floor(slash.perfBytes(exports, 0) * 100 / accountBytes + 0.5) or 0
    return BBB.FormatLabel("CMD_PERF_SAVED",
        "saved data: account file about %s KB, %d%% of what the game can safely load (counted"
        .. " in distinct saved values, not bytes; %d%% of the file is the scan export); this"
        .. " character's about %s KB, %d%%",
        slash.perfFigure(accountBytes / 1024), math.floor(accountLiterals * 100 / safe), share,
        slash.perfFigure(slash.perfBytes(character, 0) / 1024),
        math.floor(characterLiterals * 100 / safe))
end

function slash.perfLastSweep(self)
    if type(self.GetLastScanOutcome) ~= "function" then return nil end
    local ok, outcome = pcall(self.GetLastScanOutcome, self)
    if not ok or type(outcome) ~= "table" then return nil end
    local worst, pack = tonumber(outcome.worstTurnMs), tonumber(outcome.packMs)
    if not (worst and pack and worst == worst and pack == pack and worst >= 0 and pack >= 0) then
        return nil
    end
    return BBB.FormatLabel("CMD_PERF_LAST_SCAN",
        "last scan: %s ms at most in one frame, %s ms to pack it", slash.perfFigure(worst),
        slash.perfFigure(pack))
end

function slash.perfPrices(self)
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED or type(self.PriceIndexResidency) ~= "function" then
        return nil
    end
    local okKey, key = pcall(self.GetDataKey, self)
    local ok, here, _, resident, pending = pcall(self.PriceIndexResidency, self,
        okKey and key or nil)
    if not ok or type(resident) ~= "number" or type(pending) ~= "number" then return nil end
    return here and BBB.FormatLabel("CMD_PERF_PRICES_HERE",
            "price data: %d realms decoded in memory, this one included; %d waiting on disk",
            resident, pending)
        or BBB.FormatLabel("CMD_PERF_PRICES",
            "price data: %d realms decoded in memory, not this one; %d waiting on disk",
            resident, pending)
end

function slash.perfTimers()
    if type(BBB.ClientAfterCounts) ~= "function" then return nil end
    local ok, waiting, armed = pcall(BBB.ClientAfterCounts)
    if not ok or type(waiting) ~= "number" or type(armed) ~= "number" then return nil end
    return BBB.FormatLabel("CMD_PERF_TIMERS",
        "timers waiting: %d (%d armed since the last reload)", waiting, armed)
end

-- How many figures the drawing test draws. None is a price.
slash.PERF_DRAWS = 1000

function slash.perfDrawRegion()
    local region = slash.drawRegion
    if region ~= nil then return region end
    local UI, create = BBB.UI, rawget(_G, "CreateFrame")
    if type(UI) ~= "table" or type(UI.MoneyText) ~= "function" or type(create) ~= "function" then
        return nil
    end
    local okHost, host = pcall(create, "Frame", nil, rawget(_G, "UIParent"))
    if not okHost or type(host) ~= "table" then return nil end
    pcall(host.Hide, host)
    local ok, money = pcall(UI.MoneyText, host, { mode = "table" })
    if not ok or type(money) ~= "table" or type(money.BindCopper) ~= "function"
        or type(money.SetCopper) ~= "function" then
        return nil
    end
    slash.drawRegion = money
    return money
end

-- How many KB the Lua heap grows when PERF_DRAWS figures are drawn. Every figure differs from the
-- one before and from the last reading's, so neither a repeat nor a string left in memory makes the
-- cost look smaller.
function slash.perfDrawKB(region, method, reading)
    local draw, n = region[method], slash.PERF_DRAWS
    local base = n * (tonumber(reading) or 0)
    draw(region, 1)
    local before = collectgarbage("count")
    for i = 1, n do draw(region, ((base + i) * 2654435761) % 1e10) end
    return math.max(0, collectgarbage("count") - before)
end

function slash.perfOr(value, form)
    value = tonumber(value)
    if value == nil or value ~= value or value < 0 or value >= math.huge then
        return RECORD_NO_FIGURE
    end
    return form(value)
end

-- The Market's counts and the last build's time, and what drawing costs with the Market's own
-- method against plain text. The garbage collector is held during both, where the client allows it.
function slash.perfMarket()
    local UI = BBB.UI
    local read = type(UI) == "table" and UI.MarketState or nil
    if type(read) ~= "function" then return nil end
    local ok, state = pcall(read)
    if not ok or type(state) ~= "table" or state.state == "idle" then
        return BBB.LocaleLabel("CMD_PERF_MARKET_IDLE", "market: not built yet")
    end
    local region = slash.perfDrawRegion()
    if region == nil then return nil end
    slash.perfReadings = (slash.perfReadings or 0) + 1
    local held = pcall(collectgarbage, "stop")
    local okBound, bound = pcall(slash.perfDrawKB, region, "BindCopper", slash.perfReadings)
    local okText, text = pcall(slash.perfDrawKB, region, "SetCopper", slash.perfReadings)
    if held then pcall(collectgarbage, "restart") end
    if not (okBound and okText) then return nil end
    local orDash, figure = slash.perfOr, slash.perfFigure
    return BBB.FormatLabel("CMD_PERF_MARKET",
        "market: %s items, %s names known and %s loading; last build %s ms; holds %s rows,"
        .. " %s sort orders and %s names; drawing %s prices costs %s KB (%s KB the plain way)",
        orDash(state.total, groupDigits), orDash(state.namesKnown, groupDigits),
        orDash(state.namesPending, groupDigits), orDash(state.buildMs, figure),
        orDash(state.rowsHeld, groupDigits), orDash(state.ordersHeld, groupDigits),
        orDash(state.namesHeld, groupDigits), groupDigits(slash.PERF_DRAWS), figure(bound),
        figure(text))
end

-- In this order. A reading that raises costs only its own row.
slash.PERF_ROWS = { "perfMemory", "perfTime", "perfFrames", "perfTimers", "perfSaved",
    "perfLastSweep", "perfPrices", "perfMarket" }

function slash.arms.perf(self, arg)
    if arg ~= "" then return false end
    self:Print(BBB.FormatLabel("CMD_PERF_HEADER", "BootyBayBroker v%s on %s:", BBB.version,
        slash.gameVersionName(self)))
    for _, name in ipairs(slash.PERF_ROWS) do
        local ok, text = pcall(slash[name], self)
        if ok and type(text) == "string" then self:Print("  " .. text) end
    end
    return true
end

-- ── /bbb presses: how soon the auction buttons were ready again ─────────────
--
-- UI/Confirm.lua keeps these for the session, on Retail and WoW Forever only.

-- Each family with the caption on its button.
slash.PRESS_FAMILIES = { { "post", "POST_NEXT" }, { "buy", "BUY_NEXT" }, { "cancel", "CANCEL_NEXT" } }

function slash.pressesKept()
    local ui = BBB.UI
    if type(ui) ~= "table" or type(ui.PressTimingsOn) ~= "function"
        or type(ui.PressTimings) ~= "function" then
        return false
    end
    local ok, on = pcall(ui.PressTimingsOn)
    return ok and on == true
end

-- One decimal, with the client's own decimal mark.
function slash.pressSeconds(seconds)
    local tenths = math.floor(seconds * 10 + 0.5)
    local mark = rawget(_G, "DECIMAL_SEPERATOR")
    if type(mark) ~= "string" or mark == "" or #mark > 4 or mark:find("%d") then mark = "." end
    return ("%d%s%d"):format(math.floor(tenths / 10), mark, tenths % 10)
end

function slash.pressesLine(name, row)
    local presses, greyed = tonumber(row.presses) or 0, tonumber(row.greyed) or 0
    local refused = tonumber(row.refused) or 0
    local median, worst = tonumber(row.median), tonumber(row.worst)
    if median == nil or worst == nil then
        return BBB.FormatLabel("CMD_PRESSES_LINE_UNTIMED",
            "%s — presses: %d · clicks while greyed: %d · refused: %d", name, presses, greyed,
            refused)
    end
    return BBB.FormatLabel("CMD_PRESSES_LINE",
        "%s — presses: %d · ready again in %s s (median), %s s (worst) · clicks while greyed:"
        .. " %d · refused: %d", name, presses, slash.pressSeconds(median),
        slash.pressSeconds(worst), greyed, refused)
end

function slash.arms.presses(self, arg)
    if not slash.pressesKept() then return false end
    local ui = BBB.UI
    if arg == "reset" and type(ui.ResetPressTimings) == "function" then
        pcall(ui.ResetPressTimings)
        self:Print(BBB.LocaleLabel("CMD_PRESSES_CLEARED", "Press timings cleared."))
        return true
    end
    if arg ~= "" then return false end
    local ok, timings = pcall(ui.PressTimings)
    if not ok or type(timings) ~= "table" then timings = {} end
    local said = false
    for _, family in ipairs(slash.PRESS_FAMILIES) do
        local row = timings[family[1]]
        if type(row) == "table" and ((tonumber(row.presses) or 0) > 0
            or (tonumber(row.greyed) or 0) > 0 or (tonumber(row.refused) or 0) > 0) then
            self:Print(slash.pressesLine(ui.ConfirmCaption(family[2]) or family[1], row))
            said = true
        end
    end
    if not said then
        self:Print(BBB.LocaleLabel("CMD_PRESSES_NONE", "No presses recorded this session."))
    end
    return true
end

function slash.arms.help(self, arg, ctx)
    local all = arg == "all" and BBB.FIRST_OPEN == true
    if arg ~= "" and not all then return false end
    slash.helpBlock(self, ctx, all)
    return true
end
slash.arms["?"] = slash.arms.help

-- Verbs that also take their argument attached (`/bbb pacefast`, `/bbb craftreset`).
slash.FUSED = { "pace", "craft" }

-- The input and the settings the arms need, read once. The settings are the live tables, so an arm
-- that writes to one changes the saved choice.
function slash.context(self, input)
    local raw = type(input) == "string" and input or ""
    local verb, rest = raw:match("^%s*(%S*)%s*(.-)%s*$")
    verb = verb:lower()
    -- WoW Forever's sidebar calls the Destroy section Disenchant.
    if verb == "disenchant" and self.CanDisenchant then verb = "destroy" end
    return {
        verb = verb,
        rest = rest,
        -- In lower case without any space.
        token = verb .. (rest:lower():gsub("%s+", "")),
        -- For the "isn't a command" line.
        typed = (raw:match("^%s*(.-)%s*$"):gsub("%s+", " ")),
        scannerPref = self.ProfileTable and self:ProfileTable("scanner"),
        tooltipPref = self.ProfileTable and self:ProfileTable("tooltip"),
        bagsPref = self.ProfileTable and self:ProfileTable("bags"),
        -- These sections are created on first write, so a missing one is normal. Each is read by
        -- itself, so a corrupt one closes only its own commands.
        shoppingReadable = profileSectionReadable(self, "shopping"),
        recordReadable = {
            ledger = profileSectionReadable(self, "ledger"),
            dashboard = profileSectionReadable(self, "dashboard"),
        },
        logisticsReadable = profileSectionReadable(self, "logistics"),
        locationsReadable = profileSectionReadable(self, "locations"),
        standalone = slash.standalone(self),
    }
end

-- The section each word opens. Retail and WoW Forever let the player hide sections.
slash.OPENS = {
    shop = "shopping", shopping = "shopping", market = "market", auctioning = "auctioning",
    cancel = "cancel", craft = "crafting", crafting = "crafting", leveling = "leveling",
    route = "routes", farm = "routes", farmroutes = "routes",
    mail = "mail", vendor = "vendor", warehouse = "warehouse",
    destroy = "destroy", undercuts = "cancel", my = "myauctions", myauctions = "myauctions",
}

-- A word for a section the player hid says so and opens nothing.
function slash.hiddenOpen(self, name, arg, ctx)
    local ui = BBB.UI
    if type(ui) ~= "table" or type(ui.SectionHidden) ~= "function" then return false end
    local id = slash.OPENS[name]
    if name == "logistics" then
        id = arg:match("^%a*$") and logisticsSectionFor(self, arg) or nil
    elseif name == "market" then
        if ctx.rest:lower() == "categories" then id = nil end
    elseif name == "my" then
        if arg ~= "auctions" then id = nil end
    elseif name == "farm" then
        if arg ~= "routes" then id = nil end
    elseif arg ~= "" and not (name == "cancel" and arg == "scan") then
        id = nil
    end
    if id == nil then return false end
    return slash.sayHidden(self, id)
end

-- Says where to bring a hidden section back, and answers whether it was hidden.
function slash.sayHidden(self, id)
    local ui = BBB.UI
    if type(ui) ~= "table" or type(ui.SectionHidden) ~= "function"
        or ui.SectionHidden(id) ~= true then
        return false
    end
    local word = type(ui.SectionLabel) == "function" and ui.SectionLabel(id) or id
    self:Print(BBB.FormatLabel("CMD_SECTION_HIDDEN",
        "%s is hidden; show it again in Settings, Sections.", word))
    return true
end

-- An item's link, or its whole name where the addon knows it, opens the Market on it (Retail and
-- WoW Forever).
function slash.openItem(self, ctx)
    local ui = BBB.UI
    if BBB.FIRST_OPEN ~= true or type(ui) ~= "table" or type(ui.MarketShow) ~= "function"
        or type(ui.MarketKnows) ~= "function" then
        return false
    end
    local ok, known = pcall(ui.MarketKnows, ctx.typed)
    if not ok or known ~= true then return false end
    if slash.sayHidden(self, "market") then return true end
    local opened, where = pcall(ui.MarketShow, ctx.typed)
    return opened and where ~= nil
end

-- Run the verb's arm (a FUSED verb carries its argument on it); anything no arm
-- handled that names no item gets the command list.
function slash.run(self, input)
    local ctx = slash.context(self, input)
    local name = ctx.verb
    if slash.arms[name] == nil then
        name = nil
        for _, fused in ipairs(slash.FUSED) do
            if ctx.verb:sub(1, #fused) == fused then
                name = fused
                break
            end
        end
    end
    ctx.arm = name
    if name and slash.hiddenOpen(self, name, ctx.token:sub(#name + 1), ctx) then return end
    if name and slash.arms[name](self, ctx.token:sub(#name + 1), ctx) then return end
    if slash.openItem(self, ctx) then return end
    slash.helpBlock(self, ctx)
end

-- Runs as the message handler, while the failed call is still on the stack that an error addon
-- reads. Under `pcall`, so a handler that raises costs only its own report.
local function handOnCommandFault(fault)
    local current = rawget(_G, "geterrorhandler")
    if type(current) == "function" then
        local okGet, handler = pcall(current)
        if okGet and type(handler) == "function" then pcall(handler, fault) end
    end
    return fault
end

-- AceConsole does not catch errors in a command, so this does.
function BBB:OnSlashCommand(input)
    local ok, fault = xpcall(function() return slash.run(self, input) end,
        handOnCommandFault)
    if not ok then self:ReportCommandFault(fault) end
end

-- Capped and stripped of escapes, because the message can carry what the player typed. An error
-- without a text still gets a name.
function BBB:ReportCommandFault(fault)
    local named, text = pcall(tostring, fault)
    if fault == nil or not named or type(text) ~= "string" or echoable(text) == "" then
        text = BBB.LocaleLabel("CMD_FAULT_UNNAMED", "An unnamed fault")
    end
    if type(BBB.NoteFault) == "function" then BBB.NoteFault("command", text) end
    self:Print(echoable(text, 200) .. BBB.LocaleLabel("CMD_FAULT_REPORT",
        " — please report it at bootybaybroker.com."))
end
