-- Core.lua — the AceAddon bootstrap: SavedVariables defaults, the collection policy,
-- OnInitialize/OnEnable and the `/bbb` slash handler. Requires the embedded Ace3 libs.
-- Invariants: every bootstrap step runs through step(), so one failure is named and
-- costs only itself; AceEvent holds one callback per (addon, event), so a shared event
-- goes through the Collectors fan-out (AddEventListener), never a second RegisterEvent;
-- RegisterEvent raises on an event the client does not publish, so optional events are
-- registered under pcall.

local ADDON_NAME, BBB = ...

local AceAddon = LibStub and LibStub("AceAddon-3.0", true)
if not AceAddon then
    -- Libs not present (a raw repo build). The message is shared with Constants.lua's
    -- addon compartment handler.
    print(BBB.LIBS_MISSING_MESSAGE)
    return
end

AceAddon:NewAddon(BBB, ADDON_NAME, "AceConsole-3.0", "AceEvent-3.0")

local DB_DEFAULTS = {
    profile = {
        -- Toggled by `/bbb tooltip`. AceDB persists the profile, so the choice
        -- survives a reload. `market` (unset: on) and `variants` (unset: off) have NO
        -- default: AceDB strips a stored value equal to a default at logout, so a
        -- player's choice equal to it would be lost if that default ever moved.
        tooltip = { enabled = true, stack = true, trend = true, change = "3d" },
        -- Toggled by `/bbb bags` (Bags.lua). Its own sub-table: a corrupt scalar in one
        -- surface's settings must not close the other.
        bags = { enabled = true },
        -- The Settings page's switches with no command of their own (Preferences.lua):
        -- the vendor's and the bank's panels, the profession window's two parts, the
        -- interface sounds and three chat notices. One sub-table per surface. The
        -- profession window's `basis` has NO default: unset reads market value where the
        -- window offers the choice (CraftOverlay.lua), and AceDB would strip a stored value
        -- equal to a default at logout, losing the player's choice.
        merchantdock = { enabled = true },
        bankdock = { enabled = true },
        craftOverlay = { rows = true, detail = true },
        sound = { enabled = true },
        chat = { scan = true, peers = true, vendor = true, watch = true },
        -- Watch's alert sound (AHWatch.lua, WoW Forever).
        watch = { sound = true },
        -- The price in the game's own Sell slot (AHSellSlot.lua, WoW Forever).
        sellSlot = { price = true },
        -- `copper`, every money field typed as one box in copper (Preferences.lua
        -- `money.copper`), has NO default: unset is off, the three coin boxes.
        moneyEntry = {},
        -- A bait listing is passed when pricing (BaitListing.lua, Retail and WoW Forever).
        -- `skip`, the switch, and `percent`, the step as the Settings page's choice id,
        -- have NO default: unset reads on at 20 (Preferences.lua), and AceDB would strip a
        -- stored value equal to a default at logout.
        bait = {},
        -- Where chests have been found, as marks on the map (ChestMarks.lua, WoW Forever).
        -- `marks`, the switch, and `locked`, the kinds that take lockpicking, have NO
        -- default: unset reads on and off (Preferences.lua), and AceDB would strip a stored
        -- value equal to a default at logout.
        chests = {},
        -- Farms, the Farm routes page and the chest marks together (Preferences.lua `farms`,
        -- WoW Forever). `enabled` has NO default: unset reads on, as `chests`.
        farms = {},
        -- `enabled`, the player's `/bbb autoscan on|off`, has NO default: unset, the
        -- install decides (Bridge.lua AutoscanEnabled), and AceDB would strip a stored
        -- value equal to a default at logout, losing the player's choice. `getAll` is an
        -- internal preference with no toggle. `pace` (`/bbb pace`) is a plain string
        -- whose tier names Scanner.lua owns; an unknown one reads as "balanced".
        scanner = { getAll = true, pace = "balanced" },
        -- The auctioning menu's local default operation, edited in the Auctioning
        -- section's Posting rules panel and validated by AHPost.lua's
        -- AuctioningDefaults, which falls back to these values. AceDB strips a value
        -- equal to its default at logout, so an untouched operation costs nothing. The
        -- two undercuts have NO default here: AuctioningDefaults answers theirs per
        -- client, and a typed one equal to a default would be stripped at logout.
        auctioning = {
            durationCode = "medium",
            floorPercent = 50, buyoutPercent = 95, ceilingPercent = 300, vendorFloor = true,
        },
    },
    global = {
        -- Scan exports the desktop helper reads. Flushed to disk only on /reload or logout.
        exports = {},
        -- A standalone install's own sweep summaries (ScanStore.lua's LOCAL_SCAN_STORE),
        -- never read by the helper. Declared so AceDB's logout sweep manages it (see
        -- `locations`); a market revocation keeps it, as it keeps every store that stays
        -- on this computer.
        localScanPrices = {},
        -- The Scan tab's page-by-page readings (BrowseWalk.lua), for the item tooltip alone;
        -- never read by the helper. Kept by a market revocation, as the local store is.
        pageScan = {},
        -- Realm registry: which region/realm/faction/version this account plays, so
        -- the desktop helper pulls the right price keys. Written on PLAYER_LOGIN.
        realms = {},
        -- Per-character captures (gold / inventory / own auctions) keyed by
        -- "<regionToken>/<normalizedRealm>/<charName>". Written by the collectors.
        characters = {},
        -- Where this character's stock is (Locations.lua), keyed the same way. A
        -- DEFAULT, not created on demand: AceDB's logout sweep strips only declared
        -- sub-tables, and an undeclared one keeps `sv.global` linked forever. Cleared
        -- whole by ApplyCollectionPolicy in both arms of a character revocation.
        locations = {},
        -- Black Market snapshots keyed by "<region>/<normalizedRealm>", the character
        -- keys' spelling (BlackMarket.lua migrates the old display-name key).
        bmah = {},
        -- Public item index (Names.lua): localized id -> name plus each item's static
        -- vendor price, one bucket per client locale. Public game data, so a consent
        -- revocation does not clear it.
        itemNames = {},
    },
}

function BBB:ApplyCollectionPolicy()
    if not (self.db and self.db.global) then return end
    -- AppData.lua ran as addon Lua before this, so `appInfo` may be anything.
    if type(self.appInfo) ~= "table" then return end
    if self.appInfo.marketCollectionEnabled == false then
        -- Only what the desktop app uploads: the player's own readings (localScanPrices,
        -- pageScan) never leave this computer, so a revocation keeps them.
        self.db.global.exports = {}
        self.db.global.bmah = {}
        -- The realm registry is market-lane data (it plans which price keys to pull).
        self.db.global.realms = {}
        -- The scanner's visit and eviction records name the market and how much of it was
        -- read; the account's whole-market allowance stamps are the server's window, which
        -- the next read must still wait out. A read still running was begun under the
        -- revocation (ReplicateLaneMoved ends any other) and keeps the record it writes.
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
    end
    if self.appInfo.characterCollectionEnabled == false then
        -- GlobalTable resets a corrupt scalar before the pairs() loop (see Bridge.lua).
        self:GlobalTable("characters")
        -- Locations go in both arms below: a location block is in the class the
        -- local-gold tier strips. GlobalTable first for the same corrupt-scalar reason.
        self:GlobalTable("locations")
        self.db.global.locations = {}
        -- The validated generation is required here too, not only in
        -- LocalGoldCaptureAllowed, so a policy the addon rejects cannot take the
        -- preserving branch. Its region half is unresolvable this early and is not
        -- inherited.
        if self.appInfo.localGoldCaptureEnabled == true and self:CollectionGeneration() then
            -- Downgraded to local-only gold capture: keep identity, gold and timestamp;
            -- drop inventory, auctions, mail items, level and class. Mail GOLD
            -- (mailGold/mailGoldAt/mailGoldTruncated) is gold and is kept, which is why
            -- Mail.lua is wired under both collection arms.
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
        -- The lane's own store, in the per-character file; capture is gated on the same key.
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

-- AceAddon runs OnInitialize/OnEnable under safecall, which protects the caller but not
-- the remaining steps: one throw ends the bootstrap silently (script errors are off by
-- default). So each step runs on its own and the failed one is named. AceDB:New and
-- RegisterChatCommand stay unwrapped: without them the addon cannot run at all.
local function step(self, name, fn, ...)
    if not fn then return end
    local ok, err = pcall(fn, self, ...)
    if ok then return end
    -- What failed and why is /bbb status's to say and the client's error handler's to
    -- keep. Chat names the first failure of a load in one line: one cause usually fails
    -- several steps, and none is actionable in game.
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

-- ── The wiring gates that read the game version, and their one repair ────────
-- Several OnEnable branches and one OnInitialize branch read BBB:GetGameVersion ONCE.
-- When GetBuildInfo is unreadable at load the version falls back to classic-era, which
-- opens no lane; Constants.lua announces the later answer and OnIdentitySettled re-runs
-- the gates. `wiredSeams` records what this enable cycle wired and is cleared at the
-- head of OnEnable: a re-enable must re-wire, but the repair must not re-run a
-- collector's Init (InitInventory would retract a bank window the player has open).
local wiredSeams = {}

-- Whether OnEnable has finished wiring, i.e. whether a heal has anything to repair.
-- Never cleared: a heal while disabled re-runs only idempotent, consent-gated steps.
local identityWiringReady = false

-- An identity edge that arrived before OnEnable finished. The edge fires at most once
-- per load, so it is held: RecordRealm runs first in OnEnable and would otherwise leave
-- its refused row unwritten for the session.
local identityHealPending = false

-- Latched before the call: a seam that raised has had its chance; the repair is for a
-- gate that refused.
local function wireOnce(self, key, name, fn)
    if wiredSeams[key] then return end
    wiredSeams[key] = true
    step(self, name, fn)
end

-- Keep `db.global` non-empty for AceDB's own logout sweep. AceDB's PLAYER_LOGOUT
-- handler (registered at library load, so it runs before every collector's flush)
-- strips empty declared sub-tables and unlinks `sv.global` when nothing remains,
-- orphaning a capture the logout flush writes after it. A stamp kept OUT of DB_DEFAULTS
-- survives that sweep; do not move it into DB_DEFAULTS, because AceDB deletes a scalar
-- equal to its default.
function BBB:StampSchema()
    local g = self.db and self.db.global
    if type(g) ~= "table" then return end
    g.svSchema = BBB.SV_SCHEMA   -- DB-ROOT shape stamp (per-envelope svSchema is separate)
    -- A retired diagnostic ring nothing reads; AceDB would keep it in the account file.
    g.mailtrace = nil
end

-- Session-only: set when the client announces this addon's SavedVariables were too
-- large to load (SAVED_VARIABLES_TOO_LARGE). It cannot live in the DB, which is the
-- thing that failed to load.
local savedVariablesTooLarge = false

-- Fully defensive: may run at any point after ADDON_LOADED, reads nothing off disk,
-- and matches this addon by name.
function BBB:OnSavedVariablesTooLarge(_, addonName)
    if addonName ~= ADDON_NAME then return end
    savedVariablesTooLarge = true
end

-- Whether this session saw its own SavedVariables refused, so /bbb status can say "too
-- large to reload, scan again" instead of "never".
function BBB:SavedVariablesWasTooLarge()
    return savedVariablesTooLarge
end

-- The first-login note (OnLoginNote). `fresh`: the account file held no schema stamp at
-- load, so this load created it, or an earlier load owed the line and saved before saying it.
local loginNote = { delay = 8, stamp = "loginNoteSaid", owed = "loginNoteOwed" }

-- Each realm-registry row's lastSeen as this load found it on disk, before RecordRealm
-- restamps the current realm: what the desktop app plans from until the next flush.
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
    -- Before the stamp, which every load writes: only a new account file lacks it.
    local okFresh, fresh = pcall(function()
        local g = self.db.global
        return rawget(g, "svSchema") == nil or rawget(g, loginNote.owed) == true
    end)
    loginNote.fresh = okFresh and fresh == true
    -- Through step(): evaluating `self.db.global` runs AceDB's copyDefaults, which
    -- throws on a hand-edited `global = "x"`. Before the policy step so the stamp
    -- exists even if that step throws.
    step(self, "schema stamp", self.StampSchema)
    -- Registered early: the load-side fire lands around this addon's ADDON_LOADED.
    pcall(self.RegisterEvent, self, "SAVED_VARIABLES_TOO_LARGE",
        "OnSavedVariablesTooLarge")
    -- AppData.lua is sourced before AceDB opens SavedVariables, so deferred policy
    -- chunks resolve now, before ApplyCollectionPolicy decides what to keep.
    step(self, "app info policy", self.ResolveAppInfoPolicy)
    -- After the policy: plan validation compares the chunk's accountGeneration with
    -- the RESOLVED policy's.
    step(self, "workflow plans", self.ResolveWorkflowPlans)
    -- After the plan queue, so load-time refusals and expired plans become their
    -- plan_rejected receipts.
    step(self, "workflow receipts", self.CaptureWorkflowPlanReceipts)
    -- An explicit revocation removes prior local captures; a missing field (an older
    -- helper) disables new collection but keeps the tables.
    step(self, "collection policy", self.ApplyCollectionPolicy)
    -- After the policy (a revocation empties the registry), before OnEnable's RecordRealm.
    step(self, "registry on disk", noteRealmsOnDisk)
    -- The logout safety net (SavedVarsBudget.lua), priority 90 in the PLAYER_LOGOUT
    -- fan-out behind every flush, on every flavor and consent state. After the policy,
    -- because it also drops the market residue a revocation withdrew.
    step(self, "saved data budget", self.InitSavedVarsBudget)
    step(self, "vendor panel tab", self.SettleVendorDockOpening)  -- VendorHistory.lua
    self:RegisterChatCommand("bbb", "OnSlashCommand")
    self:RegisterChatCommand("bootybay", "OnSlashCommand")
    step(self, "tooltip", self.InitTooltip)      -- Tooltip.lua
    step(self, "crate tooltip", self.InitWaylaidTooltip)  -- WaylaidTooltip.lua (WoW Forever alone loads it)
    -- Price surfaces, not collectors: every flavor, gates read at call time, so never
    -- behind OnEnable's consent branches.
    step(self, "bags", self.InitBags)            -- Bags.lua
    -- The profession-window overlay, the third such surface.
    step(self, "craft overlay", self.InitCraftOverlay)  -- CraftOverlay.lua
    -- The price in the auction house's own Sell slot (WoW Forever alone loads the file).
    step(self, "sell slot", self.InitAHSellSlot)  -- AHSellSlot.lua
    step(self, "sell bait", self.InitAHSellBait)  -- AHSellBait.lua
    -- Realm/faction are reliable once the player logs in; record then for the helper.
    self:RegisterEvent("PLAYER_LOGIN", "RecordRealm")  -- Bridge.lua
    -- A Pandaren on the Wandering Isle is faction-NEUTRAL at PLAYER_LOGIN, and both the
    -- price settle and the realm registry refuse a Neutral key; the faction pick is the
    -- only event that resolves it (WireNeutralFactionWatch).
    step(self, "faction watch", self.WireNeutralFactionWatch)
end

-- NEUTRAL_FACTION_SELECT_RESULT, on the flavors where Pandaren exist (on Retail the
-- realm key carries no faction, so both lanes are idempotent there). Its own function so
-- OnIdentitySettled can re-run it when the version read refused at ADDON_LOADED.
-- Idempotent: AceEvent replaces a second registration of the same method.
function BBB:WireNeutralFactionWatch()
    local version = self:GetGameVersion()
    if version ~= "mists" and version ~= "retail" then return end
    pcall(self.RegisterEvent, self, "NEUTRAL_FACTION_SELECT_RESULT",
        "OnNeutralFactionSelected")
end

-- The faction pick, for both lanes keyed per realm AND faction: one dispatcher, since
-- AceEvent holds one method per event. Each call goes through step(), so a raise in
-- the first cannot cost the second.
function BBB:OnNeutralFactionSelected()
    step(self, "realm registry", self.RecordRealm)  -- Bridge.lua
    step(self, "prices", self.SettlePrices)         -- Bridge.lua
    -- The settle opened this side's chunk: every price surface already on screen hears it.
    step(self, "price surfaces", self.NotifyPriceSourcesChanged)  -- Bridge.lua
end

-- Every collector whose wiring gate reads the game version, wired at most once per
-- enable cycle; run from OnEnable and again from OnIdentitySettled. A silent TBC client
-- takes the local-gold arm first, and when it names its build the fuller arm adds
-- Inventory and OwnedAuctions beside the gold collectors already wired.
function BBB:WireVersionGatedCollectors()
    -- The owned-auction asker on every install, ahead of the store it also serves: the
    -- Dashboard and the cancel lane read its answers without the characters grant.
    wireOnce(self, "owned asker", "owned auction asker", self.InitOwnedAuctionAsker)
    -- Character collection wires all four collectors; local-only gold capture wires
    -- Gold and Mail only (mail gold is gold: a copper amount and a stamp, no item,
    -- sender or subject).
    if self:CharacterCollectionAllowed() then
        wireOnce(self, "gold", "gold", self.InitGold)                    -- Gold.lua
        wireOnce(self, "mail", "mail gold", self.InitMail)               -- Mail.lua
        wireOnce(self, "inventory", "inventory", self.InitInventory)     -- Inventory.lua
        wireOnce(self, "auctions", "owned auctions", self.InitOwnedAuctions)
        -- After Inventory and Mail: Locations adopts their handlers onto the fan-out,
        -- and their own bare RegisterEvent would overwrite an earlier adoption.
        wireOnce(self, "locations", "locations", self.InitLocations)     -- Locations.lua
    elseif self:LocalGoldCaptureAllowed() then
        wireOnce(self, "gold", "gold", self.InitGold)                    -- Gold.lua
        wireOnce(self, "mail", "mail gold", self.InitMail)  -- gold, so it rides here too
    end
    -- BlackMarket.lua is only listed in _Mainline/_Mists and self-gates on C_BlackMarket.
    if self:BmahCollectionAllowed() then
        wireOnce(self, "bmah", "black market", self.InitBlackMarket)
    end
    if self:ScanSweepAllowed() then
        -- InitScanner also rebuilds the scan-fresh snapshot from the export on disk.
        -- ScanSweepAllowed: consent, or a sweep that is never uploaded (a standalone
        -- install, a market only the own sweep prices, Retail); it answers no on a
        -- client whose build is unread, which the identity edge wires later.
        wireOnce(self, "scanner", "scanner", self.InitScanner)
    elseif self:AppInfoRefusal() ~= nil then
        -- A policy refused over a floor stops the sweep, not the prices this install
        -- already kept on disk.
        wireOnce(self, "scan prices", "kept scan prices", self.RebuildScanSnapshotFromDisk)
    end
end

-- The nil-to-answer edge Constants.lua announces: the client has named its build, so
-- every gate that asked once and was refused asks again. Before OnEnable has wired once
-- the edge is held (identityHealPending) and consumed at its foot, so collectors are
-- never wired out of boot order. RecordRealm leads: the desktop plans a Classic
-- install's price keys from the slug it records (sync::plan_realm_keys_with_authority),
-- and it writes nothing while the build is unread.
-- The realm the settle sequence last ran for, how many settles are running, and whether a
-- realm edge arrived inside one: that settle's own steps run with the realm named, so the
-- edge owes only BBB.OnRealmSettled, called once at the outer settle's foot.
local realmEdge = { realm = nil, settling = 0, owed = false }

-- What the login's loading screen captures, captured again for a realm named after it (the
-- roster row, the gold hour, the location record): each collector's own entering-world
-- handler, behind its own consent gate, where this enable cycle wired it. The edge is no
-- world entry: Inventory and Locations hear a word of their own, which leaves a bank or
-- mailbox standing open believed open.
realmEdge.captures = {
    { seam = "gold", handler = "OnGoldEvent",                     -- Gold.lua
      event = "PLAYER_ENTERING_WORLD" },
    { seam = "inventory", handler = "OnInventoryEnteringWorld",   -- Inventory.lua
      event = "BBB_REALM_SETTLED" },
    { seam = "locations", handler = "OnLocationsEnteringWorld",   -- Locations.lua
      event = "BBB_REALM_SETTLED" },
}

local function realmSettledHook()
    -- Inside a loading screen's own fan-out its listeners capture under the realm.
    local inScreen = type(BBB.EventDispatching) == "function"
        and BBB:EventDispatching("PLAYER_ENTERING_WORLD")
    for _, capture in ipairs(realmEdge.captures) do
        local run = BBB[capture.handler]
        if not inScreen and wiredSeams[capture.seam] and type(run) == "function" then
            pcall(run, BBB, capture.event)
        end
    end
    -- The account file's record of how the identity stands (Notices.lua), said nothing: an
    -- edge runs inside whatever turn first read the realm.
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
    -- The price settle OnEnable ran before the build answered held every chunk
    -- (primeDataKey). The price memos are reset first: a Forever client answering
    -- MAINLINE read as Retail until now.
    if type(self.ResetPriceIdentity) == "function" then pcall(self.ResetPriceIdentity, self) end
    step(self, "prices", self.SettlePrices)            -- Bridge.lua
    step(self, "price surfaces", self.NotifyPriceSourcesChanged)  -- Bridge.lua
    step(self, "faction watch", self.WireNeutralFactionWatch)
    -- Forever-only events: a client that could not name its build at OnEnable was not
    -- Forever yet.
    step(self, "hardcore watch", self.WireRulesetWatch)
    step(self, "collectors", self.WireVersionGatedCollectors)
    settleClosed()
end

-- ── The realm edge ──────────────────────────────────────────────────────────
-- Where Identity.lua is loaded (Retail and WoW Forever) it announces an upload realm named
-- late in the session, or named anew (a move). If it is not the realm the settle sequence
-- last ran for, the sequence runs once more, a move first forgetting what the session
-- memoized under the old realm, then BBB.OnRealmSettled where another file defines it.
-- Where it is that realm named again after none was (`regained`), only what was kept while
-- none was named is owed: the money lane's recovery alone.
local function uploadRealm(self)
    local ok, realm = pcall(self.GetUploadRealmName, self)
    if ok then return realm end
    return nil
end

local REALM_MOVE_RESETS = { "ResetPriceIdentity", "ResetScanIdentity", "ResetReplicateVisitRegion" }

function BBB:OnRealmEdge(regained)
    if not identityWiringReady or type(self.RecordIdentityWitness) ~= "function" then return end
    local settledFor = realmEdge.realm
    -- The read can itself announce the edge, which then settles before this compares.
    local realm = uploadRealm(self)
    if realm == nil then return end
    if realm == realmEdge.realm then
        -- Counted as a settle, so an edge its own reads announce starts no second one.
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

-- ── An identity that cannot key an upload, in the status words ──────────────
-- Where Notices.lua loaded (Retail and WoW Forever): which parts of this character's
-- identity cannot key an upload, read for a status line.
local identityWords = {}

function identityWords.health(self)
    if type(self.IdentityHealth) ~= "function" then return nil end
    local ok, health = pcall(self.IdentityHealth, self)
    if ok and type(health) == "table" then return health end
    return nil
end

-- Whether a sentence would name the realm with the placeholder: where the realm ladder
-- runs, no reading names one.
function identityWords.realmUnknown(self)
    if BBB.FIRST_OPEN ~= true then return false end
    local ok, realm = pcall(self.GetKnownRealmName, self)
    return ok and realm == nil
end

-- Whether the player's own scan keys its store here with no realm known (ScanStore.lua
-- OwnScanKey under the realm ladder): a price sentence then says "this realm".
function identityWords.scanKeyed(self)
    if type(self.OwnScanRealm) ~= "function" or type(self.OwnScanKey) ~= "function" then
        return false
    end
    local ok, key = pcall(self.OwnScanKey, self)
    return ok and type(key) == "string"
end

-- The realm a price sentence names while none is known: as the object of a verdict's
-- "for", or, with `row`, standing first in a status row ("in-game prices: %s ...").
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

--- The parts of an identity that cannot key an upload (`IdentityHealth`'s `missing`), in
--- the player's words, joined.
function BBB:IdentityPartsText(missing)
    local words = {}
    for _, part in ipairs(type(missing) == "table" and missing or {}) do
        local word = IDENTITY_PARTS[part]
        if word then words[#words + 1] = word() end
    end
    return table.concat(words, ", ")
end

-- ── The WoW Forever ruleset reset ───────────────────────────────────────────
-- A Forever character's region key carries `HC-` on the Hardcore ruleset, and the
-- session memoizes its keys on first read (Bridge's data key and pool memo, ScanPrices'
-- scan key, a replicate visit's region, the ledger's market, the professions identity,
-- the collector wiring), so a ruleset that changed mid-session would bank Hardcore
-- listings under the normal key. Called on a contradiction by every key-persisting write
-- (Bridge.lua ConfirmRulesetKey), at each loading screen and auction-house open, by
-- OnRulesetReadable, and on GAME_RULES_CHANGED (an extra trigger only: the client's UI
-- registers it on character select). It clears the memos (RULESET_RESETS), withdraws
-- what the session wrote under the normal market when the client positively reports
-- Hardcore (RULESET_RETRACTIONS), then re-runs registry, price settle and collector
-- wiring as OnEnable does. One at a time: the re-runs reach writes that call this, and a
-- nested contradiction is refused by its own write. Skipped before OnEnable has wired.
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
        -- These steps are the settle a realm named since the last one would run, so they
        -- answer that edge too and the edge's own hook follows them once.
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

-- A ruleset reading that answers again after one that could not (Constants.lua
-- foreverRulesetPrefix). Only under FOREVER_RULESET_FAIL_CLOSED did the one-shot steps
-- refuse; the reset re-runs them. Held until OnEnable has wired, like
-- OnIdentitySettled's edge.
local rulesetReadablePending = false

function BBB:OnRulesetReadable()
    if not identityWiringReady then
        rulesetReadablePending = true
        return
    end
    self:ResetRulesetIdentity()
end

-- The client's own ruleset edge, WoW Forever only (Era keeps Constants.lua's
-- specialModePrefix rule).
function BBB:OnGameRulesChanged()
    if self:GetGameVersion() ~= "forever" then return end
    self:ResetRulesetIdentity()
end

-- Every loading screen: is the session still keyed under the ruleset the client
-- reports? A contradiction re-keys; an agreeing session pays one reading. Priority -10,
-- ahead of the collectors' own PLAYER_ENTERING_WORLD handlers, so none captures under
-- a key it is about to lose.
function BBB:OnRulesetCheckpoint()
    if self:GetGameVersion() ~= "forever" then return end
    if type(self.ConfirmRulesetKey) == "function" then self:ConfirmRulesetKey() end
end

-- The flush is the last moment a normal binding can be withdrawn: a reading that turned
-- Hardcore with no edge, no loading screen and no write that disagreed has run no
-- retraction yet. Each retraction asks the reading itself. After every logout writer and
-- before SavedVarsBudget.lua's net.
function BBB:OnRulesetLogout()
    if self:GetGameVersion() ~= "forever" then return end
    for _, name in ipairs(RULESET_RETRACTIONS) do
        local run = self[name]
        if type(run) == "function" then pcall(run, self) end
    end
end

-- The ruleset watch: the checkpoint above on the fan-out (PLAYER_ENTERING_WORLD is
-- shared), listed on every client at OnEnable so the identity edge never adds a front
-- entry mid-dispatch; and on Forever the logout pass and GAME_RULES_CHANGED, the event
-- presence-checked through C_EventUtils.IsEventValid where available, then pcall'd. All
-- are idempotent.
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
    -- A disable/enable cycle is a fresh wiring: :Disable() unregisters every event.
    -- Every seam below runs through step(): a raise left to safecall would abandon the
    -- rest of OnEnable, including the identity latch and the held edges at its foot.
    for key in pairs(wiredSeams) do wiredSeams[key] = nil end
    -- Whether the realm-bearing steps below run with a realm to key: if not, the realm
    -- edge runs them again once one is named.
    realmEdge.realm = uploadRealm(self)
    -- Also registered on PLAYER_LOGIN: this call covers an enable after PLAYER_LOGIN
    -- has passed. Idempotent (a keyed upsert), so the redundant run is harmless.
    step(self, "realm registry", self.RecordRealm)
    -- The first point the client names its realm as the desktop keyed the price
    -- chunks. Its own step: prices are an entitlement axis, and RecordRealm returns
    -- early without market consent.
    step(self, "prices", self.SettlePrices)
    -- The four gate predicates run outside wireOnce's pcall.
    step(self, "collectors", self.WireVersionGatedCollectors)
    -- AuctionTab.lua is listed only in the scan-capable Classic TOCs. Not behind
    -- ScanCollectionAllowed: the panel's job is to say which axis is closed.
    if BBB.IS_CLASSIC then
        step(self, "auction tab", self.InitAuctionTab)  -- AuctionTab.lua
    end
    -- The in-game shell (UI/Window.lua): wires four client edges; frames are built on
    -- the first open.
    step(self, "ui", self.InitUIWindow)             -- UI/Window.lua
    -- The post lane (AHPost.lua): resets the visit's queue at AUCTION_HOUSE_SHOW and
    -- observes whether a post listed. BEFORE the dock: both join the fan-out at
    -- priority 40, ties go to the first registered, and the queue must reset before
    -- the dock's auctioning section paints it.
    step(self, "ah post", self.InitAHPost)          -- AHPost.lua
    -- The auction-house dock (UI/AHDock.lua): after the shell it registers into and the
    -- post lane above; one fan-out listener, no frame until an auction house opens.
    step(self, "ahdock", self.InitAHDock)           -- UI/AHDock.lua
    step(self, "host skin", self.InitHostSkin)      -- UI/HostSkin.lua
    -- The auction-house coordinator: the QueryAuctionItems post-hook that keeps a
    -- targeted search's page out of the crawl's export lane, plus its listeners.
    step(self, "ah coordinator", self.InitAHCoordinator)  -- AHCoordinator.lua
    -- The learned-recipe capture, not behind the lane's consent: its listener also
    -- says the lane is closed when a profession window opens. Capture re-asks consent.
    step(self, "professions", self.InitProfessions)  -- Professions.lua
    -- The schema declaration the helper intersects with its own per lane. Once per
    -- session: SavedVariables flush only on reload, logout or quit. Through Verify.lua,
    -- which remembers a rewrite for `/bbb tasks support`.
    step(self, "workflow support", self.DeclareWorkflowSupport or self.PublishWorkflowSupport)
    -- Resolves this client's cast-ceiling cell; here because the version-to-flavor
    -- map lives in Actions.lua, which loads after Constants.lua.
    step(self, "craft cast ceiling", self.ApplyCraftCastCeiling)  -- Constants.lua
    -- The cancel-scan lane, after the coordinator its searches go through.
    step(self, "ah cancel", self.InitAHCancel)            -- AHCancel.lua
    -- Buyer-invoice confirmation of legacy guided purchases (AHBuy.lua), the only
    -- confirmation the legacy house gives. Not with the character collectors: it feeds
    -- the `tasks` and `ledger` lanes, and one lane may not be gated on another's
    -- consent. wireOnce, so a repair pass cannot build a second frame.
    wireOnce(self, "ah buy invoices", "ah buy invoices", self.InitAHBuyInvoices)
    -- The ledger's mail-invoice observer, on its own arm for the same consent reason.
    wireOnce(self, "mail invoices", "mail invoices", self.InitMailInvoices)
    -- The craft family's write half: registers the adapter; its frames are built on
    -- the first click that needs them.
    step(self, "craft adapter", self.InitCraftAdapter)    -- CraftAdapter.lua
    -- Peer prices: inert on Retail and on a client without addon messages.
    step(self, "peer prices", self.InitPeerLane)          -- PeerPrices.lua
    -- After the price settle: counts the login as the session's first slot
    -- consumption. Joins the auction-house fan-out at priority 38, ahead of the dock.
    step(self, "live slots", self.InitLiveSlots)          -- LiveSlots.lua
    -- The logout net again (OnInitialize does not re-run after a :Disable()), then what
    -- it did at the last logout, said at login where a print can be read.
    step(self, "saved data budget", self.InitSavedVarsBudget)  -- SavedVarsBudget.lua
    step(self, "saved data report", self.ReportSavedVarsBudget)
    -- The first-login note (OnLoginNote), on the shared fan-out like every other
    -- PLAYER_ENTERING_WORLD handler.
    if type(self.AddEventListener) == "function" then
        pcall(self.AddEventListener, self, "PLAYER_ENTERING_WORLD", "OnLoginNote")
    end
    -- The identity's decision point and what the desktop app carries (Notices.lua).
    step(self, "notices", self.InitNotices)
    -- Last: arm the repair latch, re-register the watches (a :Disable() dropped them
    -- and OnInitialize does not re-run), then consume any identity edge announced
    -- before the latch.
    identityWiringReady = true
    step(self, "faction watch", self.WireNeutralFactionWatch)
    step(self, "hardcore watch", self.WireRulesetWatch)
    if identityHealPending then
        identityHealPending = false
        self:OnIdentitySettled()
    end
    -- The ruleset reading's held edge, likewise.
    if rulesetReadablePending then
        rulesetReadablePending = false
        self:ResetRulesetIdentity()
    end
    -- A realm named during the wiring itself: the realm edge has nothing to announce.
    self:OnRealmEdge()
end

-- Coarse relative age of a stored scan stamp, shared by /bbb status and AuctionTab.lua.
function BBB:ScanAgeText(at)
    if at == nil then return BBB.LocaleLabel("STATUS_AGE_NEVER", "never") end
    -- The value comes off disk: a non-numeric, NaN (which passes every comparison and
    -- formats ISA-dependently), non-positive or future stamp reads "unknown".
    at = tonumber(at)
    if not at or at ~= at or at <= 0 then
        return BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
    end
    local now = self:ServerNow()
    if not now then return BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown") end
    local delta = now - at
    if delta < 0 then return BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown") end
    -- The shared age form (Constants.lua BBB.AgeAgoText).
    return BBB.AgeAgoText(delta) or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
end

-- The next instant ScanAgeText(at) reads differently, or nil when it never will, so a
-- surface refilled only when its words change (Tooltip.lua) wakes on the next rung.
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

-- Reload the UI, the only way an addon can make WoW flush SavedVariables on demand.
-- C_UI.Reload where present, ReloadUI as the fallback; both pcall'd, because a raise
-- would come out of a slash handler or a button OnClick.
local function reloadUi()
    local c = _G.C_UI
    if type(c) == "table" and type(c.Reload) == "function" then return (pcall(c.Reload)) end
    if type(_G.ReloadUI) == "function" then return (pcall(_G.ReloadUI)) end
    return false
end

-- The player asking for their collected data to be written now (`/bbb sync` and the
-- auction-house tab's Sync now button). C_UI.Reload/ReloadUI are restricted: they need
-- the hardware event of the caller's own keypress or click and fail SILENTLY outside
-- it, so this must never be deferred (no timer, countdown or dialog). Nothing here is
-- automatic.
function BBB:RequestSync()
    -- Not in combat. An unreadable answer proceeds ("open"), since the refusal names
    -- combat as its reason. Actions.lua loads after this file, so the kit is read here.
    if BBB.ActionKit.inCombat("open") then
        self:Print(BBB.LocaleLabel("CMD_SYNC_COMBAT", "Not while you're in combat."))
        return
    end
    -- Announced before the call: a successful reload never returns. Not refused while
    -- a scan runs: every finished sweep is already banked by StoreExport.
    local announcement = BBB.LocaleLabel("CMD_SYNC_SAVING",
        "Saving your collected data now. The UI will reload.")
    -- Name what a mid-scan reload costs. GetScanProgress ships with Scanner.lua only.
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
-- IsForeverHardcore): every lane is shut because the wire has no such market.
local function foreverHardcore(self)
    if type(self.IsForeverHardcore) ~= "function" then return false end
    local ok, hardcore = pcall(self.IsForeverHardcore, self)
    return ok and hardcore == true
end

-- Whether this client is WoW Forever and cannot read its ruleset under
-- FOREVER_RULESET_FAIL_CLOSED: every lane closes through the same nil an unresolved
-- region produces, but the cause is a ruleset the addon will not guess at.
local function foreverRulesetUnreadable(self)
    if type(self.ForeverRulesetUnreadable) ~= "function" then return false end
    local ok, unreadable = pcall(self.ForeverRulesetUnreadable, self)
    return ok and unreadable == true
end

-- Whether this client's sweeps stay in the local store (Constants.lua
-- LocalSweepOnlyMarket): no delivery reaches it, and its own scan still prices it.
local function localSweepOnly(self)
    if type(self.LocalSweepOnlyMarket) ~= "function" then return false end
    local ok, only = pcall(self.LocalSweepOnlyMarket, self)
    return ok and only == true
end

-- Whether this client is WoW Forever, read for a sentence; false when unreadable.
local function foreverClient(self)
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "forever"
end

-- Whether this client's own sweep can price a market no delivery reaches: the rule
-- (LocalSweepOnlyMarket) and a scanner to run the sweep.
local function ownSweepPrices(self)
    return type(self.StartScan) == "function" and localSweepOnly(self)
end

-- Whether a price line can draw here at all, the gate of the two display switches, their
-- help rows and their closed rungs: a delivery can reach this client
-- (CanReceivePriceDelivery), or its own sweep prices it (ownSweepPrices), under the same
-- kill switch.
local function priceLinesReachable(self)
    if self:CanReceivePriceDelivery() then return true end
    return BBB.IN_GAME_PRICE_DELIVERY_ENABLED and ownSweepPrices(self) or false
end

-- The same gate for the Settings page's display switches (Preferences.lua).
function BBB:PriceLinesReachable()
    return priceLinesReachable(self) and true or false
end

-- The sentence a closed price lane gets, shared by the /bbb status segment and the
-- two closed display commands so they cannot disagree about one client. A WoW Forever
-- client in a region with no delivery is told which regions have one: the served-list
-- sentence would name WoW Forever as served while this realm is not. The second return
-- names the arm for the status verdict (slash.verdictFor).
local function noPriceLaneText(self)
    if localSweepOnly(self) and foreverClient(self) then
        return BBB.LocaleLabel("CMD_STATUS_PRICES_OWN_SCANS_FOREVER_REGION",
            "in-game prices: from your own scans only — WoW Forever prices are delivered"
            .. " in the Americas and Europe"), "FOREVER_REGION"
    end
    if foreverHardcore(self) then
        return BBB.LocaleLabel("CMD_STATUS_PRICES_FOREVER_HARDCORE",
            "in-game prices: not available on WoW Forever hardcore realms yet"),
            "FOREVER_HARDCORE"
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

-- What stands in front of ONE price display: "unreadable" when its saved preference
-- cannot be read (ProfileTable answered nil, and the surface fails closed on exactly
-- that), "hidden" when the player's own switch is off, nil when the line draws.
local function priceDisplayState(preference)
    if not preference then return "unreadable" end
    if not preference.enabled then return "hidden" end
    return nil
end

-- The qualifier `/bbb status` appends to its price segment when the tooltip line, the
-- bag line (Bags.lua) or both are dark, or nil when both draw. Each state is a whole
-- clause for translators. An unreadable preference (which no command can clear) is
-- named before a hidden one (which carries the command that turns it back on). Every
-- rung fits the status row's 150 characters.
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

-- Whether a delivery written while the player is in game can still arrive without a
-- /reload: a live slot is offered (LiveSlots.lua) and this session has one left.
local function liveSlotsLoad(self)
    if type(self.LiveSlotState) ~= "function" then return false end
    local ok, live = pcall(self.LiveSlotState, self)
    return ok and type(live) == "table" and not live.exhausted and not live.reloadNeeded
end

--- The same rung for a surface: true while a delivery the desktop app writes can still
--- load in this session with no /reload (the Market's closed state words it).
function BBB:LiveSlotsCanLoad()
    return liveSlotsLoad(self) == true
end

-- Whether the desktop app writing this install was never signed in (Bridge.lua
-- AppNotSignedIn): it delivers nothing, so /bbb status and the login line do not say it will.
local function appNeverSignedIn(self)
    local ok, unsigned = pcall(self.AppNotSignedIn, self)
    return ok and unsigned == true
end

-- The open-but-empty qualifier: a slot or the /reload loads what is on disk.
local function emptyDeliveryText(self)
    if liveSlotsLoad(self) then
        return BBB.LocaleLabel("CMD_STATUS_PRICES_EMPTY_LIVE",
            " — none loaded yet. They load within minutes, or at once on /reload")
    end
    return BBB.LocaleLabel("CMD_STATUS_PRICES_EMPTY", " — none loaded until your next /reload")
end

-- The one closed collection axis worth naming, or nil when nothing blocks collection;
-- shared by /bbb status and AuctionTab.lua. The rungs are alternatives, in order. The
-- printed data key keeps GetRegionKey's display fallback while every lane keys off the
-- fail-closed GetUploadRegionKey, so an unresolved region is named first. A second
-- return names the rung ("ruleset", "test_client", "no_region", "policy_unwritten",
-- "sharing_off", "forever_hardcore", "unsupported") for a surface that must not match
-- the words.
function BBB:CollectionStatusText()
    local uploadRegion = self:GetUploadRegionKey()
    if not uploadRegion and foreverRulesetUnreadable(self) then
        -- Ahead of the test-client rung: the Forever beta is a public-test client that
        -- captures, so that rung would name the wrong refusal.
        return BBB.LocaleLabel("STATUS_COLLECTION_FOREVER_RULESET_UNREADABLE",
            "Collection is off because the game does not say whether this WoW Forever realm is"
            .. " hardcore"), "ruleset"
    end
    if self:IsPublicTestClient() and not uploadRegion then
        -- Conditioned on the refusal, not the client: the Forever beta is a public-test
        -- client that captures (Constants.lua uploadRegionKey's carve-out).
        return BBB.LocaleLabel("STATUS_COLLECTION_TEST_REALM",
            "Test realm: nothing is collected"), "test_client"
    end
    if not uploadRegion then
        return BBB.LocaleLabel("STATUS_COLLECTION_REGION_UNKNOWN",
            "Couldn't tell this realm's region: nothing is collected"), "no_region"
    end
    -- Consent before capability: the flavors capability closes (plain Era, Hardcore)
    -- still run the flavor-agnostic local gold capture, so blaming the game version
    -- there would hide the consent the player can act on.
    if not (self:MarketCollectionConsented() or self:CharacterCollectionAllowed()
        or self:LocalGoldCaptureAllowed()) then
        -- A standalone install (Bridge.lua IsStandalone) is not waiting for anything:
        -- nil here, and callers render StandaloneStatusText. An AppData.lua carrying no
        -- policy at all (an addon manager's clean copy) means a wait, not "sign in".
        if self:IsStandalone() then return nil end
        if self:CollectionPolicyUnwritten() then return self:PolicyUnwrittenText(), "policy_unwritten" end
        -- One sentence for all three axes. The market lane has no switch, and is closed
        -- both while the app is signed out and while it holds its one-time Continue /
        -- Sign out screen, so the instruction is the one true of both.
        return BBB.LocaleLabel("STATUS_COLLECTION_SHARING_OFF",
            "Collection is off; open the BootyBayBroker desktop"
                .. " app and follow its prompts, then /reload"),
            "sharing_off"
    end
    -- An identity that cannot key an upload (Notices.lua): sync is paused, whatever the
    -- consent says. A standalone install syncs nothing anyway.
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
        -- Neither the version (WoW Forever uploads) nor the region (US/EU) is the
        -- closed axis: the Hardcore ruleset has no market on the wire.
        return BBB.LocaleLabel("STATUS_COLLECTION_FOREVER_HARDCORE",
            "Uploads: not available on WoW Forever hardcore realms yet"), "forever_hardcore"
    end
    if not (self:IsScanUploadSupported() or self:IsCharacterUploadSupported()) then
        -- Worded as the scan lane's STATUS_SCAN_UNSUPPORTED, which the auction panel
        -- renders under this verdict.
        return BBB.LocaleLabel("STATUS_COLLECTION_REGION_UNSUPPORTED",
            "Uploads: not available for this game version or region"), "unsupported"
    end
    return nil
end

-- The green verdict of a standalone install, or nil elsewhere; /bbb status and the
-- auction panel show it in place of "collection is on". One sentence per what the
-- client can do: its own scans and its guild's price it (and nothing is uploaded), with
-- BootyBayBroker Data where it prices it (Bridge.lua PackagedPricesOpen); a Retail scan
-- prices it and goes nowhere, the guild included (RetailOwnScanMarket), said only where
-- that scan can run (an auction house not known unscannable); anything else claims
-- nothing about prices. No sentence sends a player to the website.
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
-- One chat line at a new standalone account's first login, and never again: the step that
-- makes the addon useful here, by the rule the Dashboard's first step reads. Where
-- FirstOpen.lua loaded, an account the desktop app writes hears one too: whether its
-- prices are in (loginNote.appText). An account that existed before this load spends the
-- stamp without a word. The stamp is set before the print, so a session that never saves
-- (a crash) says it once more. Delayed past the login chatter of other addons.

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

-- A new account: no schema stamp at load, and no scan of its own, which an account file
-- older than the stamp can hold. A file the client refused as too large opens empty and is
-- not new.
local function loginNoteFresh(self)
    if not loginNote.fresh or savedVariablesTooLarge then return false end
    local ok, at = pcall(function() return self:GetLastScanAt() end)
    return not (ok and type(at) == "number")
end

-- How a scan of the player's own prices the tooltips here: "opens" where the house is
-- swept when it opens, "press" where the sweep waits for Scan now (Retail by default), nil
-- where no sweep can price a tooltip line (a realm with no market, prices switched off,
-- the line hidden) or where BootyBayBroker Data already prices them.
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

-- The line of an install no desktop app delivers: the scan that prices it, else the window.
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
    -- On Retail and WoW Forever prices that are in come first, whatever brought them: a line
    -- that sends the player to scan for them would be untrue.
    if not (okAlone and alone == true) or (BBB.FIRST_OPEN == true and loginNote.priced(self)) then
        return loginNote.appText(self)
    end
    return loginNote.scanText(self)
end

--- Whether this load made the account file: a player's first, whom no update is told of.
function BBB:IsNewAccount()
    return loginNoteFresh(self)
end

-- The line's words once it is due, its stamp set with them; nil where it is not.
function loginNote.speak(self)
    local g = loginNoteDue(self)
    -- An identity that cannot key an upload has this turn's line (Notices.lua); the note
    -- stays owed for a later login.
    if not g or identityWords.health(self) then return nil end
    g[loginNote.stamp] = true
    g[loginNote.owed] = nil
    if not loginNoteFresh(self) then return nil end
    return loginNoteText(self)
end

-- On the PLAYER_ENTERING_WORLD fan-out (OnEnable): armed once a session, said once an
-- account, on the login's one turn where Notices.lua keeps it.
function BBB:OnLoginNote()
    if loginNote.armed then return end
    local due = loginNoteDue(self)
    if not due then return end
    -- A session that saves before the timer fires leaves the schema stamp on disk; the owed
    -- mark keeps the next load from reading this account as an old one.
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

-- The characters-tracked cell, shared by the auction panel and /bbb characters. An
-- unreadable store reads "unknown", never "0". A closed character axis is named beside
-- the count, keyed on the axis rather than the count (a revocation leaves old rows
-- behind). The read is pcall'd: evaluating `db.global` throws inside AceDB when a
-- recovered file left it a scalar, and /bbb characters calls this bare.
function BBB:CharacterSummaryText()
    -- A standalone install keeps no character records, only each character's gold in
    -- its own history (the Dashboard's list, this game version's), so it counts those
    -- with a reading rather than read "0". The one playing is listed before its first.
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
        -- One the player forgot is in no list, so not in its count (OwnCharacters.lua).
        if not (self.CharacterForgotten and self:CharacterForgotten(stored)) then n = n + 1 end
    end
    local line = BBB.FormatLabel("STATUS_CHARACTERS_TRACKED", "characters tracked: %d", n)
    local key = self.GetCharacterKey and self:GetCharacterKey()
    local me = key and type(chars[key]) == "table" and chars[key] or nil
    if me then
        -- FormatChatMoney answers nil for anything that is not a sane copper amount.
        local gold = (self.FormatChatMoney and self:FormatChatMoney(me.gold)) or "—"
        line = line .. BBB.FormatLabel("STATUS_CHARACTERS_GOLD", " · this character: %s", gold)
    end
    if not (self:CharacterCollectionAllowed() or self:LocalGoldCaptureAllowed()) then
        -- Which axis is closed. No policy yet: the verdict names that wait.
        if self:CollectionPolicyUnwritten() then return line end
        local region = self:GetUploadRegionKey()
        if not region then
            -- The verdict names the region; a consent claim would name the wrong axis.
            return line
        end
        if not self:IsCharacterUploadSupported(region) then
            -- No character upload here: local gold capture is the switch to name.
            return line .. BBB.LocaleLabel("STATUS_CHARACTERS_GOLD_TRACKING_OFF",
                " · Track gold on this computer is off in the desktop app")
        end
        if self:CharacterCollectionConsented() then return line end
        -- The token /bbb characters prints for this state (Collectors.lua).
        line = line .. BBB.LocaleLabel("STATUS_CHARACTERS_CLOSED",
            " · character sync is off in the desktop app")
    end
    return line
end

-- The automatic crawl's switch as the status sentence, reusing the panel's
-- AH_TAB_AUTOSCAN_ON/OFF keys rather than a twin pair. Takes the state: the caller has
-- done the guarded read, and an unreadable preference renders no line. Falsy is off.
function BBB:AutoscanStateText(enabled)
    if enabled then
        return BBB.LocaleLabel("AH_TAB_AUTOSCAN_ON", "automatic auction scanning: on")
    end
    return BBB.LocaleLabel("AH_TAB_AUTOSCAN_OFF", "automatic auction scanning: off")
end

-- Whose choice that state is, as AutoscanEnabled answers it, appended to the state by
-- /bbb status and the bare /bbb autoscan. A default is the install's: off is the default
-- of an install the app delivers with no scan; on names the app's absence only where no
-- app writes the install, and an older app's install gets the bare word. Retail's default
-- is the same with and without the app (RETAIL_AUTOSCAN_DEFAULT), so it gets the bare
-- word too.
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

-- The scan lane's own closed axis, or nil when a scan can run here. CollectionStatusText
-- clears on ANY granted axis, so the panel needs this one too. Rungs, alternatives in
-- order of what the player can do about it:
--   1. no auction house this addon can read (Scanner.lua's predicate, where loaded);
--   2. no lane for this game version or region;
--   3. market consent closed (an unwritten policy is a wait, not an instruction);
--   4. the automatic crawl switched off by the player.
function BBB:ScanStatusText()
    -- pcall'd: /bbb status calls this from the slash handler.
    if self.IsAuctionHouseScannable then
        local ok, scannable = pcall(self.IsAuctionHouseScannable, self)
        if ok and not scannable then return self:NotScannableText() end
    end
    if not self:IsScanUploadSupported() then
        -- An own-sweep market's sweep is shut only by the desktop app's market-off
        -- policy (Bridge.lua ScanSweepAllowed), which the app's prompts reopen.
        if self:HasSweepLane() and not self:ScanSweepAllowed() then
            return BBB.LocaleLabel("STATUS_SCAN_SHARING_OFF",
                "Auction scans are not collected; open the BootyBayBroker"
                .. " desktop app and follow its prompts, then /reload")
        end
        return BBB.LocaleLabel("STATUS_SCAN_UNSUPPORTED",
            "Auction scan sharing is not available for this game version or region")
    end
    -- A standalone install's lane is open for its own prices (ScanSweepAllowed).
    if not self:MarketCollectionConsented() and not self:IsStandalone() then
        -- An addon manager's placeholder AppData.lua leaves sharing ON in the app, so
        -- "turn it on" would be false advice; name the wait for the helper's repair, or the
        -- sign-in an app never signed in is waiting for.
        if self:CollectionPolicyUnwritten() then return self:PolicyUnwrittenText() end
        return BBB.LocaleLabel("STATUS_SCAN_SHARING_OFF",
            "Auction scans are not collected; open the BootyBayBroker"
            .. " desktop app and follow its prompts, then /reload")
    end
    -- An unreadable preference is silence, not a rung: a manual /bbb scan still runs.
    -- The player's off only: the install's default leaves nothing closed.
    if self.AutoscanEnabled then
        local enabled, origin = self:AutoscanEnabled()
        if enabled == false and origin == "player" then
            return self:AutoscanStateText(false)
        end
    end
    return nil
end

-- A count this file will measure with: whole, non-negative and small enough to be a
-- real auction house (NaN, infinities and absurdities are corrupted reads).
-- AuctionTab.lua reads the same published ceiling, so the panel's counts and /bbb
-- status's percentage cannot disagree.
BBB.SCAN_SHARE_MAX_COUNT = BBB.SCAN_SHARE_MAX_COUNT or 1e9
local function shareCount(v)
    v = tonumber(v)
    local cap = BBB.StoredBound(BBB.SCAN_SHARE_MAX_COUNT, 1e9)
    if not v or v ~= v or v < 0 or v > cap then return nil end
    return math.floor(v)
end

-- The share of a sweep in flight, as a whole percent 0..100, or nil when no honest
-- percentage exists; shared by /bbb status and the auction-house panel so they cannot
-- disagree. A missing total or numerator is nil, never a fabricated 0% (which reads as
-- a stalled scan). FLOOR, never round: 2,899 of 2,900 must not say 100%; `seen` past
-- `total` is clamped (a crawl can bank a page the server counted before revising).
function BBB:ScanSharePercent(progress)
    -- The caller's table; a scalar would throw on index.
    if type(progress) ~= "table" then return nil end
    -- The opening sprint and the whole-market download wait read 0 honestly and look
    -- stalled, so they are nil; the surfaces show rows read this visit instead.
    if progress.sprinting or progress.waiting == "download" then return nil end
    local total = shareCount(progress.total)
    -- An empty auction house is nothing to measure.
    if not total or total <= 0 then return nil end
    -- Where the per-sweep cap binds (40,000; on Forever what the desktop app reads,
    -- BBB:ScanRowCap) the share is of THIS SWEEP'S SLICE, and the numerator is
    -- retained rows (`progress.rows`) over the retained cap: `seen` counts raw listings,
    -- which the export filter thins, so raw over the cap read 100% half way. Smaller
    -- realms stay raw over raw.
    local cap
    if type(BBB.ScanRowCap) == "function" then
        cap = shareCount(BBB:ScanRowCap())
    else
        cap = shareCount(BBB.StoredBound(BBB.SCAN_MAX_ROWS,
            BBB:GetGameVersion() == "forever" and 200000 or 40000))
    end
    local capped = cap and cap > 0 and cap < total
    if capped then total = cap end
    -- An explicit branch, not `capped and progress.rows or progress.seen`: with `rows`
    -- nil that substitutes `seen`, the mismatch above. No `rows` means no honest share.
    local seen
    if capped then
        seen = shareCount(progress.rows)
    else
        seen = shareCount(progress.seen)
    end
    if not seen then return nil end
    -- A zero numerator is not an honest percentage either.
    if seen <= 0 then return nil end
    -- The realm's own total stays on the panel's listing segment.
    if seen > total then seen = total end
    return math.floor(100 * seen / total)
end

-- Digit grouping for the listing counts, with the client's separator
-- (BBB.GroupDigits).
local function groupDigits(n)
    -- `%.0f`, not tostring: tostring goes scientific at 1e14 and the grouping pattern
    -- passes "1e+14" through; the cap is an overridable knob.
    return BBB.GroupDigits(("%.0f"):format(n))
end

-- "N listing(s)", singular at one (the rule every count surface follows), or nil for a
-- count shareCount refuses so the caller drops the segment. The noun is in the locale
-- table so a translation can reorder it. Published so ScanStore.lua's chat lines and the
-- panel agree.
function BBB:ListingPhrase(n)
    local count = shareCount(n)
    if not count then return nil end
    local grouped = groupDigits(count)
    if count == 1 then
        return BBB.FormatLabel("STATUS_LISTING_ONE", "%s listing", grouped)
    end
    return BBB.FormatLabel("STATUS_LISTING_MANY", "%s listings", grouped)
end

-- "N item(s)" by the same rule, for the counts that are items rather than listings (the
-- Scan tab's page-by-page read).
function BBB:ItemCountPhrase(n)
    local count = shareCount(n)
    if not count then return nil end
    local grouped = groupDigits(count)
    if count == 1 then
        return BBB.FormatLabel("ITEM_COUNT_ONE", "%s item", grouped)
    end
    return BBB.FormatLabel("ITEM_COUNT", "%s items", grouped)
end

-- ONE LINE FOR THE LAST AUCTION-HOUSE VISIT, off Scanner.lua's fixed-shape record at
-- `db.global.scanner.lastVisit`: how long the player stayed, what the crawl got through
-- and what became of the whole-market download, for a diagnosis made hours later. nil
-- when the record says nothing worth a line. Every figure is validated (it is ordinary
-- SavedVariables): an unreadable one costs its own clause. WoW Forever's replicate lane
-- writes the same record (`lane = "replicate"`) with one request and no close stamp,
-- so it gets its own sentence.
-- Stamps are epochs, so they are checked for finiteness rather than against
-- SCAN_SHARE_MAX_COUNT.
local function visitStamp(v)
    v = tonumber(v)
    if not v or v ~= v or v < 0 or v >= math.huge then return nil end
    return math.floor(v)
end

-- The realm's saved scan's stamp (ScanStore.lua LastScanSavedAt) where it was stored inside
-- the visit, else nil.
local function savedInside(self, started, ended)
    if not started or type(self.LastScanSavedAt) ~= "function" then return nil end
    local ok, saved = pcall(self.LastScanSavedAt, self)
    if ok and type(saved) == "number" and saved >= started and (ended == nil or saved <= ended) then
        return saved
    end
    return nil
end

-- When a settled visit read the house, as an age: where the realm's saved scan was stored
-- inside the visit, its stamp, so the visit row and the saved-scan row name one age; else the
-- visit's start. nil where neither reads.
local function visitAge(self, started, ended)
    if not started then return nil end
    local ok, aged = pcall(self.ScanAgeText, self, savedInside(self, started, ended) or started)
    return ok and type(aged) == "string" and aged or nil
end

-- Whether a replicate visit's record is this session's visit still reading the house.
local function visitRunning(self, visit)
    if visit.stopReason ~= nil then return false end
    local runs, ok, live = self.ReplicateVisitRuns, false, nil
    if type(runs) == "function" then ok, live = pcall(runs, self, visit) end
    return ok and live == true
end

-- What a settled replicate visit's row says of the realm's saved scan on Retail and WoW
-- Forever, so /bbb status says it once: whether it ends on that scan's age, and the
-- listings it counts where it read every one (nil otherwise).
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
    -- ReplicateScan.lua `settle`'s closed vocabulary; an unknown reason keeps the lead
    -- and loses the word.
    local word
    local running = false
    if reason == nil then
        -- A record with no ending is running only as the record of this session's visit;
        -- any other was cut off by a logout or a reload before it settled.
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
        -- Every listing read and every item priced, however few rows the upload carries.
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_COMPLETE", "complete")
    elseif visit.priced == "whole" then
        -- Items withheld, or a count of them that cannot be read.
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_INCOMPLETE", "incomplete")
    elseif reason == "replicate-complete" then
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_COMPLETE", "complete")
    elseif reason == "replicate-row-cap" or reason == "replicate-unresolved" then
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_INCOMPLETE", "incomplete")
    elseif reason == "replicate-timeout" or reason == "throttle-dropped" then
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_NO_ANSWER", "not answered")
    elseif reason == "replicate-empty" then
        -- The house answered with no listings, which is no whole market.
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_EMPTY", "empty answer")
    elseif reason == "replicate-refused" or reason == "no-replicate-api"
        or reason == "no-consent" or reason == "neutral-house" or reason == "ah-closed"
        or reason == "allowance-spent" or reason == "unidentified-house"
        or reason == "identity" or reason == "lane-moved" then
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_NOT_SENT", "not sent")
    elseif reason == "ruleset" or reason == "replicate-list-gone"
        or reason == "replicate-cut-short" or reason == "unidentified-answer" then
        -- The ruleset moved under the visit or could not be read at its write; or a
        -- price-only read ended before its last listing, and a part of one is no price.
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_NOT_SAVED", "not saved")
    end
    local segments = {}
    if word then
        segments[1] = BBB.FormatLabel("CMD_STATUS_REPLICATE_LAST", "last scan: %s", word)
    else
        segments[1] = BBB.LocaleLabel("CMD_STATUS_REPLICATE_LAST_UNNAMED", "last scan")
    end
    -- A whole read counts the listings read, and the rows the desktop app's copy carries
    -- where it holds fewer. Otherwise what reached the export against what the client
    -- advertised, when both read; the banked count alone otherwise.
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
    -- Which rows never resolved: three item ids named and the rest counted, so a slow
    -- item cache can be told from a listing the client will never read. Ids are not
    -- grouped.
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
        -- When the scan was, never how long the house stayed open: "320 s" read as an age.
        local aged = not running and visitAge(self, started, ended) or nil
        if aged then segments[#segments + 1] = aged end
    elseif started and ended then
        -- Visit length once the close stamped the record; an open one adds nothing.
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
    -- An open record (no AUCTION_HOUSE_CLOSED stamp: the player /reloaded at the
    -- auctioneer) reports no seconds, never a duration that grows with `now`; its
    -- counts are still true.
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
    -- Scanner.lua's closed download vocabulary; an unknown outcome is dropped. A ladder,
    -- not a lookup table: the locale scanner reads a resolver call's key immediately
    -- followed by its fallback.
    local outcome = visit.getAllOutcome
    local told
    if outcome == "pending" then
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_WAITING", "waiting")
    elseif outcome == "landed" then
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_LANDED", "landed")
    elseif outcome == "no-answer" then
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_NO_ANSWER", "not answered")
    elseif outcome == "unchanged-frame" then
        -- Same sentence as "no-answer": the same fact to a player; the record keeps
        -- them apart.
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_UNCHANGED", "not answered")
    elseif outcome == "invalidated" then
        -- A search that was not ours filled the frame; nothing is wrong.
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

-- ── The saved data: what the logout safety net read and did ──────────────────
-- SavedVarsBudget.lua's record of each logout, rendered by `/bbb status` and the next
-- login's print through one builder. Every figure is validated like the visit line's.

-- What the last logout dropped, as one phrase ("1 scan (US/Atiesh-Alliance, 40,000
-- listings) and 2 item-name lists"), or nil. Kinds come from the record's totals (it
-- names at most eight drops), else from the named drops; a single scan is named by
-- market and size where the record still carries them.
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
    -- The last rung (SavedVarsBudget.lua): a character's mailbox reading, which the next
    -- visit to that character's mailbox takes again.
    if mails == 1 then
        parts[#parts + 1] = BBB.LocaleLabel("SV_DROPPED_MAIL", "1 mailbox reading")
    elseif mails > 1 then
        parts[#parts + 1] = BBB.FormatLabel("SV_DROPPED_MAILS", "%d mailbox readings", mails)
    end
    -- The in-game menus' caches (the local-first overhaul): a dashboard roll-up or item
    -- snapshot, or a market's remembered post terms, each rebuilt when next used.
    if caches == 1 then
        parts[#parts + 1] = BBB.LocaleLabel("SV_DROPPED_CACHE", "1 menu cache")
    elseif caches > 1 then
        parts[#parts + 1] = BBB.FormatLabel("SV_DROPPED_CACHES", "%d menu caches", caches)
    end
    if #parts == 0 then return nil end
    return table.concat(parts, BBB.LocaleLabel("SV_DROPPED_AND", " and ")), scans > 0
end

-- One word of `BBB.APP_INFO_REFUSALS` in the player's own terms. A word this does not
-- know names no reason rather than printing itself.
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

-- The `/bbb status` row for a desktop policy this addon REFUSED, or nil. Only Bridge's
-- one-word reason crosses, so nothing the desktop wrote reaches chat.
local function policyRefusalText(self)
    if type(self.AppInfoRefusal) ~= "function" then return nil end
    local ok, word = pcall(self.AppInfoRefusal, self)
    if not ok or word == nil then return nil end
    return BBB.FormatLabel("CMD_STATUS_POLICY_REFUSED", "desktop app settings refused: %s",
        policyRefusalReason(word))
end

-- The `/bbb status` saved-data segments as three rows, one subject each: the files'
-- reading, what the net did at the last logout, and the last sweep retention dropped.
-- How full a saved file has to be before /bbb status mentions it: below this the
-- reading is a figure no player can act on.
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
                -- This character's own file, beside the account reading.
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
                -- The fault's own text: the login line leaves it to this row.
                local fault = tostring(record.fault)
                logout[#logout + 1] = BBB.LocaleLabel("CMD_STATUS_SV_FAULT",
                    "the saved-data check failed at last logout") .. ": "
                    .. (BBB.SafeEcho and BBB.SafeEcho(fault, 120) or fault)
            end
            -- The reading only where it means something: near the line, or beside what
            -- the last logout had to do about it.
            if not near and #logout == 0 then file = {} end
        end
    end
    -- Retention's own record (ScanStore.lua GetLastScanEviction): a sweep dropped to make
    -- room. Feature-detected, as every scan accessor is.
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

-- What the net did at the last logout, said ONCE at the login after it, in one line that
-- leaves the detail to /bbb status: the record is stamped as reported, and the next
-- logout replaces the record. Nothing is said about a logout that dropped nothing and
-- ended in no breach — the reading is /bbb status's.
function BBB:ReportSavedVarsBudget()
    if not self.SavedVarsBudgetRecord then return end
    local record = self:SavedVarsBudgetRecord()
    if type(record) ~= "table" or record.reportedAt ~= nil then return end
    local line
    if record.fault ~= nil then
        -- /bbb status names the failure but not its text, so the client's error handler
        -- hears the text, as it hears a command's fault.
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
    -- On the login's one turn where Notices.lua keeps it, else at once.
    if type(self.SayAtLogin) == "function" and self:SayAtLogin("budget", speak) then return end
    self:Print(speak())
end

-- The one sentence for a realm whose auction house this addon cannot read (Scanner.lua's
-- two /bbb scan refusals, /bbb status and the auction panel). No trailing period: two
-- callers join it into longer lines, and Scanner's chat prints add their own.
function BBB:NotScannableText()
    return BBB.LocaleLabel("STATUS_NOT_SCANNABLE",
        "This realm's auction house is not scannable by this addon version")
end

-- What the sweep that just ENDED did, in one sentence, or nil when the record
-- (ScanStore.lua GetLastScanOutcome) says nothing usable; shared by the panel and /bbb
-- status. A refused WRITE comes first whatever was read, then nothing-read, then the
-- completeness rungs. Not ScanCaptureText's chat sentences: this is a status above a
-- Sync now button.

-- The completeness axis, asked by both renderers so chat and the panel cannot
-- disagree. Stored as well as complete: a refused write captured nothing.
local function capturedEverything(outcome)
    return (outcome.complete and outcome.stored) and true or false
end

function BBB:ScanOutcomeText(outcome)
    -- The caller's record; a scalar would throw on index.
    if type(outcome) ~= "table" then return nil end
    -- The scan files' own reasons, matched verbatim: StoreExport's refused writes
    -- (ScanStore.lua) and salvageFailedSweep's "sweep-failed" (Scanner.lua). An unknown
    -- reason falls through to the completeness rungs rather than being mis-named.
    local reason = outcome.reason
    if reason == "sweep-failed" and not outcome.stored then
        -- Gated on `stored`: salvageFailedSweep settles what a dead sweep held, and a
        -- sweep that died AND stored falls through to the completeness rungs.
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
        -- WoW Forever: the ruleset the sweep was keyed under stopped confirming, so its
        -- listings were written nowhere.
        return BBB.LocaleLabel("OUTCOME_RULESET",
            "scan finished but not saved: could not tell if the realm is hardcore")
    elseif reason == "no-consent" and not outcome.stored then
        -- The market lane refused what the visit read.
        return BBB.LocaleLabel("OUTCOME_SWEEP_FAILED", "scan failed: nothing was saved")
    end
    -- The replicate lane's whole read, stored: complete with the listings it read, however
    -- few rows the upload carries, or the Scan tab's account of the items the game never
    -- loaded. No legacy lane sets `priced`.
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
    -- A count this file will not measure with is a corrupted record, not a state:
    -- say nothing rather than render a sentence around it.
    if not rows then return nil end
    if rows == 0 then
        -- Two states: listings walked but none kept by the export filter (unresolved,
        -- or no positive buyout) is not "no listings were read".
        local seen = shareCount(outcome.seen)
        if seen and seen > 0 then
            return BBB.FormatLabel("OUTCOME_NOTHING_USABLE",
                "scan stopped: %s read, none usable", self:ListingPhrase(seen))
        end
        return BBB.LocaleLabel("OUTCOME_NO_ROWS", "scan stopped: no listings were read")
    end
    local captured = self:ListingPhrase(rows)
    -- The shared predicate: a refused write never claims complete.
    if capturedEverything(outcome) then
        return BBB.FormatLabel("OUTCOME_COMPLETE", "scan complete: %s captured", captured)
    end
    -- Did this visit contribute anything? A resume starts holding its predecessor's
    -- export, so `rows` alone would render a visit that banked nothing as a capture.
    -- `banked` says; a record without a readable one skips this rung. Below the
    -- completeness rung: a resumed crawl that finished captured the whole listing.
    local banked = shareCount(outcome.banked)
    if banked == 0 then
        if outcome.resumable and outcome.parked then
            return BBB.LocaleLabel("OUTCOME_NOTHING_NEW_RESUMABLE",
                "scan stopped early: nothing new captured; it carries on next visit")
        end
        return BBB.LocaleLabel("OUTCOME_NOTHING_NEW",
            "scan stopped early: nothing new captured")
    end
    -- "It carries on" is keyed on `parked` (the cursor actually written), never on
    -- `resumable` (only the finisher's request; saveResumePoint fails closed).
    if outcome.resumable and outcome.parked then
        return BBB.FormatLabel("OUTCOME_STOPPED_RESUMABLE",
            "scan stopped early: %s captured; it carries on next visit", captured)
    end
    return BBB.FormatLabel("OUTCOME_STOPPED", "scan stopped early: %s captured", captured)
end

-- Whether this install's own sweeps are kept here while the desktop app withholds its
-- market lane (Bridge.lua SweepKeptHere). Not keptLocally: its other lanes may sync.
local function sweepKept(self)
    if type(self.SweepKeptHere) ~= "function" then return false end
    local ok, kept = pcall(self.SweepKeptHere, self)
    return ok and kept == true
end

-- Whether what this install collects is kept rather than synced: a standalone install,
-- or a market whose sweeps stay local (LocalSweepOnlyMarket). A raising accessor is a no.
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

-- The one save-now instruction: WoW flushes SavedVariables only on /reload, logout and
-- quit. A whole chat sentence (callers embedding it add their own separator). Where
-- nothing syncs (keptLocally) it says the reading is kept instead. Contained: a raising
-- accessor is not standalone.
function BBB:SyncHintText()
    if keptLocally(self) then
        return BBB.LocaleLabel("SCANMSG_SAVE_HINT_STANDALONE",
            "/reload or log out to keep it.")
    end
    return BBB.LocaleLabel("SCANMSG_SYNC_HINT", "/reload or log out to sync.")
end

-- The capture line's save instruction.
function BBB:ScanSyncHintText()
    return BBB.LocaleLabel("SCANMSG_CHAT_SAVE", "/reload to save."), false
end

-- The capture line on Retail and WoW Forever of a whole scan no upload took: nothing outside
-- the game waits for it and a logout saves it, so the line ends at its count. The scan that
-- brings the realm its first price says that instead. nil for any other capture.
function loginNote.keptScan(self, outcome)
    if BBB.FIRST_OPEN ~= true or outcome.uploads == true then return nil end
    local read = outcome.priced == "whole" and shareCount(outcome.read) or nil
    if read == nil and capturedEverything(outcome) then read = shareCount(outcome.rows) end
    if not read or read == 0 then return nil end
    -- Contained: this runs in the store's own turn, not behind a slash command.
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

-- What the sweep that just ended CAPTURED, as the chat line read while the auction
-- house is still open: the count and the one thing still owed. What it priced is the
-- Scan tab's to say. Same completeness verdict as ScanOutcomeText. Only a capture: a
-- refused write, an unusable count and an empty house answer nil (ScanStore.lua and
-- Scanner.lua have their own sentences).
function BBB:ScanCaptureText(outcome)
    -- The caller's record; a raise here would come out of a bare C_Timer closure.
    if type(outcome) ~= "table" then return nil end
    if not outcome.stored then return nil end
    local kept = loginNote.keptScan(self, outcome)
    if kept ~= nil then return kept end
    local hint = self:ScanSyncHintText()
    -- The replicate lane's whole read (ScanOutcomeText's rung).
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
    -- How much of the house a stopped sweep read, by the shared percentage rule, where
    -- the house's total is known.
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

-- The token the player typed, safe to echo back (BBB.SafeEcho strips escapes and caps
-- the length).
local echoable = BBB.SafeEcho

-- What `/bbb pace` iterates when the scanner's option list cannot be read; never
-- written.
local EMPTY_PACE_OPTIONS = {}

-- Is `token` one of the names the scanner published?
local function listedPace(names, token)
    for _, name in ipairs(names) do
        if name == token then return true end
    end
    return false
end

-- SetScanPace with a Scanner-side raise read as a refusal. The pace arm asks it in its
-- gate, so the set is the validity test; a raise and a refusal both reach the command
-- list, since neither set a pace.
local function acceptedPace(self, name)
    local ok, accepted = pcall(self.SetScanPace, self, name)
    return ok and accepted
end

-- Whether this client's sweep reads the whole house in one replicate request, which never
-- reads a pace tier. WoW Forever and Retail never page, whatever the lane answers at the
-- moment; MoP Classic's modern house is ReplicateScan.lua's own answer, which routes
-- Scanner.lua's sweeps.
local function sweepIsOneRequest(self)
    local okVersion, version = pcall(self.GetGameVersion, self)
    if okVersion and (version == "forever" or version == "retail") then return true end
    if type(self.ReplicateLaneSupported) ~= "function" then return false end
    local ok, supported = pcall(self.ReplicateLaneSupported, self)
    return ok and supported == true
end

-- The words that only open a section of the window (their arms below), which fall
-- through to the command list when the window cannot open.
local SECTION_WORDS = {
    shop = true, shopping = true, logistics = true, warehouse = true, mail = true,
    vendor = true, destroy = true, crafting = true, settings = true, options = true,
    config = true, cancel = true, market = true,
}
-- The sidebar's own names on Retail and WoW Forever (FirstOpen.lua): Undercuts, My auctions.
local FIRST_OPEN_SECTION_WORDS = { undercuts = true, my = true, myauctions = true }

-- closedSubcommandText's rungs for the commands that read a profile section of their own
-- or open the window: each a real command, so none may answer that it is not one. Nil
-- for anything else.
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
    -- A bare section word (`/bbb cancel scan`, `/bbb logistics mail` included, and
    -- `/bbb market` with any words, which it types into its search) with a window that
    -- cannot open: the side-effect-free half of the shell's gate, as the help block asks
    -- it.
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

-- A Retail client no scan can run on: a region with no lane, or one it cannot read. Its
-- scan commands are answered about the scan alone, since a Retail scan is never shared.
local function retailWithoutLane(self)
    local okVersion, version = pcall(self.GetGameVersion, self)
    return okVersion and version == "retail" and not self:HasSweepLane()
end

-- Why a subcommand the player knows about is not available here, or nil when the token
-- is not one of ours. The fall-through to the command list stays (an unusable
-- subcommand must not confirm a change); this supplies the one sentence that answers
-- the player instead. Every rung is a string: nothing here scans or writes. `ctx` is
-- slash.context's reading, with the arm slash.run dispatched to.
local function closedSubcommandText(self, ctx)
    local input, readable = ctx.token, ctx.recordReadable
    -- The scan commands are told by the arm that refused them, so a fused word naming
    -- no verb (`autoscanoff`) reaches the command list on every flavor; only `pace`
    -- takes its argument fused. Preferences are read through ProfileTable in the arm
    -- that asks.
    local paceArg = ctx.arm == "pace" and input:sub(#"pace" + 1):match("^(%a*)$") or nil
    local scanCommand = ctx.arm == "scan" or ctx.arm == "autoscan" or paceArg ~= nil
    if scanCommand then
        if not self.StartScan then
            return BBB.LocaleLabel("CMD_CLOSED_NO_SCANNER",
                "This addon has no auction scanner for this game version.")
        end
        if not (self.ProfileTable and self:ProfileTable("scanner")) then
            -- A truthy non-table `scanner` survives AceDB's copyDefaults; name it.
            return BBB.LocaleLabel("CMD_CLOSED_SCANNER_UNREADABLE",
                "This install's scanner preference is unreadable, so the scan"
                .. " commands are unavailable.")
        end
        if retailWithoutLane(self) then
            return BBB.LocaleLabel("CMD_CLOSED_SCAN_REGION",
                "This addon does not scan the auction house in this region.")
        end
        if ctx.arm ~= "scan" and not self:HasSweepLane() then
            -- The scan lane's own shared sentence, plus a period: this surface prints
            -- whole chat sentences.
            return BBB.LocaleLabel("STATUS_SCAN_UNSUPPORTED",
                "Auction scan sharing is not available for this game version or region")
                .. "."
        end
        if paceArg and sweepIsOneRequest(self) then
            -- The pace tiers pace the PAGED crawl; a replicate sweep (ReplicateScan.lua)
            -- is one request that never reads a tier.
            return BBB.LocaleLabel("CMD_CLOSED_PACE_ONE_REQUEST",
                "This auction house is read whole in one request, so there is no pace"
                .. " to set.")
        end
        if paceArg and paceArg ~= "" and self.GetScanPaceNames then
            -- A mistyped tier gets the scanner's own tier names. The list must be
            -- joinable (table.concat raises on a non-string) and must not contain the
            -- token: other routes here refuse a pace for reasons unrelated to the name.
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
    -- The paste arm's closed rungs, in the tooltip arm's order: kill switch, then no
    -- pool. A shell that will not open falls to the command list like `/bbb shop`.
    if input == "paste" then
        if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then
            return BBB.LocaleLabel("CMD_CLOSED_PASTE_OFF",
                "Prices are switched off in the addon, so there is nothing to paste.")
        end
        -- A paste carries the desktop app's copy, which a standalone install never has.
        if ctx.standalone then
            return BBB.LocaleLabel("CMD_CLOSED_PASTE_STANDALONE",
                "Paste needs prices copied from the desktop app, which this install does not"
                .. " use.")
        end
        if not self:HasPricePool() then return noPriceLaneText(self) .. "." end
        return nil
    end
    -- Black Market data is recorded only while the desktop app is in use; the sentence
    -- is /bbb characters' twin (Collectors.lua). Only where the game has a Black Market
    -- (InitBlackMarket): elsewhere the arm says the version has none.
    if input == "bmah" and ctx.standalone and self.InitBlackMarket then
        return BBB.LocaleLabel("CMD_BMAH_STANDALONE",
            "Black Market data is recorded only when the desktop app is"
            .. " in use, and this install runs without it.")
    end
    -- The display switches take `on` and `off`, so those spellings get the same rungs.
    if input == "tooltipon" or input == "tooltipoff" then input = "tooltip" end
    if input == "bagson" or input == "bagsoff" then input = "bags" end
    if input == "tooltip" then
        if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then
            return BBB.LocaleLabel("CMD_CLOSED_TOOLTIP_OFF",
                "Prices are switched off in the addon, so there is nothing to show or hide.")
        end
        -- With the rung above, exactly `not priceLinesReachable()` (the handler arm's
        -- own condition), asked in two halves so the player learns which.
        if not (self:HasPricePool() or ownSweepPrices(self)) then
            return noPriceLaneText(self) .. "."
        end
        if not (self.ProfileTable and self:ProfileTable("tooltip")) then
            -- The handler arm falls through on a truthy non-table `tooltip`; name it
            -- rather than letting CMD_UNKNOWN deny the command exists.
            return BBB.LocaleLabel("CMD_CLOSED_TOOLTIP_UNREADABLE",
                "This install's tooltip preference is unreadable, so the"
                .. " tooltip command is unavailable.")
        end
    end
    -- The bag line's three rungs, in the tooltip's order; their own sentences name the
    -- bag preference. The middle rung (no pool) is shared verbatim.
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
    -- `locations` ships in every TOC, so this answers only a build whose Locations.lua
    -- did not load, instead of CMD_UNKNOWN denying the command.
    if input == "locations" and not self.LocationsState then
        return BBB.LocaleLabel("CMD_CLOSED_NO_LOCATIONS",
            "Item locations didn't load. Reinstall the addon.")
    end
    -- The two record commands' one closed state: a truthy non-table in their profile
    -- sub-table. The answer is handed in (`readable`, from profileSectionReadable
    -- below) rather than re-derived, so a command that fell through for another reason
    -- (no Ledger.lua) says nothing here.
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

-- The realm as the PLAYER spells it, carrying the Classic faction the window is keyed
-- to, for a sentence (`/bbb status`'s price segment, `logistics ignored`, `locations`);
-- key dumps keep GetDataKey. GetRealmKey answers the normalized spelling
-- ("TwistingNether"). Prefers BBB:GetDisplayRealmName, else the client's GetRealmName
-- for a namespace without it; both type-checked and pcall'd, since no caller sits
-- inside an AceConsole boundary. nil lets the caller fall back to its key.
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
    -- Retail and WoW Forever spell the realm as the verdict above the report does
    -- (loginNote.realm): one spelling in one block, never the faction the house key carries.
    if not self.IS_CLASSIC or BBB.FIRST_OPEN == true then return name end
    return name .. "-" .. self:GetFactionKey()
end

-- How old this realm's newest price is, and in which words: "3 m ago" and "newest" from
-- the delivered chunk's observation instant or the player's own open scan where newer;
-- where no instant dates the delivery, when it arrived in the tooltip's own words
-- (PriceAgeText's `fetchedAt` arm, "delivered 3 m ago") and "delivered"; nil where
-- neither is readable. Stamps only.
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

-- The instant observedAge dates, or nil, and its source: "delivered", "packaged" or "scan".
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

--- This realm's newest price as a quote BBB:PriceAgeText words, dated as newestAge dates it,
--- for the Dashboard's Price data line where nothing held dates a price; nil where no source
--- prices the realm or no stamp reads. Stamps only, never a figure.
function BBB:NewestPriceQuote()
    if not loginNote.priced(self) then return nil end
    local at = loginNote.observedAt(self)
    if at ~= nil then return { source = "delivered", asOf = at } end
    if type(self.DeliveredFetchedAt) ~= "function" then return nil end
    local ok, fetched = pcall(self.DeliveredFetchedAt, self)
    if ok and type(fetched) == "number" then return { source = "delivered", fetchedAt = fetched } end
    return nil
end

-- Whether BootyBayBroker Data prices this realm now, and when its newest reading was
-- observed, or nil (Bridge.lua PackagedPricesOpen).
function loginNote.packagedOpen(self)
    if type(self.PackagedPricesOpen) ~= "function" then return false end
    local ok, open, at = pcall(self.PackagedPricesOpen, self)
    if not (ok and open == true) then return false end
    return true, type(at) == "number" and at or nil
end

-- Whether any open source prices this realm now, under the kill switch and the realm's
-- delivery lane.
function loginNote.priced(self)
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return false end
    local ok, priced = pcall(self.HasPrices, self)
    return ok and priced == true
end

-- The realm as a sentence names it: the player's spelling, no faction.
function loginNote.realm(self)
    local name = displayRealmName(self)
    if not name and identityWords.realmUnknown(self) then
        return identityWords.unknownRealm(self)
    end
    return name or self:GetRealmKey()
end

-- Whether the player's own switch keeps the price lines on the item tooltip.
function loginNote.tooltipDraws(self)
    local tooltipPref = type(self.ProfileTable) == "function" and self:ProfileTable("tooltip")
    return priceDisplayState(tooltipPref or nil) == nil
end

-- The first-login line where prices are in, whatever brought them: where to see one, then
-- /bbb; else on an install the desktop app writes how they arrive. A realm no delivery
-- reaches, or a tooltip line switched off, keeps the window line.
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

-- WoW Forever's continuous delivery has no window to count down, so its price row names
-- the source and how old the newest reading is (the chunk's own observedAt), or the
-- source alone where that stamp is absent or unreadable. The second answer: whether the
-- row carries that age.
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

-- The same row for BootyBayBroker Data's prices, named as such and never as delivered,
-- with how old their newest reading is (`at`) where that reads, and whether it does.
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

-- How long the desktop app keeps fetching a Retail realm after its registry row was last
-- seen (desktop sync/plan.rs RETAIL_FETCH_LAST_SEEN_MAX_AGE_SECS).
local RETAIL_REGISTRY_FETCH_MAX_AGE = 60 * 24 * 60 * 60

-- Whether this realm's registry row was on disk at load but older than that bound: the
-- app plans no fetch for it until this login's restamp reaches it at the next flush. The
-- second answer is whether that restamp happened (RecordRealm writes nothing without the
-- app's market consent), so the next flush does carry it.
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

-- Whether the desktop app has yet to plan this realm: an install it delivers with no scan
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
    local okConsent, consent = pcall(self.MarketCollectionConsented, self)
    if not (okPool and pool == true and okDelivered and delivered == true
        and okConsent and consent == true) then
        return false
    end
    local okKey, key = pcall(self.GetDataKey, self)
    if not okKey or type(key) ~= "string" or realmSeenOnDisk[key] ~= nil then return false end
    local okRealms, realms = pcall(self.GlobalTable, self, "realms")
    return okRealms and type(realms) == "table" and type(realms[key]) == "table"
end

--- The same rung for a surface: true while this realm waits on the registry row the
--- player's next /reload or logout saves (the Market's closed state words it).
function BBB:RealmAwaitsFlush()
    return realmAwaitsFlush(self) == true
end

-- The /bbb status price row on a market whose sweeps stay local: the open scan-fresh
-- source in the own-scan words with `displaysDark` (priceDisplaysDarkText) after it, else
-- what prices this realm, with its arm as noPriceLaneText's; nil on every other client.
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
    -- The desktop app's market-off policy shuts the sweep (ScanSweepAllowed), so no scan
    -- here can price it; the verdict row names why.
    if not self:ScanSweepAllowed() then
        return BBB.LocaleLabel("CMD_STATUS_PRICES_NONE_SHUT", "in-game prices: none right now"),
            "SHUT"
    end
    return BBB.LocaleLabel("CMD_STATUS_PRICES_OWN_SCANS",
        "in-game prices: only from your own scans on this realm. Scan here to get them right away")
end

-- The same sentence for a store scoped by MARKET (`<Realm>-<Faction>` on every flavor:
-- MailAdapter.lua's allowScope, Logistics.lua's ignoredScope) rather than by price
-- pool, so a read-out never names a wider scope than its store. Falls back to the
-- store's own key. A store keyed by the known market (IdentityRepair.lua's
-- KnownMarketKey) has none while none is known, so none is named: the realm where it
-- reads, else that it is unknown.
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

-- The raw profile read, as a shared upvalue rather than a closure per call
-- (Bridge.lua's readProfileSection pattern).
local function rawProfileSection(db, name)
    return db.profile[name]
end

-- Whether a profile sub-table is SAFE TO USE: a table, or ABSENT (created on first
-- write, so absent on every fresh install). A truthy non-table (left alone by AceDB's
-- copyDefaults; every read throws) or a raising `db.profile` closes the arm.
local function profileSectionReadable(self, name)
    if self.ProfileTable and self:ProfileTable(name) ~= nil then return true end
    local db = self.db
    if not db then return false end
    local ok, value = pcall(rawProfileSection, db, name)
    if not ok then return false end
    return value == nil
end

-- Open the shell and answer whether it showed. Gated on the outcome: ShowUIWindow
-- exists even under UI_SHELL_ENABLED = false, where it answers false.
local function openedShell(self)
    if type(self.ShowUIWindow) ~= "function" then return false end
    local ok, shown = pcall(self.ShowUIWindow, self)
    return ok and shown == true
end

-- The paste window (PasteImport.lua), answered the same way: on the outcome.
local function pasteOpened(self)
    if type(self.OpenPasteImport) ~= "function" then return false end
    local ok, shown = pcall(self.OpenPasteImport, self)
    return ok and shown == true
end

-- The homes a cancel-scan refusal word can have a sentence in, in the section's order
-- (UI/CancelScan.lua startRefusalText): the cancel lane's, the coordinator's readiness
-- words, the choke's shared ones, then the arm registry's, whose catch-all is excluded.
local CANCEL_SCAN_REFUSAL_RESOLVERS = {
    "AHCancelRefusalText", "AHReadyText", "ActionReasonText", "ActionArmRefusalText",
}

-- The automatic crawl's line, shared by the `on`/`off` confirmations and the bare
-- report, which alone passes `origin`. "This install only": AceDB's default profile is
-- the shared one and no profile UI ships, so the switch is account-wide within the
-- install.
local function autoscanLine(self, enabled, origin)
    -- Whole sentences, not a "%s" filled with on/off: translators need the clause.
    local line = (enabled
        and BBB.LocaleLabel("CMD_AUTOSCAN_ON", "Automatic auction scanning on")
        or BBB.LocaleLabel("CMD_AUTOSCAN_OFF", "Automatic auction scanning off"))
        .. BBB.LocaleLabel("CMD_AUTOSCAN_SCOPE", " (this install only)")
    if origin then line = line .. self:AutoscanOriginText(enabled, origin) end
    -- Through the scan-permission seam: a standalone install and an own-sweep market
    -- sweep without consent.
    if enabled and not self:ScanSweepAllowed() then
        -- Turning the switch on cannot start a crawl the seam stops, so say what is
        -- missing (an unwritten policy is a wait for the sync, or for the sign-in of a
        -- desktop app never signed in).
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

-- ── The two record read-outs: /bbb ledger and /bbb dashboard ───────────────
-- The player's own money, not market data; the one price is the dashboard's item value,
-- the model's own figure (Dashboard.lua's quote tier) with its source and age. They
-- read published accessors (LedgerState, LedgerSummary, DashboardModel) and derive
-- nothing, so chat and the window cannot disagree; an unreachable accessor is said,
-- never recomputed. Compact chat vocabulary of their own: a chat row has a length
-- budget a panel does not.

-- What an unreadable amount renders as, and the same em dash `/bbb status`'s own
-- gold cell uses for one: layout rather than a sentence, so it carries no key.
local RECORD_NO_FIGURE = "—"

-- One money cell for a chat read-out. FormatChatMoney (Bridge.lua) answers nil for
-- anything that is not a sane copper amount and refuses negatives, so a loss gets
-- UI/ViewLedger's own sign word after the number.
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

-- A count a `%d` may be handed (FormatLabel would print a raw `%d` for nil).
local function countOf(value)
    local n = tonumber(value)
    -- Non-finite is refused: `%d`'s cast of one is ISA-dependent.
    if n == nil or n ~= n or n < 0 or n >= math.huge then return 0 end
    return math.floor(n)
end

-- One accessor read, feature-detected and pcall'd, answering a table or nil.
local function readTable(self, name, argument)
    if type(self[name]) ~= "function" then return nil end
    local ok, answer = pcall(self[name], self, argument)
    if ok and type(answer) == "table" then return answer end
    return nil
end

-- Open the shell AT one section and answer whether it got there (a section's host is
-- built on first selection). `true` is the player flag: the shell remembers the
-- section, as a nav-rail click does.
local function selectedSection(self, id)
    if not openedShell(self) then return false end
    local frame = BBB.UI and BBB.UI.WindowFrame and BBB.UI.WindowFrame()
    if type(frame) ~= "table" or type(frame.Select) ~= "function" then return false end
    local ok, landed = pcall(frame.Select, frame, id, true)
    return ok and landed == id
end

-- The two refusals, each one resolver with its literal key and fallback, since each is
-- printed from two places.
local function ledgerUnreadableText()
    return BBB.LocaleLabel("CMD_LEDGER_UNREADABLE",
        "This character's ledger could not be read.")
end

local function dashboardUnbuiltText()
    return BBB.LocaleLabel("CMD_DASHBOARD_UNBUILT",
        "The dashboard could not be built here, so there is nothing to read.")
end

-- `/bbb ledger`'s lines: the four figures over EVERYTHING KEPT (LedgerSummary with no
-- filter, so no clock or built section is needed), the row count, both overflow
-- counters, the capability faults and the consent state.
local function ledgerLines(self)
    local lines = {}
    local state = readTable(self, "LedgerState")
    if state == nil then
        -- An unreadable store has no honest figure at all.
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

    -- With no generation in force the rows live in a local store nothing uploads and nothing
    -- drops for room, so it prints the Ledger footer's own count and refusal sentences.
    local localOnly = state.localOnly == true
    -- Singular at one, each count its own phrase (BBB:ListingPhrase's rule).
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
        -- The generation's rows, which the figures above sum too.
        local history = countOf(state.priorRows)
        if history > 0 then
            lines[#lines + 1] = BBB.FormatLabel("UI_LEDGER_FOOTER_APP_HISTORY",
                "Rows recorded while the desktop app was connected also stay on this computer: %d.",
                history)
        end
        -- The one loss a full local store has: the rows it refused.
        local refused = countOf(state.localRefused)
        if refused > 0 then
            lines[#lines + 1] = refused == 1
                and BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_ONE",
                    "%d more row could not be recorded because the ledger on this computer"
                    .. " is full.", refused)
                or BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_MANY",
                    "%d more rows could not be recorded because the ledger on this computer"
                    .. " is full.", refused)
        end
    else
        lines[#lines + 1] = BBB.FormatLabel("CMD_LEDGER_ROWS",
            "%s kept (limit %d), each for up to %s",
            rows == 1 and BBB.FormatLabel("CMD_LEDGER_ROW_ONE", "%d row", rows)
                or BBB.FormatLabel("CMD_LEDGER_ROW_MANY", "%d rows", rows),
            countOf(state.capacity),
            days == 1 and BBB.FormatLabel("CMD_LEDGER_DAY_ONE", "%d day", days)
                or BBB.FormatLabel("CMD_LEDGER_DAY_MANY", "%d days", days))
        -- History a standalone install left before an app connected: summed above,
        -- not in the drained store's count, so named in the footer's own sentence.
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

        -- BOTH counters, and which end each describes. "Dropped" alone would leave a
        -- player unable to tell an entry the website already has from one it never will.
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

    -- MailInvoiceState reports `unread` until a mail pass has looked; a zero from a
    -- pass that never ran would claim nothing was found.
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
        -- An absent invoice API is not a miscount, but the player's sales are missing.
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
        -- Every pass that read a sale invoice and could not book it, whatever refused it:
        -- a sale missing from the figures above, gone for good once its mail is taken.
        -- The refused invoice is read again on every later pass, so this counts attempts.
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

    -- The kill switch first: with recording off there is nothing new to sync.
    if state.enabled ~= true then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_LEDGER_LANE_OFF",
            "Transaction recording is switched off, so nothing new is written.")
    end

    -- The local store has no transaction lane to name: a standalone install says it runs
    -- on its own and shares nothing, and only while it records.
    if localOnly then
        if state.standalone == true and state.enabled == true then
            lines[#lines + 1] = BBB.LocaleLabel("UI_LEDGER_FOOTER_STANDALONE",
                "Running without the desktop app: nothing is shared.")
        end
        return lines
    end

    -- Three consent states: LedgerSyncAllowed is feature-detected and fails closed; an
    -- addon not yet told anything about the lane is not one the player switched off.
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

-- `/bbb dashboard`'s lines from BBB:DashboardModel at the range and scope the player
-- last chose (DashboardStoredView), so chat and the window agree. The item value
-- prints through the model's quote reads, with source and age, only while a price
-- window is open. An unreadable model is one sentence.
local function dashboardLines(self)
    if type(self.DashboardModel) ~= "function" then return { dashboardUnbuiltText() } end
    local stored = readTable(self, "DashboardStoredView") or {}
    local ok, model = pcall(self.DashboardModel, self, stored.range, stored.scope)
    if not ok or type(model) ~= "table" then return { dashboardUnbuiltText() } end
    local lines = {}

    local gold = type(model.gold) == "table" and model.gold or {}
    -- The characters the figure sums, of the ones the page lists, as the Gold tile
    -- counts them: an alt whose balance was never read is listed and not summed.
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
        -- A block the model could not build is its own sentence, never "nothing
        -- recorded": the page's other blocks still stand.
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_GOLD_UNREADABLE",
            "Gold: could not be read.")
    elseif listed > 0 then
        -- Characters are listed and none has a balance read: they are recorded, so "no
        -- character has been recorded" would contradict the list beside it.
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

    -- The range, in the chip's own words, then the change and the money that moved.
    local range = type(model.range) == "table" and model.range or {}
    local rangeText = nil
    if type(self.DashboardRangeText) == "function" then
        local fine, text = pcall(self.DashboardRangeText, self, range.id)
        if fine and type(text) == "string" then rangeText = text end
    end
    -- A ledger that records nothing here states why, and its four figures are no
    -- figure at all rather than four zeros that read as "nothing sold".
    local ledger = type(model.ledger) == "table" and model.ledger or {}
    -- "full" is recorded with a warning (Dashboard.lua): the figures stand, and the line
    -- after them says how many rows a full standalone ledger could not keep.
    local recorded = ledger.state ~= "error" and (ledger.status == nil or ledger.status == "ok"
        or ledger.status == "full")
    local function ledgerMoney(copper)
        if not recorded then return RECORD_NO_FIGURE end
        return moneyText(self, copper)
    end
    -- A range with no gold change figure drops the clause rather than print a dash
    -- that runs into the separator ("change — · net").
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
        -- The Ledger section footer's own sentence for the same count.
        lines[#lines + 1] = refused == 1
            and BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_ONE",
                "%d more row could not be recorded because the ledger on this computer"
                .. " is full.", refused)
            or BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_MANY",
                "%d more rows could not be recorded because the ledger on this computer"
                .. " is full.", refused)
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

    -- The value's age is its OLDEST price's, as the window states it: the model picks
    -- that quote, and says when the prices differ in age or source.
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

    -- The listings: a count and the player's own asking total, or which absence it
    -- is. None of them is a `0`, which would claim the player has no listings.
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
        -- What the window's card says under the same figures: a reading that may be short
        -- of the whole list, and the oldest reading's age.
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

    -- What is waiting, section by section, in the sidebar's own words.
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

-- Print one read-out. The builder runs under pcall, so a raise answers with that
-- read-out's own refusal sentence rather than silence.
local function printRecordLines(self, build, refuse)
    local ok, lines = pcall(build, self)
    if not ok or type(lines) ~= "table" or #lines == 0 then
        self:Print(refuse())
        return false
    end
    for i = 1, #lines do
        -- The hanging indent is layout.
        self:Print("  " .. lines[i])
    end
    return true
end

-- ── The four logistics arms' helpers ────────────────────────────────────────

-- Which shell section `/bbb logistics <word>` names, or nil, derived from
-- Logistics.lua's LOGISTICS_SECTIONS so a new section is reachable the day it lands.
-- `moves` is the family's word for the shell's `warehouse` section; both are accepted.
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

-- ── What the newest releases added (Settings' Help tab, UI/Window.lua; /bbb new) ─────
-- Newest release first, each line a locale key; `forever` marks a line whose feature WoW
-- Forever alone has, and `moved` one about something players use that moved or left, which the
-- line after an update (Notices.lua) then tells of at once. `settings` = { tab, group } of the
-- Settings page (UI/Window.lua grid.SETTINGS_TABS) makes a line the press that opens that
-- group, so its words name no way there. Retail and WoW Forever. The first
-- entry is always the release this package is (test_toc), with no lines where it only fixes;
-- an older one stands for the lines it added, and an entry past the ten the page draws is
-- dropped.
BBB.WHATS_NEW = {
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
        { text = function()
            return BBB.LocaleLabel("WHATS_NEW_MAIL_MATERIALS",
                "Mail: send materials to your other characters, one press a mail.")
        end },
        { forever = true, moved = true, text = function()
            return BBB.LocaleLabel("WHATS_NEW_DISENCHANT",
                "Destroy is now Disenchant: what each green brings, sold or broken down.")
        end },
        { forever = true, moved = true, text = function()
            return BBB.LocaleLabel("WHATS_NEW_CRAFT_NEXT",
                "Leveling: Craft next step makes your route's next craft in one press.")
        end },
        { forever = true, text = function()
            return BBB.LocaleLabel("WHATS_NEW_FAVOR_TAB",
                "Crafting has a Favor tab: Waylaid Crates by what each Favor costs.")
        end },
    } },
    { version = "0.97.0", lines = {
        { text = function()
            return BBB.LocaleLabel("WHATS_NEW_VENDOR_KEEP",
                "At a merchant, press Keep on an item so Sell all skips it.")
        end },
    } },
    { version = "0.96.0", lines = {
        { settings = { "sections", "docktabs" }, text = function()
            return BBB.LocaleLabel("WHATS_NEW_DOCK_TABS",
                "The auction house opens on its Auctioning tab, and Scan is the last tab.")
        end },
    } },
    { version = "0.95.0", lines = {
        { text = function()
            return BBB.LocaleLabel("WHATS_NEW_BID_SKIPPED",
                "Undercuts: Cancel next skips an auction with a bid unless you pick it.")
        end },
        { settings = { "general", "window" }, text = function()
            return BBB.LocaleLabel("WHATS_NEW_MINIMAP_LOCK",
                "The minimap button can be locked in place.")
        end },
    } },
}

--- For this client: the version of the newest release with a line, its lines followed by older
--- releases' to `most` (ten by default), the version each came in, whether one says that
--- something moved, and by the line's number the `settings` of those that have one; nil where
--- no release has a line. The package's own release stands first with "Fixes only." where it
--- added nothing here. With `after`, only the lines of releases newer than that version, and
--- no word of fixes.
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

--- What's new line `i` as /bbb new prints it: the version it came in, then the line. nil past
--- the last line.
function BBB:WhatsNewLine(i)
    local _, lines, versions = self:WhatsNew()
    if lines == nil or lines[i] == nil then return nil end
    return BBB.FormatLabel("WHATS_NEW_LINE", "%s: %s", versions[i], lines[i])
end

-- The slash handler's private functions: one table rather than a local each, so
-- the chunk keeps its headroom under Lua's 200-local ceiling. `arms` maps a verb to
-- its handler (the arms below the help block).
local slash = { arms = {} }

-- When this file ran (the client's GetTime), the start of /bbb perf's per-minute figure.
slash.loadedAt = tonumber(BBB.ClientCall(rawget(_G, "GetTime")))

-- The continuations of `allow` that are NOT a character name: the argument is read
-- with its spaces removed, so `/bbb logistics allowed` and `allow list` read like a
-- name, and a mistype must not add a stranger to the mail allowlist. A character
-- really called Ed or List is reached with the qualified `Name-Realm` spelling.
slash.ALLOW_RESERVED = {
    s = true, ed = true, ing = true, list = true, listed = true,
}

-- A sentence other surfaces splice after a title, standing alone on a chat line: opened
-- on a capital (the kit's UTF-8 aware rule where the kit loaded) and closed on a stop.
function slash.chatSentence(text)
    if type(text) ~= "string" or text == "" then return text end
    local capital = BBB.UI and BBB.UI.OpenOnCapital
    local ok, opened = false, nil
    if type(capital) == "function" then ok, opened = pcall(capital, text) end
    text = (ok and type(opened) == "string") and opened or (text:gsub("^%l", string.upper))
    if not text:find("[%.!?]%s*$") then text = text .. "." end
    return text
end

-- The status row's peer arm: whose scan prices this realm and for how long, from
-- PeerPrices.lua's figure-free PeerSourceStatus (the sender's name and the window's
-- remainder, read through the same open check the tooltip uses), or nil where no
-- guild or group member's scan prices anything here.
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

-- Why the cancel scan did not start, in the section's own words and order: a neutral
-- house's sentence first, then each resolver, the registry's catch-all excluded (it
-- would swap one line that says nothing for another). Nil when no home owns the word.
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

-- A name the player typed, restored to the shape the client shows (the handler
-- lowercases input). Presentation only: AllowMailRecipient folds the stored key. Each
-- hyphen- or space-separated segment is capitalised past any leading punctuation
-- (`Name-Realm`, a Forever first and last name, `Aggra (Português)`).
function slash.displayName(name)
    if type(name) ~= "string" then return nil end
    return (name:gsub("[^%-%s]+", function(part)
        return (part:gsub("^(%p*)(.)", function(lead, first) return lead .. first:upper() end))
    end))
end

-- The game version as a player names it, for the identity row. The wire slug stays on
-- /bbb probe and the auction panel, which a bug report compares across runs.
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

-- That name, qualified with the raw interface where the version map could not place
-- the build (its slug falls back to classic-era there). A slug with no name is printed
-- as it is.
function slash.gameVersionName(self)
    local slug = self:GetGameVersion()
    local named = slash.GAME_VERSION_NAMES[slug]
    local name = named and named() or tostring(slug)
    local iface = self.UnmappedInterface and self:UnmappedInterface()
    if not iface then return name end
    return BBB.FormatLabel("GAME_VERSION_UNMAPPED", "%s (interface %s)", name, iface)
end

-- `/bbb status`, split by SUBJECT into rows that each fit the chat frame (one long
-- line wraps into an unreadable wall):
--   1. identity, the two strings a bug report needs, then the action families the
--      website switched off for this addon release while any are;
--   2. collection, the verdict then what has been captured;
--   3. the last auction-house visit;
--   4. the saved data (the safety net's reading, its last drops, retention);
--   5. prices, the in-game window and which display is dark;
--   6. scan, the lane that moves.
-- The SCAN row stays LAST: test_scan_outcome and test_auction_tab read
-- `printed[#printed]` for it. A row with nothing to say is dropped.
function slash.statusReport(self)
    -- The preferences the rows below read (nil for an unreadable cell).
    local scannerPref = self.ProfileTable and self:ProfileTable("scanner")
    local tooltipPref = self.ProfileTable and self:ProfileTable("tooltip")
    local bagsPref = self.ProfileTable and self:ProfileTable("bags")

    local said = {}
    local function report(segments)
        if #segments > 0 then said[#said + 1] = table.concat(segments, BBB.JoinSeparator()) end
    end

    -- The game version by its product name (plus the raw interface only for a build
    -- the map cannot place), and the realm as the player spells it (the price row's
    -- spelling, so one block never names the realm two ways), through `self` so a scoped
    -- copy of the addon table can redirect it: on the Classic manifests behind the region,
    -- on Retail and WoW Forever alone, as the verdict above it says it. /bbb probe keeps
    -- the data key itself, the space-stripped spelling a bug report compares.
    -- A compiled release that differs from the manifest the client reports (Constants.lua)
    -- rides this row as a fact, so no reader of the row count or the last row moves.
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

    -- The action families the website switched off for this addon release, by name,
    -- only while any are: what a support conversation asks first when a press greys.
    if type(self.ActionFamiliesReleaseOff) == "function" then
        local okOff, off = pcall(self.ActionFamiliesReleaseOff, self)
        if okOff and type(off) == "table" and #off > 0 then
            report({ BBB.FormatLabel("CMD_STATUS_RELEASE_OFF",
                "switched off for this addon release: %s", table.concat(off, ", ")) })
        end
    end

    -- Asked once for the whole report: the top rung of the scan lane's precedence,
    -- shared by the collection verdict's mirror and the scan row. pcall'd; an
    -- unanswered predicate leaves the rung unclaimed.
    local scannable = true
    if self.IsAuctionHouseScannable then
        local ok, answer = pcall(self.IsAuctionHouseScannable, self)
        if ok and not answer then scannable = false end
    end

    -- The verdict, coloured whole as the panel colours it (orange closed, green
    -- open), so every substring stays byte-identical.
    local collection = {}
    local closed, closedRung = self:CollectionStatusText()
    -- The panel's second ladder, mirrored: CollectionStatusText clears on any
    -- granted axis, so a shut scan lane must turn the verdict orange here too. Only
    -- where a scan can be shared (IS_CLASSIC): Retail's own scan never is, so its
    -- verdict stays the collection's. Not on a standalone install without a lane,
    -- whose verdict is StandaloneStatusText's "nothing is shared". The crawl PREFERENCE
    -- (rung 4) is never a shut lane: a manual /bbb scan still runs.
    local standaloneWithoutLane = self.IsStandalone and self:IsStandalone()
        and not self:IsScanUploadSupported()
    local saidNotScannable = false
    if not closed and BBB.IS_CLASSIC and self.StartScan and not standaloneWithoutLane then
        local laneShut = not scannable
        -- Through the scan-permission seam (Bridge.lua `ScanSweepAllowed`), so a
        -- standalone install's open lane is not reported shut.
        if not laneShut and self.ScanSweepAllowed
            and not self:ScanSweepAllowed() then
            laneShut = true
        end
        -- A withheld install sweeps for its own prices alone: nothing is collected.
        if not laneShut and sweepKept(self) then laneShut = true end
        if laneShut then
            closed = self:ScanStatusText()
            -- Rung 1 is NotScannableText; recorded so the scan row does not repeat it.
            saidNotScannable = not scannable
        end
    end
    -- The green arm names what runs (StandaloneStatusText on a standalone install):
    -- where the scan lane was asked above and stands open, the scans' sharing; elsewhere
    -- (Retail, whose scans are never shared) the collection. Colours are the window's
    -- state register, with the old literals as fallback.
    local scanLaneAsked = BBB.IS_CLASSIC and self.StartScan and not standaloneWithoutLane
    local verdict = closed or self:StandaloneStatusText()
        or (scanLaneAsked and BBB.LocaleLabel("AH_TAB_STATE_SCANS_ON",
            "Auction scan sharing: on for this realm"))
        or BBB.LocaleLabel("AH_TAB_STATE_OK", "Collection is on for this realm")
    local verdictRow = closed and BBB.PaletteText("state", "warn", "ff8000", verdict)
        or BBB.PaletteText("state", "ok", "20ff20", verdict)
    -- A game version or region with no upload lane (plain Classic Era) is how that
    -- install works, not a fault the player can clear: stated plainly, never in orange.
    if closedRung == "unsupported" and verdict == closed then verdictRow = verdict end
    -- A verdict that is a whole sentence (ends in a stop) gets a row of its own; a
    -- short fact leads the collection row. Read off the words, so translations work.
    if tostring(verdict):find("[%.!?]%s*$") then
        report({ verdictRow })
    else
        collection[#collection + 1] = verdictRow
    end

    -- THE CAPTURE LEDGER: counters and ages only, so Retail (no legacy panel)
    -- still shows what it collects. The character count alone (the gold and the
    -- consent qualifier belong to /bbb characters), "unknown" for an unreadable
    -- store. pcall'd: evaluating `db.global` can raise inside AceDB, and every line
    -- of this report prints at the foot, so a raise here would print nothing.
    local tracked, newest = nil, nil
    local chars
    if self.GlobalTable then
        local ok, section = pcall(self.GlobalTable, self, "characters")
        if ok then chars = section end
    end
    if type(chars) == "table" then
        tracked = 0
        for stored, entry in pairs(chars) do
            -- As CharacterSummaryText counts them; the age below is any row's.
            if not (self.CharacterForgotten and self:CharacterForgotten(stored)) then
                tracked = tracked + 1
            end
            -- Off disk: NaN and infinities are refused.
            local at = tonumber(type(entry) == "table" and entry.capturedAt)
            if at and at == at and at < math.huge
                and (not newest or at > newest) then
                newest = at
            end
        end
    end
    -- A standalone install keeps no records to count or age: its cell counts the
    -- characters whose gold it recorded (CharacterSummaryText).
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
        -- The newest capture's age through the shared ScanAgeText ladder. Owed
        -- because collectors deliberately keep a stale value rather than trust a
        -- suspicious read (Gold.lua, Inventory.lua). pcall'd: the ladder reads the
        -- clock, and a raise would lose the whole buffered report.
        local okAge, aged = pcall(self.ScanAgeText, self, newest)
        collection[#collection + 1] = BBB.FormatLabel("CMD_STATUS_LAST_CAPTURE",
            "gold and bags read: %s",
            okAge and aged or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown"))
    end
    -- Gated on InitBlackMarket (BlackMarket.lua, Mainline and Mists only), never on
    -- PrintBmahStatus, which every TOC ships.
    if self.InitBlackMarket then
        -- pcall'd like the characters read above.
        local bmah
        if self.GlobalTable then
            local ok, section = pcall(self.GlobalTable, self, "bmah")
            if ok then bmah = section end
        end
        if type(bmah) == "table" then
            local markets = 0
            for _ in pairs(bmah) do markets = markets + 1 end
            -- "0 markets" on every install that never met the Black Market is noise.
            if markets > 0 then
                collection[#collection + 1] = markets == 1
                    and BBB.FormatLabel("CMD_STATUS_BMAH_ONE",
                        "Black Market: %d market", markets)
                    or BBB.FormatLabel("CMD_STATUS_BMAH_MANY",
                        "Black Market: %d markets", markets)
            end
        end
    end
    -- The owned-list asker's row, only while a visit has an ask waiting or a recent
    -- change still to confirm (OwnedAuctions.lua); nil otherwise, so it is no noise.
    if type(self.OwnedAuctionsStatusText) == "function" then
        local okOwned, ownedLine = pcall(self.OwnedAuctionsStatusText, self)
        if okOwned and type(ownedLine) == "string" then
            collection[#collection + 1] = ownedLine
        end
    end
    report(collection)

    -- A desktop policy this addon refused (fail-closed) leaves the lanes as they
    -- were; its own orange row under the verdict it explains, absent once a policy
    -- is accepted. Only Bridge's one-word reason crosses.
    local okRefusal, refusal = pcall(policyRefusalText, self)
    if okRefusal and refusal then
        report({ BBB.PaletteText("state", "warn", "ff8000", refusal) })
    end

    -- The last auction-house visit's row (LastVisitText), read here so the scan row does not
    -- report its scan again (visitRowSays); it prints before the scan row.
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
    -- The price sources whose age a row of this report says (slash.priceVerdict).
    local dated = { scan = visitDates or nil }

    local scan = {}

    -- Whether anything was ever stored, gated on the scan-permission seam
    -- (ScanSweepAllowed): a shut lane never queries, so "never" there would imply
    -- the scanner ran and found nothing.
    if self.GetLastScanAt and self:ScanSweepAllowed() then
        -- A realm this addon cannot scan has no last scan to report.
        if not scannable then
            -- The shared sentence, once per report: the collection verdict may
            -- already have said it.
            if not saidNotScannable then
                scan[#scan + 1] = self:NotScannableText()
            end
        elseif self.SavedVariablesWasTooLarge and self:SavedVariablesWasTooLarge() then
            -- The client discarded the DB on load (SAVED_VARIABLES_TOO_LARGE), so
            -- "never" would be false; say the file was too big and to scan again.
            scan[#scan + 1] = BBB.LocaleLabel("CMD_STATUS_SCAN_TOO_LARGE",
                "last saved scan was too large to reload — scan again")
        else
            -- Dated as the Dashboard dates it (ScanStore.lua LastScanSavedAt), so a scan the
            -- desktop app has taken away is not "never".
            local ok, at = pcall(self.LastScanSavedAt or self.GetLastScanAt, self)
            -- "Saved", not "last": a sweep may be running beside it. The age
            -- ladder runs under its own pcall (it reads the clock and the locale).
            local okAge, aged
            if ok then okAge, aged = pcall(self.ScanAgeText, self, at) end
            -- Retail and WoW Forever say nothing of a scan never tried: no saved scan and no
            -- visit to the house on record; nor of a scan the visit row already dates.
            if not (BBB.FIRST_OPEN == true and ok and at == nil and not slash.visitRecorded(self))
                and not visitDates then
                scan[#scan + 1] = BBB.FormatLabel("CMD_STATUS_LAST_SCAN",
                    "last saved scan: %s", (okAge and aged)
                        or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown"))
                if ok and at ~= nil and okAge and aged then dated.scan = true end
            end
        end
    end
    -- A Retail scan the desktop app's policy has shut. The verdict above stays the
    -- collection's (a Retail scan is never shared), so this row says it.
    if scannable and self.StartScan and not self:ScanSweepAllowed() then
        local okRetail, retail = pcall(self.RetailOwnScanMarket, self)
        if okRetail and retail == true then
            scan[#scan + 1] = BBB.LocaleLabel("CMD_STATUS_SCAN_OFF",
                "scans are off on this install: open the BootyBayBroker desktop app"
                .. " and follow its prompts, then /reload")
        end
    end
    -- Whether the automatic crawl is on and whose choice that is, offered exactly where
    -- the /bbb autoscan command is; an unreadable preference is silence, never an
    -- asserted "off".
    if scannable and self.StartScan
        and self:HasSweepLane()
        and scannerPref then
        local enabled, origin = self:AutoscanEnabled()
        if enabled ~= nil then
            scan[#scan + 1] = self:AutoscanStateText(enabled)
                .. self:AutoscanOriginText(enabled, origin)
        end
    end
    -- A NEUTRAL auction house in front of the player (Booty Bay, Gadgetzan,
    -- Everlook) is a market of its own: scanned under its own key where the replicate
    -- lane keys it (NeutralHouseKeyed), else the lane stands down for the visit; said
    -- only on a positive reading.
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
    -- A WoW Forever house the reading cannot name (IsUnidentifiedAuctionHouse): the lane
    -- stands down there too.
    if self.IsUnidentifiedAuctionHouse then
        local okUnnamed, unnamed = pcall(self.IsUnidentifiedAuctionHouse, self)
        if okUnnamed and unnamed == true then
            scan[#scan + 1] = BBB.LocaleLabel("CMD_STATUS_UNIDENTIFIED_HOUSE",
                "auction house not identified — not scanned")
        end
    end
    -- A sweep in flight needs no flush to report, so a player told "last scan:
    -- never" can see one running. Feature-detected (Scanner.lua only), and no policy
    -- predicate contradicts an observed running sweep.
    if self.GetScanProgress then
        local ok, progress = pcall(self.GetScanProgress, self)
        if ok and type(progress) == "table" and progress.running then
            -- The shared percentage rule (ScanSharePercent).
            local percent = self:ScanSharePercent(progress)
            scan[#scan + 1] = percent
                and BBB.FormatLabel("CMD_STATUS_SCANNING_SHARE",
                    "scanning now — %d%%", percent)
                or BBB.LocaleLabel("CMD_STATUS_SCANNING", "scanning now")
            -- The crawl stepped aside for a query it did not issue. Never a culprit
            -- (Scanner.lua OnForeignAuctionQuery says why).
            if progress.yielded then
                scan[#scan + 1] = BBB.LocaleLabel("CMD_STATUS_YIELDED",
                    "another search is running")
            end
        elseif self.GetLastScanOutcome then
            -- The sweep that just ended, through the panel's own formatter, unless it is the
            -- whole read the visit row already counts.
            local settled, outcome = pcall(self.GetLastScanOutcome, self)
            local counted = settled and type(outcome) == "table" and visitCounts ~= nil
                and outcome.stored and outcome.priced == "whole"
                and (shareCount(outcome.withheld) or 0) == 0 and shareCount(outcome.read) == visitCounts
            local scanVerdict = settled and not counted and self:ScanOutcomeText(outcome)
            if scanVerdict then scan[#scan + 1] = scanVerdict end
        end
    end
    -- How much of the auction house was somebody else's this session, by how the
    -- scanner classified each foreign query (`player` spends the visit budget,
    -- `addon` only throughput). A classification, never a culprit. Dropped when
    -- both are zero; Scanner.lua only.
    if self.GetScanYieldStats then
        local okYields, yields = pcall(self.GetScanYieldStats, self)
        if okYields and type(yields) == "table" then
            -- Bounded to a whole non-negative count; unreadable reads 0.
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
    -- In-game prices arrive for a BOUNDED window off WoW Forever (delivered by the
    -- desktop app, or opened by the player's own scan). This row reports the window
    -- (realm, deadline, or why nothing draws) and never a price, a market value or a
    -- count of priced items, the ceiling the desktop's entitlement cue is held to. It
    -- goes with the kill switch, and it names a dark tooltip or bag display.
    local prices = {}
    -- Which arm of the row says no price draws, for the verdict (slash.verdictFor).
    local priceArm = not BBB.IN_GAME_PRICE_DELIVERY_ENABLED and "OFF" or nil
    if BBB.IN_GAME_PRICE_DELIVERY_ENABLED then
        if not self:CanReceivePriceDelivery() then
            -- Names the served game versions, not this client's, so it cannot read
            -- as a promise about this realm (a PTR, CN or unresolved client reaches
            -- this arm too; the verdict names their closed axis). A market priced
            -- only by the player's own sweep names that sweep while it prices.
            local text, arm = localSweepStatusText(self, priceDisplaysDarkText(tooltipPref, bagsPref))
            if text == nil then text, arm = noPriceLaneText(self) end
            prices[#prices + 1], priceArm = text, arm
        else
            -- The delivered window and whether it holds rows, from one resolution
            -- (PriceWindowText), so a window expiring between two reads cannot say
            -- both "open" and "nothing delivered". pcall'd for the clock; an
            -- unmeasurable window is reported as none.
            local okWindow, window, windowHasRows, continuousDelivery =
                pcall(self.PriceWindowText, self)
            if not okWindow then window, windowHasRows, continuousDelivery = nil, nil, nil end
            -- BootyBayBroker Data's prices answer as a continuous delivery does, and have
            -- their own row; the player's own scan keeps its row beside it.
            local packaged, packagedAt = false, nil
            if continuousDelivery and windowHasRows then
                packaged, packagedAt = loginNote.packagedOpen(self)
            end
            -- The player's own scan-fresh source, asked only where the delivered
            -- window holds no rows: otherwise this would say "none right now" over
            -- tooltips drawn from the sweep just run. A delivered window with rows
            -- keeps its sentence (the arbitration is per item).
            local scanWindow, continuousScan
            if packaged or not ((window or continuousDelivery) and windowHasRows) then
                local okScan, text, _, continuous = pcall(self.ScanPriceWindowText, self)
                if okScan then
                    scanWindow, continuousScan = text, continuous
                end
            end
            -- The preference rungs (a dark tooltip or bag line), shared by both
            -- window arms: Tooltip.lua and Bags.lua return before drawing either
            -- way. EMPTY and REVOKED stay delivered-only: a scan snapshot is never
            -- empty, and a revocation empties the exports before one is rebuilt.
            local displaysDark = priceDisplaysDarkText(tooltipPref, bagsPref)
            local function preferenceQualifier(text)
                if displaysDark then return text .. displaysDark end
                return text
            end
            -- The peer source, asked only where neither the delivered window nor the
            -- player's own scan prices anything.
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
                -- The display spelling and faction, as the delivered sentence.
                prices[#prices + 1] = preferenceQualifier(
                    BBB.FormatLabel("CMD_STATUS_PRICES_SCAN",
                        "in-game prices: %s from your own scan for another %s",
                        displayRealmKey(self), scanWindow))
            elseif peerText then
                -- A guild or group member's scan prices the tooltip and bag line here
                -- (live lanes § 3), so "none right now" would contradict them.
                prices[#prices + 1] = preferenceQualifier(peerText)
            elseif not window and not continuousDelivery then
                -- Three rungs: an app that delivers with no scan (Bridge.lua
                -- PricesDeliveredWithoutScan) delivers to the installs it writes while it
                -- is signed in, and a /reload picks a delivery up (AppData.lua is read
                -- only at load); elsewhere the player's own sweep prices the realm at
                -- once, named only where that sweep can run (the ScanSweepAllowed seam);
                -- a shut lane gets the bare form, leaving the fix to the verdict above.
                -- On Retail the app delivers to every install it writes whatever the
                -- scan does, so there the delivery rungs speak; a standalone Retail
                -- install, or one whose app was never signed in, has only its own scan,
                -- and hears that.
                local scanner = self.StartScan and self:GetGameVersion() ~= "retail"
                local alone = slash.standalone(self)
                local unsigned = not scanner and appNeverSignedIn(self)
                local earnable = scannable and self.StartScan and (scanner or alone or unsigned)
                    and self.ScanSweepAllowed and self:ScanSweepAllowed()
                local delivers = scanner and self:PricesDeliveredWithoutScan()
                    and self:MarketCollectionConsented()
                local agedOut, restamped = false, false
                if not scanner and not alone and not unsigned then
                    agedOut, restamped = registryRowAgedOut(self)
                end
                local none
                if earnable and not delivers then
                    -- The scan-fresh source prices the realm as soon as it banks.
                    none = BBB.LocaleLabel("CMD_STATUS_PRICES_NONE",
                        "in-game prices: none yet. Scan this auction house to get them right away")
                    priceArm = "SCAN"
                elseif agedOut and restamped then
                    -- A returning player's realm, which the app fetches only once the
                    -- next flush carries this login's stamp.
                    none = BBB.LocaleLabel("CMD_STATUS_PRICES_NONE_AFTER_RELOAD",
                        "in-game prices: none yet; the desktop app delivers this realm's"
                        .. " prices within the hour after your next /reload or logout")
                    priceArm = "AFTER_RELOAD"
                elseif agedOut then
                    -- Not restamped: no /reload brings this delivery, and the verdict
                    -- above names the policy the app has still to write.
                    none = BBB.LocaleLabel("CMD_STATUS_PRICES_NONE_SHUT",
                        "in-game prices: none right now")
                    priceArm = "SHUT"
                elseif delivers and realmAwaitsFlush(self) then
                    -- A Classic realm the app has not planned yet: this login's registry
                    -- row reaches it at the next flush.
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
                    -- A standalone install has no app to deliver.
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
                -- The realm in the display spelling, with the Classic faction (a
                -- window is per realm and faction); the region is on the identity row.
                local text = BBB.FormatLabel("CMD_STATUS_PRICES_OPEN",
                    "in-game prices: %s for another %s", displayRealmKey(self), window)
                -- One qualifier, in falling order of "why no price line": nothing
                -- delivered, a display dark, then a window that outlived its consent.
                if not windowHasRows then
                    -- An open window with an empty delivery: the chunk is on disk and
                    -- unread until a /reload, or until a live slot loads it.
                    text = text .. emptyDeliveryText(self)
                elseif displaysDark then
                    -- The preference rungs (priceDisplaysDarkText).
                    text = preferenceQualifier(text)
                elseif self:IsScanUploadSupported()
                    and not self:MarketCollectionConsented() then
                    -- An open window outlives a revocation until the desktop's next
                    -- policy write. Only where scans are uploaded: on Retail no market
                    -- consent is the ordinary state.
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
    -- What the last auction-house visit did, before the scan row.
    if visitLine ~= nil then report({ visitLine }) end
    -- The saved data rows (savedDataSegments), only when there is something to say.
    local okSaved, fileRow, logoutRow, retentionRow = pcall(savedDataSegments, self)
    if okSaved then
        report(fileRow)
        report(logoutRow)
        report(retentionRow)
    end
    -- The startup steps that failed this load, each with its error (chat named the first).
    local startupFaults = rawget(self, "_startupFaults")
    if type(startupFaults) == "table" then
        for i = 1, math.min(#startupFaults, 5) do
            local fault = tostring(startupFaults[i])
            fault = BBB.SafeEcho and BBB.SafeEcho(fault, 200) or fault
            report({ i == 1 and (fault .. BBB.LocaleLabel("CMD_FAULT_REPORT",
                " — please report it at bootybaybroker.com.")) or fault })
        end
    end
    -- The price row, above the scan row.
    local priceRow = #prices > 0 and #said + 1 or nil
    report(prices)
    -- The bag value line's row (Bags.lua), only when it is on and has nowhere to show.
    if self.BagLineNoticeText then
        local okBags, bagsLine = pcall(self.BagLineNoticeText, self)
        if okBags and type(bagsLine) == "string" then report({ bagsLine }) end
    end
    -- The live-slot lane's row (LiveSlots.lua), only where the desktop app offers
    -- the slots: which slot loaded last and when, and when the next is due.
    if self.LiveStatusText then
        local okLive, liveLine = pcall(self.LiveStatusText, self)
        if okLive and type(liveLine) == "string" then report({ liveLine }) end
    end
    -- The host-skin row (UI/HostSkin.lua), only while a UI suite's look is matched.
    if self.HostSkinStatusText then
        local okHost, hostLine = pcall(self.HostSkinStatusText, self)
        if okHost and type(hostLine) == "string" then report({ hostLine }) end
    end
    -- The Farm routes page's own reads (Farms.lua), only where one failed or changed and the page
    -- is offered (FarmsView.lua's BBB:FarmsPageOffered).
    if self.FarmsCheckText and type(self.FarmsPageOffered) == "function" and self:FarmsPageOffered() then
        local okFarms, farmsLine = pcall(self.FarmsCheckText, self)
        if okFarms and type(farmsLine) == "string" then report({ farmsLine }) end
    end
    -- The farm documents (FarmDocuments.lua), one row a document, only where one was delivered
    -- or a data file holds one.
    if self.FarmDocumentsStatusRows then
        local okDocs, docRows = pcall(self.FarmDocumentsStatusRows, self)
        if okDocs and type(docRows) == "table" then
            for _, row in ipairs(docRows) do report({ row }) end
        end
    end
    -- What the client would not load of the window's look (its font): Retail and WoW Forever,
    -- where the Help tab leaves it to this report.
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

-- "Is it working", answered first (FirstOpen.lua), as a sentence: prices in, for which
-- realm and how fresh; else why none draw and what brings them, in place of the price
-- row's own words for that arm (slash.VERDICTS). An arm with no sentence of its own keeps
-- its row under a plain "no prices right now".
function slash.leadWithVerdict(self, said, priceRow, priceArm, dated)
    -- An identity that cannot key an upload leads; where it shuts the price lookup too (no
    -- realm known, or an unread region or faction) and the price row has nothing more to say
    -- than that this realm is not served, no price row or verdict stands under it.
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

-- The verdict for an identity that cannot key an upload (`IdentityHealth`). An install no
-- desktop app has written, like a market whose sweeps stay local, syncs nothing, so its
-- verdicts name prices alone (IdentityHealth answers there only where they are paused). A
-- partial fault's realm is known, so only the parts unread are listed.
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

-- The price verdict: prices in, else why none draw. Its age is the newest source's, said
-- only where no row under it (`dated`, by source) already says it.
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
    -- Where nothing scans the house on opening (Bridge.lua AutoscanEnabled), the press that does.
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

-- A report of several lines: the addon named on the first (BBB:PrintMore, FirstOpen.lua,
-- prints the rest without it), else every line through Print.
function BBB:PrintReport(lines)
    for i, text in ipairs(lines) do
        if i > 1 and type(self.PrintMore) == "function" then
            self:PrintMore(text)
        else
            self:Print(text)
        end
    end
end

-- Whether this install runs without the desktop app (Bridge.lua `IsStandalone`); an
-- unanswerable or raising predicate is not standalone.
function slash.standalone(self)
    if type(self.IsStandalone) ~= "function" then return false end
    local ok, standalone = pcall(self.IsStandalone, self)
    return ok and standalone == true
end

-- Whether the scanner keeps a record of a visit to the auction house (`scanner.lastVisit`).
function slash.visitRecorded(self)
    if type(self.GlobalTable) ~= "function" then return false end
    local ok, scanner = pcall(self.GlobalTable, self, "scanner")
    return ok and type(scanner) == "table" and type(scanner.lastVisit) == "table"
end

-- The rows a plain `/bbb help` keeps where FirstOpen.lua loaded, in the block's own order;
-- `/bbb help all` lists every row.
slash.HELP_SHORT = { status = true, market = true, scan = true, autoscan = true,
    tooltip = true, bags = true, settings = true, help = true }

-- `/bbb help`, `/bbb ?`, and the answer to everything no arm took. `ctx` is the
-- handler's reading of the input and of the preferences its arms gate on; `all` is
-- `/bbb help all`.
function slash.helpBlock(self, ctx, all)
    -- The shop row asks UI.ShellEnabled, the side-effect-free half of its arm's
    -- condition (that arm opens the shell to decide). pcall'd.
    local shellOffered = false
    if type(BBB.UI) == "table" and type(BBB.UI.ShellEnabled) == "function" then
        local okShell, enabled = pcall(BBB.UI.ShellEnabled)
        shellOffered = okShell and enabled == true
    end
    -- An unknown or closed subcommand is answered with its reason (when there is
    -- one) and one line naming where the commands are, never the list: repeated on
    -- every typo it fills the chat frame. `help` and `?` are the block itself.
    local refused = ctx.token ~= "" and ctx.token ~= "help" and ctx.token ~= "?" and not all
    local standalone = ctx.standalone
    if refused then
        local reason = closedSubcommandText(self, ctx)
            or BBB.FormatLabel("CMD_UNKNOWN",
                "'%s' isn't a BootyBayBroker command.", echoable(ctx.typed))
        -- The reason is the whole answer, so it is capitalised (two rungs reuse
        -- lower-case keys other surfaces splice into longer lines); ASCII only. The window
        -- is named only where it can open.
        self:PrintReport({ (reason:gsub("^%l", string.upper)), shellOffered
            and BBB.LocaleLabel("CMD_HELP_WINDOW",
                "Type /bbb help for the commands, or /bbb alone to open the BootyBayBroker"
                .. " window.")
            or BBB.LocaleLabel("CMD_HELP_REFUSED_HINT", "Type /bbb help for the commands.") })
        return
    end
    -- ONE table drives both halves of the block (what each subcommand is for, and
    -- the typed list), so a command is never offered without being explained. Every
    -- gate below is its handler arm's own condition: help changes how the surface
    -- reads, never what it opens.
    local commands = {
        { "status", BBB.LocaleLabel("CMD_HELP_MEANING_STATUS",
            "whether this realm has prices yet, and anything switched off") },
    }
    -- Unconditional, like its arm: every flavor collects something to flush. Its
    -- live half is named only where the desktop app offers the slots.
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
        -- Composed from the lanes this client wires: gold always (local gold
        -- capture is flavor-agnostic); inventory and auctions only with their files
        -- and the character tier.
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
        -- A standalone install records no character rows (/bbb characters says
        -- which need the desktop app), so the row claims no stored lanes there.
        commands[#commands + 1] = { "characters", standalone
            and BBB.LocaleLabel("CMD_HELP_CHARACTERS_STANDALONE",
                "gold stored for your characters; bags and auctions need the desktop app")
            or BBB.FormatLabel("CMD_HELP_CHARACTERS",
                "%s stored for your characters", list) }
    end
    -- Gate on InitBlackMarket (BlackMarket.lua), not PrintBmahStatus, which every
    -- TOC ships; a standalone install records no snapshot, and its arm says so.
    if self.InitBlackMarket and not standalone then
        commands[#commands + 1] = { "bmah", BBB.LocaleLabel("CMD_HELP_MEANING_BMAH",
            "Black Market snapshots this account has stored") }
    end
    if self.PrintWorkflowTasks then
        -- The acknowledge form rides the tasks row. With no app to deliver a task
        -- list, the command answers with where the player's own lists are.
        commands[#commands + 1] = { "tasks", standalone
            and BBB.LocaleLabel("CMD_HELP_MEANING_TASKS_STANDALONE",
                "task lists need the desktop app; your own lists are in Shopping, Auctioning"
                .. " and Crafting")
            or BBB.LocaleLabel("CMD_HELP_MEANING_TASKS",
                "your task list; /bbb tasks ack <number> acknowledges a note") }
    end
    -- `/bbb shop add` rides the shop row, as the acknowledge form rides the tasks
    -- row: it is the chat route to building that list in game, and no row named it.
    if ctx.shoppingReadable and self.ShoppingRefresh and shellOffered then
        commands[#commands + 1] = { "shop", BBB.LocaleLabel("CMD_HELP_MEANING_SHOP",
            "work your shopping list at the auction house, one confirmed buy"
            .. " at a time; /bbb shop add <item> [quantity] [max price] adds a line") }
    end
    -- The watch arm's own condition: Watch loaded (WoW Forever only).
    if type(self.WatchState) == "function" then
        commands[#commands + 1] = { "watch", BBB.LocaleLabel("CMD_HELP_MEANING_WATCH",
            "what Watch is doing and how fast the auction house answers it; /bbb watch stop"
            .. " ends it") }
    end
    -- The route arm's own condition: the Farm routes page a section (FarmsView.lua).
    if type(self.FarmsPageOffered) == "function" and self:FarmsPageOffered() then
        commands[#commands + 1] = { "route", BBB.LocaleLabel("CMD_HELP_MEANING_ROUTE",
            "the farms that pay you best an active hour; /bbb route stop ends a ride or a trip") }
    end
    -- No shell gate: both auctioning arms answer with a sentence where no window
    -- opened.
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
    -- The market arm's own condition: a window that can open and the Market's frames.
    if shellOffered and type(BBB.UI) == "table" and type(BBB.UI.MarketShow) == "function" then
        commands[#commands + 1] = { "market", BBB.LocaleLabel("CMD_HELP_MEANING_MARKET",
            "every item with a price at your auction house; /bbb market <name> searches it") }
    end
    -- The craft arm's own condition, read at call time (CraftAdapter.lua loads
    -- later). The row names `/bbb craft reset`: it lifts the session's refusal and gives
    -- the bar its Enable press back, so "allows another" holds without a reload.
    if type(BBB.CRAFT_SLASH_WORDS) == "table" and BBB.CRAFT_SLASH_WORDS[""] == true
        and self.CraftSlashCommand then
        commands[#commands + 1] = { "craft",
            BBB.LocaleLabel("CMD_HELP_MEANING_CRAFT",
                "your craft queue (nothing is crafted until you press Craft next); /bbb craft"
                .. " reset lets you try again after the game refuses a craft") }
    end
    -- `/bbb locations` is not offered: like `probe`, `verify` and `record` it is a
    -- diagnostic read-out. The logistics row names the mail allowlist command a mail
    -- refusal points at; gated on the section opener's arm and MailAdapter's two
    -- published methods.
    if ctx.logisticsReadable and self.RefreshLogisticsSection and shellOffered
        and self.AllowMailRecipient and self.MailRecipientAllowlist then
        commands[#commands + 1] = { "logistics",
            BBB.LocaleLabel("CMD_HELP_MEANING_LOGISTICS",
                "your warehouse, mail, vendor and destroy lists. /bbb logistics"
                .. " allow <name> lets this addon mail a character it has never seen,"
                .. " and /bbb logistics forget <name> undoes that. /bbb logistics unskip"
                .. " <item> stops skipping it") }
    end
    -- Both scan arms' own `scanner` guard: help must not advertise a command that
    -- would fall through.
    if self.StartScan
        and ctx.scannerPref and not retailWithoutLane(self) then
        -- No claim about an automatic scan, which this install may not run at all.
        commands[#commands + 1] = { "scan", BBB.LocaleLabel("CMD_HELP_MEANING_SCAN",
            "start a scan of this auction house now") }
        -- Advertised only where a sweep lane exists, matching the handler above, with
        -- this install's default (Bridge.lua AutoscanEnabled): off where the app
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
            elseif self:PricesDeliveredWithoutScan() then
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
            -- Tier names from the scanner, behind the handler arm's four-method
            -- detect. The read and the join are hoisted and guarded: an argument
            -- raises before FormatLabel's pcall, and table.concat raises on a
            -- non-string element; a failure drops the row, never the block.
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
    -- The paste row, on its handler arm's own condition with the shell's
    -- side-effect-free half standing in for the open, as the shop row does.
    if self.OpenPasteImport and self:CanReceivePriceDelivery() and shellOffered
        and not standalone then
        commands[#commands + 1] = { "paste", BBB.LocaleLabel("CMD_HELP_MEANING_PASTE",
            "paste the prices the desktop app copied for this game, without a reload") }
    end
    -- The two record rows, each on its own sub-table, last before `help`: they
    -- answer with a report rather than an action.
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
    -- Offered only where the peer lane runs (a scanner, not Retail, addon messages).
    if self.PeerLaneAvailable and self:PeerLaneAvailable() then
        commands[#commands + 1] = { "peers", BBB.LocaleLabel("CMD_HELP_MEANING_PEERS",
            "share auction scans with your guild and group; /bbb peers on, off or ask") }
    end
    -- Unconditional, like its arm: the address is the same on every flavor.
    commands[#commands + 1] = { "website", BBB.LocaleLabel("CMD_HELP_MEANING_WEBSITE",
        "the website's address, ready to copy") }
    -- Unconditional, like its arm: every row reads what this client can answer.
    commands[#commands + 1] = { "perf", BBB.LocaleLabel("CMD_HELP_MEANING_PERF",
        "what this addon costs the game right now: memory, frame time, frames and saved data") }
    -- The press timings' own condition: Retail and WoW Forever (slash.pressesKept).
    if slash.pressesKept() then
        commands[#commands + 1] = { "presses", BBB.LocaleLabel("CMD_HELP_MEANING_PRESSES",
            "how long Post, Buy next and Cancel next took to be ready again; /bbb presses reset"
            .. " clears the times") }
    end
    -- The two display switches sit last before `help`, against the input box, where a
    -- default chat frame still shows them after the block. The tooltip arm's own
    -- condition: priceLinesReachable (never the live window) and its readable
    -- preference. Each row names its on/off form, which also carries the typed command.
    if priceLinesReachable(self)
        and ctx.tooltipPref then
        -- The full list's row also says what the tooltip's two figures are: nowhere else in
        -- game does.
        commands[#commands + 1] = { "tooltip", BBB.FIRST_OPEN == true and not all and ctx.token ~= ""
            and BBB.LocaleLabel("CMD_HELP_MEANING_TOOLTIP_SHORT",
                "show or hide the prices on item tooltips with /bbb tooltip on or off")
            or BBB.LocaleLabel("CMD_HELP_MEANING_TOOLTIP_TERMS",
            "show or hide the prices on item tooltips with /bbb tooltip on or off. Min buyout"
            .. " is the cheapest listing when the auction house was last read. Market value"
            .. " is a typical price, steadier than one listing") }
    end
    -- A separate `if` from the tooltip row: a corrupt `tooltip` scalar drops only
    -- that row.
    if priceLinesReachable(self)
        and ctx.bagsPref then
        commands[#commands + 1] = { "bags", BBB.LocaleLabel("CMD_HELP_MEANING_BAGS",
            "show or hide the total value of your bags on the bag window; /bbb bags on or off"
                .. " sets it") }
    end
    -- The Farms switch's own condition: offered (Preferences.lua, WoW Forever).
    if type(self.PreferenceOffered) == "function" and self:PreferenceOffered("farms") then
        commands[#commands + 1] = { "farms", BBB.LocaleLabel("CMD_HELP_MEANING_FARMS",
            "show or hide farm routes and chests; /bbb farms on or off sets it") }
    end
    -- The bag space list's own condition: its frame loaded (Retail and WoW Forever).
    if type(BBB.BagSpaceToggle) == "function" then
        commands[#commands + 1] = { "space", BBB.LocaleLabel("CMD_HELP_MEANING_SPACE",
            "what costs least to give up when your bags are full") }
    end
    -- The loot session frame's: its frame loaded (Retail and WoW Forever) and the session
    -- not switched off.
    if type(BBB.LootSessionToggle) == "function" and BBB.LOOT_SESSION_ENABLED ~= false then
        commands[#commands + 1] = { "loot", BBB.LocaleLabel("CMD_HELP_MEANING_LOOT",
            "what you looted this session, its worth and gold per hour") }
    end
    -- The item lock's mode: its file loaded (Retail and WoW Forever), the arm's own gate.
    if type(BBB.ItemLockReach) == "table" and type(BBB.ItemLockReach.command) == "function" then
        commands[#commands + 1] = { "lock", BBB.LocaleLabel("CMD_HELP_MEANING_LOCK",
            "click items to lock or unlock them; type it again when done") }
    end
    -- The Leveling route's step banner's: its file loaded (WoW Forever).
    if type(BBB.LevelingBannerToggle) == "function" then
        commands[#commands + 1] = { "step", BBB.LocaleLabel("CMD_HELP_MEANING_STEP",
            "your leveling route's current step on a banner") }
    end
    -- What recent releases added: its arm's own condition (Retail and WoW Forever).
    if BBB.FIRST_OPEN == true and self:WhatsNew() ~= nil then
        commands[#commands + 1] = { "new", BBB.LocaleLabel("CMD_HELP_MEANING_NEW",
            "what recent versions added") }
    end
    -- The settings page and its search (UI/SettingsFind.lua, Retail and WoW Forever).
    if BBB.FIRST_OPEN == true and shellOffered then
        commands[#commands + 1] = { "settings", BBB.LocaleLabel("CMD_HELP_MEANING_SETTINGS",
            "open the settings, or find one: /bbb settings minimap") }
    end
    -- Unconditional and last: a player told their input is not a command needs
    -- somewhere to go.
    commands[#commands + 1] = { "help", BBB.LocaleLabel("CMD_HELP_MEANING_HELP",
        "this list, and what each command is for") }
    -- Where FirstOpen.lua loaded, a plain listing keeps the everyday rows, and its help
    -- row names the full one. The bare-`/bbb` fall-through (no window to open) lists
    -- them all: chat is then the only way to them.
    if BBB.FIRST_OPEN == true and not all and ctx.token ~= "" then
        local kept = {}
        for _, command in ipairs(commands) do
            if slash.HELP_SHORT[command[1]] then kept[#kept + 1] = command end
        end
        kept[#kept][2] = BBB.LocaleLabel("CMD_HELP_MEANING_HELP_SHORT",
            "these commands; /bbb help all lists every one")
        commands = kept
    end
    -- A heading for the rows, whose names are typed after /bbb.
    local lines = { BBB.LocaleLabel("CMD_HELP_HEADER", "Type /bbb followed by one of these:") }
    for _, command in ipairs(commands) do
        -- The hanging indent is layout and lives here, not in the value.
        lines[#lines + 1] = "  " .. BBB.FormatLabel("CMD_HELP_ROW", "%s — %s",
            command[1], command[2])
    end
    -- Name the window last (bare `/bbb` opens it, and it has no row), only where it can
    -- open and not on the bare-`/bbb` fall-through, with the section words (`/bbb mail`).
    if shellOffered and ctx.token ~= "" then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_HELP_WINDOW_SECTIONS",
            "Type /bbb alone to open the BootyBayBroker window, or /bbb and a"
            .. " section's name (/bbb mail) to open that section.")
    end
    -- The typed list answers the bare-`/bbb` fall-through (no window opened); /bbb help
    -- already printed each command once on its row. No closing line about where prices
    -- are viewed or data goes.
    if ctx.token == "" then
        local typedForms = {}
        for i, command in ipairs(commands) do typedForms[i] = "/bbb " .. command[1] end
        lines[#lines + 1] = BBB.FormatLabel("CMD_HELP_TYPED", "Commands: %s",
            table.concat(typedForms, BBB.JoinSeparator()))
    end
    self:PrintReport(lines)
end

-- ── The `/bbb` arms ─────────────────────────────────────────────────────────
-- One handler per verb, called as (self, arg, ctx). `arg` is what followed the verb,
-- lower-cased with its spaces removed (`tasks ack 2` gives `ack2`); `ctx` is
-- slash.context's reading of the input and of the preferences the arms gate on. A
-- handler answers true when it handled the command. Anything else reaches the command
-- list with the reason closedSubcommandText finds, so an unusable subcommand never
-- confirms a change that did not happen.

-- Bare `/bbb` opens the shell, gated on the outcome (ToggleUIWindow answers false
-- under the kill switch); a falsy answer or a raise falls through to the command list.
slash.arms[""] = function(self)
    if not self.ToggleUIWindow then return false end
    local opened, shown = pcall(self.ToggleUIWindow, self)
    return opened and shown
end

-- An unreadable scanner preference, and a Retail client with no lane, fall through to
-- closedSubcommandText, which names each. The panel's Scan now calls BBB.StartScan
-- directly and does run on an install with an unreadable preference: the manual boost
-- never consults the switch, and the panel is the escape hatch (test_auction_tab pins it).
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

-- A standalone install records no snapshot: closedSubcommandText says so where the game
-- has a Black Market, and PrintBmahStatus says the version has none elsewhere.
function slash.arms.bmah(self, arg, ctx)
    if arg ~= "" or not self.PrintBmahStatus then return false end
    if ctx.standalone and self.InitBlackMarket then return false end
    self:PrintBmahStatus()
    return true
end

-- The four `/bbb tasks` diagnostics (Verify.lua), each behind its own method so one
-- absent file cannot cost the others. Not in the help block: they print diagnostic
-- tokens for a bug report, like `probe`, `verify` and `record`.
slash.TASK_DIAGNOSTICS = {
    adapters = "PrintWorkflowAdapters", receipts = "PrintWorkflowQueues",
    support = "PrintWorkflowSupport", search = "PrintWorkflowSearchBudget",
}

-- With no task list on this computer, on Retail and WoW Forever: the Tasks page, whose steps
-- say how to get one and which no row leads to. False where there is a list, and where the
-- player put the page away.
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

-- The task list and its acknowledge, on every flavor and gated on the method alone:
-- plans are not a price feature and gate themselves at read time (WorkflowPlan.lua's plan
-- choke). Consent and index validity are the acknowledge's own answers, spoken to
-- the player.
function slash.arms.tasks(self, arg)
    -- Digits only: the acknowledge resolves the number against `/bbb tasks` order.
    local ack = arg:match("^ack(%d*)$")
    if ack and self.AcknowledgeWorkflowTask then
        self:AcknowledgeWorkflowTask(ack)
        return true
    end
    if arg == "" and self.PrintWorkflowTasks then
        -- The read-time receipt sweep first: this read is what surfaces an expiry.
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

-- The read-only capability probe (Probe.lua), gated on the method alone; `run`, `run on` and
-- `run off` are its post run recorder (BBB:ProbeRunCommand), which answers false for any other word.
function slash.arms.probe(self, arg)
    local run = arg:match("^run(.*)$")
    if run ~= nil and self.ProbeRunCommand then return self:ProbeRunCommand(run) end
    if arg ~= "" or not self.RunCapabilityProbe then return false end
    self:RunCapabilityProbe()
    return true
end

-- The read-only action-capability readout (Verify.lua), gated the same way.
function slash.arms.verify(self, arg)
    if arg ~= "" or not self.RunActionVerify then return false end
    self:RunActionVerify()
    return true
end

-- What the newest releases added (Retail and WoW Forever): the first three of the lines
-- Settings' Help tab lists, and where that lists more, the press on it.
function slash.arms.new(self, arg)
    if arg ~= "" or BBB.FIRST_OPEN ~= true then return false end
    local version, lines = self:WhatsNew(3)
    if version == nil then return false end
    -- Each line names its own release: the lines come from several.
    local out = { BBB.LocaleLabel("CMD_NEW_HEADER", "New in recent versions:") }
    for i = 1, #lines do out[#out + 1] = "  " .. (self:WhatsNewLine(i) or lines[i]) end
    local _, all = self:WhatsNew()
    local link = #all > #lines and self.WhatsNewLink and self:WhatsNewLink() or nil
    if link ~= nil then out[#out + 1] = "  " .. link end
    self:PrintReport(out)
    return true
end

-- The session's error list (Verify.lua), `clear` emptying it, on Retail and WoW Forever; the
-- Classic manifests answer it as any word no arm takes.
function slash.arms.errors(self, arg)
    if BBB.FIRST_OPEN ~= true or not self.PrintErrorLog then return false end
    return self:PrintErrorLog(arg)
end

-- Move the opened shell to one section. `true` is the player flag: the shell
-- remembers the section, as a nav-rail click does.
function slash.showSection(id)
    local frame = BBB.UI and BBB.UI.WindowFrame and BBB.UI.WindowFrame()
    if type(frame) == "table" and type(frame.Select) == "function" then
        frame:Select(id, true)
    end
end

-- Guided buying (UI/Shopping.lua) on every flavor. `/bbb shop add <item> [qty]
-- [price]` hands its tail over as typed (an item link is case-sensitive markup with
-- spaces) and is answered in chat either way. The bare form opens the section, and
-- only a shell that opened counts as handled, so one that would not open reaches the
-- command list rather than silence.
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

-- Watch (AHWatch.lua, WoW Forever only): what it is doing, and `stop` to end it. Chat
-- carries counts and times, never a price.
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

-- The Market browser (UI/MarketFrames.lua): the window's section, with the words after the
-- command typed into its search as the player typed them (an item link keeps its case).
-- Only a Market that opened counts as handled; chat carries no price either way. The word
-- `categories` alone holds the Market's category list to the auction house's own
-- (UI/MarketCategories.lua).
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

-- The bag space list (UI/BagSpaceFrame.lua, Retail and WoW Forever only): shown or
-- hidden. Where the frame did not load, the word is not a command.
function slash.arms.space(self, arg, ctx)
    if arg ~= "" or type(BBB.BagSpaceToggle) ~= "function" then return false end
    local ok, done = pcall(BBB.BagSpaceToggle)
    return ok and done ~= false
end

-- The item lock (Retail and WoW Forever only). Bare: its mode (ItemLockReach.lua), on, or off
-- where it is on, answered in one line where it starts or cannot. `trace`, `trace on` or
-- `trace off`: its trace (ItemLockTrace.lua), off the help list like `record`. Where neither
-- file loaded, the word is not a command.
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

-- The loot session frame (UI/LootSessionFrame.lua, Retail and WoW Forever only): shown
-- or hidden, answered on the frame alone. Where the frame did not load, or the session
-- is switched off, the word is not a command.
function slash.arms.loot(self, arg, ctx)
    if arg ~= "" or type(BBB.LootSessionToggle) ~= "function" then return false end
    local ok, done = pcall(BBB.LootSessionToggle)
    return ok and done == true
end

-- The Leveling route's step banner (LevelingBanner.lua, WoW Forever only): shown or hidden,
-- answered on the banner alone. Where its file did not load, the word is not a command.
function slash.arms.step(self, arg, ctx)
    if arg ~= "" or type(BBB.LevelingBannerToggle) ~= "function" then return false end
    local ok, done = pcall(BBB.LevelingBannerToggle)
    return ok and done == true
end

-- The first place the two lists part, in the client's words (sanitized), else why none
-- was found.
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

-- The post queue (UI/Auctioning.lua), gated on the method alone: a build with the
-- file always has something true to say, its own state sentence when no window
-- opens. It reads no preference, so it creates no profile sub-table.
function slash.arms.auctioning(self, arg)
    if arg ~= "" or not self.AuctioningRefresh then return false end
    if openedShell(self) then
        slash.showSection("auctioning")
        return true
    end
    -- The section's own sentence through its own resolver; `ready` has none, so it
    -- gets chat's one line, and anything unreadable claims nothing.
    local state
    local okState, answer = pcall(self.AuctioningState, self)
    if okState and type(answer) == "string" then state = answer end
    local sentence
    if state and BBB.UI and type(BBB.UI.AuctioningStateLabel) == "function" then
        local okText, text = pcall(BBB.UI.AuctioningStateLabel, state)
        -- Several read after the bar's title in lower case; a chat line stands alone.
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

-- The cancel scan (UI/CancelScan.lua): the press is a READ that proposes cancels;
-- every cancel is still one confirmation on one row in the section.
function slash.arms.cancelscan(self, arg)
    if arg ~= "" or not self.CancelScanRescan then return false end
    local okState, state = pcall(self.CancelScanState, self)
    -- The section's own states ahead of the press, in the section's own words: the
    -- press would collapse them into a token like `plan_stale`.
    local stateText
    if okState then
        if state == "ah_closed" then
            stateText = BBB.LocaleLabel("CMD_CANCELSCAN_CLOSED",
                "Open the auction house first. The cancel scan"
                .. " reads the listings in front of you.")
        elseif state == "no_listings" then
            -- With nothing listed there is nothing to scan.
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
    -- An unknown word or a raise gets the line that claims nothing.
    local sentence
    if okRan and type(reason) == "string" then sentence = slash.cancelScanRefusal(self, reason) end
    self:Print(sentence and slash.chatSentence(sentence)
        or BBB.LocaleLabel("CMD_CANCELSCAN_UNAVAILABLE",
            "The cancel scan did not start, and the reason could not be read."))
    return true
end

-- Crafting (CraftAdapter.lua) on every flavor: `/bbb craft` opens the Crafting
-- section (or prints the read-only ladder), `/bbb craft reset` clears the session
-- refusal latch. Entered only on a word the adapter publishes in
-- BBB.CRAFT_SLASH_WORDS, read at call time (that file loads later), so a mistype like
-- `/bbb crafting` reaches the command list rather than a false "not available".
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

-- The local transaction record (Ledger.lua) on every flavor. It PRINTS first and
-- opens second: the read-out is the answer (the checklist pastes it back), the
-- section a courtesy. Not gated on BBB.LEDGER_ENABLED: the switch stops new rows,
-- and the read-out names it.
function slash.arms.ledger(self, arg, ctx)
    if arg ~= "" or not (ctx.recordReadable.ledger and self.LedgerState) then
        return false
    end
    printRecordLines(self, ledgerLines, ledgerUnreadableText)
    if not slash.sayHidden(self, "ledger") then selectedSection(self, "ledger") end
    return true
end

-- The dashboard OPENS first and prints second: the section's blocks are built on
-- its first selection, so a read-out before the open would see an unbuilt section.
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

-- The website's address, printed first; the copyable popup is a courtesy, so its
-- raise is swallowed rather than reported under the answer.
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

-- Peer prices (PeerPrices.lua): the module answers every word itself. Which words
-- count is its BBB.PEER_SLASH_WORDS, read at call time.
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

-- THE ALLOWLIST: `/bbb logistics allow <name>` puts one character on this market's mail
-- allowlist (a guild alt that never ran this addon is a legitimate target) and
-- `/bbb logistics forget <name>` takes one off. Neither toggles: the Mail bar's refusal
-- tells the player to type `allow`, and typing it again must not undo it. The bare forms
-- only list, and the list prints after every change.
function slash.logisticsAllow(self, verb, nameArg, ctx)
    if nameArg ~= "" then
        -- The name as typed, its spaces kept (a WoW Forever first and last name) and
        -- collapsed; the stripped argument only where no spaced reading exists.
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
            -- The list folds a realm's spellings into one entry, so the store is asked about
            -- this spelling rather than the listed one.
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
                -- Held while no realm reads: gone at logout unless one reads first.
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
                -- A new market past the store's bound: refused, never another
                -- market's list dropped to make room.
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
    -- The list, after every change and on the bare form, so the result of a change is
    -- read rather than assumed.
    local okList, listed = pcall(self.MailRecipientAllowlist, self)
    if not okList or type(listed) ~= "table" then listed = {} end
    if #listed == 0 then
        self:Print(BBB.LocaleLabel("CMD_LOGISTICS_ALLOW_EMPTY",
            "No characters are on this realm's mail list yet."))
    else
        self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_HEADER",
            "Characters on the mail list for %s:",
            displayMarketKey(self)))
        -- The indent is layout.
        for _, name in ipairs(listed) do
            self:Print("  " .. tostring(name))
        end
    end
end

-- THE SKIP LIST: `/bbb logistics ignored` prints this market's "skip always" list, a
-- preference that only ever refuses a row. `/bbb logistics unskip <item|all>` removes
-- first, then prints (a skip no later plan carries has no row to undo it from).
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
            -- `all` over an empty list needs no sentence: the list below says so.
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

-- The logistics family, each sub-arm behind its own methods and all behind the
-- `logistics` profile section. `allow…`, `forget…`, `ignored` and `unskip…` are letters
-- too, so they are read before the section word: `/bbb logistics [moves|mail|vendor|destroy]`
-- opens the shell at that section (bare: the first), and only a shell that opened
-- counts as handled, as with `/bbb shop`.
function slash.arms.logistics(self, arg, ctx)
    if not ctx.logisticsReadable then return false end
    -- The class is bytes, not ASCII letters: `%a` is ASCII-only, so UTF-8 names (bytes
    -- 128-255), hyphens, realm digits and a realm's apostrophe and parentheses are admitted;
    -- AllowMailRecipient decides what a name may be.
    local allowArg = arg:match("^allow([%w%-'()\128-\255]*)$")
    if allowArg ~= nil and not slash.ALLOW_RESERVED[allowArg]
        and self.AllowMailRecipient and self.MailRecipientAllowlist then
        slash.logisticsAllow(self, "allow", allowArg, ctx)
        return true
    end
    -- Removing only ever narrows the list, so `forget` needs no reserved words.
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
    -- A word this build does not ship fails here and reaches the command list.
    local section = arg:match("^%a*$") and logisticsSectionFor(self, arg)
    if section and self.RefreshLogisticsSection and openedShell(self) then
        slash.showSection(section)
        return true
    end
    return false
end

-- THE SIDEBAR'S OWN WORDS: `/bbb mail`, `/bbb crafting`, `/bbb settings` and the rest
-- open the window at the section of that name, beside the older verbs, each through
-- the arm that already opens it. They only open: `cancel` never starts a scan. The help
-- block names them in one line (CMD_HELP_WINDOW_SECTIONS), not one row each.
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
-- `/bbb cancel scan` is the section's sidebar name, and it only opens the section: the
-- one-word `/bbb cancelscan` is the press.
function slash.arms.cancel(self, arg)
    if (arg ~= "" and arg ~= "scan") or not self.CancelScanRescan or not openedShell(self) then
        return false
    end
    slash.showSection("cancel")
    return true
end
-- Retail and WoW Forever's sidebar names that section Undercuts (FirstOpen.lua), and the name
-- opens it there; it never starts a scan either.
function slash.arms.undercuts(self, arg)
    if BBB.FIRST_OPEN ~= true or arg ~= "" then return false end
    return slash.arms.cancel(self, "")
end
-- My auctions (MyAuctionsView.lua), only where its file registered it: `/bbb my auctions`
-- as the sidebar spells it, or in one word.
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
        -- The page's own search for the words as typed (Retail and WoW Forever).
        local find = BBB.UI and BBB.UI.FindSettings
        return type(find) == "function" and find(ctx.rest) == true
    end
    if not openedShell(self) then return false end
    slash.showSection("settings")
    return true
end
slash.arms.options = slash.arms.settings
slash.arms.config = slash.arms.settings
-- Whether a file registered window section `id` on this client.
function slash.sectionHeld(id)
    local sections = BBB.UI and BBB.UI.WINDOW_SECTIONS
    for _, held in ipairs(type(sections) == "table" and sections or {}) do
        if held == id then return true end
    end
    return false
end
-- WoW Forever's Leveling section, only where its file registered it.
function slash.arms.leveling(self, arg)
    if arg ~= "" or not slash.sectionHeld("leveling") or not openedShell(self) then
        return false
    end
    slash.showSection("leveling")
    return true
end
-- WoW Forever's Farm routes page (FarmsView.lua): the bare form opens it wherever it is
-- offered, and `stop` ends what it runs, a ride or a farm's trip, as its own Stop does.
function slash.arms.route(self, arg)
    local page = type(self.FarmsPageOffered) == "function" and self:FarmsPageOffered()
    if arg == "" then
        -- The page taken down by the farm off list, or holding nothing: as where it is not offered.
        if not page then return false end
        local off = slash.farmsOff(self)
        if not openedShell(self) then return false end
        -- Farms switched off: the switch that turns them on again.
        if off and type(BBB.UI.ShowSettings) == "function" then
            BBB.UI.ShowSettings("general", "farming")
        else
            slash.showSection("routes")
        end
        return true
    end
    -- `stop` answers where the page is offered and also where the farm off list took it down.
    local withheld = type(self.FarmsWithheld) == "function" and self:FarmsWithheld()
    if not (page or withheld) or type(self.FarmRouteCommand) ~= "function" then return false end
    local line = self:FarmRouteCommand(arg)
    if line == nil then return false end
    self:Print(line)
    return true
end

-- Whether the Farms switch (Preferences.lua) is offered here and off.
function slash.farmsOff(self)
    return type(self.FarmsOn) == "function" and self:PreferenceOffered("farms")
        and self:FarmsOn() == false
end

-- WoW Forever's Farms switch: `on` and `off` set it, the bare form says it; one line each.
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

-- The minimap button's Settings switch (UI/Window.lua `window.minimap`), the typed way back
-- to a button the player hid: the bare form flips it, `on` and `off` set it, one line each.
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

-- THE COVERAGE READ-OUT: `/bbb locations` prints what this character's stock was read
-- from and when (the blocks, verdicts, row counts and Retail bonus-id ambiguity).
-- Read-only. A diagnostic off the help list: its location and coverage words are
-- Locations.lua's own tokens, printed verbatim for the in-client checklists that
-- paste them.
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
    -- The indent is layout.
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
            -- Ambiguity counters only where there are any (the Retail bonus-id hole).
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

-- Ungated, every flavor: WoW flushes SavedVariables only on /reload, logout or quit,
-- and local gold capture runs everywhere.
function slash.arms.sync(self, arg)
    if arg ~= "" then return false end
    -- The live slot first (LiveSlots.lua), when one is due, before the reload that
    -- writes the collected data out; a slot that fails still leaves the reload to run.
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

-- The paste window (PasteImport.lua): only where a delivery can reach (a paste
-- carries delivered prices) and an app can copy one (never standalone), and only a
-- window that opened counts as handled.
function slash.arms.paste(self, arg, ctx)
    if arg ~= "" or not self.OpenPasteImport or not self:CanReceivePriceDelivery()
        or ctx.standalone then
        return false
    end
    return pasteOpened(self)
end

-- A display switch's argument: the bare form flips, `on` and `off` SET (as autoscan's
-- do, so a macro or a second press cannot walk the state back). Anything else is not
-- the command.
function slash.setDisplay(pref, arg)
    if arg == "" then
        pref.enabled = not pref.enabled
    else
        pref.enabled = arg == "on"
    end
end

-- The Settings page shows the same cell: tell it a command moved one.
function slash.changed(self, id)
    if type(self.PreferenceChanged) == "function" then self:PreferenceChanged(id) end
end

-- The tooltip toggle, gated on priceLinesReachable (capability plus the kill switch),
-- the gate its help row shares: never the live window, since the player is setting
-- what the NEXT delivery or sweep does, and never a scan capability (Retail is priced
-- without scanning). The preference is kept either way.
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
    -- Whole sentences, for translators.
    self:Print(pref.enabled
        and BBB.LocaleLabel("CMD_TOOLTIP_ON", "Tooltip price line on.")
        or BBB.LocaleLabel("CMD_TOOLTIP_OFF", "Tooltip price line off."))
    return true
end

-- The bag total (Bags.lua), gated as the tooltip is; its own sub-table, so one
-- corrupt scalar closes only its own command.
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
    -- Redraw: unlike a tooltip, the bag line is a standing frame.
    if self.RefreshBagValue then self:RefreshBagValue() end
    if self.BagLineNoticeText then
        local okNotice, notice = pcall(self.BagLineNoticeText, self)
        if okNotice and notice then self:Print(notice) end
    end
    return true
end

-- Capability, not consent (HasSweepLane): InitScanner never runs where no sweep can,
-- so the switch would confirm a change that cannot happen, and a revoked consent must
-- not hide the switch. `/bbb scan` stays offered wherever its refusal explains (not on a
-- Retail client with no lane, which closedSubcommandText answers).
-- `on` and `off` SET the player's choice (a macro or a second press must not walk the
-- state back); the bare form only reports the state in force and whose choice it is,
-- so a press typed to find out cannot turn a default into a choice. A corrupt
-- `scanner` scalar falls through to the command list.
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

-- Where a pace tier means anything: a scanner that pages, a sweep lane for this market and
-- a readable scanner preference. The `/bbb pace` arm and the Settings row share it.
function BBB:ScanPaceOffered()
    if not (self.StartScan and self.GetScanPace and self.SetScanPace
        and self.GetScanPaceNames and self.GetScanPaceOptions) then
        return false
    end
    if sweepIsOneRequest(self) or not self:HasSweepLane() then return false end
    return self:ProfileTable("scanner") ~= nil
end

-- How much of each frame the crawl may take, gated as /bbb autoscan is (the same
-- background crawl). Not where the sweep is one replicate request that reads no tier
-- (WoW Forever, Retail, MoP Classic's modern house). The tier names and meanings are
-- Scanner.lua's alone.
function slash.arms.pace(self, arg, ctx)
    local tier = arg:match("^(%a*)$")
    if not (tier and self:ScanPaceOffered()
        and ctx.scannerPref
        -- The SET happens here: SetScanPace knows which names are tiers, so asking it
        -- is the validity test, and a refusal (or a raise, through acceptedPace)
        -- reaches the command list. A bare `/bbb pace` reports.
        and (tier == "" or acceptedPace(self, tier))) then
        return false
    end
    -- Each Scanner read below is pcall'd and type-checked and drops only its own row.
    local okPace, current = pcall(self.GetScanPace, self)
    -- A type check, not just okPace: a raise leaves the error message in `current`,
    -- and this value is printed as a confirmation.
    if not okPace or type(current) ~= "string" then current = nil end
    -- A refused read degrades to the shared empty list; both loops stay unguarded.
    local okOptions, options = pcall(self.GetScanPaceOptions, self)
    if not okOptions or type(options) ~= "table" then options = EMPTY_PACE_OPTIONS end
    if tier == "" then
        -- The discovery surface: the current tier, then one "  name — meaning" row per
        -- tier (concatenated, they would wrap into an unreadable wall). An unreadable
        -- `current` prints no header: `%s` of nil raises in 5.1 and the template itself
        -- would print.
        if current then
            self:Print(BBB.FormatLabel("CMD_PACE_HEADER", "Auction scan pace: %s",
                current))
        end
        -- An element that is not a `{ name, meaning }` pair costs only its own row.
        for _, option in ipairs(options) do
            -- A string name also proves `option` was a table.
            local name = type(option) == "table" and option[1] or nil
            if type(name) == "string" then
                local meaning = option[2]
                if type(meaning) == "string" then
                    -- The help block's row key; the indent is at the call site, since
                    -- translators' tooling strips leading spaces.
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
    -- "This install only", as /bbb autoscan says, and the meaning of the tier
    -- just chosen. Nothing is confirmed when `current` cannot be read: the set already
    -- happened above.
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

-- The in-client evidence recorder (Recorder.lua), gated on the method alone and off
-- the help list: it prints a raw call transcript for the in-client checklist. `on`,
-- `off` or `dump`; the bare form answers with usage.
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

-- The realm rule's hatch, off the help list, where Identity.lua loaded: clears this
-- character's record of its realm on the player's word.
function slash.arms.realm(self, arg)
    if arg ~= "forget" or type(self.ForgetIdentityRecord) ~= "function" then return false end
    self:ForgetIdentityRecord()
    -- The own scan's prices follow the key the identity now gives (ScanPrices.lua).
    if type(self.ScanStoreRepairRealmKey) == "function" then
        pcall(self.ScanStoreRepairRealmKey, self)
    end
    self:Print(BBB.LocaleLabel("CMD_REALM_FORGOTTEN", "This character's realm record is cleared."))
    return true
end

-- ── /bbb perf: what the addon costs the client, in the client's own figures ──
-- The harness measures shapes; only the client can say what a frame costs. Read-only
-- and on demand: every client API is rawget'd, type-checked and pcall'd, never assumed by
-- flavor, and nothing here turns a profiler on or names a price.

-- A client function by name, from its C_ namespace first and the global second.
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

-- A finite, non-negative number from a client call, or nil.
function slash.clientNumber(fn, ...)
    local value = BBB.ClientCall(fn, ...)
    value = tonumber(value)
    if value == nil or value ~= value or value < 0 or value >= math.huge then return nil end
    return value
end

-- A figure for a chat row: whole above ten, one decimal below, grouped as listings are.
function slash.perfFigure(value)
    if value >= 10 then return groupDigits(math.floor(value + 0.5)) end
    return ("%.1f"):format(value)
end

-- Row 1: the addon's memory, and the live-update copies the client has loaded beside it.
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
    for i = 1, math.floor(BBB.StoredBound(BBB.LIVE_SLOT_COUNT, 24)) do
        local name = ("BootyBayBroker_Live%02d"):format(i)
        if loadedFn and BBB.ClientCall(loadedFn, name) then
            slots = slots + 1
            slotsKB = slotsKB + (slash.clientNumber(get, name) or 0)
        end
    end
    return BBB.FormatLabel("CMD_PERF_MEMORY", "memory: %s KB, live updates %s KB (%d loaded)",
        slash.perfFigure(own), slash.perfFigure(slotsKB), slots)
end

-- Row 2: frame time from the client's always-on add-on profiler, else the script
-- profiler where the player turned it on, else how to turn that on.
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

-- The roots of every dock this session built (UI/AHDock.lua's registry), marked ours in
-- `owned`: a dock's frames are unnamed and hang off UIParent or Blizzard's own frames.
-- `Pane` answers a record whose `frame` is the root: the pane inside the modern house, its
-- header row and well beside the content tree.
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

-- Row 3: the frames under this addon's named frames (each frame's own name or a named
-- ancestor's) and under its docks, how many show, and how many run a script every
-- frame. Private event frames are not counted, nor are BootyBayBrokerInventoryExport's.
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
            -- A frame another addon may not touch raises on every other method; a check
            -- that itself raises is read as forbidden.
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

-- About how many bytes `value` writes to disk: string lengths, a few bytes a scalar,
-- and a few a table entry. Raw reads, so AceDB's defaults are not counted.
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

-- Row 5: each SavedVariables file's size and its share of what the game can safely
-- load (SavedVarsBudget's literal count against its safe line, /bbb status's measure),
-- and the scan export's share of the account file's size.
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

-- Row 6: the last scan's work figures, where the scanner records them.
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

-- Row 7: how many realms' price chunks sit decoded in memory and how many wait on disk,
-- and whether this realm's is one; counts of realms, never an item or a figure.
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

-- Row 4: the timers armed through the shared seam (BBB.ClientAfter) and not yet due.
function slash.perfTimers()
    if type(BBB.ClientAfterCounts) ~= "function" then return nil end
    local ok, waiting, armed = pcall(BBB.ClientAfterCounts)
    if not ok or type(waiting) ~= "number" or type(armed) ~= "number" then return nil end
    return BBB.FormatLabel("CMD_PERF_TIMERS",
        "timers waiting: %d (%d armed since the last reload)", waiting, armed)
end

-- The money figures the binder reading draws: every shape the binder has, none a price.
slash.PERF_DRAWS = 1000

-- The hidden table-money figure the binder reading draws into, built on its first run.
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

-- What `slash.PERF_DRAWS` figures drawn through `method` grow the Lua heap by, in KB. The
-- figures differ draw to draw, so no draw is the latched repeat of the one before, and
-- reading to reading (`reading`), so no composed string is one a reading before left
-- behind.
function slash.perfDrawKB(region, method, reading)
    local draw, n = region[method], slash.PERF_DRAWS
    local base = n * (tonumber(reading) or 0)
    draw(region, 1)
    local before = collectgarbage("count")
    for i = 1, n do draw(region, ((base + i) * 2654435761) % 1e10) end
    return math.max(0, collectgarbage("count") - before)
end

-- A reading for a chat row through `form`, or the dash where the reading has none.
function slash.perfOr(value, form)
    value = tonumber(value)
    if value == nil or value ~= value or value < 0 or value >= math.huge then
        return RECORD_NO_FIGURE
    end
    return form(value)
end

-- Row 8: the Market's items, its names known and still loading, the last build's own
-- milliseconds, what the model holds in counts (an interpreter's bytes a slot are not
-- known in game), and what drawing figures costs this client's Lua heap through the
-- binder the Market draws with against the composed text it replaces, the collector held
-- across both where the client lets an addon hold it.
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

-- The rows in order; each is its own pcall, so one unreadable reading costs its row.
slash.PERF_ROWS = { "perfMemory", "perfTime", "perfFrames", "perfTimers", "perfSaved",
    "perfLastSweep", "perfPrices", "perfMarket" }

function slash.arms.perf(self, arg)
    if arg ~= "" then return false end
    self:Print(BBB.FormatLabel("CMD_PERF_HEADER", "BootyBayBroker v%s on %s:", BBB.version,
        slash.gameVersionName(self)))
    for _, name in ipairs(slash.PERF_ROWS) do
        local ok, text = pcall(slash[name], self)
        -- The hanging indent is layout.
        if ok and type(text) == "string" then self:Print("  " .. text) end
    end
    return true
end

-- ── /bbb presses: how long the auction presses took to come back ───────────
-- UI/Confirm.lua keeps the counts in memory for this session on Retail and WoW Forever; this
-- reads them, one line a family the player pressed, and `reset` clears them. Where they are
-- not kept, the word is not a command.

-- Each family with the caption its press wears, in the bar's order.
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

-- Seconds to one decimal, in the client's decimal mark.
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

-- `/bbb help` and `/bbb ?` are the block itself; `/bbb help all` the whole of it where a
-- plain one is short.
function slash.arms.help(self, arg, ctx)
    local all = arg == "all" and BBB.FIRST_OPEN == true
    if arg ~= "" and not all then return false end
    slash.helpBlock(self, ctx, all)
    return true
end
slash.arms["?"] = slash.arms.help

-- Verbs that also take their argument fused on (`/bbb pacefast`, `/bbb craftreset`).
slash.FUSED = { "pace", "craft" }

-- The input, read once: the verb (its first word, lower-cased), what followed it as
-- typed, and the preferences the arms gate on, resolved through ProfileTable (nil for
-- an unreadable cell, so no arm asserts it). These are the LIVE tables the toggle arms
-- write `.enabled` through.
function slash.context(self, input)
    local raw = type(input) == "string" and input or ""
    local verb, rest = raw:match("^%s*(%S*)%s*(.-)%s*$")
    verb = verb:lower()
    -- The Destroy section by its name in WoW Forever's sidebar (FirstOpen.lua).
    if verb == "disenchant" and self.CanDisenchant then verb = "destroy" end
    return {
        verb = verb,
        rest = rest,
        -- Lower-cased with every space removed: the arms' argument follows the verb in
        -- it, and closedSubcommandText reads it whole.
        token = verb .. (rest:lower():gsub("%s+", "")),
        -- What the player typed, trimmed and collapsed, for the "not a command" echo.
        typed = (raw:match("^%s*(.-)%s*$"):gsub("%s+", " ")),
        scannerPref = self.ProfileTable and self:ProfileTable("scanner"),
        tooltipPref = self.ProfileTable and self:ProfileTable("tooltip"),
        bagsPref = self.ProfileTable and self:ProfileTable("bags"),
        -- `shopping` is created on first write and outside DB_DEFAULTS, so absence is a
        -- fresh install's normal state; only a truthy non-table closes the command.
        shoppingReadable = profileSectionReadable(self, "shopping"),
        -- The record sub-tables, read one by one so a corrupt `ledger` scalar closes
        -- only the ledger command; the same absent-is-fine shape as `shopping`.
        recordReadable = {
            ledger = profileSectionReadable(self, "ledger"),
            dashboard = profileSectionReadable(self, "dashboard"),
        },
        -- `logistics` (the skip list) and `locations`, likewise, read separately so one
        -- unreadable section closes only its own arms.
        logisticsReadable = profileSectionReadable(self, "logistics"),
        locationsReadable = profileSectionReadable(self, "locations"),
        -- Read once: the paste and bmah arms close on it, and closedSubcommandText
        -- names why.
        standalone = slash.standalone(self),
    }
end

-- The section each word opens, where it opens one (Retail and WoW Forever hide sections:
-- UI/Window.lua's UI.SectionHidden). Read on the bare word, `/bbb market` with any search,
-- `/bbb cancel scan` and `/bbb logistics <section>`.
slash.OPENS = {
    shop = "shopping", shopping = "shopping", market = "market", auctioning = "auctioning",
    cancel = "cancel", craft = "crafting", crafting = "crafting", leveling = "leveling",
    route = "routes", mail = "mail", vendor = "vendor", warehouse = "warehouse",
    destroy = "destroy", undercuts = "cancel", my = "myauctions", myauctions = "myauctions",
}

-- A word that opens a section the player hid says so in one line, and opens nothing.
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
    elseif arg ~= "" and not (name == "cancel" and arg == "scan") then
        id = nil
    end
    if id == nil then return false end
    return slash.sayHidden(self, id)
end

-- Where the player hid section `id`, the one line that says so and where to bring it back;
-- answers whether it was hidden. `/bbb ledger` and `/bbb dashboard` print it after their
-- read-out, which is the answer whatever the sidebar shows.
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

-- Run the verb's arm (a FUSED verb carries its argument on it); anything no arm
-- handled gets the command list.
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
    slash.helpBlock(self, ctx)
end

-- The client's error handler (BugSack replaces it) still hears a command's fault. It
-- runs as the message handler, while the arm's frames are still on the stack the
-- handler reads, and under pcall: a handler that raises costs only its own report.
local function handOnCommandFault(fault)
    local current = rawget(_G, "geterrorhandler")
    if type(current) == "function" then
        local okGet, handler = pcall(current)
        if okGet and type(handler) == "function" then pcall(handler, fault) end
    end
    return fault
end

-- The `/bbb` and `/bootybay` handler. AceConsole does not wrap it, so this is its one
-- boundary: a fault in any arm is named with the report pointer instead of costing the
-- whole surface. Faults an arm answers itself (a sentence, a dropped row) are caught
-- where they happen.
function BBB:OnSlashCommand(input)
    local ok, fault = xpcall(function() return slash.run(self, input) end,
        handOnCommandFault)
    if not ok then self:ReportCommandFault(fault) end
end

-- Capped and stripped of escapes: the message can carry what the player typed. A fault
-- with no text (`error(nil)`, a table whose __tostring raises) is still named.
function BBB:ReportCommandFault(fault)
    local named, text = pcall(tostring, fault)
    if fault == nil or not named or type(text) ~= "string" or echoable(text) == "" then
        text = BBB.LocaleLabel("CMD_FAULT_UNNAMED", "An unnamed fault")
    end
    if type(BBB.NoteFault) == "function" then BBB.NoteFault("command", text) end
    self:Print(echoable(text, 200) .. BBB.LocaleLabel("CMD_FAULT_REPORT",
        " — please report it at bootybaybroker.com."))
end
