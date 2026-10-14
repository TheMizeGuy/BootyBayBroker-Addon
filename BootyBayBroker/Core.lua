-- Core.lua — AceAddon bootstrap, DB, slash commands.
-- Requires the embedded Ace3 libs (fetched by the packager via .pkgmeta).

local ADDON_NAME, BBB = ...

local AceAddon = LibStub and LibStub("AceAddon-3.0", true)
if not AceAddon then
    -- Libs not present (raw repo without a packaged build). Fail loudly but safely.
    -- The message is Constants.lua's, shared with the addon compartment's handler:
    -- that button is published from there precisely because THIS return can happen,
    -- and one state should not have two spellings.
    print(BBB.LIBS_MISSING_MESSAGE)
    return
end

local Addon = AceAddon:NewAddon(BBB, ADDON_NAME, "AceConsole-3.0", "AceEvent-3.0")

local DB_DEFAULTS = {
    profile = {
        -- Toggled by `/bbb tooltip`. AceDB persists the profile, so the choice
        -- survives a reload.
        tooltip = { enabled = true },
        -- Toggled by `/bbb bags`: the total value of the carried containers, drawn
        -- under the bag window (Bags.lua). Its OWN sub-table rather than a second
        -- field on `tooltip`, deliberately — the two are separate surfaces a player
        -- may want separately, and a corrupt scalar in one must not close the other
        -- (test_core pins that per-sub-table rule for both).
        bags = { enabled = true },
        -- Scanning is automatic while the auction house is open (owner directive
        -- 2026-07-21), gated entirely by desktop-granted market consent. `enabled`
        -- is the local kill switch, toggled by `/bbb autoscan`, so a player can stop
        -- the automatic auction-house crawl without revoking the market consent that
        -- also feeds their uploads; /bbb scan remains as an explicit immediate boost.
        -- `getAll` is an INTERNAL query-type preference with no user toggle: the
        -- getAll download is always preferred when the server permits one.
        -- `pace` is how much of each frame the crawl may take, toggled by
        -- `/bbb pace`; Scanner.lua owns the tier names and their meanings, and
        -- defaults an unreadable or unknown value to this same "balanced" rather
        -- than to the fastest tier. Stored as a plain string so a hand-edited
        -- SavedVariables can carry a name a later build retired without the profile
        -- becoming unusable.
        scanner = { enabled = true, getAll = true, pace = "balanced" },
        -- The auctioning menu's LOCAL DEFAULT OPERATION (owner 2026-09-25, accepted as
        -- a set): the floor is 50% of the market value and never below the vendor
        -- price, the ceiling 300%, the undercut one copper — one silver where the
        -- auction house takes no copper — and the duration medium. Every field is
        -- edited in the Auctioning section's Posting rules panel, which Settings'
        -- Auctioning panel opens (it shows the one undercut this client posts under),
        -- and read through AHPost.lua's `AuctioningDefaults`, which validates each one
        -- and falls back to these same values; AceDB strips a value equal to its
        -- default at logout, so an untouched operation costs the saved file nothing.
        auctioning = {
            undercut = 1, undercutSilver = 100, durationCode = "medium",
            floorPercent = 50, ceilingPercent = 300, vendorFloor = true,
        },
    },
    global = {
        -- Scan exports the desktop helper reads. Flushed to disk only on /reload or logout.
        exports = {},
        -- A STANDALONE install's own sweep summaries (Scanner.lua's LOCAL_SCAN_STORE):
        -- the scan-fresh prices of an install running without the desktop app, in a
        -- table the helper never reads, so nothing in it is ever uploaded. A DEFAULT
        -- for the reason `locations` below is one: AceDB's logout sweep strips only the
        -- sub-tables its defaults declare. Cleared with the exports by a market
        -- revocation.
        localScanPrices = {},
        -- Realm registry: which region/realm/faction/version this account plays, so
        -- the desktop helper pulls the right price keys. Written on PLAYER_LOGIN.
        realms = {},
        -- Per-character captures (gold / inventory / own auctions) keyed by
        -- "<regionToken>/<normalizedRealm>/<charName>". Written by the collectors.
        characters = {},
        -- WHERE this character's stock is (Locations.lua), keyed the same way. A
        -- DEFAULT rather than a table the collector creates on demand, and that is
        -- load-bearing rather than tidiness: AceDB's logout sweep strips only the
        -- sub-tables its defaults declare, so a table created outside them keeps
        -- `sv.global` linked for ever and hides the orphan-global defect
        -- test_harness.lua models. Cleared whole by ApplyCollectionPolicy in BOTH
        -- arms of a character revocation.
        locations = {},
        -- Black Market snapshots keyed by "<region>/<normalizedRealm>" — the same
        -- spelling the character keys above use. The DISPLAY name was the old key
        -- and is retired: BlackMarket.lua keys off GetUploadRealmName and carries a
        -- one-way migrateLegacyRealmKey to heal a file still holding the old
        -- spelling, because the fork is silent in two directions at once (the
        -- empty-read guard consults the normalized key only, so the first zero-item
        -- update stores a false empty; and the desktop's upload watermark treats
        -- one market's two entries as two markets).
        bmah = {},
        -- Public item index (Names.lua) the desktop reads: localized id→name for
        -- name search, plus each item's static vendor sell price. One bucket per
        -- client locale. NOT player data, so it is deliberately NOT cleared by
        -- ApplyCollectionPolicy on a consent revocation (both halves are public
        -- game data published by the client, and the vendor price is a fixed
        -- constant of the item rather than an auction-house observation).
        itemNames = {},
    },
}

function BBB:ApplyCollectionPolicy()
    if not (self.db and self.db.global) then return end
    -- AppData.lua is arbitrary Lua executed in the addon sandbox before this runs,
    -- so `appInfo` is whatever that file assigned: `BBB.appInfo = 5` is a one-line
    -- tamper that indexes fatally on the next line. This function runs from
    -- OnInitialize, before the slash commands / tooltip / PLAYER_LOGIN registration.
    if type(self.appInfo) ~= "table" then return end
    if self.appInfo.marketCollectionEnabled == false then
        self.db.global.exports = {}
        -- The standalone sweeps' summaries go with them. Nothing in that table was ever
        -- uploaded, but a revocation is the lever that closes the scan-fresh source,
        -- and an install the helper has written a revocation to is not standalone: it
        -- keeps today's shut lanes, with no price from a sweep it ran before the app.
        self.db.global.localScanPrices = {}
        self.db.global.bmah = {}
        -- The realm registry is market-lane data too — it exists so the desktop can
        -- plan which price keys to pull — and it is the one table that used to
        -- survive a revocation, still naming which realms and factions this account
        -- plays and refreshing lastSeen on every login. Cleared with the rest.
        self.db.global.realms = {}
        -- And the scanner's per-visit diagnostic record, which is residue of exactly
        -- the same class: it names the market key, the listing size that market
        -- advertised, and how much of it this account read. Nothing uploads it and no
        -- further visit writes one after a revocation (beginVisitRecord sits behind
        -- ScanCollectionAllowed), so this is about not KEEPING what the revocation
        -- withdrew consent for, which is the same reason the three tables above go.
        self.db.global.scanner = nil
    end
    if self.appInfo.characterCollectionEnabled == false then
        -- Reset a corrupt scalar before the pairs() loop below (see
        -- Bridge:GlobalTable for why AceDB leaves one uncoerced and why a throw
        -- here is silent).
        self:GlobalTable("characters")
        -- WHERE this character's stock is (Locations.lua) goes in BOTH arms below,
        -- and it is cleared HERE — ahead of the branch — precisely because it has no
        -- surviving tier. The local-gold downgrade keeps identity + gold and strips
        -- inventory / auctions / level / class; a location block is squarely in the
        -- stripped class, and this file's own statement of purpose is "this is about
        -- not KEEPING what the revocation withdrew consent for". A new db.global.*
        -- table invisible to this function retains, after a revocation, exactly the
        -- data the revocation withdrew — equipped gear, bank stock and the account's
        -- Warband tabs — with no predicate left that would authorize refreshing it.
        --
        -- GlobalTable first, for the reason the characters reset states one line up:
        -- a hand-edited or partially recovered file can leave a truthy SCALAR under
        -- the key, and this function runs from OnInitialize under AceAddon's
        -- safecall, which swallows the throw and ends the bootstrap where it stands.
        self:GlobalTable("locations")
        self.db.global.locations = {}
        -- The generation is required HERE and not only in Bridge:LocalGoldCaptureAllowed,
        -- because this is where the destructive/preserving choice is made and it was the
        -- looser of the two tests. A policy carrying characterCollectionEnabled=false,
        -- localGoldCaptureEnabled=true and a generation the addon rejects took the
        -- preserving branch while every capture lane was closed: the rows survived a
        -- character revocation, no predicate authorized them, and nothing could ever
        -- refresh or re-verify them. CollectionGeneration() is the validated accessor, so
        -- this applies the same rigour without inheriting the predicate's REGION
        -- requirement — that one is unresolvable this early (OnInitialize runs long before
        -- PLAYER_LOGIN), and inheriting it would turn a preserve into a delete.
        if self.appInfo.localGoldCaptureEnabled == true and self:CollectionGeneration() then
            -- Downgraded to local-only gold capture (feature F2): keep identity +
            -- gold + timestamp, but DROP any inventory/auction payload AND the
            -- level/class metadata a prior full-collection grant wrote, so a
            -- local-only row carries nothing beyond the minimal gold tier
            -- (data-minimization at the downgrade boundary).
            --
            -- mailGold/mailGoldAt/mailGoldTruncated are KEPT here, deliberately and by
            -- the same rule that keeps `gold`: mail gold IS gold (#325), the copper
            -- waiting in a mailbox being the same character's money as the copper in
            -- their bags. The stored shape is a copper amount, a stamp and one honesty
            -- boolean — no sender, subject, item or attachment — so there is nothing in
            -- it the local tier withholds, and Mail.lua is wired under BOTH collection
            -- arms in OnEnable for exactly this reason. Their absence from this list is
            -- the decision, not an omission. The mailbox's ITEM reading (`mail`) is
            -- in the list: mail items are inventory, which this tier withholds.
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
end

-- AceAddon runs OnInitialize/OnEnable through safecall (xpcall + geterrorhandler),
-- which protects the CALLER, never the remaining steps: one throw ends the bootstrap
-- where it stands, and with script errors off — the client default — says nothing at
-- all. A single bad field in a desktop-written AppData.lua, or one partially
-- backported tooltip API, would cost the slash commands, the tooltip hook AND the
-- realm registry together while the desktop kept reporting a healthy sync. Run each
-- step on its own and name the one that failed: the same per-listener treatment
-- Collectors:DispatchEvent gives the event fan-out. AceDB:New and RegisterChatCommand
-- stay unwrapped: without those the addon genuinely cannot run, so wrapping them
-- would only turn a fatal condition into a silent one. (Print itself is available
-- throughout — AceAddon:NewAddon embeds AceConsole-3.0 at FILE LOAD, long before
-- OnInitialize — so the `self.Print` check below is belt-and-braces against a
-- raw-repo build, not a real ordering constraint.)
local function step(self, name, fn, ...)
    if not fn then return end
    local ok, err = pcall(fn, self, ...)
    if not ok and self.Print then
        -- The fault tail every other fault print carries: a startup failure is the
        -- one fault a player cannot act on in game, so the report pointer is the
        -- whole of what the sentence can usefully add.
        self:Print(("startup step %s failed: %s"):format(name, tostring(err))
            .. BBB.LocaleLabel("CMD_FAULT_REPORT",
                " — please report it at bootybaybroker.com."))
    end
end

-- ── The wiring gates that read the game version, and their one repair ────────
--
-- Four of OnEnable's branches and one of OnInitialize's ask BBB:GetGameVersion and
-- act on the answer ONCE. Constants.lua reads that number through a memo that keeps
-- an ANSWER and never a refusal, so a client whose GetBuildInfo is unreadable at
-- load heals the moment it answers — but healing an accessor does not re-run a
-- branch that has already been taken. On a TBC or MoP client the fallback keys as
-- classic-era, which opens no lane, so the whole session runs with no scanner, no
-- scan-fresh price source, no inventory or owned-auction collector and no Black
-- Market collector, while every per-ask diagnostic reports a healthy client.
--
-- ONE SEAM, RE-ENTERED, rather than a re-check scattered over five call sites: the
-- gates are what has to run again, and a per-site re-check would be five chances to
-- add a fifth. Constants.lua announces the nil-to-answer edge; OnIdentitySettled below
-- is the whole of what happens on it.
--
-- `wiredSeams` records what THIS enable cycle has already wired, and is cleared at
-- the head of OnEnable rather than latched for the addon's lifetime. That is the
-- distinction the two callers need: an AceAddon :Disable() unregisters every event
-- the addon holds, so a re-enable must genuinely re-wire, while the repair must not
-- — a collector's Init resets its own belief about an open window on every run
-- (InitInventory opens with `bankOpen = false`: an init that has observed no
-- BANKFRAME_OPENED believes the bank is shut), so re-running one mid-session would
-- retract a window the player has open.
local wiredSeams = {}

-- Whether OnEnable has finished wiring, i.e. whether there is anything for a heal
-- to repair.
--
-- Never cleared, and the honest statement of what that costs is: a heal that lands
-- while the addon is DISABLED still runs the repair. Reachable in principle — an
-- AceAddon :Disable() unregisters the addon's events but leaves the tooltip
-- post-call installed, so a hover can still ask for the version — and harmless in
-- both directions: RecordRealm re-asserts a row under its own consent gate, and the
-- faction watch re-registers an event whose handler is gated the same way. Both are
-- idempotent, OnEnable re-wires regardless, and the collectors half is inert because
-- `wiredSeams` still holds the previous cycle's keys. Clearing this from an OnDisable
-- would be a new lifecycle hook for a repair that costs nothing.
local identityWiringReady = false

-- An edge that arrived before the latch was armed.
--
-- The edge fires AT MOST ONCE per load: `currentInterface` announces it on the write
-- that banks the reading, and nothing in shipped code ever clears BBB.INTERFACE. So
-- an announcement made mid-bootstrap cannot simply be dropped and waited for again —
-- there is no second one. OnEnable's own gates read the healed value on their way
-- past, which is why the collectors do not need this; RecordRealm is why it exists.
-- It runs FIRST in OnEnable, so a client that answers at any point after it (inside
-- SettlePrices, inside a capability predicate) leaves the registry row it refused to
-- write unwritten, with no caller left to write it — the one damage this whole seam is
-- here to prevent.
local identityHealPending = false

-- Latched BEFORE the call, not after: step() reports and swallows, and a seam that
-- raised has had its chance. Retrying it on the repair would turn one printed fault
-- into two for no new information — the repair exists for a gate that REFUSED, not
-- for a seam that failed.
local function wireOnce(self, key, name, fn)
    if wiredSeams[key] then return end
    wiredSeams[key] = true
    step(self, name, fn)
end

-- Keep `db.global` non-empty for AceDB's own logout sweep.
--
-- AceDB registers PLAYER_LOGOUT on a frame created at LIBRARY LOAD
-- (AceDB-3.0.lua:57/:403), and every TOC loads Libs\AceDB-3.0 before Core.lua, so
-- its handler always runs BEFORE the collectors' AceEvent logout flush — no addon
-- file can beat the Libs block, which is why a plain frame created here would not
-- help. That handler calls RegisterDefaults(nil), whose removeDefaults strips every
-- sub-table left empty, and then unlinks `sv.global` entirely when nothing remains
-- (:374). `db.global` was rawset at first access and is never re-read, so a first
-- capture performed BY the logout flush lands in an orphan WoW never serializes —
-- exactly the "logged in briefly, /reload inside the gold debounce" case that flush
-- exists to rescue.
--
-- removeDefaults only walks the DEFAULTS' own keys, so a stamp kept OUT of
-- DB_DEFAULTS survives and the section is never empty. DO NOT tidy this into
-- DB_DEFAULTS: AceDB-3.0.lua:173 deletes a scalar EQUAL to its default, which
-- re-opens the hole precisely. (If a future change ever needs guaranteed pre-strip
-- execution instead, the library-sanctioned hook is the OnDatabaseShutdown callback
-- AceDB fires at :358, before the strip.)
function BBB:StampSchema()
    local g = self.db and self.db.global
    if type(g) ~= "table" then return end
    g.svSchema = BBB.SV_SCHEMA   -- DB-ROOT shape stamp (per-envelope svSchema is separate)
end

-- SESSION-ONLY. Set when the client tells us this addon's SavedVariables file was too
-- large to load back (SAVED_VARIABLES_TOO_LARGE) — a state any of the six per-flavor
-- files could reach through any table, and the one load failure a client ANNOUNCES; a
-- client that simply never delivers the file (the Forever beta, see
-- docs/handoff/handoff-reload-price-loss-20260919.md) says nothing and does not set this. It
-- CANNOT live in the DB: the whole point of the event is that
-- the DB did not load, so `db.global` is a fresh defaults copy this session — a durable
-- flag would be wiped by the very failure it records. Session-only is therefore the
-- only honest place for it, and it means the honesty survives exactly as long as the
-- session that observed the failure, which is the session the player is looking at.
local savedVariablesTooLarge = false

-- The event handler. Fully defensive by contract (§ the registration below): it may run
-- at any point after ADDON_LOADED, before or after the rest of the bootstrap, and it
-- must never be the thing that breaks it. Reads nothing off disk, indexes nothing that
-- can be a corrupt scalar, and matches THIS addon by name so another addon's oversized
-- file is not mis-attributed to ours.
function BBB:OnSavedVariablesTooLarge(_, addonName)
    if addonName ~= ADDON_NAME then return end
    savedVariablesTooLarge = true
end

-- Whether this session saw its own SavedVariables refused on load. Read by /bbb status
-- (and any surface that reports a stored-scan age) so a load failure reads honestly —
-- "too large to reload, scan again" — instead of the bare "never" a discarded DB would
-- otherwise produce, which tells a player who has scanned that the addon did nothing.
function BBB:SavedVariablesWasTooLarge()
    return savedVariablesTooLarge
end

function BBB:OnInitialize()
    self.db = LibStub("AceDB-3.0"):New("BootyBayBrokerDB", DB_DEFAULTS, true)
    -- Through step(), not as a bare statement: evaluating `self.db.global` runs
    -- AceDB's dbmt.__index → copyDefaults, which THROWS on a hand-edited
    -- `global = "x"`. That throw is swallowed inside the collection-policy step
    -- today; unwrapped here it would become a hard bootstrap failure (no slash
    -- commands, no tooltip, no realm registry). The `type(g)` guard above cannot
    -- help — the throw happens while evaluating the argument. Placed BEFORE the
    -- policy step so the stamp exists even if that step throws; ordering is
    -- otherwise free, since ApplyCollectionPolicy only clears named sub-tables and
    -- never touches the root.
    step(self, "schema stamp", self.StampSchema)
    -- The load-failure signal, registered EARLY and pcall'd. WoW fires
    -- SAVED_VARIABLES_TOO_LARGE with the addon name when a SavedVariables file was too
    -- large to load or save; the load-side fire lands around this addon's own
    -- ADDON_LOADED, so registering here — from inside the OnInitialize that ADDON_LOADED
    -- drove — is the conventional catch. pcall'd for the reason WireNeutralFactionWatch
    -- is: RegisterEvent RAISES on an event a given client build does not publish, and
    -- AceAddon's safecall protects the CALLER, not the remaining steps. A build that
    -- lacks the event simply never sets the flag, which is the same "then status says
    -- never" it says today — no regression, and the handler cannot break the bootstrap.
    pcall(self.RegisterEvent, self, "SAVED_VARIABLES_TOO_LARGE",
        "OnSavedVariablesTooLarge")
    -- AppData.lua is sourced before AceDB opens the addon's SavedVariables, so the
    -- APP_INFO rollback floor cannot be read or advanced during file load. Resolve
    -- any deferred policy chunks now, before ApplyCollectionPolicy decides whether
    -- prior local captures need to be preserved or revoked.
    step(self, "app info policy", self.ResolveAppInfoPolicy)
    -- The WORKFLOW_PLAN queue, AFTER the policy queue and deliberately so: plan
    -- validation compares the chunk's accountGeneration against the RESOLVED
    -- policy's generation (Bridge.lua, spec §5.2 step 3), so resolving plans
    -- first would refuse every load-time plan as an account mismatch.
    step(self, "workflow plans", self.ResolveWorkflowPlans)
    -- The receipts collector's resolve/boot read (WorkflowReceipts.lua),
    -- AFTER the plan queue so it reads the resolved outcome: a load-time
    -- refusal's fault and an already-expired resident plan both become their
    -- plan_rejected evidence rows here. Acceptances need no step — Bridge's
    -- acceptance seam fires the collector synchronously inside the step
    -- above.
    step(self, "workflow receipts", self.CaptureWorkflowPlanReceipts)
    -- Explicit desktop revocation also removes prior local captures. Missing
    -- fields (an older helper/AppData) disable new collection but preserve the
    -- table until the helper writes an explicit policy, avoiding a destructive
    -- upgrade migration.
    step(self, "collection policy", self.ApplyCollectionPolicy)
    -- The logout safety net (SavedVarsBudget.lua): it joins the PLAYER_LOGOUT fan-out
    -- at priority 90, behind every collector's flush, where it counts the account-wide
    -- file the way the compiler will and drops re-creatable entries past 85 % of PUC
    -- 5.1's constant-table ceiling. AFTER the collection policy, because it also takes
    -- the market residue a revocation withdrew out of its last record; on every flavor
    -- and under every consent state, because every flavor writes the file and the net
    -- collects nothing. OnEnable re-asserts it for an enable cycle.
    step(self, "saved data budget", self.InitSavedVarsBudget)
    self:RegisterChatCommand("bbb", "OnSlashCommand")
    self:RegisterChatCommand("bootybay", "OnSlashCommand")
    step(self, "tooltip", self.InitTooltip)      -- Tooltip.lua
    -- Bags.lua, beside the tooltip and for the same reason: both are price SURFACES
    -- rather than collectors, both ship on every flavor, and both read their gates
    -- at call time — so neither belongs behind OnEnable's consent branches. The wiring
    -- creates no frame; the bag line builds its own only when a bag window opens.
    step(self, "bags", self.InitBags)            -- Bags.lua
    -- The profession-window overlay (CraftOverlay.lua), the third price surface of
    -- this kind and wired beside the other two for the same reasons: every flavor, its
    -- gates read at paint time, never behind a consent branch. It builds one private
    -- ADDON_LOADED watcher only where a window adapter registered, and offers each
    -- adapter the Blizzard profession UIs already loaded; the rest arrive on demand.
    step(self, "craft overlay", self.InitCraftOverlay)  -- CraftOverlay.lua
    -- Realm/faction are reliable once the player logs in; record then for the helper.
    self:RegisterEvent("PLAYER_LOGIN", "RecordRealm")  -- Bridge.lua
    -- A Pandaren on the Wandering Isle is faction-NEUTRAL at PLAYER_LOGIN, and BOTH
    -- lanes keyed per realm AND faction refuse that state for the same reason. The
    -- key SettlePrices decodes against reads "<Realm>-Neutral" and matches no
    -- delivered chunk, because a window is granted per realm and faction, keyed to
    -- the side the player is about to pick; and RecordRealm declines to register a
    -- Neutral Classic realm at all (Bridge.lua), because the registry is append-only
    -- and one such row would make the desktop poll a key with no pool behind it for
    -- the life of the install. This event is the moment that resolves, and it is the
    -- only one: nothing else fires when a neutral character chooses.
    --
    -- BOTH lanes ride it, through the dispatcher below. AceEvent holds one method
    -- per event per addon, so the price re-settle registered here was not merely the
    -- first of two — it was the only one that could be registered, and the registry
    -- half was silently the half that lost. A player who picked a side then played
    -- out the session had their prices re-settled and their realm left unrecorded
    -- until the next login, which is the one flush the desktop reads that registry
    -- from.
    --
    -- LAST, and pcall'd, because RegisterEvent RAISES on an event the client does not
    -- know and AceAddon's safecall protects the CALLER rather than the remaining
    -- steps. The neutral start arrived with Pandaren in 5.0.4, so every flavor below
    -- Mists has no such event — the version gate is the honest statement of that, and
    -- the pcall is the belt for a client that disagrees. Placed after the realm
    -- registry's own registration so a raise here could not cost that one.
    --
    -- THE GATE IS "FLAVORS WHERE PANDAREN EXIST", which is why it names Retail as
    -- well — and the reasoning above covers only the Mists arm, so say what the
    -- Retail arm is: provably harmless on both lanes. The neutral realm key exists
    -- at all because Constants.lua appends a faction suffix only `if BBB.IS_CLASSIC`,
    -- so a Retail key carries no faction to be wrong about — RecordRealm therefore
    -- rewrites the row PLAYER_LOGIN already wrote — and the price re-settle is
    -- idempotent for the SAME reason: a Retail device really can hold a delivered
    -- window (it is served hourly without scanning for one), but that window is keyed
    -- to the factionless realm, so picking a faction cannot move it to a different
    -- key. The arm costs one AceEvent slot for a repair neither lane can need. Kept
    -- because the gate is a statement about the CLIENT (does this
    -- event exist?) and narrowing it to Mists would make it a statement about the
    -- price lane, which is a second place for that rule to live.
    --
    -- ITS OWN FUNCTION because the gate reads the game version, and the version is a
    -- reading the client can refuse: OnInitialize runs at ADDON_LOADED, the instant
    -- CLOSEST to Constants.lua's own file-scope read and therefore the likeliest of
    -- all the one-shot gates to catch a transient refusal. A MoP client silent here
    -- keys as classic-era, the gate declines, and the one event that resolves a
    -- Pandaren's realm key is never registered for the session. See
    -- BBB:OnIdentitySettled, which runs this again when the client answers.
    step(self, "faction watch", self.WireNeutralFactionWatch)
end

-- The NEUTRAL_FACTION_SELECT_RESULT registration, as a function both its own call
-- site and the identity repair can run. Idempotent by AceEvent's own contract: it
-- holds one callback per (addon, event), so a second registration of the same
-- method replaces the first rather than joining it.
--
-- WHY THE GATE IS SPELLED THIS WAY — why it names Retail as well, why it is a
-- statement about the client rather than about the price lane, and why the
-- registration is pcall'd — is argued at the OnInitialize call site above, where it
-- has always been. Only the code moved.
function BBB:WireNeutralFactionWatch()
    local version = self:GetGameVersion()
    if version ~= "mists" and version ~= "retail" then return end
    pcall(self.RegisterEvent, self, "NEUTRAL_FACTION_SELECT_RESULT",
        "OnNeutralFactionSelected")
end

-- The faction pick, for BOTH of the lanes that are keyed per realm AND faction.
--
-- A DISPATCHER and not a second RegisterEvent call, because AceEvent holds one
-- method per event per addon: registering the realm registry as well would have
-- replaced the price re-settle rather than joining it, trading one half of the
-- repair for the other.
--
-- The registry first, then the prices — the order OnEnable already runs them in,
-- and it is a statement about which fact matters most rather than an ordering
-- constraint: neither call depends on the other for the session data key, since
-- RecordRealm primes the memo at its own head and SettlePrices primes it again at
-- its own.
--
-- Through step() for the reason OnEnable's calls are, and it is load-bearing here in
-- a way it is not there: two calls now share one AceEvent dispatch, so an unwrapped
-- raise in the first would silently cost the second — which is the failure mode this
-- function exists to remove, not one to reintroduce one level down.
function BBB:OnNeutralFactionSelected()
    step(self, "realm registry", self.RecordRealm)  -- Bridge.lua
    step(self, "prices", self.SettlePrices)         -- Bridge.lua
end

-- Every collector whose wiring gate reads the game version, wired at most once per
-- enable cycle. Run from OnEnable and again from OnIdentitySettled — see wireOnce
-- above for why the record is per-cycle rather than per-load.
--
-- THE BRANCH SHAPE IS OnEnable's, unchanged. The local gold tier still wires Gold
-- and Mail and only those, and the repair rides that faithfully: a silent TBC
-- client takes the `elseif` arm (LocalGoldCaptureAllowed is flavor-agnostic — it
-- needs a region and a consent flag, not a pool), so when the client finally names
-- its build the fuller arm adds Inventory and OwnedAuctions and leaves the two
-- already-wired gold collectors alone.
function BBB:WireVersionGatedCollectors()
    -- Character collectors are locally opt-in through desktop-written APP_INFO.
    -- Full character collection wires all four collectors; local-only gold capture
    -- (feature F2) wires the two GOLD collectors and only those, so inventory/auctions
    -- are never captured under the weaker local tier.
    --
    -- Mail.lua rides BOTH arms because mail gold IS gold (#325): the copper waiting in
    -- a mailbox is the same character's money as the copper in their bags, and what it
    -- stores is a copper amount plus a stamp — identity + gold + timestamp, which is
    -- the local tier's whole definition. It reads no item, sender or subject, so
    -- nothing about it belongs to the fuller tier. Wiring it beside Inventory instead
    -- would have made a character's recorded net worth depend on which consent the
    -- player granted, which is not what either consent means.
    if self:CharacterCollectionAllowed() then
        wireOnce(self, "gold", "gold", self.InitGold)                    -- Gold.lua
        wireOnce(self, "mail", "mail gold", self.InitMail)               -- Mail.lua
        wireOnce(self, "inventory", "inventory", self.InitInventory)     -- Inventory.lua
        wireOnce(self, "auctions", "owned auctions", self.InitOwnedAuctions)
        -- Locations.lua, and it MUST come after the two above. It adopts
        -- Inventory.lua's and Mail.lua's shipped handlers onto Collectors' event
        -- fan-out, and those two register with a BARE RegisterEvent — AceEvent binds
        -- one callback per (addon, event), so an adoption made before their own
        -- registration would be overwritten by it and the fan-out would lose every
        -- location listener silently. Every TOC carries Locations.lua, so wireOnce's
        -- step() is a no-op only on a build whose copy did not load.
        wireOnce(self, "locations", "locations", self.InitLocations)     -- Locations.lua
    elseif self:LocalGoldCaptureAllowed() then
        wireOnce(self, "gold", "gold", self.InitGold)                    -- Gold.lua
        wireOnce(self, "mail", "mail gold", self.InitMail)  -- gold, so it rides here too
    end
    -- BlackMarket.lua is only listed in _Mainline/_Mists and self-gates on C_BlackMarket.
    if self:BmahCollectionAllowed() then
        wireOnce(self, "bmah", "black market", self.InitBlackMarket)
    end
    if self:ScanSweepAllowed() and BBB.IS_CLASSIC then
        -- Scanner.lua (the four clients that load it). Its InitScanner also rebuilds the
        -- scan-fresh price snapshot from the export already on disk, so a gate that
        -- refuses here costs the player the reading they took last session as well
        -- as the sweep they cannot start this one. The scan-permission seam
        -- (Bridge.lua `ScanSweepAllowed`): consent, or an install running without the
        -- desktop app, whose sweeps price its own tooltips and are never uploaded.
        wireOnce(self, "scanner", "scanner", self.InitScanner)
    end
end

-- The nil-to-answer edge Constants.lua announces: the client has finally named its
-- build, so every gate that asked once and was refused asks again.
--
-- A RE-RUN AND NOT A STATUS RUNG. The alternative was to leave the lanes shut and
-- teach the diagnostics to say so, and it is the worse half of the same trade: the
-- surfaces would then be honest about a session that still collects nothing, when
-- the client is right there answering. Honesty comes out of this shape for free and
-- in the right direction — every diagnostic reads the version to render itself, so
-- asking is what fires this repair, and a green verdict is composed AFTER the lane
-- it is green about is live.
--
-- It does nothing IMMEDIATELY before OnEnable has wired once, because running the
-- seam ahead of OnEnable would wire collectors in an order the addon does not boot
-- in. It does not DROP that edge either: there is only ever one, so an early
-- announcement is remembered and consumed at the foot of OnEnable. The gates that
-- come after the heal read the healed value on their way past and need nothing; the
-- registry row refused BEFORE it is what the deferral rescues.
--
-- RecordRealm leads, because the registry row is the ONE consumer whose damage
-- outlives the session: the desktop plans a Classic install's price keys entirely
-- from the slug the addon recorded (sync::plan_realm_keys_with_authority), and
-- RecordRealm writes nothing while the build is unread, so this edge is where the row
-- is written. Its only other callers are PLAYER_LOGIN, OnEnable and a
-- Mists/Retail-gated faction pick — all inside the window. Left alone, the session
-- would earn a scan window the desktop has no row to fetch it for.
function BBB:OnIdentitySettled()
    if not identityWiringReady then
        identityHealPending = true
        return
    end
    step(self, "realm registry", self.RecordRealm)     -- Bridge.lua
    -- The price settle, which OnEnable ran before the build answered. Bridge refused to
    -- settle a key the build had not shaped (primeDataKey) and so held every chunk the
    -- desktop wrote; this settle decodes this realm's and releases the rest. The price
    -- memos go first: the pool memo caches a success the fallback reading may have
    -- answered, and a WoW Forever client answering MAINLINE is Retail until its build
    -- says otherwise.
    if type(self.ResetPriceIdentity) == "function" then pcall(self.ResetPriceIdentity, self) end
    step(self, "prices", self.SettlePrices)            -- Bridge.lua
    step(self, "faction watch", self.WireNeutralFactionWatch)
    -- The ruleset watch's event half is Forever-only, and a client that could not name
    -- its build at OnEnable was not Forever yet — so the edge that names it re-asks, as
    -- it re-asks the faction watch above.
    step(self, "ruleset watch", self.WireRulesetWatch)
    step(self, "collectors", self.WireVersionGatedCollectors)
end

-- ── The WoW Forever ruleset reset (spec A1) ─────────────────────────────────
--
-- WHAT IT REPAIRS. A Forever character's region key carries `HC-` on the Hardcore
-- ruleset, and the session memoizes that key the moment it first reads it: Bridge's
-- data key and pool memo, Scanner's scan key and pool memo, a replicate visit's region,
-- the ledger's market and the professions identity, and the collector wiring this file
-- does once. A ruleset reading that changes after that — the client reporting a normal
-- ruleset at login and Hardcore later — left every one of them describing the normal
-- market for the whole session: Hardcore listings banked under the normal key, whose
-- scans ARE its canonical feed.
--
-- WHO CALLS IT. Every write that persists a key re-reads the ruleset first
-- (Bridge.lua `ConfirmRulesetKey`) and calls this on a contradiction, and so do two
-- checkpoints that are not writes: an auction house opening (ReplicateScan.lua
-- `beginVisit`) and every loading screen (`OnRulesetCheckpoint`, below). A reading
-- that answers again after one that could not calls it through `OnRulesetReadable`,
-- and the client's `GAME_RULES_CHANGED` calls it where the client publishes the event.
-- The event is an ADDITIONAL trigger, not the guard: the Forever client's own UI
-- registers it only on the character-select screen, so nothing promises it fires in
-- the world.
--
-- WHAT IT DOES, in three steps. It clears the memos (RULESET_RESETS). It withdraws what
-- the session already wrote under the normal market, when the client now positively
-- reports Hardcore (RULESET_RETRACTIONS): the registry rows and scan exports this
-- session wrote under a normal key, this character's normal-keyed record and
-- locations, and the ledger's and professions' normal bindings, stopping a professions
-- walk still in flight — so the next flush carries none of it. Then it re-runs the
-- registry, the price settle and the collector
-- wiring against the live reading — the same three steps OnEnable runs at login, in
-- the same order.
--
-- ONE AT A TIME. The re-runs reach the writes that call this — RecordRealm asks
-- `ConfirmRulesetKey` first — so a reading that flips between calls would recurse; a
-- nested contradiction is refused by its own write and resets nothing. And before
-- OnEnable has wired once, the re-runs are skipped: OnEnable is about to run the same
-- three steps against the live reading, and running them ahead of it would wire
-- collectors in an order the addon does not boot in (the rule OnIdentitySettled keeps).
local rulesetResetting = false

local RULESET_RESETS = { "ResetPriceIdentity", "ResetScanIdentity", "ResetReplicateVisitRegion" }

local RULESET_RETRACTIONS = {
    "RetractRulesetRealms",               -- Bridge.lua
    "RetractRulesetExports",              -- Scanner.lua
    "RetractRulesetCharacter",            -- Collectors.lua
    "ReleaseRulesetLedgerBinding",        -- Ledger.lua
    "ReleaseRulesetProfessionsIdentity",  -- Professions.lua
}

function BBB:ResetRulesetIdentity()
    if rulesetResetting then return end
    rulesetResetting = true
    for _, list in ipairs({ RULESET_RESETS, RULESET_RETRACTIONS }) do
        for _, name in ipairs(list) do
            local run = self[name]
            if type(run) == "function" then pcall(run, self) end
        end
    end
    if identityWiringReady then
        step(self, "realm registry", self.RecordRealm)     -- Bridge.lua
        step(self, "prices", self.SettlePrices)            -- Bridge.lua
        step(self, "collectors", self.WireVersionGatedCollectors)
    end
    rulesetResetting = false
end

-- A ruleset reading that answers again after one that could not (Constants.lua
-- `foreverRulesetPrefix` announces the edge). Under the strict rule
-- (`FOREVER_RULESET_FAIL_CLOSED`) WoW Forever fails closed on an unreadable reading, so
-- the one-shot steps that ran while it could not answer — the registry row, the price
-- settle, the collector wiring — refused, and nothing else re-runs them: the reset does,
-- against the reading that now answers. An edge that arrives before OnEnable has wired
-- once is held and consumed at its foot, the shape `OnIdentitySettled` keeps for the
-- build reading. With the rule off, the default until the Hardcore release, nothing
-- refuses and the edge is never announced.
local rulesetReadablePending = false

function BBB:OnRulesetReadable()
    if not identityWiringReady then
        rulesetReadablePending = true
        return
    end
    self:ResetRulesetIdentity()
end

-- The client's own ruleset edge, where it has one. WoW Forever only: the reset exists
-- for that client's Hardcore ruleset, and Era keeps its own rule (Constants.lua
-- `specialModePrefix`).
function BBB:OnGameRulesChanged()
    if self:GetGameVersion() ~= "forever" then return end
    self:ResetRulesetIdentity()
end

-- Every loading screen: is the session still keyed under the ruleset the client
-- reports? Asked of the session's own key (`ConfirmRulesetKey` with no key of its own),
-- so a contradiction re-keys and an agreeing session pays one reading. The login's own
-- PLAYER_ENTERING_WORLD comes right after PLAYER_LOGIN keyed the session, which makes it
-- the first place a reading that arrived a moment late is seen — ahead of the
-- collectors' own handlers on the same event (priority -10 against their default 0;
-- the fan-out runs the lowest first), so none of them captures under the key it is
-- about to lose.
function BBB:OnRulesetCheckpoint()
    if self:GetGameVersion() ~= "forever" then return end
    if type(self.ConfirmRulesetKey) == "function" then self:ConfirmRulesetKey() end
end

-- The ruleset watch: the loading-screen checkpoint above, on Collectors' fan-out
-- (PLAYER_ENTERING_WORLD is shared with the gold, inventory and locations collectors,
-- and AceEvent binds one handler per event), and `GAME_RULES_CHANGED` where a WoW
-- Forever client publishes it.
--
-- THE CHECKPOINT IS LISTED ON EVERY CLIENT, from OnEnable, and answers only on Forever
-- (`OnRulesetCheckpoint` asks the version when it runs). Its priority puts it at the
-- FRONT of the list, and a front entry added while that list is being dispatched
-- shifts the listener in flight onto a second run — which is exactly when a Forever
-- client that could not name its build at OnEnable would add it, from the identity
-- edge inside its first loading screen. Listed at OnEnable, before any loading screen
-- this session dispatches, the edge's own call finds it already there.
--
-- THE EVENT IS PRESENCE-CHECKED, then pcall'd. `C_EventUtils.IsEventValid` answers the
-- question directly where the client has it (Forever's generated documentation carries
-- it); a client without it is asked through the registration itself, which raises on an
-- event the client does not know — the reason it is pcall'd, as the saved-variables and
-- faction-pick registrations are. Both registrations are idempotent (the fan-out
-- dedupes, AceEvent replaces), so the identity edge may run this again.
function BBB:WireRulesetWatch()
    if type(self.AddEventListener) == "function" then
        pcall(self.AddEventListener, self, "PLAYER_ENTERING_WORLD", "OnRulesetCheckpoint", -10)
    end
    if self:GetGameVersion() ~= "forever" then return end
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
    -- A DISABLE/ENABLE CYCLE IS A FRESH WIRING, and AceAddon's :Disable()
    -- unregisters every event the addon holds while these tables survive in memory
    -- — so the per-cycle record starts empty here rather than being latched for the
    -- addon's lifetime. wireOnce states the other half of that trade.
    for key in pairs(wiredSeams) do wiredSeams[key] = nil end
    -- The realm registry runs from BOTH here and the PLAYER_LOGIN registration
    -- OnInitialize makes, deliberately, and this comment used to name the wrong case
    -- for it: "/reload" is NOT the case only this call covers. A /reload is a full
    -- bootstrap (ADDON_LOADED -> OnInitialize -> PLAYER_LOGIN -> OnEnable), so the
    -- event fires on every reload exactly as it does on every fresh login, and both
    -- paths run. The case only THIS call covers is an enable that happens after
    -- PLAYER_LOGIN has already passed — the addon enabled mid-session rather than at
    -- load — where the registered handler has no event left to ride.
    --
    -- Kept as the pair rather than collapsed to one: dropping the event would leave
    -- the registry keyed to whichever order AceAddon happens to enable in, and
    -- dropping this call would open the mid-session hole above. RecordRealm is
    -- idempotent (a keyed upsert plus a prune bounded at REALMS_MAX = 50), so the
    -- redundant run costs microseconds and cannot produce a second row.
    step(self, "realm registry", self.RecordRealm)
    -- AceAddon enables at PLAYER_LOGIN, which is the first point the client can
    -- name its realm the way the desktop keyed the AppData price chunks — so this
    -- is where a pending chunk is decoded and every foreign one is released
    -- (Bridge:SettlePrices). Its own step, beside the registry rather than inside
    -- it: prices are an entitlement axis, not a consent axis, and RecordRealm
    -- returns early without market consent.
    step(self, "prices", self.SettlePrices)
    -- Through step(), exactly as OnIdentitySettled invokes the same seam. wireOnce
    -- protects each seam it invokes, but the four gate predicates run outside any
    -- pcall — and AceAddon's safecall contains a raise by ABANDONING the rest of
    -- OnEnable, which is where `identityWiringReady` is latched and a deferred heal is
    -- consumed. Bare, one raising predicate would leave the repair seam disarmed for
    -- the session: the single state this latch exists to prevent.
    step(self, "collectors", self.WireVersionGatedCollectors)
    -- AuctionTab.lua is listed only in the scan-capable Classic TOCs, so absence —
    -- not a runtime gate — is what keeps it off Mainline, and step()
    -- returns immediately when the function is nil. Deliberately NOT behind
    -- ScanCollectionAllowed: the panel's whole job is to say WHICH axis is closed
    -- (consent, capability, region), and a tab that appears only once everything is
    -- already working could never tell a player why nothing is being collected —
    -- the same reasoning that keeps /bbb status ungated. The tab still self-gates
    -- on the legacy auction house, which is the one condition under which there is
    -- no frame to attach to at all.
    if BBB.IS_CLASSIC then
        step(self, "auction tab", self.InitAuctionTab)  -- AuctionTab.lua
    end
    -- The in-game shell (UI/Window.lua), on every flavor. It wires its four client
    -- edges — the two combat ones and the two display ones — and NOTHING else: the
    -- frame tree is built on the first open, so a player who never types /bbb pays
    -- for four listener registrations and no frames.
    -- Behind step() like every other seam: the function is absent on a build whose
    -- UI files failed to load, and a raise here would abandon the rest of OnEnable —
    -- which is where the identity latch is armed and a deferred heal is consumed.
    step(self, "ui", self.InitUIWindow)             -- UI/Window.lua
    -- The post lane (AHPost.lua), on every flavor. It resets the visit's queue at
    -- AUCTION_HOUSE_SHOW and arms the observer that says whether a post actually
    -- listed; it builds no frame beyond that observer, so a player who never opens an
    -- auction house pays for one registration and one frame.
    --
    -- AHEAD OF THE DOCK, and that is the ordering rather than a preference: both join
    -- the fan-out at priority 40, ties go to whoever registered first, and this
    -- listener's whole job is to RESET the queue the dock's auctioning section
    -- paints. Reset-then-paint is the only order in which a section shows the visit
    -- it is actually in. Behind step() for the reason every other seam is — the
    -- function is absent on a build whose lane failed to load, and a raise here would
    -- abandon the identity latch and the deferred heal below.
    step(self, "ah post", self.InitAHPost)          -- AHPost.lua
    -- The auction-house dock (UI/AHDock.lua), on every flavor, AFTER the shell it
    -- registers into and after the post lane above — for the priority-tie reason
    -- that paragraph states, not a preference. It wires ONE listener at fan-out
    -- priority 40 and builds no frame: a player who never opens an auction house
    -- pays for the registration and nothing else. Behind step() for the same reason
    -- the shell is — the function is absent on a build whose UI files failed to
    -- load, and a raise here would abandon the identity latch and the deferred heal
    -- below.
    step(self, "ahdock", self.InitAHDock)           -- UI/AHDock.lua
    -- The auction-house coordinator (AHCoordinator.lua), on every flavor. It installs
    -- the `QueryAuctionItems` post-hook that keeps a targeted search's page out of the
    -- crawl's export lane, wires one frame's worth of auction events and two fan-out
    -- listeners, and builds nothing: a player who never opens an auction house pays
    -- for the registrations and no frames. Behind step() for the reason every other
    -- seam is — the function is absent on a build whose coordinator failed to load,
    -- and a raise here would abandon the identity latch and the deferred heal below.
    step(self, "ah coordinator", self.InitAHCoordinator)  -- AHCoordinator.lua
    -- The learned-recipe capture (Professions.lua, ES-WIRE-24), on every flavor —
    -- step() returns immediately where the function is nil, which only a build whose
    -- Professions.lua did not load reaches. Deliberately NOT behind the
    -- lane's consent, and not in WireVersionGatedCollectors with the four
    -- character-tier collectors: the listener's other job is to SAY that the lane is
    -- closed when a player opens a profession window, and a wiring gated on the
    -- grant could never say it. Capture itself re-asks consent at capture time, as
    -- every other capture path does.
    step(self, "professions", self.InitProfessions)  -- Professions.lua
    -- The addon's own schema declaration (Constants.lua, spec 02 §5.10), on every
    -- flavor. It writes `db.global.workflowSupport` so the helper advertises
    -- `intersect(helper_supported, addon_declared)` per lane rather than its own
    -- constants alone — which is what stops a helper updated ahead of this addon
    -- delivering a plan body the resident build would reject whole. Written at
    -- OnEnable and nowhere else: SavedVariables flush only on reload, logout or
    -- quit, so one write per session is one write per flush.
    step(self, "workflow support", self.PublishWorkflowSupport)  -- Constants.lua
    -- The craft family's cast ceiling (Constants.lua, ES-CRAFT-25), on every flavor.
    -- It resolves this client's per-flavor cell onto the value CraftAdapter.lua reads
    -- at click time. HERE rather than at file load because the one version -> flavor
    -- map belongs to Actions.lua, which loads after Constants.lua — a second copy of
    -- that map is how the two would come to disagree about a client. It writes one
    -- number, reads nothing else and is idempotent, so a repair pass costs a lookup.
    step(self, "craft cast ceiling", self.ApplyCraftCastCeiling)  -- Constants.lua
    -- The cancel-scan lane (AHCancel.lua), on every flavor and AFTER the coordinator
    -- every one of its targeted searches goes through. It builds one private event
    -- frame, registers the completion event for THIS realm's auction generation on it
    -- and joins two fan-outs; on the flavor that carries neither Scanner.lua nor
    -- OwnedAuctions.lua it also takes AUCTION_HOUSE_CLOSED, which nothing else holds
    -- there. Behind step() for the reason every other seam is — the function is absent
    -- on a build whose lane failed to load, and a raise here would abandon the
    -- identity latch and the deferred heal below.
    step(self, "ah cancel", self.InitAHCancel)            -- AHCancel.lua
    -- The deferred confirmation from buyer invoices (AHBuy.lua, spec 04 §9.5a), on
    -- every flavor. It builds ONE private event frame for MAIL_INBOX_UPDATE and
    -- reads nothing until a guided purchase is actually outstanding.
    --
    -- ITS OWN ARM, AND DELIBERATELY NOT IN WireVersionGatedCollectors. The legacy
    -- auction house publishes no success event, so a buyer invoice arriving hours
    -- later is the ONLY real confirmation those purchases ever get — and the two
    -- lanes it feeds are `tasks` (the result receipt) and `ledger` (the money row),
    -- neither of which is `characters`. Wiring it beside InitMail would mean a
    -- player who granted receipts and ledger and declined character collection got
    -- no reader, no matcher and no confirmation for any legacy purchase: one
    -- consent lane gated on another's grant, which ADR 0022 D5 forbids. Recording
    -- re-asks each lane's own consent at record time, as every other path does.
    --
    -- Through wireOnce like the collectors rather than bare step(), so a repair
    -- pass cannot build a second frame for the same session.
    wireOnce(self, "ah buy invoices", "ah buy invoices", self.InitAHBuyInvoices)
    -- The ledger's mail-invoice observer (Mail.lua), on its own arm for the same
    -- reason: sale and purchase invoices feed the `ledger` lane, and wiring the
    -- observer beside InitMail gated that lane on the characters/local-gold grant, so
    -- a ledger-only consent lost every sale invoice (ADR 0022 D5). It owns its own
    -- event frame. A build whose Mail.lua does not publish it passes a nil, which
    -- step() skips.
    wireOnce(self, "mail invoices", "mail invoices", self.InitMailInvoices)
    -- The craft family's write half (CraftAdapter.lua), on every flavor. It
    -- registers the family with the adapter registry and does nothing else: the
    -- observation frame and the shared protection listener are armed on the first
    -- question a player's own click asks, so a session that never opens the crafting
    -- section pays for neither, and the confirm button belongs to the crafting pane.
    -- Behind step() for the reason every other seam is.
    step(self, "craft adapter", self.InitCraftAdapter)    -- CraftAdapter.lua
    -- Peer prices (PeerPrices.lua, live lanes § 3): the addon-message prefix, the
    -- message and auction-house listeners and the scan snapshot listener, on every
    -- flavor that scans. Inert on Retail and on a client without addon messages.
    step(self, "peer prices", self.InitPeerLane)          -- PeerPrices.lua
    -- The live-slot lane (LiveSlots.lua), on every flavor and AFTER the price settle
    -- above: it counts the login as the session's first consumption and drops what the
    -- login file landed from the live arrivals. It joins the auction-house fan-out only
    -- where the desktop app offers the slots, at priority 38, ahead of the dock's paint.
    step(self, "live slots", self.InitLiveSlots)          -- LiveSlots.lua
    -- The logout safety net again (SavedVarsBudget.lua), because OnInitialize does not
    -- run again and an AceAddon :Disable() drops the addon's event registrations; the
    -- fan-out dedupes the listener and re-registers the event. Then what the net did at
    -- the LAST logout, said once: a login is the first moment anybody can read it,
    -- since a print made at logout lands in a UI that is tearing down.
    step(self, "saved data budget", self.InitSavedVarsBudget)  -- SavedVarsBudget.lua
    step(self, "saved data report", self.ReportSavedVarsBudget)
    -- LAST, and in this order for one reason each.
    --
    -- The latch arms the repair: before it, the gates a repair would re-run had not
    -- been reached yet.
    --
    -- The faction watch then runs unconditionally, because OnInitialize does NOT run
    -- again and an AceAddon :Disable() unregisters what it registered — so this is
    -- the only thing that gets the watch back across an enable cycle, which the
    -- OnInitialize-only registration never did. Idempotent (AceEvent holds one
    -- callback per event per addon), so an ordinary login pays one predicate and one
    -- replaced registration.
    --
    -- And the deferred edge is consumed, which is the whole reason `OnIdentitySettled`
    -- remembers rather than drops. A client that answered anywhere between
    -- OnInitialize's gate and this line announced itself to a disarmed repair, and
    -- there is no second announcement to wait for: the memo banks the reading once.
    -- Nothing above rescues the registry row in that window — RecordRealm's other
    -- three callers have all fired by now — so the repair runs here. It costs
    -- NOTHING on a healthy login, where no edge was ever announced.
    identityWiringReady = true
    step(self, "faction watch", self.WireNeutralFactionWatch)
    -- The WoW Forever ruleset watch (ResetRulesetIdentity above), re-registered here for
    -- the reason the faction watch is: a :Disable() drops it, and OnInitialize does not
    -- run again.
    step(self, "ruleset watch", self.WireRulesetWatch)
    if identityHealPending then
        identityHealPending = false
        self:OnIdentitySettled()
    end
    -- And the ruleset reading's own edge, held for the same reason: a Forever reading
    -- that could not answer when this function's first steps asked, and answered
    -- before its last, re-runs them now (OnRulesetReadable).
    if rulesetReadablePending then
        rulesetReadablePending = false
        self:ResetRulesetIdentity()
    end
end

-- Coarse relative age for the status line's last-scan segment. A scan is only
-- observable after a SavedVariables flush plus an upload plus a server write, so
-- the one thing the player can check locally is whether anything was ever stored.
--
-- A METHOD rather than the file-local it used to be: the auction-house tab
-- (AuctionTab.lua) renders the same segment, and a hardened formatter that gets
-- duplicated is how two surfaces come to disagree about the same stamp. Both
-- callers go through this one, so the "never"/"unknown"/"just now" ladder and its
-- defences below can only ever be corrected in one place.
function BBB:ScanAgeText(at)
    if at == nil then return BBB.LocaleLabel("STATUS_AGE_NEVER", "never") end
    -- The value comes straight off disk. A hand-edited or partially recovered
    -- SavedVariables can carry a non-numeric or nonsense scannedAt, and arithmetic
    -- on it throws out of the slash handler — which AceConsole does NOT wrap, so
    -- /bbb status would print nothing at all, on exactly the client that needs
    -- diagnosing. A future stamp (a copied or clock-skewed file) is nonsense in the
    -- other direction and used to render as "just now".
    --
    -- NaN is tested BY NAME, and it is the one corrupt reading the rest of this
    -- ladder cannot catch: every comparison against a NaN is false, so `<= 0` lets
    -- it through, the future-stamp rung below lets it through, all three elapsed
    -- rungs fall past it, and it reaches `%d` — which does not refuse it. Lua 5.1's
    -- `%d` is a plain C cast of a double to a 64-bit integer, and that cast is
    -- ISA-dependent for a NaN: "0d ago" where the client runs on Apple Silicon,
    -- "-9223372036854775808d ago" on x86-64, which is most installs. Neither is
    -- "unknown", and the first is the worse of the two precisely because it reads
    -- like a real answer. Every other reader of a disk value in this addon spells the
    -- test (shareCount below, /bbb status's own capture-age loop, PrintBmahStatus,
    -- Bridge:FormatMoney, Constants' usableClock); this ladder, which four surfaces
    -- render off raw cells — `/bbb characters` hands it a stored capturedAt, the
    -- item tooltip a desktop-written observation instant (falling back to that
    -- chunk's downloadTime) — was the one that did not.
    at = tonumber(at)
    if not at or at ~= at or at <= 0 then
        return BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
    end
    local now = self:ServerNow()
    if not now then return BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown") end
    local delta = now - at
    if delta < 0 then return BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown") end
    -- The rungs themselves are the shared age form (Constants.lua `BBB.AgeAgoText`):
    -- "just now", then the largest whole unit in the client's own letters, "3 h ago".
    -- One form for this line, the tooltip and every menu's source-and-age chip.
    return BBB.AgeAgoText(delta) or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
end

-- THE NEXT INSTANT `ScanAgeText(at)` READS DIFFERENTLY, or nil when it never will
-- (an absent or unreadable stamp, or no clock). Beside the ladder so the rungs are
-- written once: a surface that is filled once and refilled only when its words
-- change (Tooltip.lua's pinned item window) wakes on the rung that changes them —
-- the next minute under an hour, the next whole hour under a day, the next day
-- beyond — rather than every minute to find out. A future stamp reads "unknown"
-- until it arrives. Always after the clock it read, so a wake is never due at once.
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

-- Reload the UI, which is the ONLY way an addon can make WoW flush
-- SavedVariables on demand (the client writes them on /reload, logout and quit,
-- never live). Feature-detected, because this addon assumes nothing about which
-- Classic flavor it is on: `C_UI.Reload` arrived in 7.2.5 and every supported
-- client runs a 9.x+ engine, but `ReloadUI` is the older name and is the one
-- guaranteed present, so it is the fallback rather than the preference. Both are
-- pcall'd: a raise here would come out of an unwrapped slash handler or a button
-- OnClick and take the whole surface with it.
local function reloadUi()
    local c = _G.C_UI
    if type(c) == "table" and type(c.Reload) == "function" then return (pcall(c.Reload)) end
    if type(_G.ReloadUI) == "function" then return (pcall(_G.ReloadUI)) end
    return false
end

-- The player asking, explicitly, for their collected data to be written to disk
-- now. Shared by `/bbb sync` and the auction-house tab's Sync now button.
--
-- BOTH callers reach this from INSIDE a hardware-event call stack — a chat Enter
-- keypress dispatched synchronously through SlashCmdList, or a mouse click — and
-- that is load-bearing: C_UI.Reload/ReloadUI are RESTRICTED APIs that require a
-- hardware event, and a restricted call outside that window fails SILENTLY rather
-- than raising. So this function must never be deferred: no C_Timer wrapper, no
-- "reloading in 3…" countdown, no confirmation dialog that performs the reload
-- from anything but its own button's OnClick. A deferred version of this looks
-- correct, tests fine off-client, and does nothing at all in game.
--
-- Nothing here is ever automatic. There is no "we noticed unsaved data" prompt
-- and no timer; the player asks or nothing happens.
function BBB:RequestSync()
    -- A reload in combat is hostile even though the hardware-event rule permits
    -- it. Refuse with the reason, in the style every other refusal in this addon
    -- uses. Feature-detected by TYPE and pcall'd, like every other client probe on
    -- an unwrapped /bbb path: a truthiness probe raised out of this handler when
    -- another addon had assigned a table over the global. A raise reads as the
    -- ABSENT arm does — proceed — because the refusal below names combat as its
    -- reason, and a client that cannot answer the question has not said "in combat".
    local combatApi = _G.InCombatLockdown
    local okCombat, inCombat = false, nil
    if type(combatApi) == "function" then okCombat, inCombat = pcall(combatApi) end
    if okCombat and inCombat then
        self:Print(BBB.LocaleLabel("CMD_SYNC_COMBAT",
            "Not while you're in combat. Try again after the fight."))
        return
    end
    -- BEFORE the call, never after: a successful reload never returns, so a
    -- message emitted afterwards is a message the player never sees.
    --
    -- Deliberately NOT refused while a scan is running. A crawl's un-banked rows
    -- are lost to a reload, but every sweep that finished has already been written
    -- through StoreExport, and refusing the player's explicit save command to
    -- protect a partial sweep is the wrong trade.
    local announcement = BBB.LocaleLabel("CMD_SYNC_SAVING",
        "Saving your collected data now. The UI will reload.")
    -- NAME WHAT THE RELOAD COSTS, when it costs anything. The non-refusal above is
    -- deliberate and correct, but the announcement said only that a save was
    -- happening — so a player who syncs mid-crawl loses the un-banked rows with no
    -- warning at all, and the sweep simply vanishes. Feature-detected and pcall'd for
    -- the reason /bbb status's copy of this read is: GetScanProgress ships with
    -- Scanner.lua, which only the scan-capable TOCs list, and a throw here would cost
    -- the announcement itself — which must be printed BEFORE the reload, because a
    -- successful reload never returns.
    if self.GetScanProgress then
        local ok, progress = pcall(self.GetScanProgress, self)
        if ok and type(progress) == "table" and progress.running then
            announcement = announcement .. BBB.LocaleLabel("CMD_SYNC_MID_SCAN",
                " The scan in progress loses whatever it has not banked yet.")
        end
    end
    self:Print(announcement)
    if not reloadUi() then
        self:Print(BBB.LocaleLabel("CMD_SYNC_NO_RELOAD",
            "The game could not reload the UI. Type /reload, or log out, to save."))
    end
end

-- The one closed axis worth naming, or nil when nothing is blocking collection.
--
-- A METHOD rather than an inline chain inside /bbb status, because the
-- auction-house panel (AuctionTab.lua) has to answer the identical question and
-- two hand-maintained copies of a five-rung ladder is how a player comes to read
-- "sharing is off" on a tab while the slash command says the uploads are fine.
-- The rung ORDER is the substance here and it is deliberate throughout:
--
-- The data key /bbb status prints renders GetRegionKey, which keeps a display "US"
-- fallback, while every collection lane keys off the fail-closed
-- GetUploadRegionKey. When those disagree the printed key authorizes nothing, so
-- name the cause rather than showing a healthy-looking key over a client that
-- captures nothing. Region first: on an unresolved region the game version is not
-- what is wrong, so the rungs are alternatives, not additions.
-- Whether this client is a WoW Forever hardcore character (Constants.lua
-- `IsForeverHardcore`): every lane is shut for it because the wire has no Forever
-- hardcore market, and the surfaces below say that instead of blaming the region or
-- listing WoW Forever among the served realms to a player standing on one.
local function foreverHardcore(self)
    if type(self.IsForeverHardcore) ~= "function" then return false end
    local ok, hardcore = pcall(self.IsForeverHardcore, self)
    return ok and hardcore == true
end

-- Whether this client is WoW Forever and cannot read its own ruleset (Constants.lua
-- `ForeverRulesetUnreadable`). Under the strict rule (`FOREVER_RULESET_FAIL_CLOSED`)
-- every lane closes through the same nil upload region an unresolved region id produces,
-- and the two need different words: this one is not a region the player is in, it is a
-- ruleset the addon will not guess at, because a Hardcore character keyed as normal
-- Forever would write into the normal market. With the rule off, the default until the
-- Hardcore release, this answers false and the rungs below stay silent.
local function foreverRulesetUnreadable(self)
    if type(self.ForeverRulesetUnreadable) ~= "function" then return false end
    local ok, unreadable = pcall(self.ForeverRulesetUnreadable, self)
    return ok and unreadable == true
end

-- The sentence a closed price lane gets, shared by the /bbb status segment and the
-- two closed display commands so they cannot disagree about one client.
local function noPriceLaneText(self)
    if foreverHardcore(self) then
        return BBB.LocaleLabel("CMD_STATUS_PRICES_FOREVER_HARDCORE",
            "in-game prices: WoW Forever hardcore realms have no price pool yet")
    end
    if foreverRulesetUnreadable(self) then
        return BBB.LocaleLabel("CMD_STATUS_PRICES_FOREVER_RULESET_UNREADABLE",
            "in-game prices: this WoW Forever ruleset could not be read")
    end
    return BBB.LocaleLabel("CMD_STATUS_PRICES_NO_LANE",
        "in-game prices: delivered on supported Retail, TBC,"
        .. " MoP Classic, SoD and WoW Forever realms")
end

-- What stands in front of ONE price display: "unreadable" when its saved preference
-- cannot be read (ProfileTable answered nil, and the surface fails closed on exactly
-- that), "hidden" when the player's own switch is off, nil when the line draws.
local function priceDisplayState(preference)
    if not preference then return "unreadable" end
    if not preference.enabled then return "hidden" end
    return nil
end

-- The one qualifier `/bbb status` appends to its price segment for the two price
-- displays the player's own preferences govern — the tooltip line and the bag line
-- (Bags.lua, owner directive 2026-08-20) — or nil when both of them draw.
--
-- IT NAMES WHICHEVER DISPLAY IS DARK, the tooltip line, the bag line or both (owner
-- decision 2026-09-23, issue #360 item 1). It named the tooltip alone, so a player who
-- switched `/bbb bags` off and forgot got no reminder from the one diagnostic they paste
-- into a bug report, while the tooltip half of the same question was answered.
--
-- NINE STATES, EIGHT SENTENCES, each a whole clause rather than parts a caller
-- assembles, because a translator needs the whole clause (the reason CMD_TOOLTIP_ON
-- and CMD_TOOLTIP_OFF are two keys). An unreadable preference is named before a
-- hidden one, the ladder's own falling order: it is corruption no command can clear
-- (`/bbb tooltip` and `/bbb bags` refuse on it), so it never carries a command, while
-- a hidden line carries the one that turns it back on. The two mixed states name both
-- displays in the compact form, because the full "this installation's …" subject
-- twice over would not fit the row.
--
-- ONE ROW'S WIDTH: the price segment has a `/bbb status` row of its own, and every
-- rung is held to that row's 150 characters with market sharing off and on alike
-- (test_core's `every_display_rung_of_the_price_qualifier_fits_the_rows_budget`).
local function priceDisplaysDarkText(tooltipPref, bagsPref)
    local tooltip, bags = priceDisplayState(tooltipPref), priceDisplayState(bagsPref)
    if tooltip == "unreadable" then
        if bags == "unreadable" then
            return BBB.LocaleLabel("CMD_STATUS_PRICES_BOTH_UNREADABLE",
                " — this installation's tooltip and bag preferences are unreadable")
        elseif bags == "hidden" then
            return BBB.LocaleLabel("CMD_STATUS_PRICES_UNREADABLE_BAGS_HIDDEN",
                " — tooltip preference unreadable, bag value line hidden — /bbb bags")
        end
        return BBB.LocaleLabel("CMD_STATUS_PRICES_UNREADABLE",
            " — this installation's tooltip preference is unreadable")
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
            " — this installation's bag preference is unreadable")
    elseif bags == "hidden" then
        return BBB.LocaleLabel("CMD_STATUS_PRICES_BAGS_HIDDEN",
            " — the bag value line is hidden — /bbb bags")
    end
    return nil
end

-- A SECOND RETURN names the rung, for a surface that has to know which closed axis
-- the sentence is about without matching its words (AuctionTab.lua's idle band, which
-- does not repeat a cause the verdict above it already states): "ruleset",
-- "test_client", "no_region", "policy_unwritten", "sharing_off", "forever_hardcore" or
-- "unsupported". Additive: every caller that takes one value reads exactly what it did.
function BBB:CollectionStatusText()
    local uploadRegion = self:GetUploadRegionKey()
    if not uploadRegion and foreverRulesetUnreadable(self) then
        -- The same nil as the region rung below, from a different cause: on WoW
        -- Forever, under the strict rule (`FOREVER_RULESET_FAIL_CLOSED`), an unreadable
        -- ruleset closes every lane rather than key a Hardcore character as normal
        -- Forever (Constants.lua `foreverRulesetPrefix`). Named here so the one
        -- refusal that is working as intended does not read as a region bug — and
        -- AHEAD of the test-client rung, because the Forever beta is a public-test
        -- client that captures (Constants.lua `uploadRegionKey`'s carve-out), so on
        -- the one client that is the whole Forever population today that rung would
        -- name a refusal that is not the one happening.
        return BBB.LocaleLabel("STATUS_COLLECTION_FOREVER_RULESET_UNREADABLE",
            "WoW Forever ruleset unreadable: no capture"), "ruleset"
    end
    if self:IsPublicTestClient() and not uploadRegion then
        -- A PTR/beta client closes every lane through the same nil the region
        -- branch reports, so it needs its own wording or the one refusal that is
        -- WORKING AS INTENDED reads as a region bug on a live install.
        --
        -- CONDITIONED ON THE REFUSAL, not on the client, and that is the correction:
        -- the WoW Forever beta is a public-test client that DOES capture
        -- (Constants.uploadRegionKey's named carve-out — the product has no live
        -- client to be confused with until 2026-11-04). Reading the flag alone printed
        -- "test client — no capture" over an install whose scan was uploading, which
        -- is the worse of the two errors: a player who has seen this line be wrong
        -- once cannot use it to diagnose the time it is right. Every client the rung
        -- ever named is unaffected — a refused public-test client resolves no upload
        -- region, so the conjunction only ever declines for the one that is NOT
        -- refused.
        return BBB.LocaleLabel("STATUS_COLLECTION_TEST_CLIENT", "Test client: no capture"),
            "test_client"
    end
    if not uploadRegion then
        return BBB.LocaleLabel("STATUS_COLLECTION_NO_REGION",
            "Region unresolved: no capture"), "no_region"
    end
    -- Consent is the axis most often closed — collection needs the desktop app to
    -- write AppData.lua AND the player to /reload — and it was the one axis status
    -- could not report, so a client collecting nothing printed a line that read
    -- entirely healthy. Same sentence /bbb scan and /bbb bmah print.
    --
    -- Checked BEFORE capability, which is the correction: capability only ever
    -- describes the UPLOAD lanes, and the flavors it closes — plain Era,
    -- Hardcore — are exactly the ones whose operative lane is the
    -- flavor-agnostic local gold capture (Bridge:LocalGoldCaptureAllowed needs only
    -- a resolvable region, checked above). So "no lane at all" was never true
    -- there, and blaming the game version pointed a player at the one thing they
    -- cannot change while the thing they can — the desktop consent flow — went
    -- unmentioned. With something consented, the capability wording below is still
    -- the honest answer about uploads.
    if not (self:MarketCollectionConsented() or self:CharacterCollectionAllowed()
        or self:LocalGoldCaptureAllowed()) then
        -- WHICH closed state first, the discriminator ScanStatusText's rung 3 asks: an
        -- AppData.lua carrying no policy at all (an addon manager's clean copy, or the
        -- packaged file on an install the app has not synced yet) closes every axis
        -- while the app may well be signed in and collecting, so "sign in" would be
        -- advice the player cannot act on. The auction panel rendered that verdict
        -- above a band naming the wait, one panel giving two causes for one state.
        --
        -- AN INSTALL NO HELPER HAS EVER WRITTEN TO IS NOT WAITING FOR ONE (Bridge.lua
        -- `IsStandalone`, owner 2026-09-29): it runs on its own, its sweeps price its
        -- own tooltips, and nothing it records is shared — so nothing here is CLOSED,
        -- and the verdict is the green StandaloneStatusText the callers render in place
        -- of "collection is on". Ahead of the wait below because that sentence is for
        -- the install the app HAS written to (a hand-replaced AppData.lua over its
        -- floor), which keeps it.
        if self:IsStandalone() then return nil end
        if self:CollectionPolicyUnwritten() then
            return BBB.LocaleLabel("STATUS_POLICY_UNWRITTEN",
                "The desktop app has not written its settings to this install yet (an addon manager"
                .. " may have replaced AppData.lua); /reload after the desktop app's next sync"),
                "policy_unwritten"
        end
        -- Deliberately SHORTER than the scan lane's own STATUS_SCAN_SHARING_OFF, and
        -- deliberately not about auction scans: that sentence answers for one lane, this
        -- one answers for all three collection axes at once. Two questions. Both name
        -- the one step that exists: the market lane has no switch since helper 1.21.0,
        -- and it is closed while the app is signed out or not linked AND while a
        -- signed-in app holds its one-time Continue / Sign out screen. Both write the
        -- same explicit false, so the sentence is the one true of both: open the app
        -- and follow its prompts (never "sign in", which the second already has).
        return BBB.LocaleLabel("STATUS_COLLECTION_SHARING_OFF",
            "Collection is off; open the BootyBayBroker desktop"
                .. " app and follow its prompts, then /reload"),
            "sharing_off"
    end
    if foreverHardcore(self) then
        -- Neither the version (WoW Forever uploads) nor the region (US/EU) is the
        -- closed axis: the Hardcore ruleset has no market on the wire.
        return BBB.LocaleLabel("STATUS_COLLECTION_FOREVER_HARDCORE",
            "Uploads: WoW Forever hardcore realms have no market yet"), "forever_hardcore"
    end
    if not (self:IsScanUploadSupported() or self:IsCharacterUploadSupported()) then
        -- Every client a shipped manifest loads uploads on SOME key (plain Era and
        -- Hardcore through Season of Discovery's `SoD-` prefix), so what closes a CN
        -- Retail client or a plain-Era realm is the pair of where it plays and what it
        -- runs. Worded as the scan lane's own STATUS_SCAN_UNSUPPORTED ("this game
        -- version or region"), which the auction panel renders under this verdict:
        -- "this realm's region" read as false to a plain-Era player on a US realm. The
        -- band keeps its own sentence about the greyed Scan now, now naming the same cause.
        return BBB.LocaleLabel("STATUS_COLLECTION_REGION_UNSUPPORTED",
            "Uploads: not available for this game version or region"), "unsupported"
    end
    return nil
end

-- The GREEN verdict of an install running without the desktop app, or nil on every
-- other install. CollectionStatusText answers nil there — nothing is closed — and the
-- two surfaces that render its green arm (/bbb status and the auction panel's verdict)
-- show this sentence in place of "collection is on", which would claim a collection
-- that does not happen.
--
-- ONE SENTENCE PER WHAT THE CLIENT CAN DO, and each names only what is true of it:
--   * a client whose sweep prices it (the scan lanes' own capability): its prices come
--     from its own scans, and nothing is shared;
--   * Retail, which is never scanned (the Classic-only scan path): nothing is shared,
--     and its prices arrive only through the desktop app;
--   * anything else (plain Era, Hardcore, a region with no lane): nothing is shared,
--     and no claim about prices this client has no source for. Both callers let it
--     stand over their shut-scan-lane mirror on such a client (the lane is the game
--     version's, shut for good), and the panel's band keeps the lane's own cause.
-- No sentence says where a player's data would go or sends them to build anything on
-- the website (owner 2026-09-25); naming the desktop app as the source of Retail's
-- delivered prices rides the precedent of AH_TAB_APP_SOURCE, the panel's pointer at
-- the app.
function BBB:StandaloneStatusText()
    if not (self.IsStandalone and self:IsStandalone()) then return nil end
    if self:GetGameVersion() == "retail" then
        return BBB.LocaleLabel("STATUS_STANDALONE_RETAIL",
            "Running without the desktop app: nothing is shared, and"
            .. " Retail prices arrive only through the desktop app")
    end
    if self:IsScanUploadSupported() then
        return BBB.LocaleLabel("STATUS_STANDALONE",
            "Running without the desktop app: prices come from"
            .. " your own scans, and nothing is shared")
    end
    return BBB.LocaleLabel("STATUS_STANDALONE_NO_SCAN",
        "Running without the desktop app: nothing is shared")
end

-- The characters-tracked cell, as one string both surfaces render. The SEVENTH
-- promotion, and the one whose two hand-written copies had already produced two
-- different answers to one question: the auction panel type-guards the table and
-- says "characters tracked: unknown", while /bbb characters does `or {}` and says
-- "characters tracked: 0" for the identical state.
--
-- UNKNOWN is the answer that survives, and the choice matters. "0" asserts a fact —
-- that nothing has been captured — which an unreadable ledger does not support: a db
-- that has not been created yet, or a global section a partially recovered
-- SavedVariables left as a scalar, is a read this surface FAILED. Saying "0" there
-- sends a player hunting for a capture bug that does not exist, while "unknown" says
-- the one true thing and costs nothing.
--
-- The QUALIFIER is what the panel had no line for at all. With market consent
-- granted and character consent withheld, CollectionStatusText returns nil — the
-- verdict above this cell is GREEN — and "characters tracked: 0" then stood for the
-- life of the install with nothing anywhere naming the axis that was closed. It keys
-- on the AXIS and not on the count: a revocation leaves the old rows behind, and an
-- unqualified count over a closed lane is the worse of the two lies, because it
-- reads as live. Both tiers are checked, since local gold capture is a real open
-- lane on every flavor and not a lesser form of nothing.
--
-- The qualifier is NOT appended to the unknown form. That read has already said the
-- honest thing; naming a consent as its cause would be a claim this surface has no
-- evidence for.
--
-- The read is pcall'd and not merely feature-detected, because `db.global` is
-- itself one of the cells a hand-edited or partially recovered SavedVariables can
-- leave as a scalar — and AceDB throws while that cell is being EVALUATED, inside
-- dbmt.__index -> copyDefaults, which is why OnInitialize runs its own read through
-- step() and why the `type` guard inside Bridge:GlobalTable arrives one call too
-- late to help. Two surfaces render this cell from handlers with different
-- protection — the auction panel pcalls it, while /bbb characters calls it bare
-- from the slash handler AceConsole does not wrap — so the guard belongs here,
-- once, rather than at each call site. The failed read then takes the UNKNOWN rung
-- the next line already ships for a db that is not there yet.
--
-- /bbb status is NOT one of the two, and this used to name it as the third. That
-- command renders the COUNT alone, off this cell's own two locale keys and under
-- its own pcall (see the capture-ledger block in OnSlashCommand, which argues why
-- it takes the number without the gold balance or the consent qualifier). Listing
-- it here read as a call that does not exist, which is the harder kind of comment
-- to disprove: both surfaces render the same words, so the page looks right.
function BBB:CharacterSummaryText()
    local chars
    if self.GlobalTable then
        local ok, section = pcall(self.GlobalTable, self, "characters")
        if ok then chars = section end
    end
    if type(chars) ~= "table" then
        return BBB.LocaleLabel("STATUS_CHARACTERS_UNKNOWN", "characters tracked: unknown")
    end
    local n = 0
    for _ in pairs(chars) do n = n + 1 end
    local line = BBB.FormatLabel("STATUS_CHARACTERS_TRACKED", "characters tracked: %d", n)
    local key = self.GetCharacterKey and self:GetCharacterKey()
    local me = key and type(chars[key]) == "table" and chars[key] or nil
    if me then
        -- FormatMoney is TOTAL over whatever disk hands it (Bridge.lua) and answers
        -- nil for a string, a table, NaN or a finite absurdity like 1e300 — which
        -- would otherwise render as "9223372036854775807g 0s 0c" and read like a
        -- real balance — rather than throwing or rendering junk.
        local gold = (self.FormatMoney and self:FormatMoney(me.gold)) or "—"
        line = line .. BBB.FormatLabel("STATUS_CHARACTERS_GOLD", " · this character: %s", gold)
    end
    if not (self:CharacterCollectionAllowed() or self:LocalGoldCaptureAllowed()) then
        -- WHICH axis is closed, on the ladder /bbb characters already climbs
        -- (Collectors.lua): the folded predicates above mix consent with capability,
        -- so they cannot say which one to name.
        --
        -- No policy has landed at all: the verdict names that wait, and "character
        -- sync is off in the desktop app" would be a claim about a setting this install
        -- has not been told.
        if self:CollectionPolicyUnwritten() then return line end
        local region = self:GetUploadRegionKey()
        if not region then
            -- An unresolved region closes every lane through the REGION, and the
            -- verdict above this cell names that; a consent claim here would name the
            -- wrong axis, and a granted one as off.
            return line
        end
        if not self:IsCharacterUploadSupported(region) then
            -- No character upload on this version or region (plain Era, a CN
            -- realm): the lane that runs here is local gold capture, so that is
            -- the switch to name — never an upload consent that opens nothing.
            return line .. BBB.LocaleLabel("STATUS_CHARACTERS_LOCAL_GOLD_OFF",
                " · local gold capture is off in the desktop app")
        end
        if self:CharacterCollectionConsented() then return line end
        -- "character sync is off" is the token /bbb characters already prints for
        -- this state (Collectors.lua); a reworded qualifier here would put the two
        -- surfaces back where the promotion found them.
        line = line .. BBB.LocaleLabel("STATUS_CHARACTERS_CLOSED",
            " · character sync is off in the desktop app")
    end
    return line
end

-- The automatic crawl's switch, as the one sentence every surface that reports it
-- renders. THREE spellings shipped before this: the auction panel's
-- "automatic auction scanning: on", /bbb autoscan's colon-less confirmation, and the
-- help row's "turn automatic auction scanning off or on" — one state, three
-- vocabularies, and /bbb status could not report it at all, so the only way to read
-- the switch was to type the toggle twice, i.e. to change it in order to observe it.
--
-- The COLON form, because this is the status spelling: the toggle's own line is a
-- confirmation of a change and says more than the state.
--
-- Deliberately reading AH_TAB_AUTOSCAN_ON/OFF rather than a new STATUS_ pair
-- carrying the same two values. The sentence's settled home is the locale table
-- under those names; a twin key would be exactly the two-copy problem this
-- promotion exists to delete, one layer further down.
--
-- Takes the state rather than reading the profile, because the caller has already
-- had to do the guarded read: a truthy non-table `scanner` survives AceDB's
-- copyDefaults and indexing it throws, and a client that cannot read the preference
-- must render NO line rather than assert one — which is a decision only the caller
-- can make. Falsy is off.
function BBB:AutoscanStateText(enabled)
    if enabled then
        return BBB.LocaleLabel("AH_TAB_AUTOSCAN_ON", "automatic auction scanning: on")
    end
    return BBB.LocaleLabel("AH_TAB_AUTOSCAN_OFF", "automatic auction scanning: off")
end

-- The scan lane's own closed axis, or nil when a scan can really run on this client.
-- The SIXTH ladder promoted onto BBB, and the one that answers a question
-- CollectionStatusText structurally cannot.
--
-- CollectionStatusText is about three OR'd axes (market, character, local gold), so
-- ANY granted axis clears it — and on a client with character consent granted and
-- market consent revoked it returns nil, which the auction-house panel renders as a
-- GREEN "collection is on for this realm" over a panel that scans nothing. The one
-- line that would have contradicted it, the last-saved-scan cell, is dropped by the
-- same consent gate. Two more routes reach the identical shape: a realm that answers
-- AUCTION_HOUSE_SCRIPT_DEPRECATED mid-session, and a plain Era or Hardcore client
-- with no scan pool at all.
--
-- PRECEDENCE, and it is the substance of this function, in falling order of what the
-- player can do about it:
--
--   1. No auction house to read. This addon version speaks only the legacy API, so
--      on a modern-auction-house realm nothing below matters: naming a consent or a
--      preference there points the player at something they can change to no effect.
--      Feature-detected, because Scanner.lua does not load on Retail and
--      this method answers on every flavor.
--   2. No lane for this game version or region. The refusal /bbb scan already
--      prints, now sayable by a surface with no button on it.
--   3. Market sharing off. The axis the player CAN clear, and the one they cannot
--      see from in game at all — it lives in the desktop app plus a /reload.
--   4. The automatic crawl switched off. Last because it is the only rung the
--      player set deliberately, and reachable only where they actually have the
--      command: /bbb autoscan is gated on IsScanUploadSupported, which rung 2 has
--      already cleared by the time execution arrives here.
--
-- The rungs are ALTERNATIVES, not additions: one sentence, the operative one.
function BBB:ScanStatusText()
    -- Feature-detected AND pcall'd, the shape every other cross-file consumer of
    -- this predicate uses (Collectors.lua's modern-AH cue, AuctionTab's scanLaneShut
    -- through its own wrapper). The panel calls this ladder under a pcall of its
    -- own, but /bbb status calls it from the slash handler AceConsole does not wrap —
    -- so a raise inside a Scanner predicate would cost the player the whole
    -- diagnostic on precisely the client that most needs to print one.
    if self.IsAuctionHouseScannable then
        local ok, scannable = pcall(self.IsAuctionHouseScannable, self)
        if ok and not scannable then return self:NotScannableText() end
    end
    if not self:IsScanUploadSupported() then
        return BBB.LocaleLabel("STATUS_SCAN_UNSUPPORTED",
            "Auction scan sharing is not available for this game version or region")
    end
    -- NOT on a standalone install (Bridge.lua `IsStandalone`): with no helper ever
    -- written here the lane is open for the player's own prices (`ScanSweepAllowed`),
    -- so consent is no closed axis there and the ladder goes on to the preference.
    if not self:MarketCollectionConsented() and not self:IsStandalone() then
        -- WHICH closed state, because the two need opposite actions from the player.
        -- "Sharing is off" is advice to go and turn it on; when a third-party addon
        -- manager has replaced AppData.lua with the packaged placeholder, sharing is
        -- already ON in the app and that advice is simply FALSE — the player enables
        -- what is enabled, sees nothing change, and reports a bug. The helper repairs
        -- the file on its next cycle and the player then needs a /reload, so the
        -- honest sentence names the wait rather than an action that does nothing.
        -- Bridge:CollectionPolicyUnwritten carries the discriminator.
        if self:CollectionPolicyUnwritten() then
            return BBB.LocaleLabel("STATUS_POLICY_UNWRITTEN",
                "The desktop app has not written its settings to this install yet (an addon manager"
                .. " may have replaced AppData.lua); /reload after the desktop app's next sync")
        end
        return BBB.LocaleLabel("STATUS_SCAN_SHARING_OFF",
            "Auction scans are not collected; open the BootyBayBroker"
            .. " desktop app and follow its prompts, then /reload")
    end
    -- The same corrupt-scalar guard every other reader of this cell carries. An
    -- unreadable preference is SILENCE and not a rung: capability and consent have
    -- both cleared by here, so a manual /bbb scan genuinely still runs, and claiming
    -- a closed axis over a cell we could not read would be the lie.
    --
    -- Through ProfileTable for the SECTION-level half of the same corruption — but
    -- as the SPELLING RULE, not as a second hole plugged. Unlike the handler's own
    -- read and the closed-subcommand ladder's, THIS rung cannot be reached from the
    -- unwrapped slash handler at all: /bbb status calls this ladder only when the
    -- lane is shut, and every cause of that (no scannable auction house, no upload
    -- lane, no market consent) returns at rung 1, 2 or 3 above. The only caller that
    -- reaches here is the auction panel, which pcalls and type-guards the result
    -- itself. Reverting this one line leaves the whole suite green, and that is a
    -- statement about reachability rather than about coverage — so it earns its place
    -- as one rule with one spelling, and is worth nothing more than that.
    local scanner = self.ProfileTable and self:ProfileTable("scanner")
    if scanner and not scanner.enabled then
        return self:AutoscanStateText(false)
    end
    return nil
end

-- A counter this rule is willing to measure with: whole, non-negative, and small
-- enough to be a real auction house. NaN fails `v == v`; an infinity and an
-- absurdity fail the bounds. All three are corrupted reads rather than readings,
-- and a percentage built from one renders exactly as truthfully as a real one.
-- AuctionTab.lua keeps its own `count` for the same reason with a different job —
-- it decides which COUNT SEGMENTS may be printed — and both read THIS ceiling, so
-- the two rules cannot drift into the panel printing "1,218 of 2,900" beside a
-- percentage /bbb status refuses. Published on BBB (not a file local) for exactly
-- that reason; overridable the way the scanner's own knobs are.
BBB.SCAN_SHARE_MAX_COUNT = BBB.SCAN_SHARE_MAX_COUNT or 1e9
local function shareCount(v)
    v = tonumber(v)
    local cap = BBB.StoredBound(BBB.SCAN_SHARE_MAX_COUNT, 1e9)
    if not v or v ~= v or v < 0 or v > cap then return nil end
    return math.floor(v)
end

-- The share of a sweep in flight, as a whole percent 0..100, or nil when no
-- honest percentage exists. Display only: the numbers are Scanner.lua's
-- (GetScanProgress); the decision about whether they may be SPOKEN as a
-- percentage is this one's.
--
-- A METHOD, and the third formatter promoted here for the reason the first two
-- were (CollectionStatusText, ScanAgeText): /bbb status renders this as a suffix
-- while the auction-house panel renders it as a number, a bar fill and a header
-- line, and two hand-maintained copies of one display decision is how a player
-- comes to read 42% in chat and 43% on the tab about the same sweep in the same
-- second. The copies had already drifted — one rejected an absurd total and the
-- other did not — before this replaced them.
--
-- `total` is the last READABLE listing total and `seen` the raw listings the sweep
-- has processed; either can be legitimately missing — a getAll download that has
-- not been told a total yet, an auction house that answered zero, an older Scanner
-- with no `seen` at all — and a missing one has to render as a bare "scanning now"
-- or an indeterminate panel line. A fabricated 0% would be read as a stalled scan,
-- which is the one thing the segment exists to distinguish from a working one.
--
-- FLOOR, never round: a sweep that has read 2,899 of 2,900 listings must not
-- announce 100% while it is still working. `seen` past `total` is clamped instead
-- of rejected — a crawl can bank a page whose listings the server counted before
-- it revised the total, and "100%" is the truthful reading of that, not an error.
function BBB:ScanSharePercent(progress)
    -- The table is the caller's, and a surface that cannot read the scanner hands
    -- back whatever it has; asking for a field of a scalar throws.
    if type(progress) ~= "table" then return nil end
    -- THE THREE STATES WHERE THE ARITHMETIC IS RIGHT AND THE ANSWER IS NOT (2026-08-18,
    -- with the scanner's opening sprint). On a hundred-thousand-listing realm the
    -- first seconds of every visit read a few hundred rows and then wait for a
    -- whole-market download, so the honest percentage is 0 for all of them — and 0%
    -- is exactly what a stalled scan looks like. This function's whole contract is
    -- "or nil when no honest percentage exists", and a figure that will be read as
    -- the opposite of what is happening does not qualify. The surfaces have a true
    -- number to show in its place: rows read this visit (GetScanProgress().visitSeen),
    -- which the panel and the header indicator both render.
    --
    -- HERE rather than in the renderers, because that is what makes /bbb status and
    -- the auction-house panel say the same thing about one sweep — the reason this
    -- formatter was promoted onto BBB in the first place.
    if progress.sprinting or progress.waiting == "download" then return nil end
    local total = shareCount(progress.total)
    -- Zero listings is a real state (an empty auction house), not a division to
    -- attempt: it is "nothing to measure", never "nought percent of something".
    if not total or total <= 0 then return nil end
    -- THE DENOMINATOR THE NUMERATOR CAN REACH — and the numerator that MEASURES THE
    -- SAME THING AS IT. `total` is the REALM's listing count, and this sweep may keep at
    -- most SCAN_MAX_ROWS of it: 40,000 on loading clients, 120,000 on Forever.
    -- The original 40,000 cap was 27.5% of the 145,356-listing realm this was
    -- measured against. A bar whose fill structurally cannot pass a quarter is
    -- a broken bar however exact the arithmetic, and nothing anywhere told the player
    -- the ceiling existed. So where the cap binds the share is of THIS SWEEP'S SLICE:
    -- 100% means "the slice this sweep can take is done; it carries on next visit",
    -- which is a sentence the outcome ladder already speaks.
    --
    -- AND THE NUMERATOR CHANGES WITH IT, which the first cut of this got wrong. The cap
    -- bounds RETAINED rows — `crawl.rows`, published as `progress.rows` — while `seen`
    -- counts RAW listings CONSUMED, and the export filter drops every bid-only, itemless
    -- and sub-1c-per-unit listing in between. On a market where half the listings carry
    -- no buyout, `seen` reaches 40,000 while 20,000 rows are banked: the sweep is half
    -- done and the share read 100%, still querying. Two quantities, one ratio, so both
    -- ends move together — retained over the retained cap, raw over the realm.
    --
    -- min(), so a realm SMALLER than the cap is measured against itself exactly as it
    -- always was, raw against raw: the swap binds only where the cap actually binds.
    -- Read through StoredBound like every other tunable, and through shareCount so a
    -- corrupted cap cannot become a denominator either.
    local defaultCap = BBB:GetGameVersion() == "forever" and 120000 or 40000
    local cap = shareCount(BBB.StoredBound(BBB.SCAN_MAX_ROWS, defaultCap))
    local capped = cap and cap > 0 and cap < total
    if capped then total = cap end
    -- An older scanner (or any caller) with no `rows` field cannot be measured against
    -- the retained cap at all, and substituting `seen` is the very mismatch above.
    -- Nil is this function's answer for "no honest percentage exists".
    --
    -- AN EXPLICIT BRANCH, because the compact form of this was a bug:
    -- `capped and progress.rows or progress.seen` reads as a ternary and is not one.
    -- With `capped` true and `progress.rows` NIL the first arm evaluates to nil, the
    -- `or` takes over, and `progress.seen` is substituted — silently doing the exact
    -- thing the paragraph above forbids, in the one case the paragraph is about. Lua's
    -- and/or cannot express a two-way choice whose first arm may legitimately be nil.
    local seen
    if capped then
        seen = shareCount(progress.rows)
    else
        seen = shareCount(progress.seen)
    end
    if not seen then return nil end
    -- THE THIRD STATE, and the one the two above were standing in for. The paragraph
    -- above argues that a figure read as the opposite of what is happening does not
    -- qualify as an honest percentage — and then keyed the refusal on a PHASE FLAG
    -- that happened to correlate with a zero numerator. The instant the sprint latched
    -- over a crawl that had banked nothing, the very display the argument forbids is
    -- exactly what rendered: "0% · 0 of 145,356 listings", measured on a megarealm
    -- where an early empty batch published the total before a single page was banked.
    -- The predicate the argument actually describes is this one, so the guard now
    -- enforces it directly rather than by proxy.
    if seen <= 0 then return nil end
    -- The realm's own figure is not lost where the cap swapped it out — it stays on the
    -- auction-house panel's listing segment, as secondary text beside this.
    if seen > total then seen = total end
    return math.floor(100 * seen / total)
end

-- Digit grouping for the listing counts in the outcome sentences below, with the
-- CLIENT's separator (#164) through Constants.lua's one grouping rule, which
-- AuctionTab.lua's counts and the widget catalog's gold column share: "1.204" on a
-- German client, "1204" on a French one. The number-to-text step stays here.
local function groupDigits(n)
    -- `%.0f` rather than `tostring`, and it is not a style choice: `tostring` renders
    -- a double in `%.14g`, which switches to SCIENTIFIC NOTATION once the exponent
    -- reaches 14 — and the grouping pattern matches only digits, so "1e+14" passes
    -- through untouched and the player reads "1e+14 listings". Unreachable at the
    -- shipped ceiling (SCAN_SHARE_MAX_COUNT is 1e9), but that ceiling is a PUBLISHED,
    -- overridable knob re-read at call time, so the guard belongs with the formatter
    -- rather than with the value that happens to be small today. `%.0f` never goes
    -- scientific, and — unlike `%d`, whose double→int cast is undefined past int64 —
    -- it stays total for every finite double. Byte-identical to `tostring` for every
    -- whole value the cap admits (shareCount floors its input, so these are always
    -- whole).
    return BBB.GroupDigits(("%.0f"):format(n))
end

-- SINGULAR AT ONE, and this is the canonical statement of that rule for every
-- surface in the addon: the panel's progress line, /bbb characters, /bbb bmah and
-- the scanner's chat lines all render counts, and "1 listings" reads like a broken
-- renderer on a surface whose whole job is looking after counts. Each of those
-- surfaces has its own key pair for its own noun; what they share is this rule.
--
-- A METHOD, and the FIFTH formatter promoted onto BBB for the reason the first four
-- were (ScanAgeText, CollectionStatusText, ScanSharePercent, ScanOutcomeText):
-- Scanner.lua's chat lines could not reach this file-local, so they printed bare
-- "%d" — "1 listings across 1 items" in chat while the panel said "1 listing" about
-- the same sweep in the same second, and "40000 listings" at the row cap.
--
-- It VALIDATES now, which the file-local did not have to: its one caller had already
-- been through shareCount. A public method is reachable from a surface holding a raw
-- count off a corrupted record, and a phrase built around NaN or 1e300 renders
-- exactly as truthfully as a real one — so answer nil and let the caller drop the
-- segment, the same trade ScanOutcomeText makes one function below.
--
-- The noun is in the LOCALE TABLE, not concatenated here. A translation may need a
-- different word order, a different separator or no space at all, and the two enUS
-- values are byte-identical to what this returned as a file-local.
function BBB:ListingPhrase(n)
    local count = shareCount(n)
    if not count then return nil end
    local grouped = groupDigits(count)
    if count == 1 then
        return BBB.FormatLabel("STATUS_LISTING_ONE", "%s listing", grouped)
    end
    return BBB.FormatLabel("STATUS_LISTING_MANY", "%s listings", grouped)
end

-- ONE LINE FOR THE LAST AUCTION-HOUSE VISIT, off the fixed-shape record Scanner.lua
-- keeps at `db.global.scanner.lastVisit`. nil when the record says nothing worth a
-- line, which is what a visit that never got a page looks like.
--
-- WHY IT EXISTS. Every other scan segment answers a question about NOW; this one
-- answers the question a diagnosis actually asks, hours later and by somebody who was
-- not standing there — how long the player stayed, what the crawl got through in that
-- time, and what became of the whole-market download it asked for. The 2026-08-18
-- field failure needed a live client and a whole wave to establish the last of those,
-- because nothing anywhere recorded it.
--
-- A METHOD on BBB, like the five formatters before it: /bbb status renders it today
-- and the panel is the obvious second reader, and two hand-maintained copies of one
-- sentence is how the two surfaces come to describe one visit differently.
--
-- EVERY FIGURE VALIDATED, because this record is ordinary SavedVariables and a
-- hand-edited or partially recovered file can put anything in it. A field that cannot
-- be read costs its own clause and nothing else -- the same drop-don't-contradict
-- posture the progress line keeps -- and a record with no readable duration at all is
-- not a line.
--
-- WOW FOREVER'S REPLICATE LANE writes the same record (ReplicateScan.lua's
-- `beginVisitRecord`, `lane = "replicate"`) and it is a different shape of visit: one
-- request, one answer, no pages, and no `ahClosedAt` ever — the close handler writes
-- through the legacy lane's own record, which Forever never opens. Read by the rules
-- below it was an OPEN visit forever, so a scan that finished hours ago printed "this
-- visit so far: · 2 listings". It reads as the scan it was instead: the lane's own
-- verdict, and what it banked of what the client advertised.
-- STAMPS, not counts, and that is why they do not go through `shareCount`: that
-- one caps at SCAN_SHARE_MAX_COUNT (1e9 shipped) because it validates listing
-- COUNTS, and a server epoch passed 1e9 in 2001. The rule an epoch needs is
-- finiteness and nothing else; the DURATION derived from two of them is what the
-- sentence renders, and it is bounded by the pair rather than by a ceiling.
local function visitStamp(v)
    v = tonumber(v)
    if not v or v ~= v or v < 0 or v >= math.huge then return nil end
    return math.floor(v)
end

local function replicateVisitText(self, visit)
    local reason = visit.stopReason
    -- The lane's closed vocabulary (ReplicateScan.lua `settle`), folded into the
    -- player-facing words below plus the unsettled record; a reason this ladder does
    -- not know keeps the lead and loses the word, rather than being narrated by a guess.
    local word
    if reason == nil then
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_RUNNING", "in progress")
    elseif reason == "replicate-complete" then
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_COMPLETE", "complete")
    elseif reason == "replicate-row-cap" or reason == "replicate-unresolved" then
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_INCOMPLETE", "incomplete")
    elseif reason == "replicate-timeout" or reason == "throttle-dropped" then
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_NO_ANSWER", "not answered")
    elseif reason == "replicate-refused" or reason == "no-replicate-api"
        or reason == "no-consent" then
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_NOT_SENT", "not sent")
    elseif reason == "ruleset" then
        -- Read and then written nowhere: the WoW Forever ruleset moved under the visit
        -- or could not be read at its write (ReplicateScan.lua `settle`).
        word = BBB.LocaleLabel("CMD_STATUS_REPLICATE_NOT_SAVED", "not saved")
    end
    local segments = {}
    if word then
        segments[1] = BBB.FormatLabel("CMD_STATUS_REPLICATE_LAST", "last scan: %s", word)
    else
        segments[1] = BBB.LocaleLabel("CMD_STATUS_REPLICATE_LAST_UNNAMED", "last scan")
    end
    -- What reached the export, against the market the client advertised when both are
    -- readable. The banked count alone when the advertised one is not (a request the
    -- server never answered advertised nothing), and no count at all while unsettled.
    local banked, seen = shareCount(visit.rowsBanked), shareCount(visit.listingsSeen)
    if banked and seen then
        segments[#segments + 1] = BBB.FormatLabel("CMD_STATUS_REPLICATE_ROWS_OF",
            "%s of %s listings", groupDigits(banked), groupDigits(seen))
    elseif banked then
        segments[#segments + 1] = self:ListingPhrase(banked)
    end
    -- WHICH ROWS NEVER RESOLVED, where the lane recorded any (ReplicateScan.lua's
    -- `settle`: the count, and up to ten item ids — the ones the client refused to load
    -- first). The count alone cannot tell a slow item cache from a listing the client
    -- will never read, and a beta report has to; three ids are named and the rest
    -- counted, so a long list does not rebuild the wall this report was split to avoid.
    -- Item ids are identifiers, not quantities, so they are spelled without grouping.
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
    -- How long the player stood at the auctioneer, once the close has stamped the
    -- record (Scanner's close handler dates both lanes). An open record adds nothing:
    -- the lead word already says the visit is in progress.
    local started, ended = visitStamp(visit.visitStartedAt), visitStamp(visit.ahClosedAt)
    if started and ended and ended >= started then
        segments[#segments + 1] =
            BBB.FormatLabel("CMD_STATUS_VISIT_SECONDS", "last visit: %d s", ended - started)
    end
    return table.concat(segments, " · ")
end

function BBB:LastVisitText(visit)
    if type(visit) ~= "table" then return nil end
    if visit.lane == "replicate" then return replicateVisitText(self, visit) end
    local started, ended = visitStamp(visit.visitStartedAt), visitStamp(visit.ahClosedAt)
    if not started then return nil end
    -- AN OPEN RECORD IS NOT A DURATION, and that is the one arm this sentence must not
    -- get wrong. `ahClosedAt` is stamped by AUCTION_HOUSE_CLOSED; a record without one
    -- belongs to a visit that never closed — the player /reloaded at the auctioneer,
    -- which is the owner's own field flow and the flow the whole record exists to
    -- diagnose. Measured against `now`, that visit's line then grows for as long as the
    -- character stays logged in, so a thirteen-second visit read back an hour later
    -- says "last visit: 3,612 s" and misleads the next diagnosis about the one number
    -- the case turns on.
    --
    -- So an open record says it is open and reports no seconds at all. The counts
    -- beside it are still true — the pages and rows are written as the visit
    -- progresses — and they are what a diagnosis actually reads.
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
    -- THE DOWNLOAD, named rather than left to be inferred from a silence. The
    -- vocabulary is Scanner.lua's own closed set (bidWholeMarketDownload and the two
    -- ways its wait ends); an outcome this ladder does not know is dropped, on the
    -- same rule an unreadable count is, because a record written by a future version
    -- must not be narrated by a guess.
    --
    -- A LADDER rather than a lookup table, and the reason is mechanical: test_locales
    -- scans the shipped sources for a resolver call whose key is IMMEDIATELY followed
    -- by its fallback, and a table of pairs handed to one resolver is invisible to it
    -- — every key here would read as an orphan a translator is asked to translate for
    -- a surface that never shows it.
    local outcome = visit.getAllOutcome
    local told
    if outcome == "pending" then
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_WAITING", "waiting")
    elseif outcome == "landed" then
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_LANDED", "landed")
    elseif outcome == "no-answer" then
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_NO_ANSWER", "not answered")
    elseif outcome == "unchanged-frame" then
        -- The same sentence as "no-answer" deliberately: a download that never came
        -- back and one whose frame never stopped being the page we already had are
        -- the same fact to a player, and the record itself keeps them apart for whoever
        -- is diagnosing. That claim is only true because every OTHER way a wait can end
        -- has a label of its own — a foreign query used to borrow this one, which made
        -- a two-second player abort indistinguishable in the file from a
        -- three-minute silence.
        told = BBB.LocaleLabel("CMD_STATUS_DOWNLOAD_UNCHANGED", "not answered")
    elseif outcome == "invalidated" then
        -- A search that was not ours filled the frame our answer would have arrived
        -- in. Nothing is wrong with the realm or the server, so the sentence says what
        -- happened rather than sounding like a fault.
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
    return table.concat(segments, " · ")
end

-- ── The saved data: what the logout safety net read and did ──────────────────
--
-- SavedVarsBudget.lua counts the account-wide file at every logout and, past its safe
-- line, drops re-creatable entries; its record is the one trace of that, and these are
-- the sentences two surfaces render off it — `/bbb status` and the print at the next
-- login. One builder for the phrase both carry, so the two cannot describe one logout
-- differently. Every figure comes off SavedVariables and is validated the way the visit
-- line's are (shareCount): a figure that cannot be read costs its own clause.

-- What the last logout dropped, as one phrase — "1 scan (US/Atiesh-Alliance, 40,000
-- listings) and 2 item-name lists" — or nil when it dropped nothing. The kinds are the
-- record's own totals over every drop (it NAMES at most eight, and the ladder at the
-- documented caps makes more), counted off the named drops only for a record that
-- carries no totals. A single scan is named by its market and size where the record
-- still carries them — a market revocation takes those out (SavedVarsBudget.lua), and
-- a scan past the eighth drop was never named — leaving "1 scan".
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

-- The `/bbb status` row for a desktop policy this addon REFUSED (issue #385), or nil
-- where nothing was. Bridge keeps the reason as one word; this row is that word and
-- nothing else, because it is all Bridge hands out — the payload and every number in
-- it stay there, so nothing the desktop wrote can reach chat through this line.
local function policyRefusalText(self)
    if type(self.AppInfoRefusal) ~= "function" then return nil end
    local ok, word = pcall(self.AppInfoRefusal, self)
    if not ok or word == nil then return nil end
    return BBB.FormatLabel("CMD_STATUS_POLICY_REFUSED", "desktop app settings refused: %s",
        policyRefusalReason(word))
end

-- The `/bbb status` segments for the saved data, as three lists, one subject each: the
-- files' reading (the account file at the last logout, beside this character's own
-- file now), what the net did at that logout (what it dropped, a breach, a fault), and
-- the last time retention dropped a sweep for room. Three rows rather than one, because
-- each is a subject the report's split puts on a row of its own — and retention's row
-- alone carries a realm key, a listing count and an age, which beside the reading ran
-- past what a chat row holds.
local function savedDataSegments(self)
    local file, logout, retention = {}, {}, {}
    if self.SavedVarsBudgetRecord then
        local ok, record = pcall(self.SavedVarsBudgetRecord, self)
        if ok and type(record) == "table" then
            local literals, safe = shareCount(record.literals), shareCount(record.safe)
            if literals and safe and safe > 0 then
                file[#file + 1] = BBB.FormatLabel("CMD_STATUS_SV_BUDGET",
                    "saved data at logout: %s of %s safe literals (%d%%)",
                    groupDigits(literals), groupDigits(safe), math.floor(literals * 100 / safe))
                -- This character's own file, counted now and only beside the account
                -- reading it is read against (SavedVarsBudget.lua says why it is not
                -- part of the logout record).
                if self.SavedVarsCharacterReading then
                    local okChar, own, line = pcall(self.SavedVarsCharacterReading, self)
                    own, line = okChar and shareCount(own), okChar and shareCount(line)
                    if own and line and line > 0 then
                        file[#file + 1] = BBB.FormatLabel("CMD_STATUS_SV_CHAR_FILE",
                            "this character's file: %s (%d%%)", groupDigits(own),
                            math.floor(own * 100 / line))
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
                logout[#logout + 1] = BBB.LocaleLabel("CMD_STATUS_SV_FAULT",
                    "the saved-data check failed at last logout")
            end
        end
    end
    -- RETENTION'S OWN RECORD (Scanner.lua's PruneExports, published by
    -- GetLastScanEviction): the aggregate budget dropping a whole sweep to make room for
    -- a newer one, which until this line left no trace any surface rendered.
    -- Feature-detected: it ships with Scanner.lua, which Retail does not load.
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

-- What the net did at the last logout, said ONCE at the login after it: the record is
-- stamped as reported, and the next logout replaces the record. Nothing is said about
-- a logout that dropped nothing and ended in no breach — the reading is /bbb status's.
function BBB:ReportSavedVarsBudget()
    if not self.SavedVarsBudgetRecord then return end
    local record = self:SavedVarsBudgetRecord()
    if type(record) ~= "table" or record.reportedAt ~= nil then return end
    local lines = {}
    if record.fault ~= nil then
        lines[#lines + 1] = BBB.FormatLabel("SV_BUDGET_LOGIN_FAULT",
            "The saved-data check failed at your last logout: %s",
            BBB.SafeEcho and BBB.SafeEcho(tostring(record.fault), 120) or tostring(record.fault))
            .. BBB.LocaleLabel("CMD_FAULT_REPORT", " — please report it at bootybaybroker.com.")
    end
    local dropped, scanWent = droppedPhrase(self, record)
    if dropped then
        local line = BBB.FormatLabel("SV_BUDGET_LOGIN_EVICTED",
            "At your last logout your saved data was over the size the game can safely"
                .. " load, so %s went to keep the rest", dropped)
        if scanWent then
            line = line .. BBB.LocaleLabel("SV_BUDGET_LOGIN_RESCAN",
                " — scan again to bring its prices back.")
        else
            line = line .. BBB.LocaleLabel("SV_BUDGET_LOGIN_END", ".")
        end
        lines[#lines + 1] = line
    end
    if record.breach then
        local literals, safe = shareCount(record.literals), shareCount(record.safe)
        if literals and safe then
            lines[#lines + 1] = BBB.FormatLabel("SV_BUDGET_LOGIN_BREACH",
                "At your last logout your saved data was still over the size the game can"
                    .. " safely load after dropping what it could (%s of %s). See /bbb status.",
                groupDigits(literals), groupDigits(safe))
        end
    end
    if #lines == 0 then return end
    for _, line in ipairs(lines) do self:Print(line) end
    if self.MarkSavedVarsBudgetReported then self:MarkSavedVarsBudgetReported() end
end

-- The same rule for the unique-item count that rides beside the listings in the chat
-- capture sentence. NOT promoted: nothing outside this file renders it, and the
-- fourth promotion's own argument is that a formatter earns the move when a SECOND
-- surface has to say the same thing. Kept here so the two halves of one sentence
-- cannot be pluralized by two different rules — which is exactly how chat came to
-- print "1 listings across 1 items".
local function itemPhrase(n)
    local count = shareCount(n) or 0
    local grouped = groupDigits(count)
    if count == 1 then
        return BBB.FormatLabel("SCANMSG_ITEM_ONE", "%s item", grouped)
    end
    return BBB.FormatLabel("SCANMSG_ITEM_MANY", "%s items", grouped)
end

-- The one sentence four surfaces render for the one state where this addon has no
-- auction house to read: Scanner.lua refuses /bbb scan with it twice, /bbb status
-- prints it instead of a last-scan age, and the auction panel renders it as a cell.
--
-- Promoted for the reason the four before it were, and with the receipt: the four
-- hand-maintained copies had ALREADY drifted before this replaced them — Scanner's
-- two carry a trailing full stop, Core's and the panel's do not — and every
-- assertion in the suite was a substring match, so nothing could see it.
--
-- NO TRAILING PERIOD. /bbb status joins this with " · " into a longer line and the
-- panel renders it as a cell; only Scanner's two prints are whole chat sentences,
-- and they add their own at the call site. A period baked in here is what forced
-- three of the four copies to differ in the first place.
function BBB:NotScannableText()
    return BBB.LocaleLabel("STATUS_NOT_SCANNABLE",
        "This realm's auction house is not scannable by this addon version")
end

-- What the sweep that just ENDED did, in one sentence, or nil when the record says
-- nothing usable. The FOURTH formatter promoted onto BBB for the reason the first
-- three were (ScanAgeText, CollectionStatusText, ScanSharePercent): the
-- auction-house panel renders this into its progress section and /bbb status renders
-- it as a segment, and two hand-maintained copies of one verdict is how a player
-- comes to read "scan complete" on the tab while chat says it stopped early.
--
-- The record is Scanner.lua's BBB:GetLastScanOutcome(). Its three player-facing
-- buckets — the whole listing swept, cut short but continuing, stopped — are exactly
-- what `complete`, `resumable` and `parked` already encode, so nothing here has to
-- know which of the thirteen finish paths ran.
--
-- PRECEDENCE, and it is the substance of this function. A refused WRITE comes first
-- whatever the sweep managed to read: "scan complete" over an export StoreExport
-- never took would sit directly under a "last saved scan: never" on the same panel,
-- and the refusal is the fact the player can act on. Then nothing-read, then the
-- three completeness rungs.
--
-- These are deliberately NOT ScanCaptureText's chat sentences. Those name an ACTION
-- on a surface with no buttons ("/reload or log out to sync"); this is a STATUS
-- sitting above a Sync now button. Same outcome, different job — they share the
-- record, the completeness predicate below, and nothing else.

-- The completeness axis, in ONE place, because the two sentences that render it are
-- the pair that had already drifted: chat announced "scan complete" for a crawl the
-- panel was simultaneously calling "scan stopped early", on the commonest finish
-- path there is (a page banked, the player walks away). Both renderers ask this, so
-- a future rung added to one is added to both or to neither.
--
-- STORED as well as complete: a sweep that read the whole house and had its write
-- refused has captured nothing, whatever it managed to read.
local function capturedEverything(outcome)
    return (outcome.complete and outcome.stored) and true or false
end

function BBB:ScanOutcomeText(outcome)
    -- The record is the caller's, and a surface that could not read the scanner
    -- hands back whatever it has; asking for a field of a scalar throws.
    if type(outcome) ~= "table" then return nil end
    -- Scanner.lua's own enum, verbatim: "identity", "no-clock", "kept-better" and
    -- "ruleset" from StoreExport, plus "sweep-failed" from salvageFailedSweep. Matched
    -- rather than re-derived, so a reason this file has not been taught falls through
    -- to the completeness rungs instead of being mis-named.
    --
    -- The four StoreExport values are refused WRITES and the fifth is a sweep that
    -- died, and they share this rung for the reason the precedence paragraph above
    -- gives: each is the fact the player can act on, and each is true whatever the
    -- counts beside it say.
    local reason = outcome.reason
    if reason == "sweep-failed" and not outcome.stored then
        -- NOT the zero-row sentence, which is what this used to render. That one is a
        -- claim about the auction house — "no listings were read" — and the auction
        -- house is the one thing a swallowed error says nothing about.
        --
        -- `stored` GATES IT, since 2026-08-19. The guard used to discard whatever the
        -- dead sweep was holding, so "nothing was saved" was true by construction;
        -- salvageFailedSweep (#291) now settles those rows through the ordinary
        -- finisher, and over a salvaged sweep this sentence would be the same untruth
        -- in the other direction. A sweep that died AND stored falls through to the
        -- completeness rungs, which say what it captured and whether it carries on —
        -- both true, and both the fact the player can act on here. The cause is not
        -- lost with the sentence: it is on the visit record and on the envelope's own
        -- stopReason, which is where a diagnosis reads it.
        return BBB.LocaleLabel("OUTCOME_SWEEP_FAILED", "scan failed: nothing was saved")
    elseif reason == "kept-better" then
        return BBB.LocaleLabel("OUTCOME_KEPT_BETTER",
            "scan finished: a larger recent scan is already saved")
    elseif reason == "no-clock" then
        return BBB.LocaleLabel("OUTCOME_NO_CLOCK",
            "scan finished: this client published no server time to stamp it")
    elseif reason == "identity" then
        return BBB.LocaleLabel("OUTCOME_IDENTITY",
            "scan finished: this character's realm or faction is unresolved")
    elseif reason == "ruleset" then
        -- WoW Forever only: the client stopped confirming the ruleset the sweep was
        -- keyed under, so its listings were written nowhere (StoreExport, and a
        -- replicate visit whose region the ruleset reset cleared).
        return BBB.LocaleLabel("OUTCOME_RULESET",
            "scan finished: this character's WoW Forever ruleset is unconfirmed")
    end
    local rows = shareCount(outcome.rows)
    -- A count this file will not measure with is a corrupted record, not a state:
    -- say nothing rather than render a sentence around it.
    if not rows then return nil end
    if rows == 0 then
        -- TWO states, and they were being told as one. `rows` is what the export
        -- kept; `seen` is what the sweep actually walked out of the listing frame,
        -- and the filter between them drops every row the client had not resolved
        -- and every row without a positive per-unit buyout. So a sweep that read a
        -- realm and kept none of it rendered as "no listings were read" — a claim
        -- about the auction house, made over a sweep that had just walked it, and
        -- the one sentence that sends a player looking at the wrong half of the
        -- problem. The counted form is what makes the two distinguishable from
        -- outside the addon at all, which is why it carries the phrase.
        local seen = shareCount(outcome.seen)
        if seen and seen > 0 then
            return BBB.FormatLabel("OUTCOME_NOTHING_USABLE",
                "scan stopped: %s read, none usable", self:ListingPhrase(seen))
        end
        return BBB.LocaleLabel("OUTCOME_NO_ROWS", "scan stopped: no listings were read")
    end
    local captured = self:ListingPhrase(rows)
    -- The shared predicate, not a second copy of the conjunction: a complete sweep
    -- whose write was refused for a reason this function does not name must not
    -- claim the strongest of the three, and chat must refuse it on the same terms.
    if capturedEverything(outcome) then
        return BBB.FormatLabel("OUTCOME_COMPLETE", "scan complete: %s captured", captured)
    end
    -- DID THIS VISIT CONTRIBUTE ANYTHING? `rows` is the size of the export the sweep
    -- is carrying and a resume BEGINS holding its predecessor's, so the two part
    -- company on exactly the record these sentences would otherwise render as a fresh
    -- capture: a player who reopened the auction house and walked away read
    -- "scan stopped early — 2 listings captured; it carries on next visit" about a
    -- visit that read no page of its own and stored nothing. Chat gets this right by
    -- construction — finishPagedSweep's deliberate third case says nothing at all on
    -- that path — and the panel could not, because the record carried no way to tell
    -- until `banked` was published for exactly this.
    --
    -- BELOW the completeness rung, deliberately: a resumed crawl that finishes the
    -- listing has captured the whole of it, which is the better and truer fact, and
    -- its count is the export a sync will carry rather than this visit's share of it.
    --
    -- "CAPTURED", the same verb the counted forms use, because it is their exact
    -- negation and it stays true on both ways of banking nothing — a visit that read
    -- no page, and a visit whose page held nothing the export keeps. A record with no
    -- readable `banked` (an older one, a corrupted one) skips the rung and renders as
    -- it always did, rather than inventing a state from a field it cannot read.
    local banked = shareCount(outcome.banked)
    if banked == 0 then
        if outcome.resumable and outcome.parked then
            return BBB.LocaleLabel("OUTCOME_NOTHING_NEW_RESUMABLE",
                "scan stopped early: nothing new captured; it carries on next visit")
        end
        return BBB.LocaleLabel("OUTCOME_NOTHING_NEW",
            "scan stopped early: nothing new captured")
    end
    -- "It carries on next visit" is keyed on `parked` — the cursor actually WRITTEN
    -- — never on `resumable`, which is only the finisher's request. saveResumePoint
    -- fails closed on seven conditions, and this is the copy that would otherwise
    -- promise a continuation on exactly those clients.
    if outcome.resumable and outcome.parked then
        return BBB.FormatLabel("OUTCOME_STOPPED_RESUMABLE",
            "scan stopped early: %s captured; it carries on next visit", captured)
    end
    return BBB.FormatLabel("OUTCOME_STOPPED", "scan stopped early: %s captured", captured)
end

-- The one instruction every save-now surface gives, in one voice. WoW flushes
-- SavedVariables on /reload, logout and quit and at no other moment, so this is the
-- single fact standing between a captured scan and a desktop app that can read it —
-- and it was being spelled by hand wherever it was needed.
--
-- Byte-identical to the tail the scanner's completion line already shipped, trailing
-- period included: it is a whole chat sentence, and the surfaces that want it inside
-- a longer line join it with their own separator.
--
-- AN INSTALL RUNNING WITHOUT THE DESKTOP APP (Bridge.lua `IsStandalone`) SYNCS
-- NOTHING: its sweeps price its own tooltips and nothing it records is shared, so
-- "to sync" would name an upload that never happens. The flush rule is the same —
-- what this session captured reaches disk only on /reload, logout or quit — so it
-- says that much and no more: the reading is kept. Feature-detected and contained,
-- because the scanner's capture line calls this from a bare C_Timer closure, where a
-- raise would cost the sweep rather than the sentence.
function BBB:SyncHintText()
    local fn = self.IsStandalone
    if type(fn) == "function" then
        local ok, alone = pcall(fn, self)
        if ok and alone == true then
            return BBB.LocaleLabel("SCANMSG_SAVE_HINT_STANDALONE",
                "/reload or log out to keep it.")
        end
    end
    return BBB.LocaleLabel("SCANMSG_SYNC_HINT", "/reload or log out to sync.")
end

-- What the sweep that just ended CAPTURED, as the chat line the player reads while
-- the auction house is still open — the sixth promotion, and the one with a
-- receipt: reportStoreOutcome was never told whether the sweep had finished, so it
-- branched on `stored` alone and announced "scan complete" over a single banked page
-- while the panel, rendering the same record through ScanOutcomeText one line above,
-- said "scan stopped early". Both now ask capturedEverything, so the two cannot
-- disagree about one record without failing a test.
--
-- The DIFFERENCE from ScanOutcomeText is the job, not the verdict: this names the
-- ACTION the player still owes (the sync tail), because chat has no Sync now button
-- under it. The counts go through ListingPhrase and itemPhrase — the pluralization
-- rule ListingPhrase states — because chat printed "1 listings across 1 items" in
-- the same second the panel said "1 listing", and "40000 listings" at the row cap.
--
-- ONLY a capture. A refused write, an unusable count and an empty auction house all
-- answer nil: there is nothing to announce, and Scanner.lua has its own sentences
-- for each of those states. Zero rows is the one that matters most — "scan complete
-- — 0 listings" would contradict the panel's "scan stopped — no listings were read"
-- outright, which is the whole class of bug this promotion closes.
function BBB:ScanCaptureText(outcome)
    -- The record is the caller's, and asking for a field of a scalar throws — out of
    -- a finisher running inside a bare C_Timer closure, which nothing reschedules.
    if type(outcome) ~= "table" then return nil end
    if not outcome.stored then return nil end
    local rows = shareCount(outcome.rows)
    if not rows or rows == 0 then return nil end
    local captured = self:ListingPhrase(rows)
    local items = itemPhrase(outcome.uniqueCount)
    if capturedEverything(outcome) then
        return BBB.FormatLabel("SCANMSG_CAPTURE_COMPLETE",
            "Scan complete: %s across %s captured. %s",
            captured, items, self:SyncHintText())
    end
    return BBB.FormatLabel("SCANMSG_CAPTURE_STOPPED",
        "Scan stopped early: %s across %s captured. %s",
        captured, items, self:SyncHintText())
end

-- The token the player typed, safe to echo back. `input` is lowercased and
-- whitespace-stripped by the handler but never escaped, so a token carrying `|c…`
-- or `|T…` renders as a colour or texture escape in the player's own chat frame:
-- self-inflicted only, no security boundary, and it makes the echo look broken.
-- Capped as well as stripped, because the argument is unbounded — a 400-character
-- paste would push the help block off the screen it is meant to explain.
--
-- The rule itself is BBB.SafeEcho (Constants.lua) now: the auction panel renders a
-- desktop-written version string, which is the same class of value from a less
-- trusted source, and two copies of an escape-stripping rule is one more than a
-- codebase should have. The name stays local because this file's call sites read
-- better with it.
local echoable = BBB.SafeEcho

-- What `/bbb pace` iterates when the scanner's option list cannot be read. Shared
-- and never written — both loops only iterate it — so the refusal path allocates
-- nothing and neither loop needs its own nil check.
local EMPTY_PACE_OPTIONS = {}

-- Is `token` one of the names the scanner published? A plain scan rather than a
-- lookup table: there are three tiers, and building a set per call would allocate
-- on a refusal path to save two comparisons.
local function listedPace(names, token)
    for _, name in ipairs(names) do
        if name == token then return true end
    end
    return false
end

-- SetScanPace, asked without letting a Scanner-side raise take the handler with it.
--
-- The pcall changes nothing this arm's own comment calls load-bearing: the call
-- still sits in the elseif CONDITION, so the set still happens exactly where it
-- did and still IS the validity test, and a false answer still leaves the chain to
-- fall through to the command list. What it removes is the fourth of the four pace
-- methods being the only one that could still take `/bbb` whole — the other three
-- now drop their own row, while a raise here printed nothing at all, not even the
-- fall-through the refusal exists to reach. A raise and a refusal are answered the
-- same way on purpose: neither one set a pace, and this surface's rule is that an
-- unusable subcommand reaches the command list rather than confirming a change
-- that did not happen. `closedSubcommandText` will not name the tier on the way
-- there — it only denies a name the scanner's own list does not carry.
local function acceptedPace(self, name)
    local ok, accepted = pcall(self.SetScanPace, self, name)
    return ok and accepted
end

-- Why a subcommand the player KNOWS about is not available here, or nil when the
-- token is not one of ours at all.
--
-- The fall-through itself is right and three tests pin it: an unusable subcommand
-- must not confirm a change that did not happen. What was wrong is that "fall
-- through" was implemented as "print the menu and say nothing" — a Retail player
-- asking to scan, and a plain-Era player asking about autoscan, both got nine lines
-- re-listing the surface instead of the one sentence that answers them. The answers
-- existed already; they were just unreachable from here.
--
-- Every rung is a SENTENCE. Nothing in this function touches StartScan, the scanner
-- preference or any collector: a refusal on Retail is a string, not a scan.
-- `readable` carries the per-sub-table guards the HANDLER has already computed, so
-- a rung can answer for an arm this file closed without re-deriving why (see the
-- record rungs at the foot). A caller with nothing to say passes nothing.
local function closedSubcommandText(self, input, paceArg, readable)
    -- The two preference reads below are ProfileTable's, like every other on this
    -- file's surfaces. They sit in the two arms rather than hoisted at the top
    -- because the arms are mutually exclusive — a scan subcommand never reaches the
    -- price rung — so hoisting would read a section this call has no question about.
    -- Both matter here for the same reason: this surface is reached from the slash
    -- handler AceConsole does not wrap, and it is the way BACK to the command list
    -- rather than a second way to lose it.
    -- `autoscan` AND ITS TWO EXPLICIT FORMS are one command to this ladder. The
    -- handler strips all whitespace, so `/bbb autoscan off` reaches here as the
    -- single token `autoscanoff` — and a Retail player who typed it is owed the
    -- same Classic-only sentence as one who typed the bare word, not CMD_UNKNOWN
    -- echoing "autoscanoff" back at them as though the addon had never heard of it.
    local scanCommand = input == "scan" or input:match("^autoscan(%a*)$") ~= nil
        or paceArg ~= nil
    if scanCommand then
        if BBB.IS_RETAIL then
            return BBB.LocaleLabel("CMD_CLOSED_RETAIL",
                "Auction scanning is Classic-only. Retail's prices come from"
                .. " Blizzard's own game data API.")
        end
        if not self.StartScan then
            return BBB.LocaleLabel("CMD_CLOSED_NO_SCANNER",
                "This game version ships no auction scanner.")
        end
        if not (self.ProfileTable and self:ProfileTable("scanner")) then
            -- A truthy non-table `scanner` survives AceDB's copyDefaults and is what
            -- every scan arm refuses on. Naming it is the difference between "the
            -- addon is broken" and "this install's saved preference is".
            return BBB.LocaleLabel("CMD_CLOSED_SCANNER_UNREADABLE",
                "This installation's scanner preference is unreadable, so the scan"
                .. " commands are unavailable.")
        end
        if input ~= "scan" and not self:IsScanUploadSupported() then
            -- The SHARED key the scan lane's own verdict renders (BBB:ScanStatusText
            -- rung 2), not a fourth wording of it. The period is added here for the
            -- reason the promoted sentences carry none: this surface prints whole
            -- chat sentences, the others join theirs into longer lines.
            return BBB.LocaleLabel("STATUS_SCAN_UNSUPPORTED",
                "Auction scan sharing is not available for this game version or region")
                .. "."
        end
        if paceArg and self:GetGameVersion() == "forever" then
            -- The pace tiers pace the PAGED crawl; Forever's sweep is one replicate
            -- request (ReplicateScan.lua) that never reads a tier.
            return BBB.LocaleLabel("CMD_CLOSED_PACE_FOREVER",
                "WoW Forever reads the whole auction house in one"
                .. " request, so there is no pace to set.")
        end
        if paceArg and paceArg ~= "" and self.GetScanPaceNames then
            -- The sharpest case in the whole surface: a real command with one
            -- mistyped token used to answer with nine lines in which the valid tier
            -- names were buried inside a 119-character row. The names come off the
            -- scanner, never a second list here.
            --
            -- The scanner's answer earns this sentence twice over. It has to be
            -- JOINABLE: table.concat RAISES on an element that is neither string nor
            -- number, and a pcall around the READ leaves that raise on the arguments
            -- of the FormatLabel below, which are evaluated before the callee — so
            -- an unjoinable list took the whole answer, including the command list
            -- this function's nil is the way back to. And it has to NOT CARRY the
            -- token: every other route into this rung refuses a pace command for a
            -- reason that has nothing to do with the tier name — a partially loaded
            -- scanner failing the four-method feature detect, a setter that raised —
            -- and telling a player there is no 'fast' tier in a sentence whose next
            -- clause lists `fast` is the one answer worse than the menu.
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
    -- The paste arm's own two closed rungs, in the tooltip arm's order below: the kill
    -- switch, then no pool that serves this client. A shell that will not open falls to
    -- the command list like `/bbb shop` does.
    if input == "paste" then
        if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then
            return BBB.LocaleLabel("CMD_CLOSED_PASTE_OFF",
                "No in-game prices are drawn, so there is nothing to paste.")
        end
        if not self:HasPricePool() then return noPriceLaneText(self) .. "." end
        return nil
    end
    if input == "tooltip" then
        if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then
            return BBB.LocaleLabel("CMD_CLOSED_TOOLTIP_OFF",
                "No in-game price line is drawn, so there is nothing to show or hide.")
        end
        -- The second half of BBB:CanReceivePriceDelivery, asked on its own because
        -- the rung above has already answered the first: the two gates close the
        -- command for different reasons and a player debugging a missing price line
        -- needs to know which one they are looking at. Together these two rungs are
        -- exactly `not self:CanReceivePriceDelivery()`, which is the handler arm's
        -- own condition — so the command cannot be closed without an explanation,
        -- or explained while it is open.
        if not self:HasPricePool() then
            return noPriceLaneText(self) .. "."
        end
        if not (self.ProfileTable and self:ProfileTable("tooltip")) then
            -- The mirror of the scan branch's CMD_CLOSED_SCANNER_UNREADABLE rung
            -- three arms up, owed for the identical reason and against the identical
            -- corruption: the handler arm falls through on a truthy non-table
            -- `tooltip` because indexing one throws out of a handler AceConsole does
            -- not wrap, and with no rung here the fall-through landed on CMD_UNKNOWN
            -- — the addon denying that a command it documents on the website exists
            -- at all, over one unreadable preference cell it could have named. The
            -- help block already drops the tooltip row in this state, so this
            -- sentence is the only part of the answer that was wrong.
            return BBB.LocaleLabel("CMD_CLOSED_TOOLTIP_UNREADABLE",
                "This installation's tooltip preference is unreadable, so the"
                .. " tooltip command is unavailable.")
        end
    end
    -- The bag line's three rungs, in the same order and answering the same three
    -- questions as the tooltip's above: can this BUILD draw an in-game price line at
    -- all, is there a pool that serves this client, and is the player's own
    -- preference readable. Spelled as its own arm rather than folded into the
    -- condition above with a `%s` for the surface, because the first and third
    -- sentences name a different preference and a different line — and a player
    -- debugging a missing bag figure is owed the one that is actually shut.
    --
    -- The MIDDLE rung is shared verbatim, and that is the point of it: "no lane"
    -- is a fact about the client rather than about either surface, so both commands
    -- say it in the same words through the same key.
    if input == "bags" then
        if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then
            return BBB.LocaleLabel("CMD_CLOSED_BAGS_OFF",
                "No in-game price line is drawn, so there is no bag value to show or hide.")
        end
        if not self:HasPricePool() then
            return noPriceLaneText(self) .. "."
        end
        if not (self.ProfileTable and self:ProfileTable("bags")) then
            return BBB.LocaleLabel("CMD_CLOSED_BAGS_UNREADABLE",
                "This installation's bag preference is unreadable, so the"
                .. " bags command is unavailable.")
        end
    end
    -- `locations`, whose file is in every TOC, so this rung answers only a build whose
    -- Locations.lua did not load. Without a rung the token fell through the whole
    -- ladder to CMD_UNKNOWN, i.e. this addon telling a player that an arm it owns and
    -- documents "isn't a BootyBayBroker command" — while every sibling feature whose
    -- file is absent names the reason instead (`/bbb scan` on Retail, `/bbb bmah` off
    -- Mainline and Mists). The arm's own guard at the handler stays where it is:
    -- falling through to the command list is the ladder's rule, and this only changes
    -- the LEAD line.
    if input == "locations" and not self.LocationsState then
        return BBB.LocaleLabel("CMD_CLOSED_NO_LOCATIONS",
            "This game version does not track item locations.")
    end
    -- The two record commands' ONE closed state, and the reason they need a rung at
    -- all: their arms refuse a truthy non-table in their own profile sub-table — the
    -- scalar AceDB's copyDefaults leaves alone and every read of the section throws
    -- on — and with no rung here the fall-through landed on CMD_UNKNOWN, i.e. the
    -- addon denying a command it documents exists at all, over one unreadable cell
    -- it could have named. That is word for word the defect the tooltip rung above
    -- was promoted to close.
    --
    -- THE ANSWER IS HANDED IN rather than re-derived, and that is not a convenience:
    -- `profileSectionReadable` is a hardened predicate declared BELOW this function
    -- (a section absent on every fresh install is readable; only a truthy non-table
    -- closes an arm), so a second copy of it here would be a second rule about the
    -- same cell — and this rung must not answer for a command that fell through for
    -- some other reason, such as a build carrying no Ledger.lua at all. A missing
    -- table therefore says nothing, exactly as an absent `paceArg` does.
    --
    -- TWO SENTENCES, not one with a `%s`: they name a different saved cell and a
    -- different section, and a player debugging one is owed the one that is shut.
    -- Neither rung reads a section, exactly as the scanner rung above does not start
    -- a scan; both are strings.
    if input == "ledger" and readable and readable.ledger == false then
        return BBB.LocaleLabel("CMD_CLOSED_LEDGER_UNREADABLE",
            "This installation's saved ledger view is unreadable, so the"
            .. " ledger command is unavailable.")
    end
    if input == "dashboard" and readable and readable.dashboard == false then
        return BBB.LocaleLabel("CMD_CLOSED_DASHBOARD_UNREADABLE",
            "This installation's saved dashboard view is unreadable, so the"
            .. " dashboard command is unavailable.")
    end
    return nil
end

-- The realm as the PLAYER spells it, carrying the Classic faction the window is
-- keyed to. For a SENTENCE about the realm somebody is standing on, and nothing
-- else: the identity line's `key %s` stays GetDataKey, because that one is a key
-- dump and the desktop's own spelling is the point of it.
--
-- GetRealmKey answers the NORMALIZED spelling — its first arm is
-- GetNormalizedRealmName and its fallback strips spaces, hyphens and periods
-- (Constants.lua) — so a player on Twisting Nether read "in-game prices:
-- TwistingNether for another 3h 12m", and one on Area 52 read "Area52".
--
-- PREFERS BBB:GetDisplayRealmName, the shared accessor. This file used to say the
-- addon published no display-name accessor "at all", which was true when it was
-- written and is the reason the probe was inlined; Constants.lua publishes one now,
-- hardened, and two copies of one rule is what that file's own header argues
-- against. The accessor answers the display name or nil, rejecting a non-string and
-- a whitespace-only answer exactly as the inline test did — so what is left to this
-- surface is the part that is genuinely its own: the Classic faction suffix, and the
-- fall back to the KEY rather than to nothing when no name resolves.
--
-- WHY THE PROBE COULD NOT STAY AS IT WAS: `_G.GetRealmName and _G.GetRealmName()`
-- calls on TRUTHINESS, so a global some other addon left as a non-function raised —
-- out of the price segment, inside the handler AceConsole does not wrap, with every
-- line of the report buffered to the foot. `/bbb status` then printed nothing at all.
-- Team BRIDGE hit the identical shape in Tooltip.lua and hardened the accessor to
-- `type(f) == "function"` plus a pcall, the idiom Constants.lua's own uploadRegionKey
-- has always used.
--
-- AND WHY THE LOCAL ARM SURVIVES ANYWAY, which is the part worth reading: this file
-- and Constants.lua land from different branches in one wave, so a tree can hold
-- this and not the accessor. Falling straight through to GetRealmKey there is NOT
-- behaviour-neutral — it renders the normalized spelling, which is the very defect
-- this function exists to fix, and a test pins it on a spaced realm. So the local
-- arm stays as a hardened MIRROR of the accessor's contract: same feature detect,
-- same pcall, same two rejections. It is dead code the moment the accessor lands,
-- and deliberately so — the alternative was shipping a branch that regresses
-- "Twisting Nether" to "TwistingNether" for however long the merge takes.
--
-- THE TWO REALM APIS ARE DIFFERENT CLOCKS, and this comment used to run them
-- together. GetNormalizedRealmName is the one that is outright ABSENT before
-- PLAYER_LOGIN; GetRealmName exists but answers "" until identity settles. Both
-- states resolve to nil here and both take the key fallback, which is why a sentence
-- that has already decided to name a realm does not lose it to either.
--
-- AND THE ACCESSOR ARM GETS THE SAME TWO PROTECTIONS, which it did not until now.
-- It tested `self.GetDisplayRealmName` for TRUTHINESS and called it bare — the
-- precise shape the paragraph above rejects for `_G.GetRealmName`, applied to the
-- accessor that replaced it. Three read-outs spell their realm through here
-- (`/bbb status`'s price segment, `logistics ignored`, `locations`), none of them
-- inside an AceConsole boundary, so one raising accessor took the whole arm down
-- rather than one sentence. Feature-detect for a FUNCTION, pcall it, and apply the
-- accessor's own two rejections; an unusable answer falls to the caller's key
-- (`GetRealmKey`/`GetMarketKey`), which is a normalized realm rather than silence.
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
    if not name then return self:GetRealmKey() end
    if not self.IS_CLASSIC then return name end
    return name .. "-" .. self:GetFactionKey()
end

-- The same sentence for a store scoped by MARKET rather than by price pool, which
-- is a second helper rather than a widening of the one above because the two name
-- different things and only one of them is free to move.
--
-- `displayRealmKey` describes the PRICE POOL, and `BBB:GetRealmKey()` is that
-- pool's own key: faction-blind on a non-Classic client, because Retail's auction
-- house is faction-blind and one pool serves both sides. The logistics stores are
-- not that. `MailAdapter.lua`'s `allowScope` and `Logistics.lua`'s `ignoredScope`
-- both bucket by `BBB:GetMarketKey()` — `<Realm>-<Faction>` on EVERY flavor — so a
-- read-out built on the pool key named a WIDER scope than the store it was
-- describing: on Retail the player read "on Atiesh" for a mail list only the
-- Alliance side of Atiesh can see. The read-out and the store must never name two
-- different scopes.
--
-- The realm is still spelled the way the player reads it, for the reason the
-- comment above gives, and the FALLBACK when neither display accessor answers is
-- the store's own key rather than the pool's — falling back to `GetRealmKey()`
-- would reintroduce the faction-blind sentence on exactly the client where the two
-- differ. On the five Classic flavors both accessors answer the same string, so
-- nothing here moves.
local function displayMarketKey(self)
    local name = displayRealmName(self)
    if not name then return self:GetMarketKey() end
    return name .. "-" .. self:GetFactionKey()
end

-- The raw profile read, as a shared upvalue rather than a closure per call: this is
-- the pattern Bridge.lua's own `readProfileSection` sets, and for the same reason —
-- a pcall that allocates to protect a field read is a worse trade than the one it
-- is preventing.
local function rawProfileSection(db, name)
    return db.profile[name]
end

-- Whether a profile sub-table is SAFE TO USE, which is not the same question
-- `ProfileTable` answers. A table is readable; so is an ABSENT section, because a
-- section created on first write (the `db.profile.ui` shape) is absent on every
-- fresh install and an arm that refused it would be closed for everyone who never
-- changed a setting. A truthy non-table is the one state that closes an arm: it is
-- what AceDB's copyDefaults leaves alone and what every read of the section throws
-- on. A raising `db.profile` is closed too — an unreadable preference is not "off".
local function profileSectionReadable(self, name)
    if self.ProfileTable and self:ProfileTable(name) ~= nil then return true end
    local db = self.db
    if not db then return false end
    local ok, value = pcall(rawProfileSection, db, name)
    if not ok then return false end
    return value == nil
end

-- Open the shell, and answer whether it actually showed. Gated on the OUTCOME and
-- never on the method: `BBB:ShowUIWindow` is published on every load, including
-- under `BBB.UI_SHELL_ENABLED = false` where it answers false, so asking whether
-- the method exists would say nothing about whether a window opened.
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

-- The three homes a cancel-scan refusal word can have a sentence in, in the order
-- `AHCancel.lua`'s own comment names them: the cancel lane's, the coordinator's
-- readiness words, and the choke's shared ones. Hoisted rather than built per call
-- for the reason every other list on this surface is (EMPTY_PACE_OPTIONS): a table
-- allocated to look something up is a worse trade than the lookup.
local CANCEL_SCAN_REFUSAL_RESOLVERS = {
    "AHCancelRefusalText", "AHReadyText", "ActionReasonText",
}

-- The automatic crawl's confirmation line, composed once for the TWO arms that set
-- the cell — the bare toggle and the explicit `on`/`off` forms. One home rather than
-- two copies: the parenthetical and the no-consent clause are the whole of what this
-- surface promises about the switch, and a second copy is how a player comes to read
-- two different guarantees about one preference.
--
-- "this installation only" and not "this character's": Core passes `true` as AceDB's
-- defaultProfile, which AceDB-3.0 maps to the shared "Default" profile, and this
-- addon ships no profile UI — so the switch is account-wide within the install, and
-- the parenthetical players read as the guarantee was the wrong half of it.
local function autoscanLine(self, enabled)
    -- Two whole sentences rather than a "%s" the caller fills with on/off, the same
    -- choice AH_TAB_AUTOSCAN_ON/OFF made and for the same reason: a translator needs
    -- the whole clause.
    local line = (enabled
        and BBB.LocaleLabel("CMD_AUTOSCAN_ON", "Automatic auction scanning on")
        or BBB.LocaleLabel("CMD_AUTOSCAN_OFF", "Automatic auction scanning off"))
        .. BBB.LocaleLabel("CMD_AUTOSCAN_SCOPE", " (this installation only)")
    -- A STANDALONE install's crawl is not stopped at the consent check — the
    -- scan-permission seam opens it for the player's own prices (Bridge.lua
    -- `ScanSweepAllowed`) — so "on" alone is the true confirmation there.
    if enabled and not self:MarketCollectionConsented() and not self:IsStandalone() then
        -- Turning the local switch ON cannot start a crawl that OnAuctionHouseShow
        -- stops at its consent check; confirming "on" alone would confirm something
        -- untrue — the rule the tooltip toggle is held to. The same cause /bbb scan
        -- and /bbb bmah name, WHICH closed state included: an AppData.lua carrying no
        -- policy at all (an addon manager's clean copy, or the app's first sync still
        -- to land) waits on the sync, and the app may well be signed in already.
        if self:CollectionPolicyUnwritten() then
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

-- ── The two record read-outs: /bbb ledger and /bbb dashboard (ES-LED-26) ────
--
-- WHAT THEY RENDER IS THE PLAYER'S OWN MONEY. Their transactions, their balances
-- and their own listings' asking prices are not market data (spec 06, and the
-- program's own reading of docs/workflow-plans-design.md section 4.2), and nothing
-- below reaches the price index, the delivered bucket or a scan. The one exception is
-- the dashboard's item value (owner 2026-09-25, "Yes, show prices"), which this file
-- does not compute: it prints the dashboard model's own figure, read through the
-- quote tier in Dashboard.lua, beside its source and age.
--
-- THEY READ PUBLISHED ACCESSORS AND DERIVE NOTHING. `BBB:LedgerState` and
-- `BBB:LedgerSummary` (Ledger.lua) are the store's own arithmetic;
-- `BBB:DashboardModel` (Dashboard.lua) is the one model the window section paints
-- too. A second arithmetic over one store is how one surface
-- comes to be confidently wrong about a sale the other has right — which is the
-- defect ES-LED-25 deleted from the Ledger section itself — so a read-out that
-- could not reach an accessor says so rather than computing a replacement.
--
-- THEIR OWN COMPACT VOCABULARY, not the two sections' footer sentences. This is the
-- choice `/bbb status` already made against the auction panel's: a chat line has a
-- length budget a panel does not, and WoW's chat frame wraps a 150-codepoint
-- sentence into rows with no hierarchy at all. The ONE key shared with a section is
-- the negative sign's word, for the reason `moneyText` gives.

-- What an unreadable amount renders as, and the same em dash `/bbb status`'s own
-- gold cell uses for one: layout rather than a sentence, so it carries no key.
local RECORD_NO_FIGURE = "—"

-- One money cell for a chat read-out.
--
-- `BBB:FormatMoney` (Bridge.lua) is TOTAL over whatever it is handed and answers
-- nil for a string, a table, NaN or a finite absurdity like 1e300 — which would
-- otherwise render as "9223372036854775807g 0s 0c" and read like a real balance.
--
-- A NEGATIVE is refused by that formatter BY CONTRACT, so the sign is a WORD after
-- the number rather than a minus faked into it, and it is read through
-- `UI/ViewLedger.lua`'s OWN key: a money string that lost its sign reads as a
-- profit, and two spellings of one sign is how two surfaces come to disagree about
-- the same loss.
local function moneyText(self, copper)
    local amount = tonumber(copper)
    if amount == nil or amount ~= amount then return RECORD_NO_FIGURE end
    if type(self.FormatMoney) ~= "function" then return RECORD_NO_FIGURE end
    if amount < 0 then
        local ok, text = pcall(self.FormatMoney, self, -amount)
        if not ok or type(text) ~= "string" then return RECORD_NO_FIGURE end
        return text .. " " .. BBB.LocaleLabel("UI_LEDGER_NET_DOWN", "down")
    end
    local ok, text = pcall(self.FormatMoney, self, amount)
    if not ok or type(text) ~= "string" then return RECORD_NO_FIGURE end
    return text
end

-- A count a `%d` may be handed. `BBB.FormatLabel` pcalls the format and falls back
-- to the raw template, so a nil here would print `%d` at a player; the floor and
-- the NaN test are the same guards every other counted line in this file carries.
local function countOf(value)
    local n = tonumber(value)
    -- The whole non-finite set is ONE rule rather than two: an infinity passes
    -- both `< 0` and `math.floor`, and `%d`'s cast of a non-finite double is
    -- ISA-dependent (`ScanAgeText` above records both answers), so the figure
    -- that reaches the player is fabricated rather than merely wrong. Same bound
    -- `shareCount` and `counted` already carry.
    if n == nil or n ~= n or n < 0 or n >= math.huge then return 0 end
    return math.floor(n)
end

-- One accessor read, feature-detected and pcall'd, answering a table or nil. Every
-- read in both read-outs goes through it: this handler is the one AceConsole does
-- not wrap, so an accessor that raised would take the whole `/bbb` surface.
local function readTable(self, name, argument)
    if type(self[name]) ~= "function" then return nil end
    local ok, answer = pcall(self[name], self, argument)
    if ok and type(answer) == "table" then return answer end
    return nil
end

-- Open the shell AT one section, and answer whether it actually got there.
--
-- SELECTED, not merely shown: `UI/Window.lua` builds a section's host on its first
-- selection, so the view a read-out reads does not exist until this returns true.
-- `true` is the PLAYER flag — typing the command is a choice, so the shell stores
-- this section as the one to open next time, the same rule a click on the nav rail
-- follows and the same flag `/bbb shop` passes.
--
-- Gated on the OUTCOME and never on the method, exactly as `openedShell` above is,
-- and pcall'd for the reason this file states at every arm.
local function selectedSection(self, id)
    if not openedShell(self) then return false end
    local frame = BBB.UI and BBB.UI.WindowFrame and BBB.UI.WindowFrame()
    if type(frame) ~= "table" or type(frame.Select) ~= "function" then return false end
    local ok, landed = pcall(frame.Select, frame, id, true)
    return ok and landed == id
end

-- The two refusals, each declared ONCE as a resolver holding its literal key and
-- its literal fallback: both are printed from two places (the builder's own arm and
-- the outer pcall below), and a second copy of a fallback is exactly the drift
-- `test_locales` exists to catch.
local function ledgerUnreadableText()
    return BBB.LocaleLabel("CMD_LEDGER_UNREADABLE",
        "This character's ledger could not be read.")
end

local function dashboardUnbuiltText()
    return BBB.LocaleLabel("CMD_DASHBOARD_UNBUILT",
        "The dashboard could not be built here, so there is nothing to read.")
end

-- `/bbb ledger`'s lines, in the order they print. Spec 06 section 9.11's list: the
-- range, the four figures, the row count, BOTH overflow counters, the capability
-- faults and the consent state — every one of them visible, none of them silent.
--
-- The range is EVERYTHING KEPT and says so, which is why this needs no clock and no
-- built section: `BBB:LedgerSummary` with no filter sums the whole store, and the
-- player picks a shorter window on the Ledger section itself. A chat read-out that
-- silently summed thirty days would be a different number under the same words.
local function ledgerLines(self)
    local lines = {}
    local state = readTable(self, "LedgerState")
    if state == nil then
        -- The store, not the section: an unreadable store is the one state in which
        -- there is no honest figure to print at all.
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

    -- STANDALONE MODE (Ledger.lua "Standalone mode"): no desktop app has ever written
    -- this install, so the rows live in a local store nothing uploads. Every row in it
    -- leaves after the retention window and none is dropped to make room, so the
    -- retention and upload counters below would describe rows it does not hold: it
    -- prints the Ledger section footer's own count and refusal sentences instead, the
    -- ones UI/ViewLedger.lua shows for the same store.
    local standalone = state.standalone == true
    -- Singular at one, each count its own phrase (BBB:ListingPhrase's rule).
    local rows, days = countOf(state.rows), countOf(state.retainDays)
    if standalone then
        local capacity = countOf(state.localCapacity or state.capacity)
        lines[#lines + 1] = rows == 1
            and BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_KEPT_ONE",
                "%d row of %d kept on this computer; a row is dropped after %d days, never"
                .. " to make room.", rows, capacity, days)
            or BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_KEPT_MANY",
                "%d rows of %d kept on this computer; a row is dropped after %d days, never"
                .. " to make room.", rows, capacity, days)
        -- The one loss a full local store has: the rows it refused. Nothing is said
        -- when there are none, because the count above already says nothing is dropped
        -- to make room.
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
            "%s of %d kept here, for up to %s",
            rows == 1 and BBB.FormatLabel("CMD_LEDGER_ROW_ONE", "%d row", rows)
                or BBB.FormatLabel("CMD_LEDGER_ROW_MANY", "%d rows", rows),
            countOf(state.capacity),
            days == 1 and BBB.FormatLabel("CMD_LEDGER_DAY_ONE", "%d day", days)
                or BBB.FormatLabel("CMD_LEDGER_DAY_MANY", "%d days", days))
        -- The history standalone mode left behind once a desktop app connected: the
        -- figures above sum it (`LedgerSummary` reads every row this file holds), and
        -- the count before this line is the drained store's alone, so the read-out
        -- names it in the Ledger footer's own sentence rather than total rows it does
        -- not count.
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

    -- THE FAULTS, and the two ways of having none. `BBB:MailInvoiceState` (Mail.lua,
    -- the sole invoice observer) reports `unread` until the first mail pass has
    -- LOOKED, and a zero from a pass that never ran would claim this client checked
    -- and found nothing — the distinction UI/ViewLedger.lua draws in the same words.
    local mail = readTable(self, "MailInvoiceState")
    local faults = 0
    local noClock = countOf(state.unkeyable)
    if noClock > 0 then
        faults = faults + 1
        lines[#lines + 1] = noClock == 1
            and BBB.FormatLabel("CMD_LEDGER_FAULT_NO_CLOCK_ONE",
                "%d observation went unrecorded: the game's server clock did not answer",
                noClock)
            or BBB.FormatLabel("CMD_LEDGER_FAULT_NO_CLOCK",
                "%d observations went unrecorded: the game's server clock did not answer",
                noClock)
    end
    local looked = mail ~= nil and mail.api ~= "unread"
    if looked then
        -- An invoice API that is absent, uncallable or raising is not a fault COUNT:
        -- nothing was miscounted, the client simply reports no sale invoices, and a
        -- player reading a clean fault list needs to know their sales are not there.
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
                    "%d placeholder invoice was seen and deliberately not booked", temp)
                or BBB.FormatLabel("CMD_LEDGER_FAULT_TEMP",
                    "%d placeholder invoices were seen and deliberately not booked", temp)
        end
    end
    if faults == 0 then
        lines[#lines + 1] = looked
            and BBB.LocaleLabel("CMD_LEDGER_FAULTS_NONE",
                "Nothing the game reported went unrecorded.")
            or BBB.LocaleLabel("CMD_LEDGER_FAULTS_UNREAD",
                "No mailbox has been read yet, so nothing is known about sale invoices.")
    end

    -- The kill switch first, because it is the stronger claim: with recording off
    -- there is nothing NEW to sync, and reporting only the lane would tell a player
    -- their entries are on their way while none are being written.
    if state.enabled ~= true then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_LEDGER_LANE_OFF",
            "Transaction recording is switched off, so nothing new is written.")
    end

    -- Standalone mode has no transaction lane and no app to turn one on in: the line
    -- says the addon runs on its own and shares nothing, and only while it records.
    if standalone then
        if state.enabled == true then
            lines[#lines + 1] = BBB.LocaleLabel("UI_LEDGER_FOOTER_STANDALONE",
                "Running without the desktop app: transactions are"
                .. " recorded on this computer, and nothing is shared.")
        end
        return lines
    end

    -- THREE consent states, not two. `BBB:LedgerSyncAllowed` is ES-WIRE-33's
    -- accessor and is feature-detected here, failing CLOSED: an addon whose Bridge
    -- predates it has not been TOLD anything about the lane, which is not the same
    -- fact as a lane the player switched off, and neither one may read "granted".
    local consent
    if type(self.LedgerSyncAllowed) == "function" then
        local ok, allowed = pcall(self.LedgerSyncAllowed, self)
        if ok then consent = allowed == true end
    end
    if consent == nil then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_LEDGER_SYNC_UNKNOWN",
            "The desktop app has not said whether the transaction"
            .. " lane is on, so nothing leaves this computer.")
    elseif consent then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_LEDGER_SYNC_ON",
            "The transaction lane is on.")
    else
        lines[#lines + 1] = BBB.LocaleLabel("CMD_LEDGER_SYNC_OFF",
            "These entries stay on this computer. Turn the"
            .. " transaction lane on in the desktop app.")
    end
    return lines
end

-- `/bbb dashboard`'s lines: the dashboard's own model in chat — gold, the range's
-- change and profit, what the items held are worth, the player's own listings and
-- what is waiting in each section.
--
-- ONE MODEL, TWO RENDERINGS. Every figure comes from `BBB:DashboardModel`
-- (Dashboard.lua), the read the window section paints, at the range and scope the
-- player last chose there (`BBB:DashboardStoredView`). A read-out that re-derived a
-- figure would be a second opinion about the same stores, which is how chat and
-- window would come to disagree. An unreadable model is one sentence, not a
-- half-rendered report.
--
-- THE ITEM VALUE IS A PRICE, and it prints the way the window shows it: through the
-- model's quote reads only, beside its source and age, and only while a price window
-- is open. With none open, or the kill switch off, the line says so instead.
local function dashboardLines(self)
    if type(self.DashboardModel) ~= "function" then return { dashboardUnbuiltText() } end
    local stored = readTable(self, "DashboardStoredView") or {}
    local ok, model = pcall(self.DashboardModel, self, stored.range, stored.scope)
    if not ok or type(model) ~= "table" then return { dashboardUnbuiltText() } end
    local lines = {}

    local gold = type(model.gold) == "table" and model.gold or {}
    local characters = type(model.characters) == "table" and #model.characters or 0
    if type(gold.now) == "number" then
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
    -- that runs into the separator ("change — · profit").
    local change = type(gold.change) == "number" and moneyText(self, gold.change) or nil
    if change and change ~= RECORD_NO_FIGURE then
        lines[#lines + 1] = BBB.FormatLabel("CMD_DASHBOARD_RANGE",
            "%s: change %s · profit %s (sold %s, spent %s, fees %s)",
            rangeText or tostring(range.id or "—"), change,
            ledgerMoney(ledger.net), ledgerMoney(ledger.sales),
            ledgerMoney(ledger.purchases), ledgerMoney(ledger.fees))
    else
        lines[#lines + 1] = BBB.FormatLabel("CMD_DASHBOARD_RANGE_NO_CHANGE",
            "%s: profit %s (sold %s, spent %s, fees %s)",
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
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_ITEMS_OFF", "Items: values are off.")
    elseif items.state == "closed" and items.pool == false then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_ITEMS_NO_POOL",
            "Items: there are no prices for this realm.")
    elseif items.state == "closed" then
        lines[#lines + 1] = BBB.LocaleLabel("CMD_DASHBOARD_ITEMS_CLOSED",
            "Items: no prices are open right now.")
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
        lines[#lines + 1] = BBB.FormatLabel("CMD_DASHBOARD_AUCTIONS",
            "your auctions: %d listed, %s asked in total",
            countOf(auctions.count), moneyText(self, auctions.asked))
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

-- Print one read-out, and survive it. Both builders are pure reads over accessors
-- that are already pcall'd one at a time, but this handler is the one AceConsole
-- does not wrap and a builder that raised would take `/bbb` whole — so the outer
-- pcall answers with that surface's OWN refusal sentence rather than with silence.
-- Its own refusal per read-out: an unreadable dashboard told in the ledger's words
-- points a player at the wrong store.
local function printRecordLines(self, build, refuse)
    local ok, lines = pcall(build, self)
    if not ok or type(lines) ~= "table" or #lines == 0 then
        self:Print(refuse())
        return false
    end
    for i = 1, #lines do
        -- The hanging indent is layout and lives here, exactly as the help block's
        -- and the roster's do.
        self:Print("  " .. lines[i])
    end
    return true
end

-- ── The four logistics arms' helpers (spec 07 section 9.8, story ES-LOG-20) ──

-- Which shell section `/bbb logistics <word>` names, or nil for a word this build
-- does not ship. DERIVED from `Logistics.lua`'s own published section list rather
-- than from a copy minted here: a section added there is reachable from the command
-- the day it lands, and a build without the file answers nil for every word — which
-- is what sends the whole arm to the command list like any other unusable
-- subcommand.
--
-- `moves` is the one alias, and it is the SPEC's spelling (section 9.8 writes
-- `/bbb logistics [moves|mail|vendor|destroy]`) against the SHELL's section id
-- (`warehouse`, UI/Window.lua's nav row). Both are accepted rather than one being
-- corrected, because a player reads the family's word on the surface and the id
-- nowhere.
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

-- The continuations of `allow` that are NOT a character name (BBB-430-103).
--
-- The handler strips all whitespace, so `/bbb logistics allowed` and `/bbb
-- logistics allow list` arrive as the single tokens "logisticsallowed" and
-- "logisticsallowlist" — indistinguishable from `/bbb logistics allow ed` and
-- `/bbb logistics allow list`. The prefix captured `ed` and `list` and the arm
-- below WROTE them: a plausible mistype spending one of the twenty-four slots on
-- the store spec 07 section 9.4 calls the real protection against an
-- unrecoverable delivery to a stranger, and pre-authorising staging for whatever
-- character bears that name on this realm-faction.
--
-- Whitespace cannot recover the boundary, so the reservation is a CLOSED set
-- derived by a rule rather than by taste: the words that turn `allow` into
-- another form of ITSELF — its inflections, and the compound this surface is
-- named after. A capture in this set is not a name, the arm is not entered, and
-- the token reaches the command list like every other unusable subcommand.
--
-- THE COST, stated: a character genuinely called Ed or List cannot be added by
-- the bare form. The qualified spelling reaches them — `/bbb logistics allow
-- Ed-Atiesh` carries a hyphen and collides with nothing — and that is the right
-- side to err on, because the failure this store exists to prevent is a name
-- being on the list that the player never meant to put there.
local LOGISTICS_ALLOW_RESERVED = {
    s = true, ed = true, ing = true, list = true, listed = true,
}

-- A name the player typed, restored to the shape the client shows. The handler
-- lowercases every input before any arm sees it (the whitespace strip on its first
-- line is what makes single-token arguments readable at all), so an allowlist that
-- echoed the argument back would answer "mizeguy" for a character called Mizeguy.
-- The STORED key is folded either way — `BBB:AllowMailRecipient` folds it — so this
-- is presentation and nothing else, and it capitalises each hyphen- or
-- space-separated segment: `Name-Realm` is the shape a cross-realm recipient arrives
-- in, and a WoW Forever name is a first and a last name joined by a space.
local function displayName(name)
    if type(name) ~= "string" then return nil end
    return (name:gsub("[^%-%s]+", function(part)
        return part:sub(1, 1):upper() .. part:sub(2)
    end))
end

-- Blizzard's addon compartment entry point is published from Constants.lua, which is
-- FIRST in every TOC and needs no external libs — never from here, because this file
-- can return before its own last line (the AceAddon guard at the top), and never from
-- AuctionTab.lua, which two TOCs omit. The name, the pcall and the reason the
-- global sits outside the addon's own `BootyBayBroker` prefix are all argued there.
function BBB:OnSlashCommand(input)
    -- The ONE argument read before the strip below: the name `/bbb logistics allow`
    -- is given. A WoW Forever name is a first and a last name joined by a space and
    -- the mail adapter folds a recipient keeping it, so a stripped "mizeguy" could
    -- never match a recipient spelled "Mize Guy". Runs of whitespace collapse to one
    -- space; the arm below still selects on the stripped token, so which arm runs is
    -- unchanged and only the name it stores keeps its space.
    local rawAllowName = type(input) == "string"
        and input:lower():match("^%s*logistics%s*allow%s+(.-)%s*$") or nil
    if rawAllowName then rawAllowName = rawAllowName:gsub("%s+", " ") end
    -- The SECOND argument read before the strip: `/bbb shop add <item> [qty] [price]`
    -- (owner 2026-09-25, "shopping lists should also be buildable in game"). An item
    -- link is case-sensitive markup with spaces inside its name, and a price is
    -- written "12g 40s", so the whole tail is kept as typed and parsed by the surface
    -- that owns the lists (UI/Shopping.lua's ShoppingSlashAdd). Matched on the words
    -- `shop` and `add` in any case, with or without the space between them, and with
    -- or without one before a shift-clicked link (which opens with `|`).
    local rawShopAdd = type(input) == "string"
        and input:match("^%s*[Ss][Hh][Oo][Pp]%s*[Aa][Dd][Dd]%f[%s%z|](.-)%s*$") or nil
    -- The THIRD: what the player typed, trimmed and with runs of whitespace collapsed,
    -- for the "not a command" echo alone. The stripped token below selects the arm;
    -- echoed, it read "'logisticsfoo' isn't a BootyBayBroker command." for
    -- `/bbb logistics foo`, a word the player never typed.
    local typed = type(input) == "string"
        and (input:match("^%s*(.-)%s*$"):gsub("%s+", " ")) or ""
    input = (input or ""):lower():gsub("%s+", "")
    -- `/bbb pace fast` arrives here as the single token "pacefast": the line above
    -- strips ALL whitespace, so this is the one subcommand that carries an argument
    -- and it cannot be found by splitting on a space. Captured before the chain
    -- because a Lua elseif arm cannot fall through once entered, and an unusable
    -- pace argument has to reach the command list like every other unusable
    -- subcommand. Empty capture (`/bbb pace`) is the report-only form; nil means
    -- this is not a pace command at all.
    local paceArg = input:match("^pace(%a*)$")
    -- `/bbb tasks ack 2` arrives as the single token "tasksack2", the same
    -- whitespace-stripped shape the pace argument takes and captured for the
    -- same reason: an elseif arm cannot fall through once entered. Digits
    -- only — the action resolves the number against the display order `/bbb
    -- tasks` prints. Empty capture (`/bbb tasks ack`) reaches the action,
    -- which answers with usage; nil means this is not an acknowledge at all
    -- (a bare "tasks" never matches, so the read-only arm below is
    -- untouched).
    local taskAckArg = input:match("^tasksack(%d*)$")
    -- `/bbb record on` arrives as the single token "recordon", the same
    -- whitespace-stripped shape the two captures above take, and captured here for
    -- the same reason: an elseif arm cannot fall through once entered, so an arm
    -- that matched a bare "record" could never see the argument. Letters only —
    -- `on`, `off` and `dump` are the three the recorder understands and the empty
    -- capture (`/bbb record`) reaches the action, which answers with usage. A token
    -- carrying a digit matches nothing here and reaches the command list like every
    -- other unusable subcommand.
    local recordArg = input:match("^record(%a*)$")
    -- `/bbb craft reset` arrives as the single token "craftreset", the same
    -- whitespace-stripped shape the three captures above take, and captured here for
    -- the same reason: a Lua elseif arm cannot fall through once entered, so an arm
    -- that matched a bare "craft" could never see the argument. Letters only —
    -- every word the craft ladder understands is letters or nothing at all, and
    -- WHICH of them it understands is not stated here (see below). A token carrying
    -- a digit matches nothing here and reaches the command list like every other
    -- unusable subcommand.
    local craftArg = input:match("^craft(%a*)$")
    -- WHICH WORDS THOSE ARE IS THE ADAPTER'S ANSWER, NOT THIS FILE'S, and it is read
    -- HERE — inside the handler, on the call — rather than captured at load, for the
    -- reason every cross-file read in this ladder is: `CraftAdapter.lua` loads after
    -- `Core.lua` (it is last of the addon's own sources), so a set captured at module
    -- load would be nil on every client. R2-UI-G had to spell the two words here
    -- because that file was out of its scope, which left one vocabulary in two files;
    -- `BBB.CRAFT_SLASH_WORDS` is now the one spelling and this is its only reader.
    --
    -- A build whose adapter did not load publishes no set, and the absence has to
    -- fail the CONDITION rather than index a nil: this handler is the one AceConsole
    -- does not wrap, so the type guard is what sends that client to the command list
    -- instead of raising out of the ladder.
    local craftWord = false
    if craftArg ~= nil and type(BBB.CRAFT_SLASH_WORDS) == "table" then
        craftWord = BBB.CRAFT_SLASH_WORDS[craftArg] == true
    end
    -- `/bbb autoscan off` arrives as the single token `autoscanoff`, the same
    -- whitespace-stripped shape the four captures above take, and captured here for
    -- the same reason: a Lua elseif arm cannot fall through once entered, so the
    -- toggle arm below — which matches the bare word — could never see the argument,
    -- and both explicit forms reached the command list while the crawl kept running.
    -- Letters only; the empty capture is the bare toggle and is left to that arm.
    local autoscanArg = input:match("^autoscan(%a*)$")
    -- `/bbb logistics allow Mizeguy-Atiesh` arrives as the single token
    -- "logisticsallowmizeguy-atiesh", the same whitespace-stripped shape the four
    -- captures above take, and captured here for the same reason: a Lua elseif arm
    -- cannot fall through once entered. The class carries the HYPHEN as well as
    -- letters, because `Name-Realm` is the shape a cross-realm recipient arrives in
    -- and a class of letters alone would read one as an unusable subcommand. The
    -- empty capture (`/bbb logistics allow`) is the read-only form.
    --
    -- CAPTURED BEFORE the section word below and matched ahead of it, because
    -- "allowmizeguy" is letters and would otherwise be read as a section name.
    --
    -- A RESERVED continuation is dropped to nil here rather than refused in the
    -- arm, and that placement is the point: an elseif arm cannot fall through
    -- once entered, so a token this surface reserves has to fail the CONDITION
    -- to reach the command list. LOGISTICS_ALLOW_RESERVED argues which words.
    --
    -- THE CLASS IS BYTES, NOT ASCII LETTERS. WoW's Lua matches `%a` against ASCII
    -- alone, so a name in any other script — every character on a Russian realm, an
    -- EU "Zoë" — failed the capture, fell to the command list as an unknown command,
    -- and could never reach the only way to allow it. Every byte of a UTF-8
    -- character outside ASCII is 128 or above, so that range goes in beside the
    -- letters; the digits go in because the realm half of `Name-Realm` can carry
    -- them (a beta realm's own name does). What a name may be is still the store's
    -- to say (`BBB:AllowMailRecipient` answers `invalid_name`).
    local logisticsAllowArg = input:match("^logisticsallow([%w%-\128-\255]*)$")
    if logisticsAllowArg ~= nil and LOGISTICS_ALLOW_RESERVED[logisticsAllowArg] then
        logisticsAllowArg = nil
    end
    -- `/bbb logistics`, `/bbb logistics mail` and `/bbb logistics ignored` share one
    -- capture and split into their own arms below. Letters only: the section words
    -- and `ignored` are all one word, and a token carrying anything else reaches the
    -- command list like every other unusable subcommand.
    local logisticsArg = input:match("^logistics(%a*)$")
    -- `/bbb screen`, `/bbb screen on` and `/bbb screen off` (ScreenExport.lua, lane D),
    -- captured here for the reason the captures above are. Any other tail is nil, so
    -- it reaches the command list.
    local screenArg = input:match("^screen(%a*)$")
    if screenArg ~= nil and screenArg ~= "" and screenArg ~= "on" and screenArg ~= "off" then
        screenArg = nil
    end
    -- `/bbb peers on`, `off` and `ask` arrive as one token, captured for the craft
    -- arm's reason; which words count is PeerPrices.lua's `BBB.PEER_SLASH_WORDS`, read
    -- at call time, so an unknown word fails the condition and reaches the list.
    local peersArg = input:match("^peers(%a*)$")
    local peersWord = peersArg ~= nil and type(BBB.PEER_SLASH_WORDS) == "table"
        and BBB.PEER_SLASH_WORDS[peersArg] == true
    -- The THREE preferences this handler reads, resolved once each, ahead of every
    -- arm. Seven arms below asked `self.db and type(self.db.profile.X) == "table"`,
    -- which guards the DB and then indexes `profile` unconditionally; ProfileTable is
    -- that whole test, and a nil answer means the identical thing the old spelling's
    -- false meant — the cell is unreadable, so no arm may assert it.
    --
    -- Hoisted rather than read per arm because this is the FIRST statement of the
    -- handler after the input is normalized: a saved `profile` section AceDB cannot
    -- layer defaults over used to raise on this line and take the entire `/bbb`
    -- surface with it. This handler is the one AceConsole does not wrap, and it is
    -- the surface that argues that fact about itself most often. All three are the
    -- LIVE tables, which the three toggle arms below write `.enabled` through.
    local scannerPref = self.ProfileTable and self:ProfileTable("scanner")
    local tooltipPref = self.ProfileTable and self:ProfileTable("tooltip")
    local bagsPref = self.ProfileTable and self:ProfileTable("bags")
    -- The FOURTH sub-table, and the one whose guard is a different shape: `shopping`
    -- is created on the first player write and is deliberately outside DB_DEFAULTS
    -- (the `db.profile.ui` precedent — AceDB's logout sweep strips every field equal
    -- to the running build's default), so ABSENCE is the ordinary state of a fresh
    -- install and must not close the command. What closes it is a truthy NON-TABLE,
    -- the scalar AceDB's copyDefaults leaves alone and every read of the section
    -- would throw on — in the one handler AceConsole does not wrap.
    local shoppingReadable = profileSectionReadable(self, "shopping")
    -- The two RECORD sub-tables, each read on its own for the reason the three
    -- above are: a corrupt `ledger` scalar must close the ledger command and leave
    -- the dashboard alone, which is this ladder's per-sub-table rule rather than a
    -- style. Both take the `shopping` shape, not the `scanner` one — `db.profile
    -- .ledger` and `db.profile.dashboard` are written by `UI/ViewLedger.lua` and
    -- `UI/ViewDashboard.lua` on the first PLAYER change and are outside DB_DEFAULTS,
    -- so ABSENCE is the ordinary state of a fresh install and only a truthy
    -- non-table closes the arm.
    local recordReadable = {
        ledger = profileSectionReadable(self, "ledger"),
        dashboard = profileSectionReadable(self, "dashboard"),
    }
    -- The FIFTH and SIXTH sub-tables, read exactly as `shopping` is and for the same
    -- reason. `logistics` holds the player's own "skip always" list (spec 07 section
    -- 5.5, `Logistics.lua`'s store) and `locations` is the coverage read-out's own
    -- section; both are created on a first player write and are ABSENT on a fresh
    -- install, so absence must not close the command. A truthy NON-TABLE does — the
    -- scalar AceDB's copyDefaults leaves alone and every read of the section would
    -- throw on, in the one handler AceConsole does not wrap.
    --
    -- TWO READS RATHER THAN ONE, which is the ladder's rule rather than a style: the
    -- three `logistics` arms and the `locations` arm are four arms with four guards,
    -- and a shared read would let one unreadable section close a command that never
    -- touches it.
    local logisticsReadable = profileSectionReadable(self, "logistics")
    local locationsReadable = profileSectionReadable(self, "locations")
    -- Resolved once, ahead of the arms, because the section word decides whether the
    -- opener arm is entered at all: a word this build does not ship has to reach the
    -- command list, and an arm that resolved it in its BODY could not fall through.
    local logisticsSection = nil
    if logisticsArg ~= nil then
        logisticsSection = logisticsSectionFor(self, logisticsArg)
    end
    -- BARE `/bbb` OPENS THE SHELL, and this arm sits AHEAD of the chain because it
    -- answers the empty input the chain's own `else` treats as the help block.
    --
    -- GATED ON THE OUTCOME, NEVER ON THE METHOD. BBB:ToggleUIWindow is published on
    -- every load, including under BBB.UI_SHELL_ENABLED = false where it answers
    -- false, so asking whether the method EXISTS would say nothing about whether a
    -- window opened. A falsy answer — the shell severed by the kill switch, a client
    -- that refused CreateFrame, a window that never built — falls through to the
    -- command list below, so a player never loses the only discovery path this addon
    -- has. `/bbb help` and `/bbb ?` are deliberately NOT routed here: they are the
    -- block, and a player who typed the word for it gets it.
    --
    -- Its own pcall, like every other arm here: this handler is the one AceConsole
    -- does not wrap, so a raise inside the shell would take the whole `/bbb` surface
    -- with it.
    if input == "" and self.ToggleUIWindow then
        local opened, shown = pcall(self.ToggleUIWindow, self)
        if opened and shown then return end
    end
    -- The `scanner` table guard the autoscan branch below carries applies here too.
    -- It is NO LONGER a guard against a throw: StartScan reads the same cell through
    -- the same ProfileTable now, which answers nil for a corrupt scalar and cannot
    -- raise, so the hazard this arm used to be argued from is gone. What survives is
    -- the rule every rung of this surface is held to — an unreadable preference is
    -- not a state the command asserts. Falling through to the command list sends the
    -- player to closedSubcommandText, which NAMES the unreadable cell; starting a
    -- scan here would silently pick the defaults on their behalf instead.
    --
    -- THE PANEL'S "Scan now" DELIBERATELY DOES NOT SHARE THIS ARM. It calls
    -- BBB.StartScan directly (AuctionTab.lua), so it runs the manual boost on an
    -- install whose preference cannot be read — which is the point: the manual boost
    -- never consults the switch, and the panel is the escape hatch such an install
    -- has. The two paths differ on purpose; do not "resolve" the difference by
    -- dropping this guard or by gating the button
    -- (test_auction_tab.lua pins the button's half).
    if input == "scan" and BBB.IS_CLASSIC and self.StartScan
        and scannerPref then
        self:StartScan(true) -- explicit manual boost (prints progress)
    elseif input == "characters" and self.PrintCharacterStatus then
        self:PrintCharacterStatus()
    elseif input == "bmah" and self.PrintBmahStatus then
        self:PrintBmahStatus()
    -- The Wave 1 read-only task list (workflow-plans design §3.7). Offered on
    -- every flavor — plans are not a price feature and are not gated on a
    -- price pool, a scan lane, or any collection consent (delivery and
    -- collection are separate axes; the display gates itself at read time
    -- through the plan family's own choke point in Bridge.lua). The printer is
    -- the feature-detect: Bridge.lua ships in every TOC, so a nil method means
    -- a build without the plan surface, and the token then falls through to the
    -- command list like every other unusable subcommand.
    -- The acknowledge action (WorkflowReceipts.lua, workflow-plans design
    -- §3.6): the one Wave 1 command that acts on the task list. Gated on the
    -- method exactly as the printer arm below is — a build without the
    -- collector falls through to the command list like every other unusable
    -- subcommand — and on nothing else: consent, plan state and index
    -- validity are the ACTION's answers, spoken to the player, because a
    -- consent-off install typing a valid acknowledge must hear why nothing
    -- was recorded rather than "not a command".
    elseif taskAckArg and self.AcknowledgeWorkflowTask then
        self:AcknowledgeWorkflowTask(taskAckArg)
    elseif input == "tasks" and self.PrintWorkflowTasks then
        -- The read-time receipt sweep, BEFORE the printer: `/bbb tasks` is
        -- the read that surfaces an expiry, and exit-matrix row 1's receipt
        -- half writes the once-per-sequence plan_rejected(expired) row at
        -- exactly that read. Guarded like every cross-file call here; the
        -- sweep prints nothing.
        if self.CaptureWorkflowPlanReceipts then self:CaptureWorkflowPlanReceipts() end
        self:PrintWorkflowTasks()
    -- The four `/bbb tasks` DIAGNOSTIC sub-arms (ES-WIRE-24, spec 02 §9.2). Each is
    -- its own `elseif` behind its own guard, because this handler is the one
    -- AceConsole does not wrap: an arm sharing a guard with its neighbour would let
    -- one absent file cost all four, and a raise here costs the whole `/bbb`
    -- surface. Gated on the METHOD and on nothing else — these are read-only
    -- read-outs over accessors other files publish, so no consent axis, price pool
    -- or upload lane has anything to say about them, and a build whose file failed
    -- to load falls through to the command list like every other unusable
    -- subcommand.
    --
    -- Deliberately NOT in the help block below, for the reason `probe`, `verify` and
    -- `record` are not: every row there is a command a player has a reason to type,
    -- and these four answer a wall of diagnostic tokens for a bug report.
    elseif input == "tasksadapters" and self.PrintWorkflowAdapters then
        self:PrintWorkflowAdapters()
    elseif input == "tasksreceipts" and self.PrintWorkflowQueues then
        self:PrintWorkflowQueues()
    elseif input == "taskssupport" and self.PrintWorkflowSupport then
        self:PrintWorkflowSupport()
    elseif input == "taskssearch" and self.PrintWorkflowSearchBudget then
        self:PrintWorkflowSearchBudget()
    -- The read-only capability probe (Probe.lua, story ECW-B1). Offered on every
    -- flavor, and gated on nothing but the method: the probe reads THIS CLIENT's
    -- API surface, so no consent axis, price pool or upload lane has anything to
    -- say about it, and a build without the file falls through to the command list
    -- like every other unusable subcommand. Deliberately NOT in the help block
    -- below: every row there is a command a player has a reason to type, and this
    -- one answers a wall of API tokens for a bug report or a capability-evidence
    -- file (docs/research/wow-api-capability-matrix-20260825.md § A.1).
    elseif input == "probe" and self.RunCapabilityProbe then
        self:RunCapabilityProbe()
    -- The read-only action-capability readout (Verify.lua, story ES-HVR-13). Beside
    -- the probe arm above and gated the same way — on the method alone. It reads
    -- which of this addon's action families can run on THIS client and issues no
    -- server request, so no consent axis, price pool or upload lane has anything to
    -- say about it, and a build without the file falls through to the command list
    -- like every other unusable subcommand. Deliberately NOT in the help block for
    -- the reason the probe arm gives: every row there is a command a player has a
    -- reason to type, and this one answers a wall of capability tokens for an
    -- in-client verification checklist.
    elseif input == "verify" and self.RunActionVerify then
        self:RunActionVerify()
    -- `/bbb shop add` — its own arm, gated on the method alone: adding to the
    -- player's own list needs no window, and the answer is a chat sentence either
    -- way (what was added, or why not). Ahead of the bare `shop` arm, whose token is
    -- only ever the stripped `shop`.
    elseif rawShopAdd ~= nil and self.ShoppingSlashAdd then
        pcall(self.ShoppingSlashAdd, self, rawShopAdd)
    -- Guided buying's surface (UI/Shopping.lua, spec 04 section 9.8). Offered on
    -- every flavor, because a plan's buy tasks deliver everywhere, and a client with
    -- no auction panel reaches the surface through the dock's companion frame and the
    -- standalone window.
    --
    -- ITS OWN `elseif`, ITS OWN GUARD, ITS OWN SUB-TABLE, which is the ladder's rule
    -- rather than a style: this handler has no outer error boundary, so an arm
    -- sharing a guard with its neighbour lets one absent file cost both. The
    -- feature detect is `ShoppingRefresh` — the surface's own published method, so a
    -- build whose file failed to load falls through to the command list like every
    -- other unusable subcommand — and `ShowUIWindow` for the shell that hosts it.
    --
    -- GATED ON THE OUTCOME, exactly as bare `/bbb` is: `ShowUIWindow` answers false
    -- under the shell's kill switch, on a client that refused CreateFrame and on a
    -- window that never built, and in every one of those there is nothing to select
    -- a section in. Its own pcall for the reason this file states five times.
    --
    -- THE OPEN HAPPENS IN THE CONDITION, and deliberately — the same shape `/bbb
    -- pace` uses for its set. A Lua `elseif` arm cannot fall through once entered,
    -- so an arm that opened the window in its BODY and failed would answer a player
    -- with silence; asking `ShowUIWindow` in the condition makes a false answer
    -- reach the command list, which is what an unusable subcommand must do.
    elseif input == "shop" and shoppingReadable and self.ShoppingRefresh
        and openedShell(self) then
        local frame = BBB.UI and BBB.UI.WindowFrame and BBB.UI.WindowFrame()
        -- `true` is the PLAYER flag: typing the command is a choice, so the shell
        -- stores this section as the one to open next time — the same rule a click
        -- on the nav rail follows.
        if type(frame) == "table" and type(frame.Select) == "function" then
            pcall(frame.Select, frame, "shopping", true)
        end
    -- The post queue (UI/Auctioning.lua, spec 03 §9.5). Offered on every flavor,
    -- because a plan's `post` tasks deliver everywhere, and a client with no auction
    -- panel reaches the section through the dock's companion frame and the
    -- standalone window.
    --
    -- GATED ON THE METHOD ALONE, which is what §9.5 asks for and what makes this arm
    -- different from `/bbb shop` above: `shop` is gated on the OUTCOME and reaches
    -- the command list where no window opened, while a build that HAS this file has
    -- something true to say either way — the lane's own state sentence. A build
    -- WITHOUT the file falls through to the command list like every other unusable
    -- subcommand. It reads and writes no preference, so this arm creates no
    -- `ProfileTable` sub-table: an empty saved table would spend the account file's
    -- constant-table budget on a setting that does not exist. Its own guard and its
    -- own pcalls, because this handler is the one AceConsole does not wrap.
    elseif input == "auctioning" and self.AuctioningRefresh then
        if openedShell(self) then
            local frame = BBB.UI and BBB.UI.WindowFrame and BBB.UI.WindowFrame()
            -- `true` is the PLAYER flag: typing the command is a choice, so the
            -- shell stores this section as the one to open next time — the same
            -- rule a click on the nav rail follows.
            if type(frame) == "table" and type(frame.Select) == "function" then
                pcall(frame.Select, frame, "auctioning", true)
            end
        else
            -- THE SECTION'S OWN SENTENCE, resolved through the section's own
            -- resolver, so chat and the panel cannot drift into describing one lane
            -- as two states. Both reads are pcall'd and type-checked for the reason
            -- this file states five times. `ready` is the one member of the closed
            -- set with no sentence — the section says it by rendering its rows and
            -- arming its button — so it gets the only line chat can say about it,
            -- and anything we could not read gets the line that claims nothing.
            local state
            local okState, answer = pcall(self.AuctioningState, self)
            if okState and type(answer) == "string" then state = answer end
            local sentence
            if state and BBB.UI and type(BBB.UI.AuctioningStateLabel) == "function" then
                local okText, text = pcall(BBB.UI.AuctioningStateLabel, state)
                if okText and type(text) == "string" then sentence = text end
            end
            if sentence == nil and state == "ready" then
                sentence = BBB.LocaleLabel("CMD_AUCTIONING_READY",
                    "Your post queue is ready; open the auction house to work it.")
            end
            self:Print(sentence or BBB.LocaleLabel("CMD_AUCTIONING_UNAVAILABLE",
                "The post queue could not be read here."))
        end
    -- The cancel scan (UI/CancelScan.lua, spec 03 §9.5), gated on the method alone
    -- exactly as the arm above is. What it presses is the section's own rescan, and
    -- that press is a READ: it searches the market for the player's own listings and
    -- PROPOSES cancels. Nothing is cancelled from here — every cancel is still one
    -- confirmation on one row in the section, which is the assisted-execution
    -- boundary rather than a detail of this arm.
    elseif input == "cancelscan" and self.CancelScanRescan then
        local okState, state = pcall(self.CancelScanState, self)
        -- THE THREE STATES THE SECTION'S OWN LADDER RESOLVES AHEAD OF THE LANE'S
        -- REFUSALS, each printed in the section's own words. Asked BEFORE the press
        -- rather than after it: the press refuses with a token, and these are the
        -- sentences those tokens mean. The section's own read decides, never a second
        -- probe here — it latches the visit on its own frame, so it is the one thing
        -- that knows what the sweep would see.
        --
        -- (`no_plan` has since gone: with no cancel task the section scans the player's
        -- own listings, and `no_listings` is the state with nothing to scan.)
        -- `no_plan` and `wrong_scope` were missing and that cost the arm its honesty:
        -- `CancelScanRescan` collapses "no plan at all" and "the plan moved on" into
        -- `plan_stale`, so a first-time player standing at an open auction house was
        -- told their plan was OUT OF DATE and sent to re-sync one that never existed
        -- — while the Cancel panel two inches away said the opposite about the same
        -- state. The keys are the SECTION'S, resolved here rather than re-spelled: a
        -- fourth wording of one refusal is how a player comes to believe there are
        -- four states. `plan_stale` stays honest on the press for a uid that went
        -- away mid-session, which is why the rescan path keeps it.
        local stateText
        if okState then
            if state == "ah_closed" then
                stateText = BBB.LocaleLabel("CMD_CANCELSCAN_CLOSED",
                    "Open the auction house first. The cancel scan"
                    .. " reads the listings in front of you.")
            elseif state == "no_listings" then
                -- No plan is needed any more (the lane scans the player's own listings
                -- under their own posting rules); with nothing listed there is simply
                -- nothing to scan, and the sentence says what to do in game.
                stateText = BBB.LocaleLabel("AUC_CANCEL_NO_LISTINGS",
                    "You have nothing listed here. Post from your"
                    .. " bags on the Auctioning tab, then scan.")
            elseif state == "wrong_scope" then
                stateText = BBB.LocaleLabel("AUC_CANCEL_WRONG_SCOPE",
                    "these cancel tasks belong to another character or realm.")
            end
        end
        if stateText then
            self:Print(stateText)
        else
            local okRan, started, reason = pcall(self.CancelScanRescan, self)
            if okRan and started == true then
                self:Print(BBB.LocaleLabel("CMD_CANCELSCAN_STARTED",
                    "Checking your own listings against the market."))
            else
                -- THE LANE'S OWN WORDS, in the lane's own sentences, through the
                -- THREE homes `AHCancel.lua` names in its own comment and in the
                -- order it names them: the cancel lane's refusals
                -- (`AHCancelRefusalText`), the coordinator's readiness words
                -- (`AHReadyText` — `throttled` and the generation refusals) and the
                -- choke's shared ones (`ActionReasonText`). None is re-spelled here,
                -- because a fourth home for one refusal is how a player comes to
                -- believe they are four different states. Each is feature-detected
                -- and pcall'd like every cross-file read on this surface; a word no
                -- resolver knows, and a raise, both land on the one line that claims
                -- nothing rather than echoing a token at the player.
                local sentence
                if okRan and type(reason) == "string" then
                    for _, resolver in ipairs(CANCEL_SCAN_REFUSAL_RESOLVERS) do
                        if sentence == nil and type(self[resolver]) == "function" then
                            local okText, text = pcall(self[resolver], self, reason)
                            if okText and type(text) == "string" then sentence = text end
                        end
                    end
                end
                self:Print(sentence or BBB.LocaleLabel("CMD_CANCELSCAN_UNAVAILABLE",
                    "The cancel scan did not start, and the reason could not be read."))
            end
        end
    -- The crafting arm (CraftAdapter.lua, story ES-CRAFT-19), on every flavor and
    -- gated on the ONE named predicate the adapter publishes — the shape spec 05
    -- §9.8 asks for, and the same shape the two arms above take. `/bbb craft` opens
    -- the shell at the Crafting section and prints the read-only ladder where the
    -- shell is unavailable; `/bbb craft reset` clears the session refusal latch and
    -- says what set it. Neither reads or writes a preference, so this arm creates no
    -- `ProfileTable` sub-table: an empty saved table would spend the account file's
    -- constant-table budget on a setting that does not exist. A build without the
    -- adapter falls through to the command list like every other unusable
    -- subcommand, and the arm carries its own guard because this handler is the one
    -- AceConsole does not wrap.
    --
    -- ENTERED ONLY ON A WORD THE LADDER UNDERSTANDS (BBB-430-124). The capture
    -- takes any trailing letters, so `/bbb craftx` and `/bbb crafting` used to
    -- enter this arm and be answered "crafting is not available on this client."
    -- — a claim about the CLIENT'S CAPABILITY, on a client where `/bbb craft
    -- reset` works. An elseif arm cannot fall through once entered, so an
    -- unknown word has to fail the condition, which is exactly what `/bbb
    -- autoscan` and `/bbb pace` already do with theirs. `craftWord` above is
    -- that test, and the words it tests against are `BBB.CRAFT_SLASH_WORDS` —
    -- the adapter's own published set, so this arm carries no second copy of a
    -- vocabulary it does not own. The unavailable sentence below is left
    -- standing for the case it is actually about — a raise, or a ladder that
    -- refused for its own reason.
    elseif craftWord and self.CraftSlashCommand then
        local handled, ran = pcall(self.CraftSlashCommand, self, craftArg)
        if not handled or ran ~= true then
            self:Print(BBB.LocaleLabel("CMD_CRAFT_UNAVAILABLE",
                "Crafting is not available here."))
        end
    -- The local transaction record (Ledger.lua, spec 06 section 9.11). On every
    -- flavor, because the store is fed by the player's own mail, bags and merchant
    -- window and has nothing to do with an auction house, a scan lane or a price
    -- pool. ITS OWN `elseif`, ITS OWN GUARD, ITS OWN SUB-TABLE, which is the
    -- ladder's rule rather than a style: this handler has no outer error boundary,
    -- so an arm sharing a guard with its neighbour lets one absent file cost both.
    --
    -- The feature detect is `LedgerState`, the store's OWN published accessor, so a
    -- build whose Ledger.lua failed to load falls through to the command list like
    -- every other unusable subcommand rather than printing an empty report.
    --
    -- IT PRINTS FIRST AND OPENS SECOND, which is the whole difference between this
    -- arm and `/bbb shop` above. The read-out is the answer — the checklist pastes
    -- it back, and it is the only route to these figures on a client whose shell
    -- never built — so the section is a courtesy on top and the open sits in the
    -- BODY rather than in the condition. A refusal costs the window, never the
    -- numbers. NOT gated on `BBB.LEDGER_ENABLED`: the switch stops new rows from
    -- being written, it does not delete the ones already banked, and the read-out
    -- names the switch in its own line instead of vanishing over it.
    elseif input == "ledger" and recordReadable.ledger and self.LedgerState then
        printRecordLines(self, ledgerLines, ledgerUnreadableText)
        selectedSection(self, "ledger")
    -- The dashboard (UI/ViewDashboard.lua, spec 06 section 9.8), gated the same way
    -- on the section's OWN declared-blocks accessor and reading nothing else: every
    -- figure it prints is a block's own answer, never a second arithmetic over the
    -- same store (ES-LED-25 F-2).
    --
    -- IT OPENS FIRST AND PRINTS SECOND, and that order is forced rather than
    -- stylistic: `UI/Window.lua` builds a section's host on its FIRST selection and
    -- the blocks are painted from that build, so a read-out taken before the open
    -- would report an unbuilt section on every client. A shell that refused still
    -- gets an answer — the one sentence saying the dashboard could not be built.
    elseif input == "dashboard" and recordReadable.dashboard and self.DashboardBlockIds then
        selectedSection(self, "dashboard")
        printRecordLines(self, dashboardLines, dashboardUnbuiltText)
    -- The website's address (Constants.lua `BBB.WEBSITE_URL`), on every flavor. It
    -- prints first and opens second, the `ledger` arm's order: the line is the answer,
    -- and the popup holding the address ready to copy is the courtesy, feature-detected
    -- and in its own pcall because this handler is the one AceConsole does not wrap.
    elseif input == "website" then
        self:Print(BBB.FormatLabel("CMD_WEBSITE", "The BootyBayBroker website is %s",
            tostring(BBB.WEBSITE_URL)))
        local shell = self.UI
        if type(shell) == "table" and type(shell.ShowWebsiteAddress) == "function" then
            pcall(shell.ShowWebsiteAddress)
        end
    -- Peer prices (PeerPrices.lua, live lanes § 3): the state, the player's switch, and
    -- an ask now. The module answers every word itself, including "not here".
    elseif peersWord and self.PeerSlashCommand then
        pcall(self.PeerSlashCommand, self, peersArg)
    -- ── The four logistics arms (spec 07 section 9.8, story ES-LOG-20) ──────
    --
    -- FOUR ARMS, FOUR GUARDS, FOUR PREDICATES, and the order below is load-bearing
    -- rather than incidental: `logisticsallow…` and `logisticsignored` are both
    -- letters after `logistics`, so the two specific arms are matched ahead of the
    -- section opener that would otherwise swallow them.
    --
    -- THE ALLOWLIST. `/bbb logistics allow <name>` TOGGLES one character on this
    -- realm-faction's mail allowlist (spec 07 section 9.4's guild-alt case: a
    -- character that never ran this addon is a legitimate target, and the only
    -- honest way to reach it is an opt-in the player types). Bare `/bbb logistics
    -- allow` is the read-only form. Gated on ONE named predicate,
    -- `BBB:AllowMailRecipient` — `MailAdapter.lua`'s own published method, so a
    -- build without that file falls through to the command list — and its own pcall,
    -- because this handler is the one AceConsole does not wrap.
    --
    -- A TOGGLE rather than an add, and the reason is the surface it has: one arm and
    -- one argument. `/bbb tooltip` and `/bbb bags` set the same precedent, the list
    -- prints after every change so the result is never guessed at, and removing a
    -- name is the direction a player needs in a hurry.
    elseif logisticsAllowArg ~= nil and logisticsReadable
        and self.AllowMailRecipient and self.MailRecipientAllowlist then
        if logisticsAllowArg ~= "" then
            -- The name as typed, spaces kept (see `rawAllowName`); the stripped token
            -- only where no raw reading exists.
            local typedName = (rawAllowName ~= nil and rawAllowName ~= "") and rawAllowName
                or logisticsAllowArg
            local shown = displayName(typedName)
            local held = {}
            local okList, listed = pcall(self.MailRecipientAllowlist, self)
            if okList and type(listed) == "table" then
                for _, name in ipairs(listed) do
                    -- The element's shape is asked once per row, which is the
                    -- rule the pace-options loop below states: `name:lower()`
                    -- raises on a number, and this handler is the one AceConsole
                    -- does not wrap, so an unusable element would cost the whole
                    -- `/bbb` surface rather than its own row. The print loop
                    -- twenty lines down already degrades that way, because
                    -- `BBB.FormatLabel` pcalls its own format.
                    if type(name) == "string" then held[name:lower()] = true end
                end
            end
            if held[typedName] then
                local okDrop, dropped = pcall(self.ForgetMailRecipient, self, shown)
                if okDrop and dropped then
                    self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_REMOVED",
                        "%s will not be offered as a mail recipient any more.", shown))
                else
                    self:Print(BBB.LocaleLabel("CMD_LOGISTICS_ALLOW_UNREADABLE",
                        "That list could not be changed here."))
                end
            else
                local okAdd, added, why = pcall(self.AllowMailRecipient, self, shown)
                if okAdd and added then
                    self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_ADDED",
                        "%s may now be offered as a mail recipient.", shown))
                elseif okAdd and why == "full" then
                    self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_FULL",
                        "That list already holds %d names; remove one first.",
                        math.floor(tonumber(BBB.MAIL_ALLOWED_RECIPIENTS_MAX) or 24)))
                elseif okAdd and why == "markets_full" then
                    -- A new market past the store's bound: refused, never another
                    -- market's list dropped to make room.
                    self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_MARKETS_FULL",
                        "Mail names are already kept for %d markets; remove one market's names while playing there first.",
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
        -- The list, after every change and on the bare form, so the result of a
        -- toggle is read rather than assumed.
        local okList, listed = pcall(self.MailRecipientAllowlist, self)
        if not okList or type(listed) ~= "table" then listed = {} end
        if #listed == 0 then
            self:Print(BBB.LocaleLabel("CMD_LOGISTICS_ALLOW_EMPTY",
                "No characters are on this realm's mail list yet."))
        else
            self:Print(BBB.FormatLabel("CMD_LOGISTICS_ALLOW_HEADER",
                "Characters this addon may offer to mail on %s:",
                displayMarketKey(self)))
            -- A row is the name alone, and its indent is layout, which lives here
            -- (the rule at the head of Locales/enUS.lua).
            for _, name in ipairs(listed) do
                self:Print("  " .. tostring(name))
            end
        end
    -- THE SKIP LIST. `/bbb logistics ignored` prints the player's own "skip always"
    -- list for this market (spec 07 section 5.5). Gated on ONE named predicate,
    -- `BBB:LogisticsIgnoredList` — `Logistics.lua`'s own published accessor. It is a
    -- display and execution PREFERENCE, never an entitlement: it grants nothing, and
    -- the only thing it can do is refuse a row the site keeps sending.
    --
    -- `/bbb logistics unskip <item|all>` stops skipping first and then prints the
    -- same list, as the allow arm does. A row's own undo reaches only an item the
    -- plan still sends, so a skip no later plan carries could never be removed and a
    -- full list refused every new skip for good. The whole tail is taken (a key
    -- carries a colon, a shift-clicked link its markup) and `BBB:UnskipLogistics`
    -- says what it names; matched in the condition, so the handler gains no local.
    elseif (logisticsArg == "ignored" or input:match("^logisticsunskip") ~= nil)
        and logisticsReadable and self.LogisticsIgnoredList then
        local unskip = input:match("^logisticsunskip(.*)$")
        if unskip ~= nil then
            local okDrop, removed, why, key = pcall(self.UnskipLogistics, self, unskip)
            if okDrop and why == "invalid_key" then
                self:Print(BBB.LocaleLabel("CMD_LOGISTICS_UNSKIP_USAGE",
                    "Name a skipped item as the list below shows it, or all, as in /bbb logistics unskip i:2589."))
            elseif okDrop and removed and unskip == "all" then
                self:Print(BBB.FormatLabel("CMD_LOGISTICS_UNSKIP_CLEARED",
                    "Items cleared from this market's skip list: %d.", removed))
            elseif okDrop and removed then
                self:Print(BBB.FormatLabel("CMD_LOGISTICS_UNSKIP_REMOVED",
                    "%s is no longer skipped on this market.", tostring(key)))
            elseif okDrop and why == "not_ignored" then
                -- `all` over an empty list needs no sentence: the list below says so.
                if type(key) == "string" then
                    self:Print(BBB.FormatLabel("CMD_LOGISTICS_UNSKIP_NOT_SKIPPED",
                        "%s is not skipped on this market.", key))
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
                "Nothing is skipped on this market."))
        else
            self:Print(BBB.FormatLabel("CMD_LOGISTICS_IGNORED_HEADER",
                "Items you asked this addon to skip on %s (%d of %d):",
                displayMarketKey(self), #rows,
                math.floor(tonumber(BBB.LOGISTICS_MAX_IGNORED) or 200)))
            for _, key in ipairs(rows) do
                self:Print("  " .. tostring(key))
            end
        end
    -- THE SECTION OPENER. `/bbb logistics [moves|mail|vendor|destroy]` opens the
    -- shell at that section; the bare form opens the first. Gated on ONE named
    -- predicate, `BBB:RefreshLogisticsSection` — `Logistics.lua`'s own published
    -- method — plus the SHELL's outcome, exactly as `/bbb shop` is: `ShowUIWindow`
    -- answers false under the kill switch, on a client that refused CreateFrame and
    -- on a window that never built, and in each of those there is nothing to select
    -- a section in, so the arm has to reach the command list rather than answer with
    -- silence. The open therefore happens in the CONDITION, the shape `/bbb pace`
    -- and `/bbb shop` both use.
    elseif logisticsSection ~= nil and logisticsReadable
        and self.RefreshLogisticsSection and openedShell(self) then
        local frame = BBB.UI and BBB.UI.WindowFrame and BBB.UI.WindowFrame()
        -- `true` is the PLAYER flag: typing the command is a choice, so the shell
        -- stores this section as the one to open next time — the same rule a click
        -- on the nav rail follows.
        if type(frame) == "table" and type(frame.Select) == "function" then
            pcall(frame.Select, frame, logisticsSection, true)
        end
    -- THE COVERAGE READ-OUT. `/bbb locations` prints what this character's stock was
    -- read from and when — the nine blocks, their verdicts, their row counts and the
    -- ambiguity the Retail bonus-id hole leaves behind (spec 07 section 11.6 step 2
    -- and step 11 both paste this). Gated on ONE named predicate,
    -- `BBB:LocationsState` — `Locations.lua`'s own published accessor. Every TOC
    -- carries that file, so only a build whose copy did not load falls through to
    -- the command list like every other unusable subcommand.
    --
    -- READ-ONLY, and deliberately: it issues no request, takes no reading and
    -- changes nothing. Its own pcall per call, for the reason this file states five
    -- times.
    --
    -- A DIAGNOSTIC, like /bbb probe and /bbb verify, and off the help list for their
    -- reason: its location and coverage words (`reagent_bank`, `not_observed`) are
    -- Locations.lua's own tokens, printed verbatim because the checklist rows that
    -- paste this read them (docs/verification's LOG-25 W4 and W5).
    elseif input == "locations" and locationsReadable and self.LocationsState then
        local okState, state = pcall(self.LocationsState, self)
        if not okState or type(state) ~= "table" then state = {} end
        self:Print(BBB.FormatLabel("CMD_LOCATIONS_HEADER",
            "Where this character's stock was read from on %s:",
            displayRealmKey(self)))
        -- The rows below are indented under the header, and the indent is layout,
        -- which lives here rather than in the values (Locales/enUS.lua's head).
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
        else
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
                    -- The ambiguity counters, on their own line and only where there
                    -- is any: they measure the Retail bonus-id hole (section 5.1),
                    -- and a zero on every block is the answer the checklist wants to
                    -- see rather than nine lines of noise.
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
        end
    -- Ungated, on every flavor: WoW flushes SavedVariables only on /reload, logout
    -- or quit, so "write what you have collected to disk now" is meaningful
    -- wherever the addon collects ANYTHING — and local gold capture is
    -- flavor-agnostic (Collectors.lua), so that is everywhere. No alias: `sync` is
    -- already the word the scan-completion line uses for this ("/reload or log out
    -- to sync"), and a second spelling for a one-shot action is surface for nothing.
    elseif input == "sync" then
        -- THE LIVE HALF FIRST (LiveSlots.lua): when the desktop app's slot for this
        -- window is due it is loaded, and the line says so, before the reload that
        -- writes the collected data out. Silent when nothing was due.
        if self.ConsumeLiveSlot then
            local okLive, landed = pcall(self.ConsumeLiveSlot, self, "sync")
            if okLive and landed == true then
                self:Print(BBB.LocaleLabel("LIVE_SYNC_LOADED",
                    "Loaded the desktop app's newest data."))
            end
        end
        self:RequestSync()
    -- The paste window (PasteImport.lua), gated on its handler and on the arm the
    -- tooltip toggle carries — a paste carries delivered prices, so a client no delivery
    -- can reach has nothing to paste — and opened in the CONDITION, `/bbb shop`'s shape,
    -- so a window that did not open reaches the command list and its reason.
    elseif input == "paste" and self.OpenPasteImport and self:CanReceivePriceDelivery()
        and pasteOpened(self) then
        return
    -- CAPABILITY AND THE KILL SWITCH, which is what CanReceivePriceDelivery
    -- (Constants.lua) asks in one call — the same call the `status` price segment
    -- and the help row below carry, so the three surfaces cannot open and close
    -- separately. It is deliberately NOT the live price window: a preference that
    -- appeared and vanished every few hours as one realm's window opened and closed
    -- would read as a bug, and the player setting it is describing what they want
    -- the NEXT delivery to do. With the switch thrown, `addPriceLine` returns
    -- immediately, so a toggle could only flip a flag and print "Tooltip price line
    -- on." about a line that is never drawn — a setting that confirms something untrue.
    -- The stored preference is left alone either way, so a player who had it off
    -- keeps it off.
    --
    -- The capability half asks whether a delivery can ARRIVE, and not
    -- IsScanUploadSupported, which asks whether this device can EARN one by
    -- scanning. Those were one question while every window came from a scan; the
    -- hourly no-scan Retail lane is where they part, and the upload-shaped gate
    -- closed the preference hardest on the flavor with the largest served pool.
    -- Plain Era and Hardcore are unmoved: they have no pool in either
    -- direction, so this preference would govern a line with no route to draw and
    -- flipping it would confirm a change that cannot happen.
    --
    -- Same corrupt-scalar rule as the autoscan arm below: a truthy non-table
    -- `tooltip` survives AceDB's copyDefaults, and indexing it throws out of this
    -- unwrapped handler.
    elseif input == "tooltip" and self:CanReceivePriceDelivery()
        and tooltipPref then
        tooltipPref.enabled = not tooltipPref.enabled
        -- Two whole sentences rather than a "%s" the caller fills with on/off, the
        -- same choice AH_TAB_AUTOSCAN_ON/OFF made and for the same reason: a
        -- translator needs the whole clause.
        self:Print(tooltipPref.enabled
            and BBB.LocaleLabel("CMD_TOOLTIP_ON", "Tooltip price line on.")
            or BBB.LocaleLabel("CMD_TOOLTIP_OFF", "Tooltip price line off."))
    -- The bag total (Bags.lua), gated on exactly what the tooltip arm above is gated
    -- on and for exactly the reasons its comment gives: CanReceivePriceDelivery is
    -- capability plus the kill switch, never the live window — a preference that
    -- appeared and vanished as one realm's window opened and closed would read as a
    -- bug, and the player setting it is describing what they want the NEXT delivery
    -- to do.
    --
    -- Its OWN sub-table, so a corrupt `tooltip` scalar cannot close this command and
    -- a corrupt `bags` scalar cannot close that one. Same guard shape either way: a
    -- truthy non-table survives AceDB's copyDefaults, and indexing it throws out of
    -- this unwrapped handler.
    elseif input == "bags" and self:CanReceivePriceDelivery()
        and bagsPref then
        bagsPref.enabled = not bagsPref.enabled
        self:Print(bagsPref.enabled
            and BBB.LocaleLabel("CMD_BAGS_ON", "Bag value line on.")
            or BBB.LocaleLabel("CMD_BAGS_OFF", "Bag value line off."))
        -- REDRAW, which the tooltip arm above needs no equivalent of: a tooltip is
        -- rebuilt on the player's next hover, so flipping that preference is visibly
        -- instant. The bag line is a frame that stays as it was drawn, so without this
        -- the command printed "bag value line off" over a total still on the screen —
        -- and left it there until the next bag change. Feature-detected because
        -- Bags.lua publishes it, and pcall'd because this handler is the one AceConsole
        -- does not wrap: a failure here costs the redraw, never the confirmation the
        -- player has already been given.
        if self.RefreshBagValue then pcall(self.RefreshBagValue, self) end
    -- Capability, not consent: InitScanner never runs where the game version and
    -- region have no scan lane, so the automatic crawl this switches off does not
    -- exist there and flipping it would confirm a change that cannot happen — the
    -- same rule the tooltip toggle above is held to. Gating on ScanCollectionAllowed
    -- instead would make the switch vanish whenever a player merely revoked market
    -- sharing, which is not the same thing. `/bbb scan` stays offered everywhere
    -- because its refusal is what explains the mode to the player.
    elseif input == "autoscan" and BBB.IS_CLASSIC and self.StartScan
        and self:IsScanUploadSupported()
        -- A corrupt `scanner` scalar survives AceDB's copyDefaults, and indexing it
        -- throws out of an unwrapped slash handler; fall through to the command
        -- list instead, as every other unusable subcommand does.
        and scannerPref then
        scannerPref.enabled = not scannerPref.enabled
        self:Print(autoscanLine(self, scannerPref.enabled))
    -- `/bbb autoscan on` and `/bbb autoscan off`, BESIDE the toggle above and never
    -- in place of it. Both used to match no arm at all: the handler strips the space,
    -- so the input arrived as `autoscanon`/`autoscanoff`, fell through to the command
    -- list, and left the crawl running — the addon documenting a switch it did not
    -- have, and answering the one state a player asked for with a menu.
    --
    -- They SET rather than flip, which is the whole reason to spell them: a macro, a
    -- second press or a player who cannot see the current state must not walk it back.
    --
    -- Gated on EXACTLY the toggle's own conjunction — Classic, a loaded Scanner, an
    -- upload lane, a readable preference — because they change the same cell for the
    -- same reason, and an arm offered where the toggle is refused would be a second
    -- answer to one capability question. Retail has no scanner, so `BBB.IS_CLASSIC`
    -- keeps both forms off it and closedSubcommandText says why.
    elseif (autoscanArg == "on" or autoscanArg == "off")
        and BBB.IS_CLASSIC and self.StartScan
        and self:IsScanUploadSupported()
        -- The same corrupt-scalar guard the toggle carries: a truthy non-table
        -- `scanner` survives AceDB's copyDefaults and indexing it throws out of this
        -- unwrapped handler.
        and scannerPref then
        scannerPref.enabled = autoscanArg == "on"
        self:Print(autoscanLine(self, scannerPref.enabled))
    -- How much of each frame the automatic crawl may take. Gated exactly as
    -- /bbb autoscan is — the same capability axis, the same corrupt-scalar guard —
    -- because the two describe the SAME background crawl: a client offered one and
    -- not the other would be advertising a speed knob for a scan it never runs.
    -- StartScan stays in the conjunction as autoscan's proxy for "Scanner.lua is
    -- loaded"; the four pace methods are feature-detected on their own because this
    -- arm is what calls them, and Core deliberately holds no copy of the tier names
    -- OR of what they mean.
    --
    -- NOT ON WOW FOREVER, where Scanner.lua loads and the scan lane is open but the
    -- sweep is ReplicateScan's one whole-market request, which never reads a tier:
    -- the knob confirmed settings that changed nothing. closedSubcommandText says so.
    elseif paceArg and BBB.IS_CLASSIC and self.StartScan
        and self.GetScanPace and self.SetScanPace and self.GetScanPaceNames
        and self.GetScanPaceOptions
        and self:GetGameVersion() ~= "forever"
        and self:IsScanUploadSupported()
        and scannerPref
        -- The SET happens HERE, in the condition, and deliberately: SetScanPace is
        -- the only thing that knows which names are tiers, so asking it IS the
        -- validity test, and a false answer leaves the chain to fall through to the
        -- command list — which is what an unusable subcommand must do. `/bbb pace`
        -- with no argument short-circuits before the call and only reports. The
        -- call goes through acceptedPace so a Scanner-side RAISE reads as the same
        -- refusal, at the same point in the condition, rather than as the loss of
        -- the whole handler (see that helper for why the position is the property
        -- worth preserving).
        and (paceArg == "" or acceptedPace(self, paceArg)) then
        -- Guarded like every OTHER cross-file read on this surface, and for the
        -- reason this file states five times: `/bbb` is the one handler AceConsole
        -- does not wrap. IsAuctionHouseScannable, GlobalTable, GetLastScanAt,
        -- GetScanProgress and GetLastScanOutcome are all pcall'd and type-checked
        -- here; closedSubcommandText even pcalls GetScanPaceNames on the REFUSAL
        -- path — so the same accessor family was guarded when the command failed and
        -- bare when it succeeded. A Scanner-side raise, or a non-table reaching
        -- `ipairs`, printed nothing at all under the client's default of hidden Lua
        -- errors. Each read now drops its OWN row instead of the arm.
        local okPace, current = pcall(self.GetScanPace, self)
        -- A TYPE check and not merely `okPace`, for two reasons that arrive
        -- together. `pcall` hands back the error MESSAGE as its second result, so a
        -- raise leaves `current` holding a Lua error string that would otherwise be
        -- printed at the player as the tier in force; and a Scanner that answers a
        -- table or a boolean renders `table: 0x…` through the same `%s`. The tier is
        -- a name — the sibling reads on this surface are type-checked for exactly
        -- this reason, and one of the two prints below is a CONFIRMATION of a change
        -- the player just made, which is the last line that may carry a guess.
        if not okPace or type(current) ~= "string" then current = nil end
        -- A refused read degrades to the shared empty list rather than to nil, so
        -- BOTH loops below stay unguarded reads of a table: the menu prints no rows
        -- and the set-confirmation finds no meaning, which is exactly the row-level
        -- degradation wanted, without a nil check duplicated at each `ipairs`.
        local okOptions, options = pcall(self.GetScanPaceOptions, self)
        if not okOptions or type(options) ~= "table" then options = EMPTY_PACE_OPTIONS end
        if paceArg == "" then
            -- The discovery surface: this is where a player learns the tier names,
            -- since there is deliberately no auction-tab control. Three bare names
            -- told them what to type and nothing about what to pick, so each name
            -- carries the sentence that says what choosing it does.
            --
            -- ONE LINE PER TIER, in the same "  name — meaning" shape the bare `/bbb`
            -- help list uses, and for the same reason that list is not one line
            -- either: three explanatory sentences concatenated run past 200
            -- characters, and WoW's chat frame wraps them into a wall in which the
            -- names — the only part the player has to type — stop being findable.
            -- The current tier is named first, on its own line, so the answer to
            -- "what am I on" does not have to be picked out of the menu.
            --
            -- Each half prints only if its own read answered. An unreadable `current`
            -- would otherwise reach `%s`, which RAISES in 5.1 rather than rendering
            -- "nil", so FormatLabel's pcall would fall all the way to arm three and
            -- print the template itself — a line reading "auction scan pace: %s" at
            -- the player. Silence on that row is the better half of the trade; the
            -- menu below it, the part they came for, still prints.
            if current then
                self:Print(BBB.FormatLabel("CMD_PACE_HEADER", "Auction scan pace: %s",
                    current))
            end
            -- The same rule carried down to the ROWS. A list element that is not a
            -- `{ name, … }` pair is one row's worth of damage and not the arm's:
            -- `option[2]` on a scalar raises where it is indexed, and a non-string
            -- name reaches `%s` exactly as an unreadable `current` would. The shape
            -- is asked once per row and an unusable row is skipped, so a Scanner
            -- that answers a half-built list still tells the player the tiers it
            -- did build.
            for _, option in ipairs(options) do
                -- A string name is also the proof that `option` was a table, so the
                -- meaning below is read without asking a second time.
                local name = type(option) == "table" and option[1] or nil
                if type(name) == "string" then
                    local meaning = option[2]
                    if type(meaning) == "string" then
                        -- The same "name — meaning" row shape the help block uses,
                        -- and the same key: one indent rule for both menus. The
                        -- INDENT is at the call site, never in the value — a
                        -- translator's tooling strips leading spaces from a string as
                        -- a matter of routine, and nothing would have caught the
                        -- flush-left result.
                        self:Print("  " .. BBB.FormatLabel("CMD_HELP_ROW", "%s — %s",
                            name, meaning))
                    else
                        self:Print("  " .. BBB.FormatLabel("CMD_PACE_ROW_BARE", "%s",
                            name))
                    end
                end
            end
        else
            -- Same scope claim /bbb autoscan makes, and for the same AceDB reason:
            -- Core passes `true` as the defaultProfile, so the choice is account-wide
            -- within this install.
            --
            -- What the tier they JUST CHOSE does, not what a slower one would have
            -- done. The line this replaced explained that slower paces leave more of
            -- each frame to the game and take longer — printed on every set, so a
            -- player who had asked for the fastest tier was told about the road they
            -- had just declined. /bbb autoscan's parenthetical, which this is modelled
            -- on, states a fact about the change actually made.
            --
            -- The SAME guard the header above carries, and this is the branch it
            -- matters most on: this line is a CONFIRMATION, so an unreadable
            -- `current` reaching `%s` does not merely lose a row — it tells the
            -- player a falsehood about the setting they just changed ("auction scan
            -- pace: nil", or the raw template on the client's own 5.1). The set
            -- itself already happened, in the condition; what cannot be read cannot
            -- be confirmed, and this surface answers an unusable read with silence
            -- everywhere else.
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
                        "Auction scan pace: %s — %s (this installation only)",
                        current, meaning))
                else
                    self:Print(BBB.FormatLabel("CMD_PACE_SET",
                        "Auction scan pace: %s (this installation only)", current))
                end
            end
        end
    -- The screen export (ScreenExport.lua, lane D), gated on its own published reader
    -- so a client without the file (Retail) reaches the command list. `on`/`off` SET
    -- the player toggle, as `/bbb autoscan on|off` does; every form then prints the
    -- state it leaves. Its own pcalls, because this handler is the one AceConsole does
    -- not wrap.
    elseif screenArg ~= nil and self.ScreenExportStatusText and self.SetScreenExportEnabled then
        if screenArg ~= "" then pcall(self.SetScreenExportEnabled, self, screenArg == "on") end
        local okLine, line = pcall(self.ScreenExportStatusText, self)
        if okLine and type(line) == "string" then self:Print(line) end
    -- The in-client evidence recorder (Recorder.lua, story ES-HVR-14). Gated on the
    -- method alone, exactly as the probe arm above is and for the same reason: the
    -- recorder observes THIS CLIENT's own calls through secure post-hooks, so no
    -- consent axis, price pool or upload lane has anything to say about it, and a
    -- build without the file falls through to the command list like every other
    -- unusable subcommand. Deliberately NOT in the help block below: every row there
    -- is a command a player has a reason to type, and this one answers a raw call
    -- transcript for the owner's in-client checklist.
    elseif recordArg and self.RunActionRecorder then
        self:RunActionRecorder(recordArg)
    elseif input == "status" then
        -- THREE LINES, not one. This was a single AddMessage running 158 codepoints
        -- on an ordinary loaded Classic client and 215 on a client with something
        -- shut — `·`-joined clauses that WoW's chat frame wraps into three rows with
        -- no hierarchy at all, with the one clause the player has to act on
        -- somewhere in the middle of them. The /bbb pace arm above makes exactly
        -- this argument about a shorter string ("three explanatory sentences
        -- concatenated run past 200 characters, and WoW's chat frame wraps them into
        -- a wall"), and this command was the wall that argument describes.
        --
        -- The split is by SUBJECT, and the order is what a player reads down:
        --   1. identity  — the two strings a bug report needs, and nothing else
        --   2. collection — the verdict, then what has actually been captured (on a
        --      row of their own where the verdict is a whole sentence: see below)
        --   3. the last auction-house visit — what happened at the auctioneer, when
        --      this client has been to one
        --   4. the saved data — what the logout safety net last read (beside this
        --      character's own file), what the net dropped at the last logout, and what
        --      retention last dropped, when there is a record of any of it
        --   5. prices — the in-game price window, and which display is dark if one is
        --   6. scan — the lane that moves, when this client has one
        --
        -- PRICES got a row of their own for the reason the visit did (#360 item 1,
        -- owner 2026-09-23): the qualifier naming the dark display has to fit the row's
        -- 150-character budget, and at the end of the scan row it did not — a client
        -- with market sharing on had spent 108 of the 150 on the scan lane before the
        -- price segment began, so even the tooltip rungs ran to 152 and 163.
        --
        -- The VISIT gets a row of its own rather than a clause on the scan row, and
        -- the width net in test_core is the reason: that row is already the widest
        -- this command composes, and hanging a second subject off it is how a
        -- three-row report becomes the wall the split undid. It is also a different
        -- subject — a report about one visit, not about the lane.
        --
        -- The SCAN row is LAST and stays last: three suites read `printed[#printed]`
        -- for a scan verdict or a live percentage (test_scan_outcome,
        -- test_auction_tab), and the scan lane is genuinely the most volatile subject
        -- here.
        -- A line with nothing to say is dropped rather than printed empty, so a
        -- Retail client with the price kill switch thrown prints two.
        local said = {}
        local function report(segments)
            if #segments > 0 then said[#said + 1] = table.concat(segments, " · ") end
        end

        -- THE GAME VERSION, not the word "Classic". `IS_RETAIL and "Retail" or
        -- "Classic"` collapsed five flavors into one token, so a pasted bug report
        -- from a Cata client read exactly like a TBC one — and GetGameVersion has
        -- always answered the finer question, in the very slug the upload matrix,
        -- the desktop and the wire contract all key on.
        --
        -- The key is `self:GetDataKey()`, never `BBB:` — Constants.lua moved that
        -- method and GetRealmKey onto their own receiver precisely so a scoped copy of
        -- the addon table could redirect them, and dispatching this one back through
        -- the module upvalue put it out of reach again, on the same line its sibling
        -- reads `self`. (The two DOT reads beside it are a different thing: FormatLabel
        -- and `version` are published off the module by design.)
        --
        -- THE TOKEN rather than the bare slug, which is the same argument one step
        -- further out: majors 6-9 have no row in the version map, so a future Classic
        -- client reports as classic-era — indistinguishable from a real Era player,
        -- whose report looks ordinary rather than broken. GameVersionToken adds the
        -- unplaceable reading and nothing else, so every client the map does place
        -- prints exactly what it printed before.
        report({ BBB.FormatLabel("CMD_STATUS_IDENTITY", "v%s · %s · realm %s",
            BBB.version, self:GameVersionToken(), self:GetDataKey()) })

        -- Whether this realm runs an auction house this addon version can read at
        -- all, asked ONCE for the whole report rather than once per line. It is the
        -- top rung of the scan lane's own precedence (BBB:ScanStatusText), the
        -- condition the collection verdict's shut-lane mirror shares with the scan
        -- line below, and everything either of them could otherwise say describes
        -- something the player can change to no effect. Two arms asking the same
        -- predicate twice is also how the report came to print one dead end twice.
        --
        -- Feature-detected, because Scanner.lua does not load on Retail
        -- and this command answers on every flavor. pcall'd like the ladder's
        -- own read and Collectors' cue: this is the unwrapped handler, and a raise
        -- here took the WHOLE report with it — every segment above it had already
        -- been composed and none of them printed. A predicate that cannot answer
        -- leaves the rung unclaimed rather than asserting a modern auction house,
        -- which is the same posture the ladder's own arm takes.
        local scannable = true
        if self.IsAuctionHouseScannable then
            local ok, answer = pcall(self.IsAuctionHouseScannable, self)
            if ok and not answer then scannable = false end
        end

        -- The verdict, COLOURED from the outside exactly as the panel colours it
        -- (AuctionTab.lua's verdictLine): orange for a closed axis, green for the
        -- open one. The escape wraps the whole sentence rather than any part of it,
        -- so every substring inside stays byte-identical and the verbatim pins on
        -- both surfaces go on matching. Colour is the cheapest way to make the one
        -- actionable clause findable in a chat frame; this line is otherwise the
        -- same sentence the panel has always shown.
        local collection = {}
        local closed = self:CollectionStatusText()
        -- The panel's SECOND ladder (AuctionTab.lua's verdictLine), mirrored: the
        -- general ladder ORs three axes, so character consent alone clears it — and
        -- this command then printed a GREEN verdict, with "automatic auction
        -- scanning: on" a few rows below, over a scan lane that is shut. Same
        -- shut-lane gate as the panel, a CONDITION and not a ladder copy: rung 4 of
        -- ScanStatusText is the crawl's PREFERENCE — a manual /bbb scan still runs
        -- with it off — so it must not turn this verdict orange.
        --
        -- WHERE A SCAN LANE PHYSICALLY EXISTS, and nowhere else — the same gate the
        -- autoscan segment below carries, and the mirror shipped without it. Only the
        -- first probe was feature-detected off Scanner.lua; ScanCollectionAllowed
        -- lives in Bridge.lua, which every TOC loads, and on Retail
        -- IsScanUploadSupported is false BY DESIGN — so the mirror set laneShut for
        -- ANY consent state and replaced a healthy Retail install's green verdict
        -- with an orange refusal about a lane Retail is never meant to have. Nothing
        -- about that case was the mirror's business: AuctionTab.lua, the panel being
        -- mirrored, is not loaded on Mainline at all, and the "automatic auction
        -- scanning: on" the mirror exists to stop a green verdict sitting above is
        -- itself gated on BBB.IS_CLASSIC below and cannot render there.
        --
        -- NOT ON A STANDALONE INSTALL WITH NO SCAN LANE (plain Era, Hardcore, a region
        -- with no lane): the lane is shut by the game version there, for good, and with
        -- no desktop app nothing is collected to be shut out of — so the verdict is
        -- StandaloneStatusText's own sentence for that client ("nothing is shared"),
        -- the one its comment promises, rather than a scan-sharing refusal about an
        -- upload that install never makes. No scan segment below contradicts it: the
        -- last-scan line asks the seam and the autoscan line the capability, and both
        -- are closed on that client.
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
            if laneShut then
                closed = self:ScanStatusText()
                -- ScanStatusText's rung 1 IS BBB:NotScannableText, reached on exactly
                -- the probe above — and the scan line renders the same sentence off
                -- the same probe. Recorded rather than re-derived there, because the
                -- report is three lines long and it spent two of them saying one dead
                -- end twice.
                saidNotScannable = not scannable
            end
        end
        -- The GREEN arm names what is actually running: on an install with no helper
        -- ever written to it, "collection is on" would claim a collection that does
        -- not happen, so it says the install runs without the desktop app instead
        -- (BBB:StandaloneStatusText, nil on every other install).
        --
        -- The two colours are the window's state register (BBB.PaletteText: warn and
        -- ok, under the colour-vision palette the player picked), with the old chat
        -- literals as the fallback where the theme did not load.
        local verdict = closed or self:StandaloneStatusText()
            or BBB.LocaleLabel("AH_TAB_STATE_OK", "Collection is on for this realm")
        local verdictRow = closed and BBB.PaletteText("state", "warn", "ff8000", verdict)
            or BBB.PaletteText("state", "ok", "20ff20", verdict)
        -- A VERDICT THAT IS A WHOLE SENTENCE IS A ROW OF ITS OWN. These are the
        -- sentences the auction panel and the dock draw on a line by themselves, and
        -- " · " joins short facts: after a sentence's full stop it reads as ". ·",
        -- with the one clause the player acts on run into the ledger behind it. So a
        -- verdict that ends in a stop ends its row, and the counters start the next
        -- one; a verdict with no stop leads the row as a fact, as it always has. Read
        -- off the words rather than a list of keys, so a translation that writes a
        -- sentence gets the row a sentence needs.
        if tostring(verdict):find("[%.!?]%s*$") then
            report({ verdictRow })
        else
            collection[#collection + 1] = verdictRow
        end

        -- THE CAPTURE LEDGER: counters and ages, and nothing else. Every optional
        -- segment this command had was scanner-gated or price-gated, so on Retail —
        -- which ships no Scanner.lua AND no AuctionTab.lua — a healthy install
        -- printed its identity, a permanent negative, and not one word about the
        -- four lanes Retail actually runs. That client had no in-game evidence the
        -- addon does anything at all.
        --
        -- The COUNT alone, through the promoted cell's own two keys rather than a
        -- second spelling of it. BBB:CharacterSummaryText builds the panel's cell
        -- around this number — the current character's gold, and a qualifier naming
        -- the closed character axis — and both of those belong to a surface that is
        -- ABOUT the characters: the gold balance is /bbb characters' subject, and
        -- the qualifier would repeat the verdict standing beside it here on three of
        -- the five rungs. UNKNOWN rather than zero for an unreadable ledger, for the
        -- reason that cell states: "0" asserts that nothing was captured, which a
        -- read this surface failed does not support.
        --
        -- pcall'd, like every other cross-file read on this surface and for a
        -- sharper reason than most: the cell it reaches THROUGH is `db.global`
        -- itself, which a hand-edited or partially recovered SavedVariables can
        -- leave as a scalar — the exact corruption OnInitialize runs its own read
        -- through step() for, and one Bridge:GlobalTable's `type` guard cannot
        -- catch, because AceDB raises while `self.db.global` is being evaluated.
        -- Every line of this report is buffered and printed at the foot of the
        -- handler, so an unwrapped raise here printed NOTHING AT ALL: the identity
        -- line a bug report needs, the collection verdict and the price window were
        -- lost together, on the one install whose whole problem is that its saved
        -- data is unreadable.
        local tracked, newest = nil, nil
        local chars
        if self.GlobalTable then
            local ok, section = pcall(self.GlobalTable, self, "characters")
            if ok then chars = section end
        end
        if type(chars) == "table" then
            tracked = 0
            for _, entry in pairs(chars) do
                tracked = tracked + 1
                -- Every stamp comes off disk, so the whole non-finite set is one
                -- rule here as it is in PrintBmahStatus: NaN fails `at == at`, and
                -- an infinity would otherwise win every comparison and date the
                -- ledger "unknown" from a single corrupt row.
                local at = tonumber(type(entry) == "table" and entry.capturedAt)
                if at and at == at and at < math.huge
                    and (not newest or at > newest) then
                    newest = at
                end
            end
        end
        collection[#collection + 1] = tracked
            and BBB.FormatLabel("STATUS_CHARACTERS_TRACKED",
                "characters tracked: %d", tracked)
            or BBB.LocaleLabel("STATUS_CHARACTERS_UNKNOWN", "characters tracked: unknown")
        if tracked then
            -- The age of the NEWEST capture, through the shared ScanAgeText ladder —
            -- so "never", "unknown" and "12m ago" mean here exactly what they mean on
            -- the scan line below and on the panel. It is owed because two collectors
            -- deliberately KEEP a stale value rather than trust a suspicious read
            -- (Gold.lua refuses an unvouched zero balance, Inventory.lua an empty
            -- bag sweep), which turns freshness from a nicety into a correctness
            -- requirement.
            --
            -- pcall'd for the reason the GlobalTable read thirty lines above is, and
            -- against a hazard that read cannot reach: the ladder consults the CLOCK.
            -- BBB:ServerNow used to call its two globals on truthiness alone, so a
            -- `GetServerTime` some other addon left as a non-function raised here —
            -- and every line of this report is buffered to the foot, so an unwrapped
            -- raise cost the identity, the verdict and the price window together.
            -- Constants.lua now feature-detects and pcalls both clocks at the source;
            -- this pcall stays as defense in depth, because the value that reaches
            -- this line already came out of a pcall, and handing it to an unwrapped
            -- ladder would reopen what that pcall's own comment says it prevents the
            -- day the ladder grows another foreign read.
            local okAge, aged = pcall(self.ScanAgeText, self, newest)
            collection[#collection + 1] = BBB.FormatLabel("CMD_STATUS_LAST_CAPTURE",
                "last capture: %s",
                okAge and aged or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown"))
        end
        -- Gated on InitBlackMarket — a symbol from BlackMarket.lua, which only the
        -- _Mainline and _Mists TOCs list — and never on PrintBmahStatus, which lives
        -- in Collectors.lua and ships in every TOC. That is the same mistake the bmah
        -- help row already documents avoiding.
        if self.InitBlackMarket then
            -- pcall'd for the reason the characters read above is: same cell, same
            -- corruption, same unwrapped handler buffering every line to the foot.
            local bmah
            if self.GlobalTable then
                local ok, section = pcall(self.GlobalTable, self, "bmah")
                if ok then bmah = section end
            end
            if type(bmah) == "table" then
                local markets = 0
                for _ in pairs(bmah) do markets = markets + 1 end
                collection[#collection + 1] = markets == 1
                    and BBB.FormatLabel("CMD_STATUS_BMAH_ONE",
                        "Black Market: %d market", markets)
                    or BBB.FormatLabel("CMD_STATUS_BMAH_MANY",
                        "Black Market: %d markets", markets)
            end
        end
        report(collection)

        -- THE DESKTOP APP'S SETTINGS, WHEN THIS ADDON REFUSED THEM (issue #385): a
        -- policy refused fail-closed — a revocation older than the floor another
        -- computer's clock had pushed ahead, a file that would not read — left the
        -- lanes where they were and said so nowhere. Its own row, under the verdict it
        -- explains and in the verdict's orange, because it is the same kind of fact: a
        -- reason collection is not what the app says it is. The row is the reason and
        -- nothing else (policyRefusalText says why nothing the desktop wrote can reach
        -- it), and it is absent whenever the last policy read was accepted.
        local okRefusal, refusal = pcall(policyRefusalText, self)
        if okRefusal and refusal then
            report({ BBB.PaletteText("state", "warn", "ff8000", refusal) })
        end

        local scan = {}
        -- `scannable` is the one hoisted above the collection verdict, which reads it
        -- too — see there for why it is feature-detected and pcall'd, and why the two
        -- arms must not ask it separately.

        -- On a scan-capable flavor, whether anything was ever stored is the question
        -- this command exists to answer, and it was answerable only by reading
        -- SavedVariables off disk: GetLastScanAt had zero callers. Gated on the
        -- scan-permission seam (ScanSweepAllowed), not the capability alone: a client
        -- whose lane is shut never sends a query, so "last scan: never" there implied
        -- the scanner had run and found nothing. A standalone install's lane is open,
        -- and GetLastScanAt reads its own store there. A corrupt exports entry makes
        -- the reader itself throw, and this handler is not wrapped, so the whole line
        -- would vanish.
        if self.GetLastScanAt and self:ScanSweepAllowed() then
            -- A modern-auction-house realm has no legacy scan lane at all
            -- (Scanner.lua speaks only QueryAuctionItems), so "last scan: never"
            -- there would imply the scanner ran and found nothing.
            if not scannable then
                -- The promoted sentence, not a copy of it. This line and the
                -- auction panel's cell and Scanner's two refusals are one state,
                -- and they had already drifted apart on punctuation before the
                -- promotion; the separator is this surface's own.
                --
                -- ONCE PER REPORT. The collection verdict renders the identical rung
                -- off the identical probe, so on a fully consented modern-auction-
                -- house realm this report was three lines long and spent two of them
                -- on one dead end. Dropping the copy rather than qualifying it,
                -- because the segment list tolerates being empty — report() skips a
                -- zero-length line — and the orange verdict above is the operative
                -- statement of the state.
                if not saidNotScannable then
                    scan[#scan + 1] = self:NotScannableText()
                end
            elseif self.SavedVariablesWasTooLarge and self:SavedVariablesWasTooLarge() then
                -- The stored-scan age is unreadable in the honest sense here: the client
                -- discarded the whole DB on load (SAVED_VARIABLES_TOO_LARGE), so
                -- GetLastScanAt would answer "never" over a fresh defaults table and tell
                -- a player who HAS scanned that nothing was ever captured. Say what
                -- actually happened instead — the scan lane is fine, the file was too big
                -- to load back, and a fresh scan repopulates prices in memory at once.
                -- A plain field read (no disk, no clock), so it cannot throw out of this
                -- unwrapped handler the way the age ladder below is guarded against.
                scan[#scan + 1] = BBB.LocaleLabel("CMD_STATUS_SCAN_TOO_LARGE",
                    "last saved scan was too large to reload — scan again")
            else
                local ok, at = pcall(self.GetLastScanAt, self)
                -- SAVED, not merely last — AH_TAB_LAST_SCAN's own comment in
                -- Locales/enUS.lua argues the qualifier. Here the contradiction it
                -- prevents is with the "scanning now" segment on the next line of
                -- this same output; the auction panel's cell says one thing about
                -- one quantity for the same reason.
                --
                -- The ladder is called INSIDE its own pcall rather than inside the
                -- accessor's: `ok` only says GetLastScanAt answered, and ScanAgeText
                -- then reaches the clock and the locale — a second read the first
                -- pcall never covered (see the capture-age segment above; the clock
                -- itself is hardened at the source now, and this stays as the same
                -- defense in depth). A stamp this client cannot age reads "unknown" —
                -- the value that arm already ships for a stamp it cannot read.
                local okAge, aged
                if ok then okAge, aged = pcall(self.ScanAgeText, self, at) end
                scan[#scan + 1] = BBB.FormatLabel("CMD_STATUS_LAST_SCAN",
                    "last saved scan: %s", (okAge and aged)
                        or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown"))
            end
        end
        -- Whether the automatic crawl is switched on, which this surface could not
        -- answer at all: the only way to read the state from chat was to type
        -- /bbb autoscan TWICE, i.e. to change the addon's single most disruptive
        -- behaviour in order to observe it. Rendered through the promoted
        -- AutoscanStateText so the panel's cell and this segment are one sentence.
        --
        -- Offered exactly where the COMMAND is (the /bbb autoscan arm's own
        -- conjunction, minus the preference read it guards): a client with no scan
        -- lane has no automatic crawl to report on, and a corrupt `scanner` scalar
        -- is silence rather than an asserted "off" — indexing it throws out of this
        -- unwrapped handler, and a state we could not read is not a state.
        if scannable and BBB.IS_CLASSIC and self.StartScan
            and self:IsScanUploadSupported()
            and scannerPref then
            scan[#scan + 1] = self:AutoscanStateText(scannerPref.enabled)
        end
        -- A NEUTRAL auction house in front of the player (Booty Bay, Gadgetzan,
        -- Everlook): a market of its own that no export key can hold, so the scan lane
        -- stands down for the visit (Scanner.lua's readAuctionHouseKind). /bbb scan says
        -- so when it is refused; this is the same fact for a player who asks why nothing
        -- is scanning, beside the autoscan state it would otherwise seem to contradict.
        -- Only on a POSITIVE reading at an open house, which is all the predicate answers
        -- true for. Feature-detected and pcall'd: Scanner.lua does not load on Retail.
        if self.IsNeutralAuctionHouse then
            local okNeutral, neutral = pcall(self.IsNeutralAuctionHouse, self)
            if okNeutral and neutral == true then
                scan[#scan + 1] = BBB.LocaleLabel("CMD_STATUS_NEUTRAL_HOUSE",
                    "neutral auction house — not scanned")
            end
        end
        -- A sweep in flight, next to the stamp of the last one that finished. It
        -- earns its place beside a stored-scan age precisely because it needs NO
        -- SavedVariables flush: a player who has just been told "last scan: never"
        -- can see that one is running right now, which is the difference between
        -- "this addon does nothing" and "wait for the crawl".
        --
        -- FEATURE-DETECTED rather than gated on IS_CLASSIC or on consent, and the
        -- distinction matters in both directions. GetScanProgress ships with
        -- Scanner.lua, which only the scan-capable TOCs list, so a nil method here
        -- means "this client has no scanner" and must read as silence rather than
        -- throw. And a sweep that IS running is an observable fact about this
        -- moment, so no policy predicate gets to contradict it — unlike the stored
        -- age above, which is a claim about a lane that may never have opened.
        --
        -- pcall for the same reason every other read on this line has one: the
        -- slash handler is UNWRAPPED, so a throw inside the accessor would cost the
        -- whole status line — the identity, the closed axis and the scan age
        -- together — on exactly the client that needs diagnosing.
        if self.GetScanProgress then
            local ok, progress = pcall(self.GetScanProgress, self)
            if ok and type(progress) == "table" and progress.running then
                -- ScanSharePercent is the SHARED rule the auction-house panel and
                -- its header indicator read too, so this line and those surfaces
                -- cannot disagree about the same sweep. This file owns only the
                -- suffix it is wrapped in.
                local percent = self:ScanSharePercent(progress)
                scan[#scan + 1] = percent
                    and BBB.FormatLabel("CMD_STATUS_SCANNING_SHARE",
                        "scanning now — %d%%", percent)
                    or BBB.LocaleLabel("CMD_STATUS_SCANNING", "scanning now")
                -- The crawl has stepped aside for a query it did not issue. Until
                -- this segment existed, a starved sweep and a healthy one printed
                -- the identical line, which is how a player watched "scanning now"
                -- for a whole visit that captured nothing.
                --
                -- "ANOTHER SEARCH" and never a culprit — Scanner.lua's
                -- OnForeignAuctionQuery states why no surface may name one. The panel
                -- says the same thing through its own wrapper; that string takes a
                -- "%s" the segments fill and belongs to the locale table, which is
                -- why this file spells out its own bare phrase rather than sharing
                -- one that could not be rendered here.
                if progress.yielded then
                    scan[#scan + 1] = BBB.LocaleLabel("CMD_STATUS_YIELDED",
                        "another search is running")
                end
            elseif self.GetLastScanOutcome then
                -- The sweep that just ENDED. Rendered through the same shared
                -- formatter the auction-house panel calls, off the same record, so
                -- the two surfaces cannot drift about a verdict. Feature-detected
                -- for the reason the accessor above is: GetLastScanOutcome ships
                -- with Scanner.lua, which only the scan-capable TOCs list.
                local settled, outcome = pcall(self.GetLastScanOutcome, self)
                local verdict = settled and self:ScanOutcomeText(outcome)
                if verdict then scan[#scan + 1] = verdict end
            end
        end
        -- HOW MUCH of the auction house was somebody else's, and how the scanner
        -- read each claim on it. A co-resident auction addon is the interference
        -- with no trace anywhere: classified `addon` it costs throughput and the
        -- sweep survives, classified `player` — which is what an unparseable
        -- debugstack produces, since Scanner.lua's classifier fails safe toward the
        -- person — it spends the three-unit visit budget in seconds and ends the
        -- sweep. Neither showed on any surface, and BBB is not a global, so
        -- GetScanYieldStats could not be read in game either: a counter nobody can
        -- reach is not a diagnostic.
        --
        -- The CLASSIFICATION, never a culprit — the same rule the step-aside
        -- sentence above carries and for the same reason: the hook is a post-hook
        -- on QueryAuctionItems and the classifier asks "an addon that is not us and
        -- not Blizzard", so this line can say how a query was READ and can never
        -- say by whom.
        --
        -- SESSION counts, and dropped when both are zero. Zero and zero is not a
        -- finding, and this report is already three lines a player reads down; the
        -- segment list tolerates being empty exactly as the arms above rely on.
        -- Feature-detected and pcall'd like every other cross-file read here: the
        -- accessor ships with Scanner.lua, which only the scan-capable TOCs list,
        -- and this handler is UNWRAPPED — a raise would cost the identity line, the
        -- verdict and the price window together.
        if self.GetScanYieldStats then
            local okYields, yields = pcall(self.GetScanYieldStats, self)
            if okYields and type(yields) == "table" then
                -- Whatever the counters answer, bounded into a whole non-negative
                -- number here: they are ordinary Lua fields and this is the last
                -- place a nonsense figure can be stopped before a player reads it
                -- as fact — the same `v == v` and bounds shape the percentage arm
                -- above and the character ledger apply to their own readings. A
                -- count that cannot be read is 0, i.e. the segment says nothing
                -- about that half rather than asserting something it cannot support.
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
        -- In-game prices arrive for a BOUNDED window — earned by this realm's scan on
        -- Classic, delivered hourly without one on Retail. The segment reports the
        -- WINDOW — realm, deadline, and the reason nothing is drawing when that is
        -- the answer — and it reports nothing else: no price, no market value and no
        -- count of priced items. That ceiling is the same one the desktop's own
        -- entitlement cue is held to, and it is why the empty-delivery arm below says
        -- "nothing delivered" rather than a number.
        --
        -- Four things this replaced, all in one clause of `tostring(HasPrices())`:
        --   * a raw Lua boolean on a surface where every other sentence is English;
        --   * a PERMANENT false on every client with no price pool — Wrath, Cata,
        --     plain Era and Hardcore, and on Retail too until the no-scan delivery
        --     lane landed. Gate on the capability, exactly as /bbb autoscan and
        --     /bbb pace do, and name the closed lane instead of printing a bare
        --     negative;
        --   * blindness to db.profile.tooltip.enabled, which stands in FRONT of the
        --     delivery: a player drawing no lines at all was told the lane was
        --     healthy, which is the exact failure this segment claimed to prevent;
        --   * blindness to a live window with nothing in it. HasPrices adds a ROW
        --     requirement the window does not have (Bridge.lua), and the clock was
        --     gated on it, so an entitlement open for another three hours read as
        --     "false".
        --
        -- The whole segment still goes with the kill switch: a build that draws
        -- nothing must not report on a lane it will not render.
        --
        -- ITS OWN ROW since #360 item 1 (owner 2026-09-23: the qualifier names
        -- whichever display is off, within the row's 150-character budget). It rode the
        -- end of the scan row, and on a client with market sharing on that row already
        -- carried the scan lane's own segments — 108 characters before a qualifier — so
        -- even the two tooltip rungs ran it to 152 and 163. Alone, the longest rung
        -- (both preferences unreadable) measures 116 with the window beside it.
        local prices = {}
        if BBB.IN_GAME_PRICE_DELIVERY_ENABLED then
            if not self:CanReceivePriceDelivery() then
                -- Names the game versions that ARE served rather than this client's,
                -- so it cannot be read as a promise about the realm the player is
                -- standing on. CanReceivePriceDelivery is the exact mirror of "can a
                -- delivery arrive here": retail in US/EU/KR/TW, tbc/mists on a plain
                -- US/EU, classic-era through a SoD- prefix. It also answers false on
                -- a PTR client, which is consistent with how the autoscan and pace
                -- commands vanish there — and is why the sentence says "supported"
                -- realms: a PTR, CN or region-unresolved client is standing on a
                -- LISTED flavor and still reaches this arm (enUS.lua carries the full
                -- reader list). The verdict line above names their closed axis.
                --
                -- Inside the kill switch's own branch it is the POOL half that
                -- decides — the switch above has already answered the other half —
                -- and it is spelled as the whole predicate anyway, because this
                -- segment, the toggle and the help row have to open and close
                -- together on one condition rather than on three copies of it.
                prices[#prices + 1] = noPriceLaneText(self)
            else
                -- The WINDOW, through the accessor that goes through currentBucket's
                -- one expiry check like every other price surface. nil means no
                -- window is open, which is a different fact from "no rows" — and
                -- BOTH facts come back from the one call, off the same bucket: a
                -- separate HasPrices read resolved the bucket a second time, so a
                -- window expiring between the two reads rendered "open for another
                -- 1m" beside "nothing delivered", one sentence contradicting
                -- itself.
                --
                -- pcall'd, and NOT because the bucket is suspect: Bridge builds
                -- `rows` itself and validates `expiresAt` before any arithmetic, so
                -- no raise is constructible out of the delivered chunk. The hazard
                -- was the CLOCK the window is measured against — currentBucket's
                -- expiry check and the countdown both reach BBB:ServerNow, which used
                -- to call its globals on truthiness alone and is now hardened at the
                -- source. Same buffered-report cost, same defense-in-depth treatment
                -- as the capture-age segment above, and for the same reason. A window
                -- that cannot be measured is reported as no window, which is the
                -- fail-closed direction: the arms below name what a player can do
                -- next, and none of them claims a delivery.
                local okWindow, window, windowHasRows, continuousDelivery =
                    pcall(self.PriceWindowText, self)
                if not okWindow then window, windowHasRows, continuousDelivery = nil, nil, nil end
                -- THE SECOND SOURCE, asked only where the delivered lane has no
                -- figures to report, and the asymmetry is deliberate rather than an
                -- omission. A player's own banked sweep prices this realm's
                -- surfaces until its window runs out (owner directive 2026-09-01),
                -- so a report that knew only about delivery said "none right now —
                -- a scan here earns a window" over tooltips that were drawing from
                -- the scan they had just run: the one sentence a player checks this
                -- segment to get, and it was the opposite of what they were looking
                -- at.
                --
                -- ROWS, NOT MERELY A WINDOW, is what makes the delivered arm the
                -- right report. An open window holding an EMPTY delivery is a real
                -- state the desktop writes, and beside an open sweep it produced the
                -- same contradiction one clause over — "for another 3h — nothing
                -- yet; /reload when it lands" printed above tooltips full of the
                -- player's own figures. Both halves of the pair come off one
                -- resolution (PriceWindowText), so asking about rows here costs
                -- nothing and cannot disagree with the deadline beside it.
                --
                -- WHERE THE DELIVERED WINDOW HOLDS ROWS IT KEEPS THE SENTENCE. That
                -- line already answers "why am I seeing prices" and carries the
                -- deadline; a second provenance clause beside it would be the
                -- duplication this report keeps removing, and the arbitration is
                -- per ITEM — so no one sentence can name the source of a figure the
                -- player has not hovered yet.
                --
                -- pcall'd for the reason the delivered read is: the clock, not the
                -- data. A window that cannot be measured is reported as no window.
                local scanWindow, continuousScan
                if not ((window or continuousDelivery) and windowHasRows) then
                    local okScan, text, _, continuous = pcall(self.ScanPriceWindowText, self)
                    if okScan then
                        scanWindow, continuousScan = text, continuous
                    end
                end
                -- THE PLAYER-PREFERENCE RUNGS OF THE QUALIFIER LADDER, shared by both
                -- window arms because they are facts about the SURFACES rather than
                -- about either source. `Tooltip.lua` and `Bags.lua` each resolve their
                -- own cell through the same `ProfileTable` and return before drawing,
                -- so an unreadable or switched-off preference means a blank tooltip or
                -- no bag line whichever source would have fed them — and the segment's
                -- own header names exactly that state ("a player drawing no lines at
                -- all was told the lane was healthy") as the third of the four failures
                -- it exists to prevent. The new scan arm shipped without them and
                -- reintroduced it. `priceDisplaysDarkText` picks the rung, naming the
                -- tooltip line, the bag line or both.
                --
                -- The two rungs that are NOT shared stay where they are, and both are
                -- delivered-specific rather than overlooked: EMPTY is about a
                -- delivered chunk that arrived holding no rows, which a scan snapshot
                -- cannot be (an empty map is refused at install, so an open scan
                -- window always has something to price); REVOKED explains a delivered
                -- window that outlived the consent that fed it, which the scan source
                -- cannot reach — a revocation empties `db.global.exports` before
                -- `InitScanner` would rebuild from it, so there is no snapshot left to
                -- qualify.
                local displaysDark = priceDisplaysDarkText(tooltipPref, bagsPref)
                local function preferenceQualifier(text)
                    if displaysDark then return text .. displaysDark end
                    return text
                end
                if continuousDelivery and windowHasRows then
                    prices[#prices + 1] = preferenceQualifier(
                        BBB.FormatLabel("CMD_STATUS_PRICES_CONTINUOUS",
                            "in-game prices: live for %s", displayRealmKey(self)))
                elseif continuousScan then
                    prices[#prices + 1] = preferenceQualifier(
                        BBB.FormatLabel("CMD_STATUS_PRICES_SCAN_CONTINUOUS",
                            "in-game prices: %s from your own scan", displayRealmKey(self)))
                elseif scanWindow then
                    -- The DISPLAY spelling and the faction, exactly as the
                    -- delivered sentence below spells them: this is one report
                    -- about one realm, and two spellings of it would read as two.
                    prices[#prices + 1] = preferenceQualifier(
                        BBB.FormatLabel("CMD_STATUS_PRICES_SCAN",
                            "in-game prices: %s from your own scan for another %s",
                            displayRealmKey(self), scanWindow))
                elseif not window and not continuousDelivery then
                    -- THE ADVICE ONLY WHERE THE SCAN IT ADVISES CAN RUN.
                    -- CanReceivePriceDelivery, which is what reached this arm, answers
                    -- about (game version, region) and nothing else — and it now
                    -- admits Retail, which has no scanner AT ALL: its TOC gates
                    -- Scanner.lua to WoW Forever, so `self.StartScan` below is nil
                    -- there and the bare form is what a Retail player reads. On Classic,
                    -- StartScan refuses on two further axes (Scanner.lua): an auction
                    -- house this addon version cannot read, and market sharing
                    -- switched off. In any of those states no scan runs, so no 202 is
                    -- issued and no grant is ever minted, and "scanning this realm's
                    -- auction house earns a window" describes an action the addon
                    -- itself declines.
                    -- On a modern-auction-house realm it contradicted the clause
                    -- immediately before it INSIDE ONE LINE.
                    --
                    -- The bare form keeps the fact this segment exists to report —
                    -- no window is open — and drops the instruction. It does not
                    -- name the closed axis: the orange verdict two lines up is
                    -- already that sentence, and a second copy of it here is the
                    -- duplication the scan line above just stopped making.
                    --
                    -- THE /reload IS THE HALF NOBODY SAID. Prices reach the game
                    -- through AppData.lua, which WoW sources at addon LOAD and at no
                    -- other moment, so a delivery written while the player is logged
                    -- in reaches the tooltip only after the interface reloads — the
                    -- least intuitive fact in the product, and every string that
                    -- mentions reloading described the OUT direction (/bbb sync
                    -- writing collected data to disk). The addon cannot see the file
                    -- it has not loaded, so this is guidance rather than a report:
                    -- both arms that name an action name that one too.
                    --
                    -- THREE RUNGS, and the discriminator on the second is the one
                    -- Tooltip.lua's closed-window cue already uses — `StartScan` is
                    -- whether this client ships a scanner AT ALL (absent on Mainline
                    -- by design), which is what separates the DELIVERED lane from a
                    -- Classic client whose scan is merely refused. Telling the
                    -- refused one that the app delivers prices would promise a
                    -- delivery its own closed axis is holding shut, so that rung
                    -- keeps the bare form and leaves the fix to the verdict above.
                    --
                    -- THROUGH THE SCAN-PERMISSION SEAM (Bridge.lua `ScanSweepAllowed`),
                    -- the gate every sweep entry asks: consent on an install the app
                    -- has granted, or an install running without the desktop app,
                    -- whose own sweep prices the realm just the same. Asking consent
                    -- alone told a standalone player nothing about the one source
                    -- they have.
                    local earnable = scannable and self.StartScan
                        and self.ScanSweepAllowed and self:ScanSweepAllowed()
                    local none
                    if earnable then
                        -- The player's own sweep prices the realm the moment it
                        -- banks (the scan-fresh source), so this names neither a
                        -- window, which WoW Forever does not have, nor a /reload.
                        none = BBB.LocaleLabel("CMD_STATUS_PRICES_NONE",
                            "in-game prices: none right now — a scan here prices this"
                            .. " realm at once")
                    elseif not self.StartScan then
                        none = BBB.LocaleLabel("CMD_STATUS_PRICES_NONE_DELIVERED",
                            "in-game prices: none right now — the desktop app delivers"
                            .. " them; /reload picks them up")
                    else
                        none = BBB.LocaleLabel("CMD_STATUS_PRICES_NONE_SHUT",
                            "in-game prices: none right now")
                    end
                    prices[#prices + 1] = none
                elseif window then
                    -- The realm, not the full data key: the region is on the
                    -- identity line two rows up. On Classic it carries the faction,
                    -- because those auction houses are faction-split and a window is
                    -- per realm AND faction; Retail's is the bare realm, which is the
                    -- same realm its delivery is keyed to (the delivery key itself
                    -- carries the region too — "US/Stormrage" — and the region is the
                    -- line above's business, not this one's).
                    --
                    -- The DISPLAY spelling, because this is a sentence rather than a
                    -- key: displayRealmKey says why, and the identity line keeps the
                    -- normalized form the desktop actually writes under.
                    local text = BBB.FormatLabel("CMD_STATUS_PRICES_OPEN",
                        "in-game prices: %s for another %s", displayRealmKey(self), window)
                    -- ONE qualifier, in falling order of "why am I seeing no price
                    -- line": nothing was delivered, then a preference standing in
                    -- front of a line is unreadable, then the player's own switch
                    -- is hiding one, then the window outlived the consent that fed it.
                    -- The first three are silence the player is trying to explain;
                    -- the last explains a line two rows up, which is a smaller debt.
                    if not windowHasRows then
                        -- THE ONE ARM THAT NAMED NO NEXT STEP. All three no-window
                        -- arms above end in one; this one reported an open window
                        -- with an empty delivery and stopped, on precisely the state
                        -- a /reload answers — the chunk lands in AppData.lua, which
                        -- WoW sources at addon load and at no other moment, so a
                        -- delivery written mid-session is on disk and unread. The
                        -- tail is byte-identical to CMD_STATUS_PRICES_NONE_DELIVERED
                        -- because it is the same instruction about the same file.
                        --
                        -- AND THE CLAUSE COST NOTHING. Both "delivered" and "for this
                        -- realm" restated the sentence this hangs off:
                        -- CMD_STATUS_PRICES_OPEN names the realm three words earlier,
                        -- and a delivery is the only thing an open window can hold. So
                        -- dropping BOTH bought the action clause and still landed two
                        -- glyphs shorter than the bare report it replaced — 145 on the
                        -- scan row it rode then, under the 150 that row was held to;
                        -- on the price row of its own it measures 87. Saying what to
                        -- do here never needed the width; it needed the two words that
                        -- were saying nothing.
                        text = text .. BBB.LocaleLabel("CMD_STATUS_PRICES_EMPTY",
                            " — nothing yet; /reload when it lands")
                    elseif displaysDark then
                        -- The PREFERENCE rungs, hoisted into `priceDisplaysDarkText`
                        -- so the scan arm inherits the identical ladder. The
                        -- corrupt-scalar ones take the switch's place in the order
                        -- because they stand exactly where the switch does: Tooltip.lua
                        -- and Bags.lua resolve the same cells through the same
                        -- ProfileTable and return BEFORE drawing, so an unreadable
                        -- preference draws no line either — and the enabled check alone
                        -- could not see it, since a truthy non-table collapses to
                        -- `false` and skips it. Worded off CMD_CLOSED_SCANNER_UNREADABLE,
                        -- which is what the sibling preference already ships for the
                        -- identical corruption, but WITHOUT that sentence's trailing "so
                        -- the X is unavailable" clause: the rungs are held to the price
                        -- row's 150 (its suite measures every rung on it) and the effect
                        -- is the very question the ladder is answering.
                        text = preferenceQualifier(text)
                    elseif self:IsScanUploadSupported()
                        and not self:MarketCollectionConsented() then
                        -- Entitlement and consent are independent axes (Bridge.lua
                        -- states it, test_entitlement pins it) and the desktop only
                        -- strips delivered lines on its NEXT policy write, so an open
                        -- window really does outlive a revocation. Naming its
                        -- provenance is what keeps this from reading as the addon
                        -- contradicting the line above it.
                        --
                        -- THE SCAN-LANE TERM IS WHAT MAKES THE PROVENANCE TRUE. This
                        -- sentence says the window came from a scan, which only a
                        -- client that can upload one could have run. On Retail the
                        -- window is delivered rather than earned, and market sharing
                        -- IS the scan consent — so a Retail player has no reason ever
                        -- to have granted it and `false` is that flavor's ORDINARY
                        -- state, not an edge case. Without this term every delivered
                        -- retail window carried a sentence crediting a scan the client
                        -- has no code to perform.
                        text = text .. BBB.LocaleLabel("CMD_STATUS_PRICES_REVOKED",
                            " — from a scan you ran while signed in")
                    end
                    prices[#prices + 1] = text
                else
                    prices[#prices + 1] = preferenceQualifier(
                        BBB.FormatLabel("CMD_STATUS_PRICES_CONTINUOUS",
                            "in-game prices: live for %s", displayRealmKey(self))
                        .. BBB.LocaleLabel("CMD_STATUS_PRICES_EMPTY",
                            " — nothing yet; /reload when it lands"))
                end
            end
        end
        -- WHAT THE LAST AUCTION-HOUSE VISIT ACTUALLY DID, off the record Scanner.lua
        -- writes as the visit progresses (db.global.scanner.lastVisit), and BEFORE the
        -- scan row so that row stays last.
        --
        -- Every other line here is about NOW: a sweep in flight, the verdict of the
        -- one that just ended, the age of what is on disk. None of them could answer
        -- the question the 2026-08-18 field failure took a diagnosis wave and a live
        -- client to settle — how long the player stood at the auctioneer, how much the
        -- crawl got through in that time, and whether the whole-market download this
        -- realm's server sanctions ever comes back at all.
        --
        -- Feature-detected and pcall'd like every other cross-file read here: the
        -- section ships with Scanner.lua, which only the scan-capable TOCs list, and
        -- this handler is UNWRAPPED.
        if scannable and self.GlobalTable then
            local okVisit, visit = pcall(self.GlobalTable, self, "scanner")
            visit = okVisit and type(visit) == "table" and visit.lastVisit or nil
            if type(visit) == "table" then
                local okLine, line = pcall(self.LastVisitText, self, visit)
                if okLine and type(line) == "string" then report({ line }) end
            end
        end
        -- THE SAVED DATA, on rows of their own and only when there is something to say
        -- (savedDataSegments): the files as the logout safety net last read them, what
        -- the net itself dropped at that logout, and the last sweep retention dropped for
        -- room. Their own subjects, so their own rows — and BEFORE the scan row, which
        -- stays last. A client that has not logged out since this build (no record) and
        -- whose retention never dropped a sweep prints none of them.
        local okSaved, fileRow, logoutRow, retentionRow = pcall(savedDataSegments, self)
        if okSaved then
            report(fileRow)
            report(logoutRow)
            report(retentionRow)
        end
        -- The in-game price window on its own row (see where `prices` is built), just
        -- above the scan row it used to end, which stays last.
        report(prices)
        -- The screen export's row (ScreenExport.lua, lane D), only when it has something
        -- to say: switched off, or a scan already sent. Above the scan row, which stays
        -- last.
        if self.ScreenExportStatusText then
            local okScreen, screenLine = pcall(self.ScreenExportStatusText, self, true)
            if okScreen and type(screenLine) == "string" then report({ screenLine }) end
        end
        -- The live-slot lane's row (LiveSlots.lua), only where the desktop app offers
        -- the slots: which slot loaded last and when, and when the next is due.
        if self.LiveStatusText then
            local okLive, liveLine = pcall(self.LiveStatusText, self)
            if okLive and type(liveLine) == "string" then report({ liveLine }) end
        end
        report(scan)
        for _, text in ipairs(said) do self:Print(text) end
    else
        -- WHY the player is looking at this block, when they did not ask for it.
        -- Every mistyped or unusable subcommand silently re-printed the whole help
        -- list, with no line saying the input was not understood or why the command
        -- is closed here — nine chat lines in answer to "/bbb pacefoo", and the same
        -- nine to a Retail player who typed /bbb scan.
        --
        -- `help` and `?` reach this arm BY DESIGN (they are the block), so they are
        -- the two tokens that get no outcome line; the list below names `help` so
        -- that is intentional rather than accidental.
        --
        -- A REFUSAL IS ANSWERED IN THREE LINES, not the block: the reason, the line
        -- that names the window, then the typed list (built from the same gated table
        -- below, so what it offers is exactly what the block would). The meaning rows
        -- ran to about 35 wrapped chat rows on Forever and pushed the one sentence that
        -- answers the player well above the rows a default chat frame shows;
        -- `/bbb help`, last on the typed list, is where they still are.
        local refused = input ~= "" and input ~= "help" and input ~= "?"
        if refused then
            local reason = closedSubcommandText(self, input, paceArg, recordReadable)
                or BBB.FormatLabel("CMD_UNKNOWN",
                    "'%s' isn't a BootyBayBroker command.", echoable(typed))
            -- The reason is the whole answer, so it opens like a sentence. Two rungs
            -- reuse a lower-case key that other surfaces splice into a longer line
            -- (STATUS_SCAN_UNSUPPORTED, the no-price-lane segment); capitalising here
            -- keeps their one wording. ASCII only: a start outside a-z is left alone.
            self:Print((reason:gsub("^%l", string.upper)))
        end
        -- Bare `/bbb`. ONE table drives both halves of the answer — the lines that
        -- say what each subcommand is for, and the line the player copies — so a
        -- command can never be offered without being explained, or explained
        -- without being offered. Every gate below is the same condition its handler
        -- arm above carries: this branch changes how the surface READS, never what
        -- it opens. A bare row of command names left the two that matter most on a
        -- client collecting nothing — status, which says WHY, and sync, which is
        -- the only route to disk — looking exactly like the ones that do not apply.
        local commands = {
            -- What the line actually prints, in the order it prints it. The older
            -- wording promised "what this client is collecting", which no part of
            -- the status line answers: it renders identity, the one closed axis and
            -- a stored-scan age.
            { "status", BBB.LocaleLabel("CMD_HELP_MEANING_STATUS",
                "this addon's version, realm, and anything stopping collection") },
        }
        -- Unconditional, for the reason the handler arm above is: every flavor
        -- collects something, so every flavor has something to flush. Gating it on
        -- scan support would hide it on exactly the local-gold-only clients
        -- (plain Era, Hardcore) whose only route to disk it is.
        -- Its live half is named only where the desktop app offers the slots
        -- (LiveSlots.lua `LiveSlotState`), which is the only place the arm loads one.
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
            -- COMPOSED from the lanes this client actually wires, never from a fixed
            -- sentence. `PrintCharacterStatus` lives in Collectors.lua, which ships
            -- in every TOC, so the guard above proves the COMMAND exists and
            -- nothing whatever about the collectors — and any flavor under the
            -- local-gold-only tier has both files and neither lane, and was
            -- promised "gold, inventory and auctions" regardless. This is the exact
            -- mistake the bmah row one branch below documents avoiding, and the
            -- argument was simply not carried up here.
            --
            -- Gold is unconditional because the local gold lane is flavor-agnostic
            -- (Bridge:LocalGoldCaptureAllowed asks for a resolvable region and the
            -- desktop's flag, nothing else). The other two need the FILE and the
            -- character tier that authorizes them; "inventory" is the word the
            -- printer's own cell uses and the wider claim of the two, since that cell
            -- counts the bank as well as the bags.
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
            commands[#commands + 1] = { "characters",
                BBB.FormatLabel("CMD_HELP_CHARACTERS",
                    "%s stored for your characters", list) }
        end
        -- Gate on InitBlackMarket, not PrintBmahStatus: the printer lives in
        -- Collectors.lua, which EVERY flavor ships, so it can never distinguish the
        -- TOCs that actually carry BlackMarket.lua (_Mainline/_Mists). Advertising it
        -- elsewhere pointed Vanilla/TBC/Wrath/Cata players at an NPC that does not
        -- exist on their game version.
        if self.InitBlackMarket then
            commands[#commands + 1] = { "bmah", BBB.LocaleLabel("CMD_HELP_MEANING_BMAH",
                "Black Market snapshots this account has stored") }
        end
        -- The handler arm's own condition, spelled once and shared (the
        -- one-table rule above): the row is offered exactly where the command
        -- answers, which is every flavor whose build ships the printer.
        if self.PrintWorkflowTasks then
            -- The acknowledge form rides the tasks row rather than taking a
            -- row of its own: it is a sub-form of one command, and the typed
            -- list below stays the list of subcommands.
            commands[#commands + 1] = { "tasks", BBB.LocaleLabel("CMD_HELP_MEANING_TASKS",
                "your task list; /bbb tasks ack <number> marks one done") }
        end
        -- The three surfaces that WORK that list, beside the row that renders it.
        -- ES-SHOP-17 shipped `/bbb shop` without a row because this block was pinned
        -- as four ordered lists it could not extend on its own; ES-AUC-13 adds all
        -- three and moves the pins with them.
        --
        -- The shop row's gate is its handler arm's own condition MINUS the one half a
        -- help block may not ask. That arm opens the shell IN its condition, and
        -- opening a window to decide whether to print a line about it is not a read —
        -- so the row asks `UI.ShellEnabled`, the side-effect-free half of the same
        -- outcome (the kill switch that makes `ShowUIWindow` answer false wherever it
        -- is thrown). Its own pcall, like every cross-file read on this surface.
        local shellOffered = false
        if type(BBB.UI) == "table" and type(BBB.UI.ShellEnabled) == "function" then
            local okShell, enabled = pcall(BBB.UI.ShellEnabled)
            shellOffered = okShell and enabled == true
        end
        -- `/bbb shop add` rides the shop row, as the acknowledge form rides the tasks
        -- row: it is the chat route to building that list in game, and no row named it.
        if shoppingReadable and self.ShoppingRefresh and shellOffered then
            commands[#commands + 1] = { "shop", BBB.LocaleLabel("CMD_HELP_MEANING_SHOP",
                "work your shopping list at the auction house, one confirmed buy"
                .. " at a time; /bbb shop add <item> [quantity] [max price] adds a line") }
        end
        -- The two auctioning rows carry NO shell gate, and that is their handler
        -- arms' own condition rather than an oversight: both are gated on the method
        -- alone, and both still answer with a sentence where no window opened.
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
        -- The craft arm's own condition: the word set CraftAdapter.lua publishes (the
        -- bare word in it) and the method, both read here at call time because that
        -- file loads after this one. The row names `/bbb craft reset` because the
        -- refusal that needs it (CRAFT_BLOCKED_LATCHED) tells the player to type it.
        if type(BBB.CRAFT_SLASH_WORDS) == "table" and BBB.CRAFT_SLASH_WORDS[""] == true
            and self.CraftSlashCommand then
            commands[#commands + 1] = { "craft",
                BBB.LocaleLabel("CMD_HELP_MEANING_CRAFT",
                    "your craft queue, one confirmed craft at a time; /bbb craft reset"
                    .. " allows another after the game refuses one") }
        end
        -- `/bbb locations` is deliberately NOT offered, for the reason `probe`, `verify`
        -- and `record` are not: it is the coverage read-out the in-client checklist
        -- pastes back, block lines of location and coverage tokens for a bug report
        -- (docs/verification's LOG-25 W4 and W5 rows read those tokens verbatim).
        -- The logistics section, naming its mail allowlist in the same row: a mail
        -- task's unverified-recipient refusal names `/bbb logistics allow <name>`,
        -- and no help row named the command before. Gated on the section opener's
        -- own arm (the shell, as /bbb shop is) and on MailAdapter's two published
        -- methods; Logistics.lua and MailAdapter.lua ship together on every
        -- manifest.
        if logisticsReadable and self.RefreshLogisticsSection and shellOffered
            and self.AllowMailRecipient and self.MailRecipientAllowlist then
            commands[#commands + 1] = { "logistics",
                BBB.LocaleLabel("CMD_HELP_MEANING_LOGISTICS",
                    "your warehouse, mail, vendor and destroy lists; /bbb logistics"
                    .. " allow <name> lets this addon mail a character it has never seen;"
                    .. " /bbb logistics unskip <item> stops skipping an item") }
        end
        -- The `scanner` table guard is BOTH handler arms' own, and help must not
        -- advertise a command that would only fall through to this list: a truthy
        -- non-table scalar survives AceDB's copyDefaults, both arms above refuse
        -- it, and a player who typed /bbb scan on that install got no scan and a
        -- full sentence telling them scan scans the auction house.
        if BBB.IS_CLASSIC and self.StartScan
            and scannerPref then
            -- No claim about a background crawl: the automatic scan needs
            -- capability AND the scan-permission seam (ScanSweepAllowed: consent, or
            -- an install no helper has ever written to), so it runs on neither plain
            -- Era nor an install whose helper has not synced its policy yet. "Without
            -- waiting for" describes what the player is asking for and stays true
            -- wherever the row is offered; the two do not stack in any case, since a
            -- manual start is refused while an automatic sweep is live.
            commands[#commands + 1] = { "scan", BBB.LocaleLabel("CMD_HELP_MEANING_SCAN",
                "scan this auction house now, without waiting for the automatic scan") }
            -- Advertised only where a scan lane exists, matching the handler above.
            if self:IsScanUploadSupported() then
                -- "Turn off or on", not "restart": the handler flips a preference
                -- and nothing else, and the automatic scan only ever starts from
                -- OnAuctionHouseShow — so a player who switches it back on at the
                -- auctioneer gets nothing until their next visit.
                commands[#commands + 1] = { "autoscan",
                    BBB.LocaleLabel("CMD_HELP_MEANING_AUTOSCAN",
                        "turn automatic auction scanning off or on, or set it "
                        .. "outright with autoscan on / autoscan off") }
                -- The tier names come off the scanner, never a second list here:
                -- a help line naming tiers the setter would refuse is precisely the
                -- kind of drift the one-table rule above exists to prevent. Same
                -- four-method feature-detect the handler arm carries, so help cannot
                -- advertise a command the arm would refuse.
                --
                -- "and how often it asks for a page" because that is half of what the
                -- tier changes and the more visible half: the per-page hitch a player
                -- feels is the client rebuilding its listing, which no per-frame
                -- budget touches. A row that promised frame-budget control alone
                -- described only the whole-market download.
                --
                -- BOTH the read and the JOIN are hoisted out of the FormatLabel
                -- argument list and guarded the way closedSubcommandText guards the
                -- same accessor. Arguments are evaluated before the callee, so
                -- FormatLabel's own pcall could never have caught a raise from
                -- either — and `/bbb` is the handler AceConsole does not wrap, so
                -- that raise took the ENTIRE help block with it, including the
                -- `status` and `sync` rows the block exists to guarantee are
                -- reachable on a client that is collecting nothing. Drop the row,
                -- never the block.
                --
                -- The join is its own guard because `type(names) == "table"` does
                -- not make a table joinable: table.concat raises on the first
                -- element that is neither a string nor a number, so a Scanner
                -- answering `{ {}, {} }` cleared the type check and took the block
                -- one line later.
                if self.GetScanPace and self.SetScanPace and self.GetScanPaceNames
                    and self.GetScanPaceOptions and self:GetGameVersion() ~= "forever" then
                    local okNames, names = pcall(self.GetScanPaceNames, self)
                    if okNames and type(names) == "table" then
                        local okJoined, joined = pcall(table.concat, names, ", ")
                        if okJoined then
                            commands[#commands + 1] = { "pace",
                                BBB.FormatLabel("CMD_HELP_MEANING_PACE",
                                    "how much of each frame the auction scan may take, and how"
                                        .. " often it asks for a page: %s",
                                    joined) }
                        end
                    end
                end
            end
        end
        -- The screen export's row (ScreenExport.lua, lane D), beside the scan rows it
        -- follows, on its own gate rather than the `scanner` sub-table's: its arm reads
        -- none of it. Offered where a sweep can reach the upload store at all (the kill
        -- switch, a scan lane, and not standalone, where no strip is ever drawn).
        if self.ScreenExportStatusText and self.ScreenExportOffered then
            local okOffered, offered = pcall(self.ScreenExportOffered, self)
            if okOffered and offered == true then
                commands[#commands + 1] = { "screen",
                    BBB.LocaleLabel("CMD_HELP_MEANING_SCREEN",
                        "the strip at the top of the screen that saves each scan without a /reload;"
                        .. " /bbb screen on or /bbb screen off sets it") }
            end
        end
        -- The handler arm's own condition, spelled once and shared: offering a
        -- command that cannot affect anything is worse than not listing it, and a
        -- row that came and went with each realm's price window would be worse
        -- still — which is why the gate is CanReceivePriceDelivery (can a delivery
        -- arrive on this client at all?) and never the live window. The type check
        -- is the handler arm's own corrupt-scalar guard: a truthy non-table
        -- `tooltip` survives AceDB's copyDefaults, the arm above refuses it, and
        -- help must not advertise a command that would only fall through to this
        -- list.
        if self:CanReceivePriceDelivery()
            and tooltipPref then
            commands[#commands + 1] = { "tooltip", BBB.LocaleLabel("CMD_HELP_MEANING_TOOLTIP",
                "show or hide the price line on item tooltips") }
        end
        -- The bag total's row, gated on its handler arm's own condition exactly as
        -- the tooltip row above is. It is a SEPARATE `if` rather than a second entry
        -- inside that one: the two arms read different profile sub-tables, so a
        -- corrupt `tooltip` scalar must drop the tooltip row and leave this one — the
        -- per-sub-table rule the handler already follows, spelled the same way here.
        if self:CanReceivePriceDelivery()
            and bagsPref then
            commands[#commands + 1] = { "bags", BBB.LocaleLabel("CMD_HELP_MEANING_BAGS",
                "show or hide the total value of your bags on the bag window") }
        end
        -- The paste row, on its handler arm's own condition with the shell's
        -- side-effect-free half standing in for the open, as the shop row does.
        if self.OpenPasteImport and self:CanReceivePriceDelivery() and shellOffered then
            commands[#commands + 1] = { "paste", BBB.LocaleLabel("CMD_HELP_MEANING_PASTE",
                "paste the prices the desktop app copied for this game, without a reload") }
        end
        -- THE TWO RECORD ROWS, each gated on its handler arm's own condition exactly
        -- as the tooltip and bag rows above are, and each a SEPARATE `if` for the
        -- same reason those two are: they read different profile sub-tables, so a
        -- corrupt `ledger` scalar must drop the ledger row and leave this one.
        --
        -- They sit LAST, ahead of `help`, and deliberately: they are the shell's
        -- Records group and they are the only two rows on the list that answer with
        -- a report rather than with an action, so grouping them at the foot keeps
        -- the collection commands above reading as one sequence.
        if recordReadable.ledger and self.LedgerState then
            commands[#commands + 1] = { "ledger",
                BBB.LocaleLabel("CMD_HELP_MEANING_LEDGER",
                    "the sales, purchases and fees this character has recorded") }
        end
        if recordReadable.dashboard and self.DashboardBlockIds then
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
        -- Unconditional, and last: `/bbb help` and `/bbb ?` already worked by falling
        -- through to this block, so naming the row costs nothing and turns an
        -- accident into a promise. It is also the row that makes the outcome line
        -- above safe — a player told "sta" is not a command needs somewhere to go.
        commands[#commands + 1] = { "help", BBB.LocaleLabel("CMD_HELP_MEANING_HELP",
            "this list, and what each command is for") }
        -- Meanings first, typed forms last. Chat scrolls upward, so the final line
        -- is the one sitting against the player's input box and the one a busy
        -- frame is slowest to carry away — which is where the list they are about
        -- to type belongs. Naming the bare subcommand above and the `/bbb ` form
        -- only here keeps the two halves doing different jobs rather than saying
        -- the same thing twice.
        local typed = {}
        for i, command in ipairs(commands) do typed[i] = "/bbb " .. command[1] end
        if not refused then
            -- A heading for the rows, whose names are typed after /bbb.
            self:Print(BBB.LocaleLabel("CMD_HELP_HEADER",
                "Type /bbb followed by one of these:"))
            for _, command in ipairs(commands) do
                -- The hanging indent is layout and lives here, not in the value.
                self:Print("  " .. BBB.FormatLabel("CMD_HELP_ROW", "%s — %s",
                    command[1], command[2]))
            end
        end
        -- THE WINDOW IS NAMED BESIDE THE INPUT BOX: bare `/bbb` opens it, and no row
        -- says so, because that arm runs ahead of the chain and has no entry in the
        -- table. A header at the top of /bbb help scrolled out of a default chat frame
        -- (about 40 wrapped rows on Forever), and a refused command printed none, so
        -- the line sits directly above the typed list on both paths. Only where a
        -- window can open: the shell's own kill switch (`shellOffered`), and not on
        -- the bare-`/bbb` fall-through, which reaches this arm only because the
        -- window just failed to open.
        if shellOffered and input ~= "" then
            self:Print(BBB.LocaleLabel("CMD_HELP_WINDOW",
                "Type /bbb alone to open the BootyBayBroker window."))
        end
        -- No closing line about where prices are viewed or where data goes (owner
        -- 2026-09-25: a player learns that when they sign up), so the typed list is
        -- the block's last line.
        self:Print(BBB.FormatLabel("CMD_HELP_TYPED", "Commands: %s",
            table.concat(typed, " · ")))
    end
end
