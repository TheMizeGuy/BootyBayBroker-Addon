-- Bridge.lua — the desktop-app ⇄ addon data bridge (TSM AppData/LoadData pattern).
--
-- The desktop helper OVERWRITES AppData.lua with calls to BBB:LoadData(...). That
-- file is loaded as part of the addon, so it can reach this API via `...`.
-- Direction in  (policy):  desktop writes AppData.lua → BBB:LoadData("APP_INFO", …)
--                          — the collection/consent policy + generation, written
--                          on every sync whether or not any prices go with it.
-- Direction in  (prices):  same file, BBB:LoadData("PRICES", …) — one chunk per
--                          realm the desktop currently has prices for: a Classic
--                          grant it holds, a delivered retail TTL window (Retail
--                          is served hourly without earning one), or WoW Forever's
--                          CONTINUOUS delivery. The first two carry their own
--                          `expiresAt`, which currentBucket re-checks on every
--                          read (see there) and cannot tell apart; a continuous
--                          Forever chunk carries none and is admitted only on a
--                          live Forever client (windowIsOpen's continuous arm).
-- Direction out (scans):   Scanner.lua writes BootyBayBrokerDB.global.exports
--                          → desktop reads the SavedVariables file after /reload.
-- Direction out (realms):  RecordRealm writes BootyBayBrokerDB.global.realms — the
--                          set of markets this account plays. TWO desktop consumers,
--                          which is why it is not filtered to priced ones: the price
--                          plan (which region/realm/faction/version to pull, and
--                          under which key to write it back), and commands.rs
--                          read_addon_realms, which answers the broader "which
--                          markets does this device play?" for a player the priced
--                          sources cannot describe. (The in-app view that consumed
--                          that answer was deleted in 2026-08 with the Prices tab;
--                          the reader and its un-gated rationale outlived it, as
--                          RecordRealm says at more length.) See RecordRealm.

local ADDON_NAME, BBB = ...

-- In-memory price index, keyed by data key ("US/Atiesh-Alliance") then itemId.
--
-- A FILE-LOCAL rather than a field on BBB, and the locality is the point. BBB is
-- the table Core.lua hands to AceAddon:NewAddon, which registers it under the
-- addon's name in a registry every other addon in the client can read: as a public
-- field this index answered
-- `LibStub("AceAddon-3.0"):GetAddon("BootyBayBroker").prices[key].rows` to anyone
-- who asked for it. That was the ONE price path that did not go through
-- currentBucket, so it also skipped the read-time expiry check the eight
-- sanctioned accessors all inherit — and an expired bucket stays resident and
-- indexed BY DESIGN (see currentBucket), so a direct reader saw closed windows
-- too. Held as an upvalue the accessors close over, the choke point is the only
-- reachable path BY CONSTRUCTION rather than by convention. test_locales's
-- INDEX_INTERNALS guard is the second, textual half of the same rule: no shipped
-- file but this one may so much as NAME the index.
--
-- Be precise about what that buys, because it is narrower than it sounds. It
-- protects nothing from the machine's OWNER — AppData.lua is a plain text file
-- they can open in ten seconds — and it is not confidentiality in any case: the
-- Classic corpus delivered here is anonymously readable from bootybaybroker.com's
-- own API, because public price viewing IS the product. What it removes is the
-- automated, population-scale, silent path — a popular addon copying every BBB
-- user's decoded index into its own SavedVariables from four lines in its
-- OnEnable, with no per-user effort, no consent, and nothing in `/bbb status` to
-- show for it. Closing the last bypass of the expiry gate is the other half, and
-- that one is an invariant rather than a threat model.
local priceIndex = {}

-- Price chunks the desktop wrote, still UNDECODED, under the literal key it used.
-- A file-local for the reason priceIndex is one, and with more of the payload at
-- stake: an undecoded chunk is the delivered rows VERBATIM, so a public field here
-- handed a reader a whole realm's data in one string, no index-walking required.
--
-- AppData.lua is the LAST entry in every TOC, so BBB:LoadData runs while that file
-- is being SOURCED — earlier than ADDON_LOADED and well before PLAYER_LOGIN, which
-- is the first event at which GetNormalizedRealmName answers. The desktop keys a
-- PRICES chunk with the NORMALIZED realm (it copies the registry's own dataKey), and
-- comparing a load-time key against that threw the payload away for a large share of
-- realms, silently and with no error.
--
-- THE SPELLING HALF OF THAT MISMATCH IS CLOSED; the deferral is not, and the two are
-- not in tension. This comment used to name the spelling as the whole reason —
-- "US/Area 52-Alliance" against the desktop's "US/Area52-Alliance" — and that arm no
-- longer exists: `GetUploadRealmName`'s fallback normalizes in place (Constants.lua),
-- so `GetDataKey` spells the realm the NORMALIZED way before PLAYER_LOGIN too. What
-- survives is every OTHER way a load-time key is not yet the key: the "UnknownRealm"
-- placeholder while the client cannot name its realm at all, GetRegionKey's "US"
-- fallback for a region API that has not answered, and a Classic key carrying a
-- faction a Pandaren has not picked. Each still mints a key the desktop never wrote,
-- which is exactly what primeDataKey below refuses one arm at a time.
--
-- Deferring the DECODE (rather than indexing everything and pruning later) is what
-- keeps the residency invariant this bridge is held to: one AppData.lua covers
-- every realm the account plays, and compiling plus indexing all of them at load is
-- exactly the profile the key comparison was introduced to kill. A pending entry is
-- one string; only the current realm's is ever executed, and Core:OnEnable releases
-- the rest through BBB:SettlePrices once identity is stable.
local pendingPrices = {}
local pendingAppInfo = nil

local function validSafeInteger(n)
    return type(n) == "number" and n > 0 and n < 2 ^ 53 and n == math.floor(n)
end

-- The current realm's data key, memoized for the session.
--
-- Region and realm cannot change without a relog, and the call is not free:
-- GetDataKey runs GetRegionKey (a pcall'd GetCurrentRegion plus two more pcall'd
-- special-mode probes) and GetRealmName on every price lookup, which a hovered
-- tooltip repeats several times a second.
--
-- FACTION can change without one, though, and a Classic key carries it: a Pandaren
-- starts faction-Neutral on the Wandering Isle and picks a side mid-session — a
-- shipped MoP Classic state RecordRealm's own Neutral refusal (below) exists for.
-- So the memo is filled ONLY from a post-PLAYER_LOGIN caller (SettlePrices /
-- RecordRealm), only once the client can actually name its realm, region and build
-- for real, and on Classic only once the character has a real side. Each refusal closes
-- a way the memo could outlive its input: a load-time cache would freeze the display
-- spelling (the divergence the deferred decode above exists to survive),
-- GetRealmName's "UnknownRealm" placeholder would outlive the loading screen that
-- produced it, GetRegionKey's "US" fallback would outlive a region API that answered
-- nothing, a key shaped without the build reading would outlive the build's answer,
-- and "<Realm>-Neutral" would outlive the faction pick. Anything refused
-- falls through to a live computation, so the memo is an optimization and never a
-- source of truth.
local sessionDataKey
local pricePoolEligible = false

local function primeDataKey(self)
    if not self:GetUploadRealmName() then return nil end
    -- The REGION half, through the FAIL-CLOSED accessor rather than through the one
    -- that builds the key. GetRegionKey deliberately keeps a "US" display fallback
    -- for an API that throws or answers an id no live realm list uses
    -- (Constants.lua), so it answers a spelling rather than a refusal — and a
    -- fabricated half memoized here is the realm-axis regression SettlePrices
    -- documents, one component over: the key is truthy, so the stash is released as
    -- if identity had resolved, and the memo then pins a region this client is not
    -- in for the rest of the session. GetUploadRegionKey is the accessor RecordRealm
    -- mints the registry key from, so a memo that passes it can only hold a spelling
    -- the desktop could have written.
    --
    -- Two things it deliberately does not do. It refuses on a public-test client,
    -- where upload identity is closed by policy even when the region id itself
    -- resolves — the memo is lost there, not the key, and the desktop registers no
    -- realm for that install to deliver against anyway. And it cannot see a
    -- special-mode divergence: both accessors compose specialModePrefix, so a
    -- throwing C_Seasons probe answers "US" on both sides and passes here. That
    -- axis lives in Constants.lua, not in this refusal set.
    if not self:GetUploadRegionKey() then return nil end
    -- The BUILD half. The key's SHAPE is decided by the client's build reading, not only
    -- its spelling: whether a faction suffix follows the realm (`IS_CLASSIC`, which a
    -- WoW Forever client answering MAINLINE holds false until its build is read) and
    -- whether a `SoD-` or `HC-` prefix leads the region (Constants.lua
    -- `specialModePrefix`, which asks the version). A client that has not named its
    -- build yet (a supported state: Constants.lua `currentInterface` re-asks, and
    -- Core's `OnIdentitySettled` re-runs the login steps when it answers) therefore
    -- computes a key the desktop never wrote — "US/Thunderstrike" for the helper's
    -- "US/Thunderstrike-Alliance" — and memoizing it released every chunk in the file
    -- as if identity had resolved. Asked through GetGameVersion, which re-asks the
    -- client while the reading is missing, so the memo field read after it is the
    -- answer that ask produced.
    self:GetGameVersion()
    if BBB.INTERFACE == nil then return nil end
    -- Retail is unaffected: its key carries no faction suffix, so a neutral
    -- Pandaren there already points at the one valid bucket.
    if self.IS_CLASSIC then
        local faction = self:GetFactionKey()
        if faction ~= "Alliance" and faction ~= "Horde" then return nil end
    end
    sessionDataKey = self:GetDataKey()
    return sessionDataKey
end

local function dataKey(self)
    -- Re-attempt the prime rather than only recomputing. The memo is refused while
    -- identity is still settling — and, on a client whose upload identity never
    -- opens at all (a public-test build, an unmapped region id), for the whole
    -- session — so the first lookup after it settles is the natural place to fill
    -- it.
    --
    -- Until then every lookup pays the prime's refusals, plus the live GetDataKey for
    -- a client that can still resolve one — dearer than the pre-memo code, and accepted
    -- rather than overlooked:
    -- the refused client is exactly the one whose identity may still resolve, so
    -- caching the refusal would trade a settled session for a saved pcall. The bill
    -- is a handful of pcalls on a path a hover enters once (Tooltip.lua resolves the
    -- bucket a single time per draw), and the memo's whole purpose is that the
    -- SETTLED client — every real one — pays none of it.
    --
    -- THE FINAL ARM REFUSES AN UNRESOLVABLE UPLOAD REGION, so this resolution and the
    -- player-facing surfaces close on ONE identity. `GetDataKey` builds its region
    -- half from `GetRegionKey`, which answers the documented "US" display spelling for
    -- an absent, throwing or unmapped `GetCurrentRegion` — a fallback Constants.lua
    -- keeps deliberately, for a key DUMP. Reaching a price bucket through it meant a
    -- client that cannot name its own region still resolved and DREW a `US/<Realm>`
    -- chunk, while `CanReceivePriceDelivery` closed the `/bbb tooltip` toggle, its help
    -- row and the `/bbb status` price segment for that same client: a line the player
    -- had no control left to switch off, from a command telling them they have no lane.
    --
    -- The refusal is narrower than it looks and costs no real player a line. The memo
    -- is answered first and was minted under this very accessor, so a settled session
    -- is untouched by a region API that breaks later. This arm therefore runs only
    -- while identity is still SETTLING, and the two components that settle late — the
    -- realm name, and a Pandaren's faction on Classic — leave the region resolvable and
    -- still fall through to the live key. What it closes is the population whose upload
    -- region never opens at all: a public-test build, and a client whose region API is
    -- missing, throwing, or answering an id `REGION_BY_ID` deliberately leaves unmapped.
    -- Every (game version, region) pair the server actually serves resolves an upload
    -- region, so no served client reaches the refusal.
    --
    -- WHAT IT CLOSES IS A RETAIL SHAPE, which is why the decision belongs on this line
    -- rather than at each render surface. Classic is registry-only and the fallback was
    -- already inert there: the desktop's key planner (`sync::plan_realm_keys`) returns
    -- before its bootstrap arm for a Classic install, and `RecordRealm` mints registry
    -- rows from the fail-closed `GetUploadRegionKey`, so a fabricated region could only
    -- MISS. Retail falls through that early return — keys are the registry UNIONED with
    -- the account's WTF realm folders, and a bootstrap key needs NO registry row to be
    -- delivered (`sync::retail_row_is_recent` counts `last_seen: None` as eligible).
    -- The REGION half used to end in an unconfirmed default: after
    -- `sync::registry_region` and the caller's `wow_detect::WowInstall::client_region`
    -- came `settings.region`, whose "US" value the desktop's own comment called one
    -- nothing ever asked the player to confirm. So the desktop COULD mint `US/<Realm>`
    -- for an install whose region was never confirmed, and on a realm name both regions
    -- carry (`wow_detect` names Ravencrest, Blackrock and Silvermoon) the display
    -- fallback landed on exactly that key. What the player was shown was the other
    -- region's CURRENT retail prices: wrong-region pricing, not stale pricing, and
    -- never another player's data.
    --
    -- THE DESKTOP HALF WAS CLOSED by issue #346. `sync::resolved_bootstrap_region` now
    -- answers from the install's own unanimous registry, its `.build.info` client
    -- branch, or an explicitly confirmed `Settings::explicit_bootstrap_region` — the
    -- legacy display field is deliberately absent from that API — and the bootstrap arm
    -- returns NO keys when none of the three answers. The refusal stays on this line
    -- anyway, because it is the ADDON's own guarantee rather than a mirror of the
    -- desktop's: a client that cannot name its own region resolves no bucket here,
    -- whatever a local process writes into `AppData.lua`.
    --
    -- Cited by SYMBOL, never by line, and that rule is the durable half of this
    -- comment: nothing tests prose, and the arms that would falsify these sentences
    -- live in another language in another directory, where no compiler, linter or test
    -- can see the reference. Five line citations stood here and rotted ~99 lines onto
    -- unrelated code inside one release, while every claim they carried stayed true —
    -- which is the failure that costs a reader the most, because the prose still reads
    -- as verified.
    if sessionDataKey then return sessionDataKey end
    local primed = primeDataKey(self)
    if primed then return primed end
    if not self:GetUploadRegionKey() then return nil end
    return self:GetDataKey()
end

-- The registry rows THIS session wrote, by key: what each key held before the
-- session's first write of it, or false where it held nothing (RecordRealm fills it).
local sessionRealmPrior = {}

-- Withdraw the registry rows this session wrote under a NORMAL WoW Forever key, once
-- the client positively reports Hardcore (Constants.lua `ForeverRulesetHardcore`).
--
-- The re-key stops every write that follows; this is the half for the writes that
-- came BEFORE it. A row RecordRealm wrote at login under the normal reading describes
-- a market this Hardcore character does not play, and the helper plans prices and
-- workflow flavours from it. So each such key gets back what it held before this
-- session — the row another character wrote, when a normal realm shares the name —
-- or goes, when it held nothing. Rows this session did not write are not touched,
-- and a Hardcore row is never withdrawn: no lane reads one. Published for Core's
-- `ResetRulesetIdentity`, the one caller.
function BBB:RetractRulesetRealms()
    if type(self.ForeverRulesetHardcore) ~= "function" or not self:ForeverRulesetHardcore() then
        return
    end
    local g = self.db and self.db.global
    local realms = type(g) == "table" and g.realms or nil
    for key, prior in pairs(sessionRealmPrior) do
        if not key:find("^HC%-") then
            if type(realms) == "table" then realms[key] = prior or nil end
            sessionRealmPrior[key] = nil
        end
    end
end

-- Forget the price path's session identity: the data key memo and the pool memo.
--
-- Both cache a reading of the RULESET as well as of region and realm — the key's
-- region half carries the `HC-` prefix, and the pool memo caches a success that
-- `HasPricePool` answers from that same prefix — so a WoW Forever ruleset reading that
-- changes after login would keep this session pricing, and re-settling, the market it
-- first read. The pool memo can equally cache a success the build's fallback reading
-- answered. Published for Core's `ResetRulesetIdentity` and `OnIdentitySettled`; both
-- memos refill on the next lookup exactly as they do at login.
function BBB:ResetPriceIdentity()
    sessionDataKey = nil
    pricePoolEligible = false
end

-- The write-time ruleset check every persisted key goes through (spec A1): the realm
-- registry here, the scan export (Scanner.lua `StoreExport`), the character record
-- (Collectors.lua `EnsureCharacterEntry`) and the ledger's market (Ledger.lua).
--
-- IT ASKS TWO KEYS, because a write can be wrong either way. The key about to be
-- written (`key`, a region token or a key led by one) can be stale — a replicate visit
-- carries the region it opened under — and the SESSION's own key can be stale while the
-- write is computed live: RecordRealm and EnsureCharacterEntry read the region fresh,
-- so their key always agrees with the live reading, and what a late ruleset reading
-- has left wrong is everything the session memoized from the first one. The session
-- key is the data key memo above, the one identity every later memo was minted beside.
--
-- ON A CONTRADICTION it resets the session identity before answering false: the memos
-- here and in Scanner.lua, a replicate visit's region, then the registry, the price
-- settle and the collector wiring re-run against the live reading (Core.lua
-- `ResetRulesetIdentity`). Under the strict rule (Constants.lua
-- `FOREVER_RULESET_FAIL_CLOSED`) an UNREADABLE reading refuses the write and resets
-- nothing, since it is no evidence the session was keyed wrong; with the rule off, the
-- default until the Hardcore release, that reading is a normal ruleset and is checked
-- like one.
--
-- Returns whether the write may proceed, and whether a refusal was a contradiction.
-- Feature-detected at call time: a scoped copy of the addon table without the
-- predicate writes as it always did.
function BBB:ConfirmRulesetKey(key)
    if type(self.RulesetAgrees) ~= "function" then return true, false end
    local agrees, contradicted = self:RulesetAgrees(key)
    if agrees and sessionDataKey then
        agrees, contradicted = self:RulesetAgrees(sessionDataKey)
    end
    if agrees then return true, false end
    if contradicted and type(self.ResetRulesetIdentity) == "function" then
        self:ResetRulesetIdentity()
    end
    return false, contradicted and true or false
end

-- One report per dataType: a file that carries the same malformed chunk on every
-- login must name itself once, not once per login. Mirrors Collectors' listener
-- fault table.
BBB._loadDataFaults = BBB._loadDataFaults or {}

-- How many distinct fault names one session will spell out, and why this table
-- needs a ceiling the listener table it mirrors does not: those keys are the
-- (event, method) pairs THIS ADDON registered, a set the addon itself closes,
-- while these are the first argument of a call in AppData.lua — a file the addon
-- merely parses. "Reported once" is therefore once PER KEY, so a file emitting a
-- thousand distinct dataTypes bought a thousand chat lines and a thousand table
-- entries, on every login, from one bad write. Eight is well past what any real
-- file uses (APP_INFO, PRICES, and room for whatever the desktop adds next) and
-- small enough that the pathological case is a nuisance rather than a wall.
local MAX_FAULT_KEYS = 8

-- Where every name past that cap folds, so the ninth distinct failure still says
-- something — once — instead of the report going quiet exactly when the file is
-- at its most broken. An ellipsis and not a sentence because it lands in the `%s`
-- a chunk name lands in, which is the one part of that line no translator writes.
local FOLDED_FAULT_KEY = "…"

-- The DEDUPE key for that folded line, and a private table rather than the string
-- above, because the string is a value AppData.lua can also write. While the two
-- were one key, a `dataType` of "…" arriving inside the first eight faults both
-- spent a named slot AND pre-set the fold, so the ninth distinct name folded onto
-- an entry that already existed and said nothing: eight lines instead of nine, the
-- one line the cap exists to guarantee lost to a name the file chose. A table
-- identity is unforgeable from disk — every key AppData.lua can supply is a string.
local FOLDED_FAULT_SENTINEL = {}

-- A compile error carries the OFFENDING TOKEN, verbatim, and for a PRICES chunk
-- that token is delivered market data:
--
--     [string "BBB-AppData"]:1: '}' expected near '13500'
--
-- 13500 is a marketValue cell. Naming the chunk sanitizes the LOCATION and never
-- the token, so the tail is dropped here instead. What is left — the position and
-- what the parser expected — is the whole of the diagnostic value; the token is
-- the only part of the message that is data rather than description.
--
-- Anchored to the end and greedy, so a token that itself contains a quote takes
-- the rest of the message with it rather than leaving half of itself behind.
--
-- Then the SAME shared rule the fault NAME goes through below, because this half is
-- untrusted for its own reason: the message is written by the RUNTIME, but over
-- text the file chose. `attempt to call field '<name>'` and `invalid option
-- '%<char>' to 'format'` both quote a value out of the chunk and neither carries a
-- `near '…'` clause for the strip above to take, so a `|c…|Hitem…|h` field name
-- reached chat as a coloured, clickable link prefixed with this addon's own name.
-- Bounded by a MESSAGE length rather than by SafeEcho's token default: a diagnostic
-- is a sentence — where the parser gave up and what it expected — while the name it
-- quotes is one line of a file, so a 400-character name bought a 464-character chat
-- line. The strip stays AHEAD of it: that one is about delivered market data, and
-- dropping the token whole is what keeps a marketValue cell out of the message
-- before any of it is capped.
local FAULT_TEXT_MAX = 160

local function scrubFault(err)
    return BBB.SafeEcho((tostring(err):gsub("%s+near%s+'.*$", "")), FAULT_TEXT_MAX)
end

local function reportFault(self, faultKey, err)
    if not self.Print then return end
    -- SANITIZED BEFORE IT IS EITHER PRINTED OR STORED, and both halves are the fix.
    --
    -- LoadData's caller is AppData.lua, so this name is a string the desktop wrote
    -- reaching a chat surface — the same class of value as the panel's appVersion
    -- cell and the token typed at `/bbb`, and the one that skipped the shared rule.
    -- `|` is WoW's escape introducer, so a dataType of
    -- `|cffff0000|Hitem:6948|h[Free gold]|h|r` drew a coloured, clickable item link
    -- prefixed with our own name; BBB.SafeEcho strips every pipe and caps the
    -- length, which is the whole rule (Constants.lua names this exact source).
    --
    -- Unguarded, unlike the panel's fail-closed `type(BBB.SafeEcho) == "function"`
    -- check: that site drops a decoration, while dropping this one loses the only
    -- signal a player gets that the bridge itself is broken — and the very same
    -- print already calls two other Constants.lua helpers, so a client that somehow
    -- reached here without that file has no report to lose.
    --
    -- KEYING the table with the sanitized form is the second half: two names that
    -- would render as one line dedupe to one line, and every stored key is bounded
    -- by SafeEcho's cap rather than by whatever the file wrote.
    faultKey = BBB.SafeEcho(faultKey)
    local faults = self._loadDataFaults
    if faults[faultKey] then return end
    local named = 0
    for _ in pairs(faults) do named = named + 1 end
    if named >= MAX_FAULT_KEYS then
        -- Past the cap the name is dropped and only the fold is recorded, against the
        -- sentinel. The printed FOLDED_FAULT_KEY is never stored, so nothing the file
        -- writes can occupy the fold and nothing the fold prints can occupy a name.
        if faults[FOLDED_FAULT_SENTINEL] then return end
        faults[FOLDED_FAULT_SENTINEL] = true
        faultKey = FOLDED_FAULT_KEY
    else
        faults[faultKey] = true
    end
    -- The FOURTH fault print, and the one the shared treatment missed: it is the
    -- fault a player hits when the desktop bridge itself is broken, and it named no
    -- next action and carried no locale key while the other three had both.
    self:Print(BBB.FormatLabel("CMD_FAULT_APPDATA",
        "AppData %s could not be read (reported once): %s", faultKey, scrubFault(err))
        .. BBB.LocaleLabel("CMD_FAULT_REPORT",
            " — please report it at bootybaybroker.com."))
end

-- Sandbox for executing the AppData chunk. The chunk is "return { ... }" of pure
-- data; we load it into an EMPTY environment so a corrupt/hostile file cannot
-- read or mutate globals. WoW runs Lua 5.1, where loadstring(chunk, name) ignores
-- any mode/env args — so on 5.1 we must sandbox via setfenv; 5.2+ takes the env
-- argument to load(). A fresh env per call prevents chunks leaking into each other.
--
-- What the empty environment does NOT buy: the shared string metatable stays
-- reachable through any string literal, so a chunk can still allocate without
-- bound (`('a'):rep(2^30)`) or spin in a loop no pcall can interrupt. Neither is an
-- escalation — WoW executes the OUTER AppData.lua as ordinary addon code before
-- this function is ever reached, so whoever can write the inner chunk can already
-- run addon-sandbox Lua — which is exactly why the containment claim above has to
-- stay narrow: globals, not resources.
--
-- Returns the chunk's value, or `nil, reason`. The second return is what makes the
-- once-per-type fault report reachable: every failure here used to collapse into a
-- bare nil that the caller could not tell apart from "a payload of the wrong
-- shape", so the realistic corrupt-file case — the one the report exists for — was
-- the one case that printed nothing.
local function loadDataChunk(chunk)
    local env = setmetatable({}, {})
    local fn, err
    if loadstring then                       -- Lua 5.1 / LuaJIT (the WoW client)
        -- A control that is skipped when its primitive is missing is not a
        -- control: `if fn and setfenv` made "sandboxed" and "cannot sandbox" take
        -- the same branch, silently handing the chunk the real _G. No setfenv, no
        -- execution.
        if not setfenv then return nil, "this client cannot sandbox the chunk" end
        -- The 5.2 arm below refuses a PRECOMPILED chunk through its mode argument;
        -- 5.1's loadstring has no mode parameter and loads one, so the refusal
        -- existed in the arm no WoW client takes and was missing from the arm every
        -- WoW client takes. A first byte of ESC (27) is what makes a chunk bytecode
        -- rather than source, raw bytes are legal inside the long-bracket literal
        -- the desktop writes, and setfenv confines a bytecode chunk's globals while
        -- saying nothing about the bytecode itself — LuaJIT verifies none of it, so
        -- a malformed dump is not a Lua error the pcall below can catch.
        --
        -- Deliberately narrow about what this buys: whoever writes the inner chunk
        -- already runs addon-sandbox Lua from the outer file (see above), and
        -- whether Blizzard's own loadstring passes binary chunks through at all is
        -- unverified from here. This bridge asks a chunk for `return { ... }` and
        -- nothing else, so refusing anything that is not source costs nothing that
        -- was ever delivered — it is the sibling arm's refusal, made symmetric.
        if type(chunk) == "string" and chunk:byte(1) == 27 then
            return nil, "this chunk is precompiled, not source"
        end
        fn, err = loadstring(chunk, "BBB-AppData")
        if fn then setfenv(fn, env) end
    else                                     -- Lua 5.2+
        fn, err = load(chunk, "BBB-AppData", "t", env)
    end
    if not fn then return nil, err or "chunk did not compile" end
    local ok, result = pcall(fn)
    if ok then return result end
    return nil, result
end

-- Index one realm's decoded payload. Only ever reached for the CURRENT realm (see
-- resolvePending), which is why there is no key comparison left here: the caller
-- has already decided this bucket is the one that will be read.
local function applyPrices(key, payload)
    -- `or {}` substitutes for nil only: any other wrong type sails through it and
    -- dies at the first ipairs.
    local fields = type(payload.fields) == "table" and payload.fields or {}
    local rows = type(payload.data) == "table" and payload.data or {}
    local fieldCol = {}
    -- Only STRING names are indexed, and for the same throw the row-id filter nine
    -- lines below already carries: this array is disk-borne too, so a
    -- `fields = {"itemId", 0/0, "minBuyout"}` makes `fieldCol[0/0] = i` raise
    -- "table index is NaN" — caught by resolvePending's pcall, which costs the
    -- realm its ENTIRE bucket over one unusable column name. A non-string name
    -- cannot answer GetField's lookup by name anyway, so skipping it loses nothing
    -- that was ever reachable.
    for i, name in ipairs(fields) do
        if type(name) == "string" then fieldCol[name] = i end
    end
    local itemIdCol = fieldCol.itemId or 1
    local index = {}
    for _, row in ipairs(rows) do
        local itemId = type(row) == "table" and row[itemIdCol] or nil
        -- `index[NaN] = row` raises "table index is NaN", and a disk-borne 0/0
        -- arrives here as a perfectly truthy number. That throw used to be absorbed
        -- by LoadData's pcall; indexing now runs from an accessor instead, so the
        -- row is filtered here rather than relying on a caller's guard.
        if itemId and itemId == itemId then index[itemId] = row end
    end
    priceIndex[key] = {
        downloadTime = payload.downloadTime,
        -- When the MARKET was observed, which is a different instant from the
        -- `downloadTime` above it: that one stamps the DELIVERY — the moment the
        -- desktop fetched this payload — while this one stamps the data inside it.
        -- On a lane whose canonical collection is hourly the two can be an hour
        -- apart before anything is late, and on a session that has held the same
        -- chunk since login they part by however long the client has been up.
        --
        -- PER CHUNK, NOT PER ROW, and the distinction is the one a reader has to
        -- carry: the server stamps it as `max(captured_at)` over the rows it served,
        -- so it is the age of the FRESHEST figure in this payload, not of any
        -- particular item. Every row is at least this old and some may be older, so
        -- a surface rendering it under one item's price errs in the REASSURING
        -- direction for that item. The spread is NOT ~0, and this comment used to say
        -- it was. The Retail route serves each item's latest hourly row from the last
        -- 14 days, so an item nobody listed for ten days rides under an observedAt of
        -- about an hour; and a TSM-fed Classic chunk carries the service's COLLECTION
        -- instant, which says nothing about when TSM last scanned the house. Only a
        -- WoW Forever continuous chunk carries a per-row instant (`itemObservedAt`
        -- below); a finite chunk has none on the wire to prefer, so the fix is the
        -- server's: ship per-item stamps on the finite routes too.
        --
        -- OPTIONAL, and its absence is the ordinary shape rather than a fault:
        -- the desktop emits it only when the server sent one, so every chunk
        -- written before it existed carries none. A reader that wants an age
        -- prefers this and falls back to `downloadTime`, and it validates
        -- whichever one it ends up with — because, like every other cell here,
        -- this is carried VERBATIM and unvalidated for the reason the sibling
        -- comment below gives: a bucket is decoded once and then read for hours.
        observedAt = payload.observedAt,
        -- Forever delivery is intentionally open-ended, but only when the desktop
        -- helper vouches for both the request's game version and the delivery mode.
        -- These values stay raw here and are checked together with the live client
        -- flavor at every read; a hand-edited or older payload therefore falls back
        -- to the ordinary expiresAt gate rather than widening it.
        gameVersion = payload.gameVersion,
        deliveryMode = payload.deliveryMode,
        -- Per-item observation instants. The helper renders JSON object keys as Lua
        -- numbers, so lookup is direct and does not allocate tostring(itemId) on the
        -- tooltip and bag hot paths. Values remain untrusted until read.
        itemObservedAt = type(payload.itemObservedAt) == "table" and payload.itemObservedAt or nil,
        -- The window this realm's delivery was made under, carried VERBATIM and
        -- unvalidated. Both halves are deliberate: it is checked at read time
        -- (currentBucket) rather than here, because a bucket is decoded once —
        -- at login, or on the first hover — and then read for hours, so a
        -- decode-time check would hold the window open for the whole session.
        expiresAt = payload.expiresAt,
        fields = fields,
        fieldCol = fieldCol,
        rows = index,
    }
end

-- Decode and index the pending chunk for `key`, if any. Returns the bucket or nil.
-- The chunk is released either way, so a chunk that cannot be read is not retried
-- on every subsequent hover.
local function resolvePending(self, key)
    if type(key) ~= "string" then return nil end
    local chunk = pendingPrices[key]
    if chunk == nil then return nil end
    pendingPrices[key] = nil
    local payload, fault = chunk, nil
    if type(chunk) == "string" then payload, fault = loadDataChunk(chunk) end
    if fault then
        reportFault(self, "PRICES", fault)
        return nil
    end
    if type(payload) ~= "table" then return nil end
    -- A chunk delivered BEFORE the resident one never replaces it. Only a live slot or
    -- a paste can reach a key that is already resident (the login file is decoded once),
    -- and a slot the desktop app last wrote an hour ago is a real slot. The rule holds
    -- only for a resident stamp the clock could have produced (at most the five minutes
    -- of skew AdmitPriceTable allows ahead of ServerNow): a hand-dated chunk from the
    -- future would otherwise pin this realm's index against every real delivery after it.
    local resident = priceIndex[key]
    if resident and validSafeInteger(resident.downloadTime)
        and validSafeInteger(payload.downloadTime)
        and payload.downloadTime < resident.downloadTime then
        local now = self:ServerNow()
        if type(now) == "number" and now == now and resident.downloadTime <= now + 300 then
            return resident
        end
    end
    -- Contained for the same reason LoadData contains applyData: this now runs from
    -- an accessor (a tooltip hover, /bbb status) rather than from the AppData file,
    -- and a corrupt row must not throw out of whatever asked for a price.
    local ok, err = pcall(applyPrices, key, payload)
    if not ok then
        reportFault(self, "PRICES", err)
        return nil
    end
    return priceIndex[key]
end

local function readDbGlobal(db)
    return db.global
end

local function appInfoStore(self)
    local db = self.db
    if not db then return nil end
    local ok, g = pcall(readDbGlobal, db)
    if ok and type(g) == "table" then return g end
    return nil
end

-- The semantic tuple recorded beside the policy floor, VERSIONED. "v1" is the
-- historical four-field shape; "v2" adds the tasks lane (`taskSyncEnabled`, the
-- fourth consent lane — task-sync/receipts). The version is derived from the
-- PAYLOAD's shape — a payload carrying the tasks key in any state is "v2", one
-- without it is "v1" — because that is the only signal a renderer can send: the
-- helper that first emits the lane advances the policy sequence in the same
-- write, while a DOWNGRADED helper re-renders four fields at the sequence it
-- finds persisted, with no notion of a rule that shipped after it.
--
-- The version is what makes an equal sequence safe to compare across that
-- boundary (sync-spine spec §7, exit-matrix row 11): at an equal sequence a
-- four-field payload against a stored five-field tuple — or the reverse — is a
-- fingerprint mismatch and refuses the WHOLE payload, never a per-lane guess.
-- That refusal is the designed outcome, not a defect: on the cold load after a
-- helper downgrade every lane disarms fail-closed, and recovery is any ordinary
-- sequence advance (the v1-side write at N+1 applies with both sides at v1,
-- the missing tasks lane reading as off).
--
-- "v3" adds D-B.2's two NEW lanes — `ledgerSyncEnabled` and
-- `professionsSyncEnabled` — under the same shape rule: a payload naming EITHER
-- key in any state is "v3", one naming neither but naming the tasks key is
-- "v2", one naming none is "v1". A helper that has never asked about the two
-- lanes emits neither key and stays v2, exactly as a pre-tasks helper stayed v1.
--
-- The upload WATERMARKS (`receiptsUploadedThrough`, `ledgerStoresUploadedThrough`,
-- the `ledgerUploadedThrough` an older helper wrote, and the professions twin a
-- later helper may add) are deliberately NOT in the
-- tuple, and the exclusion is load-bearing rather than an oversight. They are
-- evidence of what the helper has already SENT, not policy: the helper's own
-- fingerprint cannot see them either (savedvars.rs), so a batch acknowledgement
-- never advances `policySequence`. Were they in the tuple, the ordinary
-- equal-sequence re-render that carries a fresh acknowledgement would read as a
-- different policy at the same sequence and refuse the WHOLE payload — every
-- lane disarming because a queue drained.
local function appInfoSemanticTuple(payload)
    local tuple = {
        marketCollectionEnabled = payload.marketCollectionEnabled,
        characterCollectionEnabled = payload.characterCollectionEnabled,
        localGoldCaptureEnabled = payload.localGoldCaptureEnabled,
        collectionGeneration = validSafeInteger(payload.collectionGeneration)
            and payload.collectionGeneration or nil,
        tupleVersion = "v1",
    }
    if payload.taskSyncEnabled ~= nil then
        tuple.tupleVersion = "v2"
        tuple.taskSyncEnabled = payload.taskSyncEnabled
    end
    if payload.ledgerSyncEnabled ~= nil or payload.professionsSyncEnabled ~= nil then
        tuple.tupleVersion = "v3"
        tuple.taskSyncEnabled = payload.taskSyncEnabled
        tuple.ledgerSyncEnabled = payload.ledgerSyncEnabled
        tuple.professionsSyncEnabled = payload.professionsSyncEnabled
    end
    return tuple
end

-- `tupleVersion or "v1"`: a tuple persisted by a build that predates the version
-- field could only ever have been built from a four-field payload, so a missing
-- version IS "v1" — normalizing it here is what keeps the first post-upgrade
-- login from refusing the helper's ordinary equal-sequence re-render and
-- silently disarming every lane until the next policy change.
local function sameAppInfoTuple(a, b)
    return type(a) == "table" and type(b) == "table"
        and (a.tupleVersion or "v1") == (b.tupleVersion or "v1")
        and a.marketCollectionEnabled == b.marketCollectionEnabled
        and a.characterCollectionEnabled == b.characterCollectionEnabled
        and a.localGoldCaptureEnabled == b.localGoldCaptureEnabled
        and a.collectionGeneration == b.collectionGeneration
        and a.taskSyncEnabled == b.taskSyncEnabled
        and a.ledgerSyncEnabled == b.ledgerSyncEnabled
        and a.professionsSyncEnabled == b.professionsSyncEnabled
end

local function queueAppInfo(payload)
    if pendingAppInfo == nil then pendingAppInfo = {} end
    pendingAppInfo[#pendingAppInfo + 1] = payload
end

-- ── Upload acknowledgements (the `*UploadedThrough` watermarks) ──────────────
--
-- What the helper has already ACCEPTED from a queue, per lane, as
-- `{deviceRef, captureOrdinal, generation}`. Each is the stamp a local queue
-- prunes against: rows at or below the acknowledged ordinal for that
-- (deviceRef, generation) have landed on the server and may be reclaimed.
--
-- EVIDENCE, NEVER AUTHORIZATION. Nothing here opens a lane, and no consent
-- predicate reads one: a device that has never been granted the ledger lane can
-- still be told what it once sent. The lane keys are `receiptsUploadedThrough`,
-- the device-wide `ledgerUploadedThrough` an older helper renders (the ledger lane
-- now reads its per-store map below instead), and the professions twin, so the
-- reader exists on the day that key first ships rather than a release later.
--
-- FAIL CLOSED WHOLE-STAMP: a ref that is not the server's lowercase-hex
-- varchar(32), or an ordinal or generation outside the shared exact-integer
-- contract, drops the ENTIRE stamp rather than a repaired part of it. A partial
-- stamp would tell a queue to delete rows against a value neither side agreed
-- on, and a queue is far easier to re-send than to un-delete.
local APP_INFO_UPLOAD_LANES = {
    receipts = "receiptsUploadedThrough",
    ledger = "ledgerUploadedThrough",
    professions = "professionsUploadedThrough",
}
local MAX_UPLOAD_STAMP_DEVICE_REF_BYTES = 32

-- A file-local for the reason the plan state is one: the accessor below is the
-- only reachable path, so a shipped file cannot reach past it to a stamp that
-- failed validation.
local appInfoWatermarks = {}

local function uploadedThroughStamp(raw)
    if type(raw) ~= "table" then return nil end
    local deviceRef = raw.deviceRef
    if type(deviceRef) ~= "string" or #deviceRef == 0
        or #deviceRef > MAX_UPLOAD_STAMP_DEVICE_REF_BYTES
        or not deviceRef:find("^[0-9a-f]+$") then
        return nil
    end
    if not validSafeInteger(raw.captureOrdinal) then return nil end
    if not validSafeInteger(raw.generation) then return nil end
    return {
        deviceRef = deviceRef,
        captureOrdinal = raw.captureOrdinal,
        generation = raw.generation,
    }
end

-- THE REFS BEFORE THE RENEWAL (`receiptsUploadedThroughPriorRefs`). The stamp above
-- names the device's CURRENT origin ref, and a queue reclaims only rows captured
-- under the ref a stamp names, so every row captured under the ref in force before
-- the ~30-day token renewal was never covered by any stamp: a protected residue that
-- grew with each renewal until the plan's money surfaces refused to arm. The helper
-- now also renders one stamp per earlier ref still holding rows in a store that reads
-- the file, each resolved under the same per-store cap as the current one, as a list
-- of at most eight (savedvars.rs `MAX_RECEIPT_PRIOR_REF_STAMPS`). Each entry is a
-- whole stamp on the terms above, and the LIST fails closed whole: an entry that is
-- not a stamp, a key that is not a position, or a list longer than the renderer ever
-- writes is not the renderer's output, so the list reads as empty and reclaims
-- nothing. Only the receipts lane carries one. The list is kept under `priorRefs`
-- beside the lane stamps, a key `BBB:UploadedThrough` never answers for.

-- The LEDGER lane's acknowledgements, one per per-character store:
-- `ledgerStoresUploadedThrough = {generation = G, stores = {[storeRef] = ordinal}}`.
--
-- The single `ledgerUploadedThrough` above cannot serve that lane. Every character's
-- store counts its capture ordinals from 1, and one value rendered into every
-- `AppData.lua` told an alt whose rows no helper had sent that they were acknowledged
-- up to another character's ordinal — so they aged out and overflowed as "uploaded".
-- Each store names itself with its own `storeRef` (Ledger.lua), the helper keys each
-- acknowledgement by it, and a store reads only its own. `BBB:UploadedThrough("ledger")`
-- still reads the old key for what an older helper writes; the ledger no longer asks it.
--
-- Fail closed PER ENTRY: an entry whose ref or ordinal is out of shape is dropped, and
-- the store it names reads as acknowledged by nothing. The generation, the table and
-- the entry count are the whole map's, so any of them out of shape drops it all — the
-- helper renders at most 256 entries (upload_ledger.rs
-- `MAX_RENDERED_LEDGER_STORE_STAMPS`), so a longer map is not one it wrote. A `storeRef`
-- is sixteen lowercase hex characters (Ledger.lua `LEDGER_STORE_REF_BYTES`). Both bounds
-- are spelled inside `applyAppInfoWatermarks` rather than as locals of this file's main
-- chunk, which sits close to Lua's 200-local ceiling.
local ledgerStoreWatermarks = nil

local function applyAppInfoWatermarks(payload)
    local stamps = { priorRefs = {} }
    for lane, key in pairs(APP_INFO_UPLOAD_LANES) do
        stamps[lane] = uploadedThroughStamp(payload[key])
    end
    -- Positions 1..8 and nothing else, each a whole stamp: n integer keys in that
    -- range, every one of 1..n present, is exactly the list 1..n with no hole.
    local raw = payload.receiptsUploadedThroughPriorRefs
    if type(raw) == "table" then
        local prior, count = {}, 0
        for key in pairs(raw) do
            count = count + 1
            if type(key) ~= "number" or key < 1 or key > 8 or key % 1 ~= 0 then
                prior = nil
            end
        end
        for index = 1, prior and count or 0 do
            prior[index] = uploadedThroughStamp(raw[index])
            if prior[index] == nil then
                prior = nil
                break
            end
        end
        stamps.priorRefs.receipts = prior
    end
    appInfoWatermarks = stamps

    ledgerStoreWatermarks = nil
    local rawStores = payload.ledgerStoresUploadedThrough
    if type(rawStores) ~= "table" or not validSafeInteger(rawStores.generation)
        or type(rawStores.stores) ~= "table" then
        return
    end
    local stores, count = {}, 0
    for storeRef, ordinal in pairs(rawStores.stores) do
        count = count + 1
        if count > 256 then return end
        if type(storeRef) == "string" and #storeRef == 16
            and storeRef:find("^[0-9a-f]+$") and validSafeInteger(ordinal) then
            stores[storeRef] = ordinal
        end
    end
    ledgerStoreWatermarks = { generation = rawStores.generation, stores = stores }
end

-- The named lane's acknowledgement, as a FRESH table per call so a consumer
-- cannot mutate the resident stamp, or nil when the helper acknowledged nothing
-- this lane can use. The lane names are `receipts`, `ledger` and `professions`.
function BBB:UploadedThrough(lane)
    if APP_INFO_UPLOAD_LANES[lane] == nil then return nil end
    local stamp = appInfoWatermarks[lane]
    if type(stamp) ~= "table" then return nil end
    return {
        deviceRef = stamp.deviceRef,
        captureOrdinal = stamp.captureOrdinal,
        generation = stamp.generation,
    }
end

-- The named lane's acknowledgements for its origin refs BEFORE the current one, as a
-- fresh list of fresh stamps (each shaped like `BBB:UploadedThrough`'s answer), or nil
-- when the helper rendered none this lane can use. Only `receipts` answers.
function BBB:UploadedThroughPriorRefs(lane)
    local stamps = appInfoWatermarks.priorRefs and appInfoWatermarks.priorRefs[lane]
    if type(stamps) ~= "table" then return nil end
    local out = {}
    for index, stamp in ipairs(stamps) do
        out[index] = {
            deviceRef = stamp.deviceRef,
            captureOrdinal = stamp.captureOrdinal,
            generation = stamp.generation,
        }
    end
    return out
end

-- One ledger store's acknowledgement, `{captureOrdinal, generation}`, as a FRESH table,
-- or nil when the helper acknowledged nothing for the store `storeRef` names.
function BBB:LedgerStoreUploadedThrough(storeRef)
    local held = ledgerStoreWatermarks
    if type(held) ~= "table" or type(storeRef) ~= "string" then return nil end
    local ordinal = held.stores[storeRef]
    if ordinal == nil then return nil end
    return { captureOrdinal = ordinal, generation = held.generation }
end

-- ── Why the last policy was refused (issue #385) ─────────────────────────────
--
-- `applyAppInfo` refuses a policy fail-closed: a sequence it cannot read, a persisted
-- floor it cannot trust, an unsequenced payload once a floor exists, a sequence below
-- the floor, a different policy at the floor's own sequence — and the decode step
-- refuses a chunk it cannot read at all. None of it was said anywhere: a revocation
-- refused because another computer's clock had run ahead left every lane where it
-- was, with nothing on any surface to say why. The reason is kept as ONE WORD from
-- this closed set and `/bbb status` renders it.
--
-- SESSION-SCOPED, never persisted: it describes what this session read, and the next
-- ACCEPTED policy clears it, because from then on the refused one is not the policy
-- the player is looking for. A file-local like the plan state, so `AppInfoRefusal`
-- is the only path out, and it hands out the word — never the payload, never a
-- number from it.
BBB.APP_INFO_REFUSALS = {
    "unreadable", "sequence_unreadable", "floor_unreadable", "unsequenced",
    "sequence_regression", "sequence_conflict",
}

local appInfoRefusal = nil

local function refuseAppInfo(reason)
    appInfoRefusal = reason
    return false
end

-- Why the desktop app's policy was refused this session, as one word of
-- `BBB.APP_INFO_REFUSALS`, or nil where nothing has been refused since the last one
-- this addon accepted.
function BBB:AppInfoRefusal()
    return appInfoRefusal
end

local function applyAppInfo(self, payload)
    local sequence = payload.policySequence
    if sequence ~= nil and not validSafeInteger(sequence) then
        return refuseAppInfo("sequence_unreadable")
    end

    local g = appInfoStore(self)
    if not g then
        queueAppInfo(payload)
        return false
    end

    local floor = g.appDataPolicySequenceFloor
    local hasFloor = validSafeInteger(floor)
    if floor ~= nil and not hasFloor then return refuseAppInfo("floor_unreadable") end

    if sequence == nil then
        if hasFloor then return refuseAppInfo("unsequenced") end
        self.appInfo = payload
        applyAppInfoWatermarks(payload)
        appInfoRefusal = nil
        return true
    end

    local tuple = appInfoSemanticTuple(payload)
    if hasFloor then
        if sequence < floor then return refuseAppInfo("sequence_regression") end
        if sequence == floor and not sameAppInfoTuple(tuple, g.appDataPolicySemanticTuple) then
            return refuseAppInfo("sequence_conflict")
        end
    end

    self.appInfo = payload
    appInfoRefusal = nil
    -- AFTER the floor comparison, so a refused payload never moves a queue's
    -- prune point; the watermarks ride an ACCEPTED payload only.
    applyAppInfoWatermarks(payload)
    if not hasFloor or sequence > floor then
        g.appDataPolicySequenceFloor = sequence
        g.appDataPolicySemanticTuple = tuple
    end
    return true
end

-- A stamped instant off disk, held to a positive SAFE integer and for a strict
-- reason: it is the only thing standing between a file on disk and an in-game
-- number. `> 0` alone admits 1.5, and — the value that actually matters — `1/0`,
-- which compares greater than every clock forever, i.e. a window with no end
-- written by anyone who can edit the file. The `< 2 ^ 53` bound is where integer
-- identity in a double ends.
--
-- Declared HERE, above both families, because both hold their clocks to it: the
-- delivered price window (windowIsOpen, currentBucket) and the plan family's own
-- `expiresAt`, `validUntil` and legend `asOf` stamps. One predicate, so a stamp
-- that would be refused on one lane cannot be admitted on the other.
local function validExpiry(e)
    return type(e) == "number" and e > 0 and e < 2 ^ 53 and e == math.floor(e)
end

-- ── WORKFLOW_PLAN — the website-authored task plan ───────────────────────────
--
-- The addon half of the plan channel (workflow-plans design §3.2, sync-spine
-- spec §5.2): the helper renders ONE account-scoped
-- `BBB:LoadData("WORKFLOW_PLAN", "plan", …)` line into AppData.lua, and this
-- section validates it fail-closed at every step, keeps it behind its OWN
-- monotonic sequence floor, and renders it behind its OWN read-time expiry
-- choke point (currentWorkflowPlan, at the foot of this file). It is SIBLING
-- machinery to the price family, deliberately not shared: a plan is one
-- account-scoped chunk where prices are per-realm, its validity is
-- sequence/expiry-shaped rather than delivery-window-shaped, and it is NOT
-- gated by HasPricePool — plans deliver on every flavor, including the clients
-- with no canonical price pool. It neither reads nor widens the price gate:
-- BBB.IN_GAME_PRICE_DELIVERY_ENABLED and currentBucket are never consulted.
--
-- Wave 1 renders and acknowledges — it never executes. A plan is bounded,
-- versioned, expiring DATA; nothing in it is evaluated as code beyond the same
-- empty-environment `loadDataChunk` sandbox every AppData chunk already goes
-- through, and no accessor below hands back anything executable.

-- The schema versions this addon build can display. A chunk outside the set is
-- refused whole as `schema_unsupported` — never partially rendered.
--
-- Schema 3 is the economy suite's wire (spec 02 §5.1): a v2 body plus the
-- `logistics` block, the three per-task v3 fields, the `limits` echoes, and the
-- discriminated `action` block the nine action kinds carry. The set is a MAP
-- rather than a list so a chunk naming 4 fails the lookup rather than a range
-- check nobody widened.
local SUPPORTED_WORKFLOW_PLAN_SCHEMA_VERSIONS = { [1] = true, [2] = true, [3] = true }

-- The task kinds this build can display, by NAME — twelve, never a count
-- (00-program.md §2.1 settles the vocabulary, and spec 02 §5.3's prose said
-- "2 to 13" while enumerating twelve). Wave 1's two display-only kinds, Wave
-- 3's `move` and `restock_note`, and the eight remaining action kinds. An
-- unknown kind SKIPS that row and counts it, never a crash and never partial
-- execution (spec §5.2 step 8) — the count is what `/bbb tasks` reports so the
-- loss is visible without inventing a wire event.
local SUPPORTED_WORKFLOW_TASK_KINDS = {
    acknowledge = true, manual_note = true, restock_note = true,
    buy = true, post = true, cancel_scan = true, craft = true, gather = true,
    mail = true, vendor = true, move = true, destroy = true,
}

-- The nine kinds an `action` block is REQUIRED for; the three absent from this
-- table forbid one. A `.superRefine` pins both directions server-side (spec
-- §5.2), so a row on the wrong side of it is a compile bug or a hand edit —
-- either way the row is skipped rather than rendered half-understood.
local WORKFLOW_ACTION_KINDS = {
    buy = true, post = true, cancel_scan = true, craft = true, gather = true,
    mail = true, vendor = true, move = true, destroy = true,
}

-- Structural ceiling on tasks, over and above the plan's OWN declared
-- `maxTasksPerPlan` (also enforced): a hand-edited limits block must not
-- authorize an unbounded loop. Mirrors the helper renderer's MAX_WORKFLOW_TASKS.
local MAX_WORKFLOW_TASKS = 2000

-- Per-field byte bounds, mirroring the helper renderer's admission rules
-- (savedvars.rs) with byte-cap slack for multi-byte UTF-8: the renderer bounds
-- title/body/scopeValue in UTF-16 units (120/500/128). Valid UTF-8 costs at most
-- three bytes per UTF-16 unit (astral characters consume two units), so the
-- existing 384-byte scope ceiling also covers the widened 128-unit contract.
-- Title/body retain their existing slack. `deviceRef` and identifier caps are
-- ASCII on the wire, so those mirror exactly. A field past its bound was never
-- written by the renderer; skip that row and render the rest (exit-matrix row 9).
local MAX_WORKFLOW_DEVICE_REF_BYTES = 64
local WORKFLOW_TASK_UID_LENGTH = 26
local MAX_WORKFLOW_IDENT_BYTES = 32
local MAX_WORKFLOW_TITLE_BYTES = 480
local MAX_WORKFLOW_BODY_BYTES = 2000
local MAX_WORKFLOW_SCOPE_VALUE_BYTES = 384
-- Schema 3 carries two distinct identity strings. `assignedCharacter` and the
-- logistics/move character are bare names (64 UTF-16 units); post/cancel's action
-- character is a RegionCharacterKey (128 units). Unlike the surrounding fields,
-- these bounds must stay in the wire's own UTF-16 units: byte slack would accept a
-- string the helper refused to render.
local MAX_WORKFLOW_CHARACTER_UNITS = 64
local MAX_WORKFLOW_REGION_CHARACTER_KEY_UNITS = 128

-- THE CHUNK LENGTH GUARD — the one bound this file did not have (spec §5.6).
--
-- The plan decodes EAGERLY at load (workflow-plans-design §3.2, deliberately
-- unlike PRICES), so without a guard the raw chunk string went straight into
-- `loadDataChunk` — a `load()` plus execute of an unbounded string, at every
-- login, from a file any local process can rewrite (Collectors.lua:41-43), and
-- before any ceiling below could fire. Checked against `#chunk` BEFORE the
-- decode: over it the chunk is refused whole as `plan_rejected(truncated)`
-- with NOTHING compiled, which is the property §11.3 asserts with a spy.
--
-- The number mirrors the renderer's own version-keyed cap
-- (`MAX_WORKFLOW_PLAN_CHUNK_BYTES_V3`, savedvars.rs = 2 MiB + a 256-byte
-- envelope). It is stated in BYTES against a Lua string length, which counts
-- bytes — the same unit the renderer bills itself in.
local MAX_WORKFLOW_PLAN_CHUNK_CHARS = 2097408

-- Structural ceilings on the v3 `action` surface, over and above the plan's own
-- echoed `limits` (both apply, lower wins — the shape `maxTasksPerPlan` already
-- has). A hand-edited chunk must not be able to authorize 2 000 action blocks
-- or an unbounded nested walk (spec §5.6).
local MAX_WORKFLOW_ACTION_TASKS = 200
-- The plan-wide sum of nested ACTION-array elements (`items[]`, `reagents[]`,
-- `sources[]`, `expectedOutputs[]`, `srcs[]`, `bonusIds[]`,
-- `blockedByTaskUid[]`). The logistics block is bounded separately, by its own
-- section/coverage/move ceilings. The server's own bill at defaults is ≈ 900, so
-- this is an order of slack over the compiler and still a hard bound on the
-- FILE. Over it the plan is refused WHOLE, never trimmed to a prefix.
local MAX_WORKFLOW_ACTION_ENTRIES = 8000

-- Per-kind array mirrors (spec §5.6's table). Kept per KIND rather than as one
-- flat map because the arms genuinely differ — `cancel_scan.items` is 200 where
-- `mail.items` is 12, and one number would either refuse a legal sweep or admit
-- a mail no client can send. The table doubles as the closed set of array names
-- a kind may carry: an array the renderer never writes is refused rather than
-- walked, which is what keeps the accept-time walk's cost a function of the
-- wire's own ceilings.
--
-- `srcs` is deliberately ABSENT from every row: the legend is validated ahead of
-- the walk (it is what every money leaf resolves against) and the walk skips it,
-- so it is counted once rather than twice.
local WORKFLOW_ACTION_ARRAYS = {
    buy         = { bonusIds = 8 },
    post        = { bonusIds = 8 },
    cancel_scan = { items = 200 },
    craft       = { reagents = 12, blockedByTaskUid = 4 },
    gather      = { sources = 6, bonusIds = 8 },
    mail        = { items = 12 },
    vendor      = { bonusIds = 8 },
    move        = { bonusIds = 8 },
    destroy     = { expectedOutputs = 6, bonusIds = 8 },
}

-- The per-task source legend (spec §5.4): at most six entries, index 0 reserved
-- for `literal`. Every money leaf's `source` is an index INTO it, so the legend
-- is what makes attribution checkable at all.
local MAX_WORKFLOW_LEGEND_ENTRIES = 6
local MAX_WORKFLOW_LEGEND_NAME_BYTES = 128
-- The highest legend index a money leaf may name, structurally. The RESOLVING
-- bound is the task's own legend length, which is stricter whenever the compiler
-- emitted fewer than six entries.
local MAX_WORKFLOW_MONEY_SOURCE = MAX_WORKFLOW_LEGEND_ENTRIES - 1

-- A closed server vocabulary rendered as data (an absence `reason`, a coverage
-- verdict, a location kind …). Bounded and charset-restricted rather than
-- ENUMERATED, mirroring the renderer's `workflow_vocab_ok`: these vocabularies
-- belong to the server and grow without this file, and a build that hard-refused
-- a future member would strand the whole lane instead of one row.
local MAX_WORKFLOW_VOCAB_BYTES = 128

-- How deep the accept-time walk descends inside one `action` block. The deepest
-- shape the wire admits is `action → items[] → item → min` (four), so six is
-- slack over the contract and a hard stop for a hand-edited file that nests
-- further.
local MAX_WORKFLOW_ACTION_DEPTH = 6

-- How deep the LOGISTICS copy descends, which is ONE level below the action
-- walk's bound and separate from it for that reason. The deepest shape the
-- `logistics` block admits is a move's OWN refusal:
-- `logistics(1) -> sections(2) -> section(3) -> moves(4) -> move(5) ->
-- blocked(6) -> missing(7)` — `savedvars.rs` renders `moves[].blocked` as
-- `{missing={…},reason=…}` inside the move cell (`WorkflowPlanMove.blocked` in
-- `protocol.rs`), and `missing` is a LIST. The section-level `blocked[]` beside
-- `moves[]` bottoms out at six, so a cap of six truncated the per-move refusal
-- alone, silently: the accessor handed out a refusal with no locations and no
-- caller could tell that from one that named none. Raising the ACTION bound
-- instead would have loosened the accept-time walk over a shape whose deepest
-- path is four.
local MAX_WORKFLOW_LOGISTICS_DEPTH = 7

-- The `logistics` block's own structural ceilings, mirroring the renderer
-- (savedvars.rs MAX_WORKFLOW_LOGISTICS_SECTIONS / _COVERAGE_ENTRIES / _MOVES).
-- `blocked[]` — the solver's refusals, which travel BESIDE `moves[]` rather than
-- inside one (the 2026-09-05 ruling on spec 07's D11) — is OPTIONAL and gets its
-- own budget of the same size: a section whose moves fill the ceiling must still
-- be able to say what it could not compose.
local MAX_WORKFLOW_LOGISTICS_SECTIONS = 64
local MAX_WORKFLOW_COVERAGE_ENTRIES = 32
local MAX_WORKFLOW_MOVES = 2000

-- The v3 `limits` echoes, by name. Every one is a config value the ACCOUNT set,
-- so the addon bounds a chunk against the operator's own ceilings rather than a
-- hardcoded twin that drifts the first time a knob moves. `maxCompiledEntries`
-- is echoed even though compiled entries ride `strategy` and are never rendered:
-- it is the number a surface needs to say WHY an attributed figure is not one it
-- holds.
local WORKFLOW_V3_LIMIT_ECHOES = {
    "maxActionTasks", "maxCancelScanItems", "maxCancelScanTasks",
    "maxCompiledEntries", "maxLocationItemsPerBlock", "maxMoves",
    "maxTargetedSearchesPerVisit", "maxTaskMoneyCopper",
}

-- Plan state, FILE-LOCAL like priceIndex and for the same reason (spec §5.2
-- step 10): BBB is registered in the AceAddon registry every other addon can
-- read, so a public field would hand the whole plan to anyone who asked without
-- passing the read-time choke. The accessors at the foot of this file are the
-- only reachable path BY CONSTRUCTION, and test_workflow_plan's token scan is
-- the textual half of the same rule: no shipped file but this one may so much
-- as NAME these three.
--
--   pendingWorkflowPlans — decoded chunks queued before AceDB opens
--                          SavedVariables (AppData.lua is sourced during file
--                          load, long before OnInitialize), resolved by
--                          BBB:ResolveWorkflowPlans in Core's bootstrap, AFTER
--                          the APP_INFO queue so the generation check below
--                          reads the resolved policy.
--   acceptedWorkflowPlan — the last chunk that passed every validation step.
--                          Its `expiresAt` is carried VERBATIM and enforced at
--                          READ time (spec §5.2 step 6), exactly as a price
--                          bucket's is: a decode-time check would hold the
--                          window open for the whole session.
--   workflowPlanFault    — why the last chunk since that acceptance was
--                          REFUSED, as { reason, sequence? } drawn from the
--                          closed plan_rejected vocabulary (schema_unsupported,
--                          sequence_regression, account_mismatch,
--                          validation_failed, truncated — `expired` is a
--                          read-time status, never an apply-time refusal).
--                          Surfaced through WorkflowPlanState so the receipts
--                          collector (ECW-W1-10) can consume it; a refusal
--                          never clobbers the accepted plan (exit-matrix row 2:
--                          the previously accepted plan remains usable).
local pendingWorkflowPlans = nil
local acceptedWorkflowPlan = nil
local workflowPlanFault = nil

-- The admitted `action` blocks, keyed by taskUid — a FOURTH file-local, and the
-- most load-bearing of them (spec §4 row 5, §9.3).
--
-- It is a SIDE TABLE rather than a field on the records `BBB:WorkflowTasks()`
-- hands out, and that distinction is the whole guard: those records are handed
-- to any caller, and a plan's `action` block is the only part of this wire that
-- carries money. Keeping it here means the eligibility choke ES-WIRE-20 lands
-- (`BBB:WorkflowActionTask`) is the only reachable route to an action block BY
-- CONSTRUCTION, and `no record from WorkflowTasks() contains a copper key` is a
-- property of the shape rather than of a reviewer's attention.
--
-- Cleared and rebuilt on every acceptance, so a task that vanishes from a newer
-- plan cannot leave its old numbers reachable under the same uid.
local workflowActionBlocks = {}

-- The eligibility choke's deep-validation verdicts, memoized per
-- (planSequence, taskUid) — which is what this table's LIFETIME expresses rather
-- than a composite key: it is rebuilt beside the side table above on every
-- acceptance, so a verdict can never outlive the plan it was reached on. Only
-- the verdict is cached; the block the choke hands out is copied fresh per call.
local workflowActionVerdicts = {}

-- The ONE acceptance seam (ECW-W1-10): a single registered callback the
-- receipts collector installs at file load, invoked at the ONE point a chunk
-- is accepted (the foot of applyWorkflowPlan) and handed NOTHING — the
-- collector reads BBB:WorkflowPlanState, so no plan content crosses the seam
-- at all. One slot, last registration wins, deliberately not a listener list:
-- exactly one consumer exists and a fan-out surface here would be surface for
-- nothing. A file-local like the plan state above it, and for the same
-- reason: the SETTER is the only reachable path by construction, and
-- test_workflow_plan's token scan holds every other shipped file to that.
local workflowPlanAcceptObserver = nil

-- Register (or, with a non-function, clear) the acceptance observer. The
-- callback fires on EVERY acceptance — the idempotent equal-sequence
-- re-render included — and never on a refusal; refusals are surfaced through
-- WorkflowPlanState's fault fields, which the collector reads at resolve/boot
-- instead (its sweep), so the seam stays exactly one callsite wide.
function BBB:SetWorkflowPlanAcceptObserver(fn)
    workflowPlanAcceptObserver = type(fn) == "function" and fn or nil
end

-- ── The plan's semantic identity (the equal-sequence valve) ──────────────────
--
-- The floor accepts an equal sequence only when the chunk is the SAME plan —
-- the idempotent-retry valve for a helper that re-renders an unchanged plan on
-- every sync cycle — and refuses different content at the same sequence as
-- `sequence_regression` (exit-matrix row 2). APP_INFO records its four-scalar
-- tuple verbatim for that comparison; a plan's content is up to hundreds of
-- tasks, so persisting it verbatim in SavedVariables would spend the shared
-- node budget on a copy of a file we already hold. What is persisted instead is
-- a compact identity: a canonical, type-tagged, sorted-key serialization of the
-- decoded payload, folded through two independent polynomial hashes plus the
-- serialized length.
--
-- Be precise about what the hash buys. Against the ACCIDENT this valve exists
-- for — a helper honestly re-emitting, a corrupt byte, a divergent re-render —
-- a 62-bit-plus-length collision is not a real event. Against a CRAFTED
-- collision it proves nothing, and does not need to: whoever writes the inner
-- chunk already executes addon-sandbox Lua from the outer file (loadDataChunk's
-- own header), so forging a tuple match is strictly more work than the access
-- the writer already has.
--
-- The rule version prefix ("v1:") is the same discipline the helper's own
-- fingerprints carry: a build that serializes differently bumps the prefix, so
-- an equal sequence compared across two rules reads "different" and fails
-- closed instead of colliding two rules' outputs into a false "same".
--
-- "v2" is schema 3's rule: the serialization now reaches into `action` blocks
-- and the `logistics` section, so two chunks differing only inside an action —
-- a changed `maxUnitCopper`, a different legend `asOf` — are DIFFERENT plans at
-- an equal sequence and refuse as `sequence_regression` instead of colliding
-- into a false "same". A stored "v1:" identity therefore never compares equal to
-- a "v2:" one, which is the fail-closed direction: the first sequence advance
-- recovers, and until then the previously accepted plan stays usable.
local WORKFLOW_IDENTITY_RULE = "v2"

-- One number, deterministically. NEVER tostring: %.14g corrupts about two
-- thirds of the 48-bit generation space (validGeneration's header), and the
-- serialized payload carries generations and sequences. Integral values in the
-- exact-double range render through `%.0f`, NEVER `%d` (issue #484, the reason
-- Ledger.lua's `token` gives): PUC 5.1's `%d` casts through a C `long`, 32 bits on
-- Windows builds, so every integer of 2^31 or more (every 48-bit generation, a
-- 300,000g cap) spelled -2147483648 and two plans differing only there collided
-- into one identity. Zero is spelled by hand because `%.0f` writes -0 as "-0" where
-- `%d` wrote "0", and inside the 32-bit range the two conversions otherwise agree,
-- so no identity an older build stored for an ordinary plan moves. The junk shapes
-- a hand-edited file can carry (NaN, infinities, fractions) each get one fixed
-- spelling so identity stays a function of the value alone.
--
-- `legacy` reproduces the older builds' `%d` spelling, on this client, for the one
-- re-key the equal-sequence comparison performs (see the floor step in
-- applyWorkflowPlan) and for nothing else.
local function canonicalNumber(v, legacy)
    if v ~= v then return "nan" end
    if v == math.huge then return "inf" end
    if v == -math.huge then return "-inf" end
    if v == math.floor(v) and v > -2 ^ 53 and v < 2 ^ 53 then
        if legacy then return ("%d"):format(v) end
        if v == 0 then return "0" end
        return ("%.0f"):format(v)
    end
    return ("%.17g"):format(v)
end

-- Serialize `value` into `parts`, deterministically: keys sorted (numbers then
-- strings), every string length-prefixed so no delimiter can be injected, every
-- scalar type-tagged so "1" and 1 differ. Depth-capped: past the cap a fixed
-- token stands in, so a pathologically nested table still serializes to
-- SOMETHING deterministic (and validation refuses the payload on shape long
-- before its identity matters). Non-string/number keys fold to one token —
-- unorderable, and nothing the renderer can produce.
local function canonicalInto(parts, value, depth, legacy)
    local kind = type(value)
    if kind == "table" then
        if depth >= 8 then
            parts[#parts + 1] = "!deep;"
            return
        end
        local numberKeys, stringKeys, exotic = {}, {}, 0
        for key in pairs(value) do
            local keyKind = type(key)
            if keyKind == "number" then
                numberKeys[#numberKeys + 1] = key
            elseif keyKind == "string" then
                stringKeys[#stringKeys + 1] = key
            else
                exotic = exotic + 1
            end
        end
        table.sort(numberKeys)
        table.sort(stringKeys)
        parts[#parts + 1] = "t{"
        for _, key in ipairs(numberKeys) do
            parts[#parts + 1] = "[" .. canonicalNumber(key, legacy) .. "]="
            canonicalInto(parts, value[key], depth + 1, legacy)
        end
        for _, key in ipairs(stringKeys) do
            parts[#parts + 1] = "[" .. #key .. ":" .. key .. "]="
            canonicalInto(parts, value[key], depth + 1, legacy)
        end
        if exotic > 0 then parts[#parts + 1] = "!key;" end
        parts[#parts + 1] = "}"
    elseif kind == "string" then
        parts[#parts + 1] = "s" .. #value .. ":" .. value .. ";"
    elseif kind == "number" then
        parts[#parts + 1] = "n" .. canonicalNumber(value, legacy) .. ";"
    elseif kind == "boolean" then
        parts[#parts + 1] = value and "b1;" or "b0;"
    else
        parts[#parts + 1] = "!" .. kind .. ";"
    end
end

-- The identity string persisted beside the floor, plus how many bytes it
-- serialized and hashed (reported beside the accept walk's own counters). Both
-- hash states stay under 2^31, so every intermediate (h * 131 + 255 < 2^39) is
-- exact in a double.
--
-- THE VALUE MUST NEVER MOVE for a given payload and rule: every login re-renders
-- the resident plan at the floor's own sequence and compares against the stored
-- identity, so a changed answer refuses that re-render and leaves the player with no
-- plan until the next sequence advance (test_workflow_plan pins a literal). What may
-- change is the cost of computing it. Bytes are read eight at a time through one
-- `string.byte` call into locals rather than one call per byte, which answers the
-- same h1/h2 and allocates nothing (a table per block trips the decode's churn
-- ceiling in test_ui_perf): measured on a 2 MB plan, ~59 ms -> ~28 ms on PUC-Rio
-- and ~80 ms -> ~62 ms on LuaJIT's interpreter. `legacy` is canonicalNumber's.
local function workflowPlanIdentity(payload, legacy)
    local parts = {}
    canonicalInto(parts, payload, 0, legacy)
    local text = table.concat(parts)
    local byte = string.byte
    local h1, h2 = 0, 0
    local length = #text
    local i = 1
    while i + 7 <= length do
        local a, b, c, d, e, f, g, h = byte(text, i, i + 7)
        h1 = (h1 * 31 + a) % 2147483647; h2 = (h2 * 131 + a) % 2147483629
        h1 = (h1 * 31 + b) % 2147483647; h2 = (h2 * 131 + b) % 2147483629
        h1 = (h1 * 31 + c) % 2147483647; h2 = (h2 * 131 + c) % 2147483629
        h1 = (h1 * 31 + d) % 2147483647; h2 = (h2 * 131 + d) % 2147483629
        h1 = (h1 * 31 + e) % 2147483647; h2 = (h2 * 131 + e) % 2147483629
        h1 = (h1 * 31 + f) % 2147483647; h2 = (h2 * 131 + f) % 2147483629
        h1 = (h1 * 31 + g) % 2147483647; h2 = (h2 * 131 + g) % 2147483629
        h1 = (h1 * 31 + h) % 2147483647; h2 = (h2 * 131 + h) % 2147483629
        i = i + 8
    end
    while i <= length do
        local value = byte(text, i)
        h1 = (h1 * 31 + value) % 2147483647
        h2 = (h2 * 131 + value) % 2147483629
        i = i + 1
    end
    return ("%s:%d:%d:%d"):format(WORKFLOW_IDENTITY_RULE, length, h1, h2), length
end

-- ── Per-task validation (fail closed per ROW, never per plan) ────────────────

-- A bare-identifier vocabulary value (`kind`, `scopeKind`): ASCII alphanumerics
-- and underscore, the same admission rule the helper's workflow_ident_ok
-- applies on the way out.
local function workflowIdentOk(value)
    return type(value) == "string" and #value > 0 and #value <= MAX_WORKFLOW_IDENT_BYTES
        and value:find("^[%w_]+$") ~= nil
end

-- A non-negative safe integer — the priority/displayOrder/limit shape.
-- validSafeInteger (top of file) is its strictly-positive sibling.
local function workflowCount(v)
    return type(v) == "number" and v >= 0 and v < 2 ^ 53 and v == math.floor(v)
end

-- A bounded, non-empty disk-borne string.
local function workflowTextOk(value, maxBytes)
    return type(value) == "string" and #value > 0 and #value <= maxBytes
end

-- The workflow wire measures character fields in UTF-16 code units. WoW's Lua
-- runtimes do not provide a portable UTF-8 decoder, so validate the byte sequence
-- while counting: one unit for scalar values through U+FFFF, two for supplementary
-- scalars. Reject NUL and malformed/overlong/surrogate/out-of-range sequences as the
-- helper's Rust `&str` admission does, rather than treating arbitrary bytes as text.
local function workflowUtf8Continuation(value, index)
    local byte = value:byte(index)
    return byte ~= nil and byte >= 128 and byte <= 191
end

local function workflowUtf16TextOk(value, maxUnits)
    if type(value) ~= "string" or #value == 0 then return false end
    local units, index, length = 0, 1, #value
    while index <= length do
        local lead = value:byte(index)
        if lead >= 1 and lead <= 127 then
            units = units + 1
            index = index + 1
        elseif lead >= 194 and lead <= 223 then
            if not workflowUtf8Continuation(value, index + 1) then return false end
            units = units + 1
            index = index + 2
        elseif lead == 224 then
            local second = value:byte(index + 1)
            if not (second and second >= 160 and second <= 191
                    and workflowUtf8Continuation(value, index + 2)) then
                return false
            end
            units = units + 1
            index = index + 3
        elseif (lead >= 225 and lead <= 236) or (lead >= 238 and lead <= 239) then
            if not (workflowUtf8Continuation(value, index + 1)
                    and workflowUtf8Continuation(value, index + 2)) then
                return false
            end
            units = units + 1
            index = index + 3
        elseif lead == 237 then
            local second = value:byte(index + 1)
            if not (second and second >= 128 and second <= 159
                    and workflowUtf8Continuation(value, index + 2)) then
                return false
            end
            units = units + 1
            index = index + 3
        elseif lead == 240 then
            local second = value:byte(index + 1)
            if not (second and second >= 144 and second <= 191
                    and workflowUtf8Continuation(value, index + 2)
                    and workflowUtf8Continuation(value, index + 3)) then
                return false
            end
            units = units + 2
            index = index + 4
        elseif lead >= 241 and lead <= 243 then
            if not (workflowUtf8Continuation(value, index + 1)
                    and workflowUtf8Continuation(value, index + 2)
                    and workflowUtf8Continuation(value, index + 3)) then
                return false
            end
            units = units + 2
            index = index + 4
        elseif lead == 244 then
            local second = value:byte(index + 1)
            if not (second and second >= 128 and second <= 143
                    and workflowUtf8Continuation(value, index + 2)
                    and workflowUtf8Continuation(value, index + 3)) then
                return false
            end
            units = units + 2
            index = index + 4
        else
            return false
        end
        if units > maxUnits then return false end
    end
    return true
end

-- ── The accept-time `action` admission (spec §5.6's staging rule) ─────────────
--
-- ACCEPT SHALLOW, VALIDATE DEEP ON REACH. At accept time this file checks only
-- the structural envelope of each `action`: the kind is known and matches its
-- task, the block is a table, the legend is a legend, every array is dense and
-- within ITS kind's mirror, the plan-wide entry budget holds, and — the one
-- semantic rule that cannot wait, because it is what decides whether a figure
-- may ever be shown — every money leaf resolves to a legend entry. The per-field
-- work (types, ranges, byte bounds, the per-kind required set) runs on first
-- reach through the eligibility choke and is memoized there.
--
-- The split is a budget, not a preference: the plan decodes EAGERLY at login on
-- five clients, one of them running PUC-Lua 5.1, so accept-time work has to stay
-- O(tasks + entries). §11.3 asserts the shape of that claim in interpreter-
-- independent quantities — nodes visited and fields validated over a
-- ceiling-sized chunk — rather than in a wall clock that measures this laptop.
--
-- `cost` is the plan-wide accumulator those quantities are read from:
--   nodes    — tables the walk ENTERS (reads keys from). A value it only
--              type-checks is not entered and is not counted.
--   fields   — VALUE CONTRACTS checked: a task row's own field set, an action's
--              kind discriminator, each array's bound, each legend entry, each
--              money leaf, each logistics section and array. Walking a key to
--              find the next table is traversal and is billed to `nodes`; only
--              a check that can fail with a reason is a field.
--   entries  — nested action-array ELEMENTS, against MAX_WORKFLOW_ACTION_ENTRIES.
--   overflow — the entry budget was exceeded, which refuses the WHOLE plan
--              rather than one task: a chunk past a plan-wide ceiling is not a
--              plan with one bad row in it.

-- One money leaf: `{copper, source}` attributed to a legend index, or
-- `{reason}` — a reasoned absence, the same shape `buy.blocked` carries.
--
-- THE ATTRIBUTION RULE (spec §5.4, binding at every depth): `source` must
-- resolve to an entry of THIS task's own legend. A leaf that names index 3 of a
-- two-entry legend has no source, so the number has no age and no provenance and
-- must never reach a frame — the task is blocked whole rather than rendered with
-- one unattributed figure, because "never a partial render" is what keeps the
-- execution surface's attribution promise checkable.
--
-- Sign is NOT decided here: `craft.marginCopper` and `destroy.marginCopper` are
-- genuinely negative, and which FIELD a leaf sits in is per-kind knowledge the
-- deep pass has. This gate bounds the magnitude to the Lua-exact range and
-- leaves the sign to the field.
local function admitWorkflowMoney(leaf, legendCount, cost)
    cost.nodes = cost.nodes + 1
    cost.fields = cost.fields + 1
    local keys = 0
    for _ in pairs(leaf) do keys = keys + 1 end
    local copper = leaf.copper
    if copper ~= nil then
        if keys ~= 2 then return false end
        if type(copper) ~= "number" or copper ~= math.floor(copper)
            or copper <= -2 ^ 53 or copper >= 2 ^ 53 then
            return false
        end
        local source = leaf.source
        return type(source) == "number" and source == math.floor(source)
            and source >= 0 and source <= MAX_WORKFLOW_MONEY_SOURCE
            and source < legendCount
    end
    return keys == 1 and workflowTextOk(leaf.reason, MAX_WORKFLOW_VOCAB_BYTES)
end

-- Is this table a money leaf rather than an ordinary object? Keyed on the two
-- field names the wire gives a leaf and nothing else — a leaf is the only shape
-- in an `action` carrying either.
local function looksLikeWorkflowMoney(value)
    return value.copper ~= nil or value.reason ~= nil
end

local admitWorkflowActionTable

-- One nested array: dense, within its kind's mirror, and billed to the
-- plan-wide entry budget.
local function admitWorkflowActionArray(node, cap, mirrors, legendCount, cost, depth)
    cost.nodes = cost.nodes + 1
    cost.fields = cost.fields + 1
    local declared = 0
    for key in pairs(node) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return false end
        declared = declared + 1
    end
    if declared > cap then return false end
    for index = 1, declared do
        local value = node[index]
        -- A hole is structural damage, not a row: `ipairs` would stop at it and
        -- drop every later element uncounted, which is the same refusal the
        -- tasks array itself takes.
        if value == nil then return false end
        cost.entries = cost.entries + 1
        if cost.entries > MAX_WORKFLOW_ACTION_ENTRIES then
            cost.overflow = true
            return false
        end
        if type(value) == "table" then
            if looksLikeWorkflowMoney(value) then
                if not admitWorkflowMoney(value, legendCount, cost) then return false end
            elseif not admitWorkflowActionTable(value, mirrors, legendCount, cost, depth + 1) then
                return false
            end
        end
    end
    return true
end

-- One object inside an `action` (`recipe`, `rule`, `variant`, `blocked`, an
-- array element). Keyed by name throughout: a table-valued key whose name is one
-- of the kind's mirrors is an array, a table carrying `copper`/`reason` is a
-- money leaf, and anything else is another object.
function admitWorkflowActionTable(node, mirrors, legendCount, cost, depth)
    if depth > MAX_WORKFLOW_ACTION_DEPTH then return false end
    cost.nodes = cost.nodes + 1
    for key, value in pairs(node) do
        -- An action object is keyed by NAME. A numeric key here is an array
        -- where the wire has an object, which the renderer cannot write.
        if not workflowIdentOk(key) then return false end
        if type(value) == "table" then
            local cap = mirrors[key]
            if cap then
                if not admitWorkflowActionArray(value, cap, mirrors, legendCount, cost, depth) then
                    return false
                end
            elseif looksLikeWorkflowMoney(value) then
                if not admitWorkflowMoney(value, legendCount, cost) then return false end
            elseif not admitWorkflowActionTable(value, mirrors, legendCount, cost, depth + 1) then
                return false
            end
        end
    end
    return true
end

-- The per-task source legend, validated BEFORE the walk that resolves against
-- it. Answers the entry count, or nil for a legend the renderer never wrote.
--
-- An entry with an empty name or an unreadable `asOf` is refused rather than
-- dropped: a leaf pointing at it would otherwise render a number whose age this
-- client cannot state, and the surface's own contract is number + source + age
-- together or nothing.
local function workflowLegendCount(srcs, cost)
    if srcs == nil then return 0 end
    if type(srcs) ~= "table" then return nil end
    cost.nodes = cost.nodes + 1
    local declared = 0
    for key in pairs(srcs) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return nil end
        declared = declared + 1
    end
    if declared > MAX_WORKFLOW_LEGEND_ENTRIES then return nil end
    for index = 1, declared do
        local entry = srcs[index]
        if type(entry) ~= "table" then return nil end
        cost.nodes = cost.nodes + 1
        cost.fields = cost.fields + 1
        cost.entries = cost.entries + 1
        if cost.entries > MAX_WORKFLOW_ACTION_ENTRIES then
            cost.overflow = true
            return nil
        end
        if not workflowTextOk(entry.name, MAX_WORKFLOW_LEGEND_NAME_BYTES) then return nil end
        -- The stamp is EPOCH SECONDS in the chunk where the wire carries
        -- ISO-8601 (savedvars.rs converts on the way out); this addon has no
        -- ISO parser, and `validExpiry`'s contract is the one every plan-family
        -- clock is held to.
        if not validExpiry(entry.asOf) then return nil end
    end
    return declared
end

-- Admit one task's `action` block, or nil for a block this build will not carry.
-- Returns the RAW block: the side table holds what the sandbox decoded, the
-- eligibility choke hands out a fresh copy, and nothing in between aliases it
-- into a record a caller can reach.
local function admitWorkflowAction(kind, raw, cost)
    if type(raw) ~= "table" then return nil end
    local mirrors = WORKFLOW_ACTION_ARRAYS[kind]
    if not mirrors then return nil end
    cost.nodes = cost.nodes + 1
    -- The discriminator is carried INSIDE the block as well as on the task, and
    -- the two must agree: a `post` block under a `buy` task is a row whose two
    -- halves describe different actions, and picking either would be a guess.
    cost.fields = cost.fields + 1
    if raw.kind ~= kind then return nil end
    local legendCount = workflowLegendCount(raw.srcs, cost)
    if legendCount == nil then return nil end
    for key, value in pairs(raw) do
        if not workflowIdentOk(key) then return nil end
        if key ~= "srcs" and key ~= "kind" then
            if type(value) == "table" then
                local cap = mirrors[key]
                if cap then
                    if not admitWorkflowActionArray(value, cap, mirrors, legendCount, cost, 1) then
                        return nil
                    end
                elseif looksLikeWorkflowMoney(value) then
                    if not admitWorkflowMoney(value, legendCount, cost) then return nil end
                elseif not admitWorkflowActionTable(value, mirrors, legendCount, cost, 1) then
                    return nil
                end
            end
        end
    end
    return raw
end

-- ── The `logistics` block (Wave 3 §7.1, plus the ruled `blocked[]`) ───────────
--
-- ENVELOPE ONLY at accept, for the reason the action blocks get the same
-- treatment: a plan may carry 2 000 moves and 64 sections of coverage, and
-- validating every field of every one of them on the login path is the cost the
-- staging rule exists to refuse. What is checked here is what a later reader
-- cannot check for itself without re-deriving the ceilings: the arrays are dense
-- arrays of tables, each is within its own ceiling AND the plan's echoed one
-- (lower wins), and `blocked[]` — optional, and beside `moves[]` rather than
-- inside one — carries its own budget of the same size.
local function admitWorkflowLogisticsArray(node, cap, cost)
    if type(node) ~= "table" then return nil end
    cost.nodes = cost.nodes + 1
    cost.fields = cost.fields + 1
    local declared = 0
    for key in pairs(node) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return nil end
        declared = declared + 1
    end
    if declared > cap then return nil end
    for index = 1, declared do
        if type(node[index]) ~= "table" then return nil end
    end
    return declared
end

local function admitWorkflowLogistics(raw, moveCap, cost)
    if type(raw) ~= "table" then return false end
    cost.nodes = cost.nodes + 1
    for key in pairs(raw) do
        if key ~= "sections" then return false end
    end
    local sections = raw.sections
    if type(sections) ~= "table" then return false end
    cost.nodes = cost.nodes + 1
    local declared = 0
    for key in pairs(sections) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return false end
        declared = declared + 1
    end
    if declared > MAX_WORKFLOW_LOGISTICS_SECTIONS then return false end
    local moves, blocked = 0, 0
    for index = 1, declared do
        local section = sections[index]
        if type(section) ~= "table" then return false end
        cost.nodes = cost.nodes + 1
        cost.fields = cost.fields + 1
        local coverage = admitWorkflowLogisticsArray(section.coverage, MAX_WORKFLOW_COVERAGE_ENTRIES, cost)
        if coverage == nil then return false end
        local sectionMoves = admitWorkflowLogisticsArray(section.moves, moveCap, cost)
        if sectionMoves == nil then return false end
        moves = moves + sectionMoves
        if section.blocked ~= nil then
            local sectionBlocked = admitWorkflowLogisticsArray(section.blocked, moveCap, cost)
            if sectionBlocked == nil then return false end
            blocked = blocked + sectionBlocked
        end
        if moves > moveCap or blocked > moveCap then return false end
    end
    return true, declared, moves, blocked
end

-- Validate one raw task row into a fresh record, or nil for a row the renderer
-- could never have written. A COPY, not an alias: the payload table came out of
-- the sandbox and is about to be released; the record is what the accessors
-- hand out, and nothing else should keep the decoded chunk alive.
--
-- `schemaVersion` is a PARAMETER because the v3 block's presence is a
-- per-version rule, exactly as it is on the renderer's side
-- (`workflow_task_in_contract`): `assignedCharacter`, `validUntil`, `progress`
-- and `action` exist at 3 and at no version below it. One legal shape per
-- version is what keeps "renders no v3 key" and "has no v3 block" the same
-- value, so a row on the wrong side of the rule is skipped like any other
-- out-of-contract row.
local function workflowTaskRecord(raw, schemaVersion)
    if type(raw) ~= "table" then return nil end
    local uid = raw.taskUid
    if type(uid) ~= "string" or #uid ~= WORKFLOW_TASK_UID_LENGTH
        or not uid:find("^%w+$") then
        return nil
    end
    if not workflowIdentOk(raw.kind) then return nil end
    if not workflowIdentOk(raw.scopeKind) then return nil end
    if type(raw.title) ~= "string" or #raw.title == 0
        or #raw.title > MAX_WORKFLOW_TITLE_BYTES then
        return nil
    end
    if raw.body ~= nil
        and (type(raw.body) ~= "string" or #raw.body > MAX_WORKFLOW_BODY_BYTES) then
        return nil
    end
    if raw.scopeValue ~= nil
        and (type(raw.scopeValue) ~= "string"
            or #raw.scopeValue > MAX_WORKFLOW_SCOPE_VALUE_BYTES) then
        return nil
    end
    -- The game version the task was compiled for, where the plan names one: a
    -- vocabulary token (`mop-classic`, `classic_era`), so the helper's own admission
    -- rule — 1..32 bytes of letters, digits, `_` and `-` — at any schema version.
    -- Optional at every version because a helper or a server that predates it sends
    -- none, and the scope then compares as it always has (`MatchesWorkflowScope`).
    local scopeGameVersion = raw.scopeGameVersion
    if scopeGameVersion ~= nil
        and (type(scopeGameVersion) ~= "string" or #scopeGameVersion == 0
            or #scopeGameVersion > MAX_WORKFLOW_IDENT_BYTES
            or not scopeGameVersion:find("^[%w_%-]+$")) then
        return nil
    end
    if not validSafeInteger(raw.revision) then return nil end
    if not validSafeInteger(raw.listId) then return nil end
    if not workflowCount(raw.priority) then return nil end
    if not workflowCount(raw.displayOrder) then return nil end
    if raw.requestedQty ~= nil and not validSafeInteger(raw.requestedQty) then
        return nil
    end
    -- The version-keyed half. Below 3 the four v3 keys do not exist, and a row
    -- carrying one is refused rather than silently read as a v1 row with extra
    -- luggage: the renderer emits one legal shape per version, so the extra key
    -- is either a compile bug or a hand edit, and both are rows to skip.
    local assignedCharacter, validUntil, progress
    if schemaVersion == 3 then
        assignedCharacter = raw.assignedCharacter
        if assignedCharacter ~= nil
            and not workflowUtf16TextOk(assignedCharacter, MAX_WORKFLOW_CHARACTER_UNITS) then
            return nil
        end
        validUntil = raw.validUntil
        if validUntil ~= nil and not validExpiry(validUntil) then return nil end
        local rawProgress = raw.progress
        if rawProgress ~= nil then
            if type(rawProgress) ~= "table"
                or not workflowCount(rawProgress.qty)
                or not workflowCount(rawProgress.requestedQty)
                or type(rawProgress.interrupted) ~= "boolean" then
                return nil
            end
            progress = {
                qty = rawProgress.qty,
                requestedQty = rawProgress.requestedQty,
                interrupted = rawProgress.interrupted,
            }
        end
    elseif raw.assignedCharacter ~= nil or raw.validUntil ~= nil
        or raw.progress ~= nil or raw.action ~= nil then
        return nil
    end
    return {
        taskUid = uid,
        revision = raw.revision,
        listId = raw.listId,
        kind = raw.kind,
        title = raw.title,
        body = raw.body,
        scopeKind = raw.scopeKind,
        scopeValue = raw.scopeValue,
        scopeGameVersion = scopeGameVersion,
        requestedQty = raw.requestedQty,
        priority = raw.priority,
        displayOrder = raw.displayOrder,
        assignedCharacter = assignedCharacter,
        validUntil = validUntil,
        progress = progress,
    }
end

-- Record why a chunk was refused, in the closed vocabulary, WITHOUT touching the
-- accepted plan: a rejected chunk must leave the previously accepted plan
-- usable (exit-matrix row 2). Returns false so refusal sites read as one line.
-- `deviceRef` is the REFUSED CHUNK'S own origin ref, kept only in contract
-- shape: the receipts collector freezes it into the fault's plan_rejected row
-- (section 3.4's originDeviceRef), and a ref the chunk cannot honestly name —
-- absent, wrong type, out of bounds — records as nil, which skips that row
-- exactly as an unnameable sequence does.
local function recordWorkflowPlanFault(reason, sequence, deviceRef)
    if type(deviceRef) ~= "string" or #deviceRef == 0
        or #deviceRef > MAX_WORKFLOW_DEVICE_REF_BYTES then
        deviceRef = nil
    end
    workflowPlanFault = {
        reason = reason,
        sequence = validSafeInteger(sequence) and sequence or nil,
        deviceRef = deviceRef,
    }
    return false
end

local function queueWorkflowPlan(payload)
    if pendingWorkflowPlans == nil then pendingWorkflowPlans = {} end
    pendingWorkflowPlans[#pendingWorkflowPlans + 1] = payload
end

-- Validate and index one decoded WORKFLOW_PLAN payload — spec §5.2, in its
-- step order. Eager, like APP_INFO and unlike PRICES: a single account-scoped
-- key, so lazy decoding buys nothing.
local function applyWorkflowPlan(self, payload)
    -- The floor lives in BootyBayBrokerDB.global and AppData.lua is sourced
    -- before AceDB opens it, so a load-time chunk defers exactly as APP_INFO
    -- does. Resolution order (Core:OnInitialize) puts the policy queue first,
    -- so the generation check below reads the resolved policy.
    local g = appInfoStore(self)
    if not g then
        queueWorkflowPlan(payload)
        return false
    end

    local sequence = payload.planSequence

    -- Step 2: schema version, before anything else is believed.
    if not SUPPORTED_WORKFLOW_PLAN_SCHEMA_VERSIONS[payload.schemaVersion] then
        return recordWorkflowPlanFault("schema_unsupported", sequence, payload.deviceRef)
    end

    -- Step 3: the account generation must EQUAL the recorded one. A client with
    -- no resolved generation (no APP_INFO ever, or one that was refused) cannot
    -- attribute the plan to the current account, and fails closed the same way.
    local generation = payload.accountGeneration
    if not validSafeInteger(generation) or generation ~= self:CollectionGeneration() then
        return recordWorkflowPlanFault("account_mismatch", sequence, payload.deviceRef)
    end

    -- The device ref is required — the floor is recorded against it (step 4) —
    -- and bounded like every disk-borne string here.
    local deviceRef = payload.deviceRef
    if type(deviceRef) ~= "string" or #deviceRef == 0
        or #deviceRef > MAX_WORKFLOW_DEVICE_REF_BYTES then
        return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
    end

    -- A PRESENT sequence must be a positive safe integer (the same shape every
    -- ordering token in this file is held to); nil takes the legacy arm below.
    if sequence ~= nil and not validSafeInteger(sequence) then
        return recordWorkflowPlanFault("validation_failed", nil, payload.deviceRef)
    end

    -- The persisted floor. A corrupt one fails closed for the reason the
    -- APP_INFO floor does: AppData cannot decide how to repair its own
    -- rollback guard, and with ordering unprovable every chunk reads as a
    -- possible regression.
    local floor = g.workflowPlanSequenceFloor
    local hasFloor = validSafeInteger(floor)
    if floor ~= nil and not hasFloor then
        return recordWorkflowPlanFault("sequence_regression", sequence, payload.deviceRef)
    end

    -- The floor is GENERATION-SCOPED: an account-generation rotation starts
    -- with no floor (spec §5.3), so a floor recorded under another generation
    -- does not order this chunk. (Step 3 already proved the chunk's generation
    -- is the CURRENT one.)
    if hasFloor and g.workflowPlanFloorGeneration ~= generation then
        hasFloor = false
    end

    -- Step 4: the deviceRef is compared BEFORE the floor is consulted, because
    -- sequences are allocated per device and the ~30-day token renewal mints a
    -- new ref whose sequence space restarts at 1 (D15 — the EXPECTED monthly
    -- path, not an attack). Evaluating the floor first would refuse the renewed
    -- device's sequence 1 as a regression and strand the lane for a full token
    -- lifetime. A changed ref under the matching generation resets the floor to
    -- this chunk's sequence — which the raise at the foot of this function
    -- performs, so the reset only lands if the chunk validates.
    local refChanged = hasFloor and g.workflowPlanFloorDeviceRef ~= deviceRef

    -- Step 5: the floor itself. Equal accepts ONLY the identical semantic
    -- identity (the idempotent-retry valve); an unsequenced chunk is legacy and
    -- valid only while no floor has EVER been persisted — the RAW persisted
    -- value decides that, not the generation-scoped view, so a rotation does
    -- not reopen the legacy arm.
    --
    -- The identity serializes and hashes the WHOLE decoded payload, action and
    -- logistics blocks included — work the staging rule keeps off the accept walk —
    -- so it is computed only where it is read: this equal-sequence comparison, and
    -- the floor persisted at the foot of this function. A refused chunk and a legacy
    -- acceptance pay nothing.
    --
    -- THE ONE RE-KEY. canonicalNumber's spelling of an integer of 2^31 or more moved
    -- from `%d` to `%.0f` (issue #484), so on a client whose `%d` wraps, a floor an
    -- older build stored names the WRAPPED spelling of the very plan resident now.
    -- Refusing that plan would leave the player with none until the next sequence
    -- advance, so a stored identity that equals this payload's identity in the old
    -- spelling is accepted once and re-keyed to the new one below. That reading is
    -- computed only after the new one missed, and on a client whose `%d` does not
    -- wrap the two spellings agree, so it adds nothing there.
    local identity, identityBytes, rekeyIdentity = nil, 0, false
    if sequence == nil then
        if g.workflowPlanSequenceFloor ~= nil then
            return recordWorkflowPlanFault("sequence_regression", nil, payload.deviceRef)
        end
    elseif hasFloor and not refChanged then
        if sequence < floor then
            return recordWorkflowPlanFault("sequence_regression", sequence, payload.deviceRef)
        end
        if sequence == floor then
            identity, identityBytes = workflowPlanIdentity(payload)
            if g.workflowPlanSemanticTuple ~= identity then
                if g.workflowPlanSemanticTuple ~= workflowPlanIdentity(payload, true) then
                    return recordWorkflowPlanFault("sequence_regression", sequence,
                        payload.deviceRef)
                end
                rekeyIdentity = true
            end
        end
    end

    -- Step 7: plan-level shape — the limits block, the tasks array and its
    -- count. These refuse the WHOLE chunk: an over-cap plan is one the server
    -- refused to compile and the helper refused to render, so its presence
    -- here means truncation-adjacent tampering, and shipping a prefix would be
    -- the silent truncation the cap exists to prevent. `profileRevision` is
    -- OPTIONAL and its absence is valid (an empty removal plan descends from no
    -- published revision); present-but-malformed refuses.
    local limits = payload.limits
    if type(limits) ~= "table"
        or not workflowCount(limits.maxTasksPerPlan)
        or not validSafeInteger(limits.receiptQueueMax) then
        return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
    end

    -- The VERSION-KEYED envelope fields, checked before anything is walked: the
    -- `logistics` block and the v3 `limits` echoes exist at schema 3 and at
    -- no version below it, exactly as the renderer's own `SchemaShape` refusal
    -- states it (savedvars.rs). Both directions refuse: a v1 chunk carrying keys
    -- no v1 reader consults is a chunk that means something this build cannot
    -- see, and a v3 chunk without them is one whose ceilings this build would
    -- have to invent.
    local isV3 = payload.schemaVersion == 3
    if (payload.logistics ~= nil) ~= isV3 then
        return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
    end
    for _, name in ipairs(WORKFLOW_V3_LIMIT_ECHOES) do
        local echoed = limits[name]
        if (echoed ~= nil) ~= isV3 or (isV3 and not workflowCount(echoed)) then
            return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
        end
    end

    local rawTasks = payload.tasks
    if type(rawTasks) ~= "table" then
        return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
    end
    -- The array must be proven DENSE before `#` or `ipairs` touches it. A nil
    -- slot is not a ROW (no honest writer emits one) — it is structural damage
    -- to the array itself: `ipairs` would stop at it and silently drop every
    -- later row UNCOUNTED, contradicting step 8's row-local promise, and `#`
    -- on a holed table is boundary-undefined, so the cap below could pass a
    -- shape the walk never visits. Keys must be exactly 1..n: count them, then
    -- prove every index up to that count is occupied.
    local declared = 0
    for key in pairs(rawTasks) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then
            return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
        end
        declared = declared + 1
    end
    for index = 1, declared do
        if rawTasks[index] == nil then
            return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
        end
    end
    if declared > math.min(limits.maxTasksPerPlan, MAX_WORKFLOW_TASKS) then
        return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
    end
    local revision = payload.profileRevision
    if revision ~= nil then
        if type(revision) ~= "table"
            or not validSafeInteger(revision.profileId)
            or not validSafeInteger(revision.revisionSeq) then
            return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
        end
    end

    -- Step 8 + exit-matrix row 9: per-row, fail closed per ROW and only per
    -- row — a malformed row or an unknown kind is skipped and counted while
    -- later rows still render; the loop never breaks. The two counts fold into
    -- one player-facing number (`/bbb tasks` reports it) but stay distinct
    -- here: a malformed row is corruption, an unsupported kind is version skew,
    -- and the receipts collector may care which.
    --
    -- Schema 3 adds a THIRD skip class beside those two — `blocked`: a task
    -- whose own `action` block fails the accept-time admission. It is deliberately
    -- not folded into `malformed`, because it is neither corruption nor version
    -- skew but a task this build understands and refuses to arm — the shape the
    -- unattributable-money rule produces. Its action is never stored, so the
    -- eligibility choke has nothing to hand out and NO figure can reach a frame
    -- from a half-admitted block.
    local tasks, malformed, unsupported, blocked = {}, 0, 0, 0
    local actionBlocks, actionTasks = {}, 0
    local cost = { nodes = 0, fields = 0, entries = 0, overflow = false }
    local actionTaskCap = MAX_WORKFLOW_ACTION_TASKS
    if isV3 then
        actionTaskCap = math.min(limits.maxActionTasks, MAX_WORKFLOW_ACTION_TASKS)
    end
    for _, raw in ipairs(rawTasks) do
        cost.nodes = cost.nodes + 1
        -- The row contract's own field set: twelve checks every version runs
        -- (uid, kind, scopeKind, title, body, scopeValue, scopeGameVersion, revision,
        -- listId, priority, displayOrder, requestedQty) plus schema 3's three.
        cost.fields = cost.fields + (isV3 and 15 or 12)
        local record = workflowTaskRecord(raw, payload.schemaVersion)
        if not record then
            malformed = malformed + 1
        elseif not SUPPORTED_WORKFLOW_TASK_KINDS[record.kind] then
            unsupported = unsupported + 1
        elseif isV3 and WORKFLOW_ACTION_KINDS[record.kind] then
            -- The nine action kinds REQUIRE their block. A missing one is the
            -- server-side `.superRefine` having been bypassed, which is a task
            -- nothing may execute.
            local block = admitWorkflowAction(record.kind, raw.action, cost)
            if cost.overflow then
                -- Plan-wide, so the refusal is plan-wide: a chunk past the
                -- entry ceiling is not a plan with one bad row in it, and
                -- shipping its prefix would be the silent truncation every
                -- other ceiling here exists to refuse.
                return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
            end
            if not block then
                blocked = blocked + 1
            else
                actionTasks = actionTasks + 1
                if actionTasks > actionTaskCap then
                    return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
                end
                actionBlocks[record.taskUid] = block
                tasks[#tasks + 1] = record
            end
        elseif raw.action ~= nil then
            -- `action` is FORBIDDEN on `acknowledge`, `manual_note` and
            -- `restock_note`: a note carrying an action block is a row whose two
            -- halves disagree about what it is.
            blocked = blocked + 1
        else
            tasks[#tasks + 1] = record
        end
    end

    -- The logistics block, once the tasks have been walked so the entry budget
    -- they spent is already billed. Its ceiling is the plan's own echoed
    -- `maxMoves` against this build's structural one, lower wins — the shape
    -- `maxTasksPerPlan` already has.
    local logistics, sectionCount, moveCount, blockedMoveCount = nil, 0, 0, 0
    if isV3 then
        local ok, sections, moves, blockedMoves = admitWorkflowLogistics(
            payload.logistics, math.min(limits.maxMoves, MAX_WORKFLOW_MOVES), cost)
        if not ok then
            return recordWorkflowPlanFault("validation_failed", sequence, payload.deviceRef)
        end
        logistics = payload.logistics
        sectionCount, moveCount, blockedMoveCount = sections, moves, blockedMoves
    end

    -- Display order is the plan's own displayOrder, ties broken by wire
    -- position — sorted ONCE here so every read pays nothing and the sort
    -- cannot disagree with itself across surfaces.
    local position = {}
    for i, record in ipairs(tasks) do position[record] = i end
    table.sort(tasks, function(a, b)
        if a.displayOrder ~= b.displayOrder then
            return a.displayOrder < b.displayOrder
        end
        return position[a] < position[b]
    end)

    -- The identity the floor is persisted beside, computed only now that the chunk
    -- has validated and only when the floor actually moves (the raise below).
    local raisesFloor = sequence ~= nil and (not hasFloor or refChanged or sequence > floor)
    if raisesFloor and identity == nil then
        identity, identityBytes = workflowPlanIdentity(payload)
    end

    -- Accepted. `expiresAt` and `generatedAt` are carried VERBATIM — the choke
    -- point validates the expiry at read time (spec §5.2 step 6), so a chunk
    -- whose window is already past, or whose stamp is junk, still ACCEPTS here
    -- (the floor advances; replaying it later buys nothing) and simply never
    -- renders.
    acceptedWorkflowPlan = {
        schemaVersion = payload.schemaVersion,
        accountGeneration = generation,
        deviceRef = deviceRef,
        planSequence = sequence,
        generatedAt = payload.generatedAt,
        expiresAt = payload.expiresAt,
        profileRevision = revision and {
            profileId = revision.profileId,
            revisionSeq = revision.revisionSeq,
        } or nil,
        tasks = tasks,
        malformedTasks = malformed,
        unsupportedTasks = unsupported,
        blockedTasks = blocked,
        actionTasks = actionTasks,
        -- Held for the surfaces spec 07 builds over it. It is the RAW decoded
        -- block: its per-entry fields are validated on reach, exactly as an
        -- action block's are, and this file hands out no accessor to it.
        logistics = logistics,
        logisticsSections = sectionCount,
        logisticsMoves = moveCount,
        logisticsBlockedMoves = blockedMoveCount,
        -- The accept-time cost, in the two interpreter-independent quantities
        -- §11.3 states the decode budget in. Reported rather than enforced: the
        -- ceilings that keep them bounded are the task, action-task and entry
        -- caps above, and a counter that refused its own plan would hide which
        -- of those was the one that moved.
        acceptNodesVisited = cost.nodes,
        acceptFieldsValidated = cost.fields,
        acceptActionEntries = cost.entries,
        -- And the one accept-time cost those counters do not bill: the bytes the
        -- identity serialized and hashed (0 when this acceptance needed none).
        acceptIdentityBytes = identityBytes,
        limits = {
            maxTasksPerPlan = limits.maxTasksPerPlan,
            receiptQueueMax = limits.receiptQueueMax,
            -- The account's OWN money ceiling, echoed at schema 3 and nil below
            -- it. Held because the eligibility choke bounds every money leaf
            -- against it (both it and this build's structural ceiling apply,
            -- lower wins) and a per-field bound is not a check the accept-time
            -- walk has a map to apply. It is a CONFIG ceiling, never a rendered
            -- figure, and no accessor hands it out.
            maxTaskMoneyCopper = isV3 and limits.maxTaskMoneyCopper or nil,
            -- The two echoes the cross-cutting rules at the foot of this file
            -- bound themselves against, held for the same reason as the money
            -- ceiling above and under the same restriction: CONFIG values, never
            -- rendered figures, and no accessor hands either of them out. The
            -- visit budget is what every lane's targeted search is spent from
            -- (spec §9.3) and the cancel-scan item count is what bounds the
            -- resume cursor's index (§5.4); both are the ACCOUNT's own numbers,
            -- so the rules bound against the operator's ceiling rather than a
            -- hardcoded twin that drifts the first time a knob moves.
            maxTargetedSearchesPerVisit =
                isV3 and limits.maxTargetedSearchesPerVisit or nil,
            maxCancelScanItems = isV3 and limits.maxCancelScanItems or nil,
        },
    }
    workflowActionBlocks = actionBlocks
    -- Rebuilt beside the blocks, never merged: a memoized verdict belongs to the
    -- plan it was reached on, and one carried across an acceptance would answer
    -- for a block that is no longer the one under that uid.
    workflowActionVerdicts = {}
    -- The fault surface reads "refused since the last acceptance", so an
    -- acceptance clears it.
    workflowPlanFault = nil

    -- Raise (or reset — a changed deviceRef, a new generation) the floor,
    -- together with everything the next comparison needs. A legacy unsequenced
    -- acceptance persists nothing, exactly as APP_INFO's legacy arm doesn't:
    -- the first sequenced chunk is what starts the ordering.
    if raisesFloor then
        g.workflowPlanSequenceFloor = sequence
        g.workflowPlanSemanticTuple = identity
        g.workflowPlanFloorDeviceRef = deviceRef
        g.workflowPlanFloorGeneration = generation
    end
    -- The re-key the floor step admitted (the old spelling of this same payload):
    -- only now that the chunk has validated, and only the identity — the floor's
    -- sequence, ref and generation are the ones it already holds.
    if rekeyIdentity then g.workflowPlanSemanticTuple = identity end
    -- The acceptance seam, AFTER every acceptance effect (plan resident,
    -- fault cleared, floor raised) so the observer reads settled state.
    -- pcall'd of its own accord rather than inheriting LoadData's: a
    -- collector fault must not cost the acceptance its return value, must
    -- not abort ResolveWorkflowPlans' remaining queue, and must not be
    -- reported as a FILE fault — the file was fine; the observer was not.
    if workflowPlanAcceptObserver then
        pcall(workflowPlanAcceptObserver)
    end
    return true
end

-- Resolve plan chunks that arrived while SavedVariables were still closed.
-- Called from Core:OnInitialize AFTER ResolveAppInfoPolicy — the generation
-- check reads the resolved policy — and mirrors it exactly.
function BBB:ResolveWorkflowPlans()
    if pendingWorkflowPlans == nil then return end
    local queue = pendingWorkflowPlans
    pendingWorkflowPlans = nil
    for _, payload in ipairs(queue) do
        applyWorkflowPlan(self, payload)
    end
end

-- ── The live receive (docs/superpowers/specs/2026-10-14-live-lanes.md § 2) ──
--
-- A live slot (LiveSlots.lua) is a copy of AppData.lua the client loads AFTER
-- PLAYER_LOGIN, so its LoadData calls reach a session whose login file has already
-- been settled. While a slot runs (`BeginLiveReceive` .. `EndLiveReceive`) its chunks
-- are HELD and then applied together: the policy first, through the same sequence
-- floor the login file met, and the slot's task list and prices only when that policy
-- was accepted. A slot older than the login file (`sequence_regression`) or a
-- placeholder (`unsequenced`) therefore lands nothing, and the refusal is the slot's,
-- not the session's: `/bbb status` keeps describing the policy in force, and the
-- receipts lane records no plan refusal a stale slot caused (the login file the
-- desktop app writes beside the slots is where a real one is read).
--
-- `arrivals` names the kinds that landed since the last `LiveResettle`, which is what
-- re-runs the post-login steps for them. ONE local for all of it: this file's main
-- chunk sits close to Lua's 200-local ceiling.
local live = { arrivals = {}, receive = nil }

local function applyData(self, dataType, key, chunk)
    if dataType == "PRICES" then
        -- Stashed UNDECODED under the desktop's literal key (see pendingPrices).
        -- The type check keeps a nil or non-string key a plain no-op instead of a
        -- "table index is nil" throw — which is the one thing the old load-time key
        -- comparison did buy.
        if type(key) == "string" then
            if live.receive then
                live.receive.prices[key] = chunk
            else
                pendingPrices[key] = chunk
                live.arrivals.PRICES = true
            end
        end
        return
    end

    -- THE LENGTH GUARD, before the decode and therefore before any `load()`
    -- (spec §5.6). The plan lane is the one that decodes eagerly at login, so
    -- this is the only place a bound can stand between a file on disk and a
    -- compile: over the cap the chunk is refused whole as `truncated` and
    -- `loadDataChunk` is never reached at all, which is what §11.3 asserts.
    --
    -- Refused QUIETLY rather than raised: an over-length chunk decodes fine as
    -- Lua and is data the addon is designed to skip, not a file it cannot read
    -- — the same line the wrong-SHAPE payloads below are on.
    if dataType == "WORKFLOW_PLAN" and type(chunk) == "string"
        and #chunk > MAX_WORKFLOW_PLAN_CHUNK_CHARS then
        if live.receive then live.receive.unreadable[dataType] = true end
        recordWorkflowPlanFault("truncated")
        return
    end

    local payload, fault = chunk, nil
    if type(chunk) == "string" then payload, fault = loadDataChunk(chunk) end
    -- A chunk that will not compile, cannot be sandboxed, or throws while running is
    -- a FILE fault: the desktop wrote bytes this client cannot read at all, and the
    -- once-per-type report is the only signal the player gets. Raised so LoadData's
    -- pcall reports it. Deliberately distinct from a payload that decodes cleanly but
    -- carries the wrong SHAPE — that is data the addon is designed to skip quietly,
    -- and reporting it would nag on every login for rows it already handles.
    --
    -- A WORKFLOW_PLAN fault additionally lands in the plan family's own rejection
    -- state BEFORE the raise, in the closed plan_rejected vocabulary the receipts
    -- collector consumes: a chunk cut off by the AppData byte budget stops
    -- compiling at end-of-input — the parser's `near '<eof>'` — and is recorded
    -- as `truncated` (exit-matrix row 9); any other unreadable or wrong-shape
    -- chunk is `validation_failed`. Best-effort classification of an error
    -- string, and honestly so: a chunk that is unreadable for a subtler reason
    -- still fails closed, just under the wider name.
    if fault then
        if live.receive then live.receive.unreadable[dataType] = true end
        if dataType == "WORKFLOW_PLAN" then
            recordWorkflowPlanFault(
                tostring(fault):find("<eof>", 1, true) and "truncated"
                    or "validation_failed")
        elseif dataType == "APP_INFO" then
            -- A policy the addon could not read is a policy it refused, and the
            -- once-per-type fault line is gone the moment chat scrolls.
            refuseAppInfo("unreadable")
        end
        error(fault, 0)
    end
    if type(payload) ~= "table" then
        if live.receive then live.receive.unreadable[dataType] = true end
        if dataType == "WORKFLOW_PLAN" then
            recordWorkflowPlanFault("validation_failed")
        elseif dataType == "APP_INFO" then
            refuseAppInfo("unreadable")
        end
        return
    end

    -- A live slot's policy and task list wait for the end of the slot (see `live`).
    if live.receive and (dataType == "APP_INFO" or dataType == "WORKFLOW_PLAN") then
        local held = live.receive[dataType]
        held[#held + 1] = payload
        return
    end

    if dataType == "APP_INFO" then
        -- `key` is deliberately ignored: the collection policy is account-wide and
        -- the renderer always writes "Global".
        --
        -- `collectionGeneration` is a RANDOM account-era nonce (desktop
        -- `sync::new_account_data_generation`, 48 bits of getrandom), and every
        -- desktop reader compares it for EXACT equality. It rotates on an account
        -- boundary, never on a consent toggle, so it does not order policy writes:
        -- two draws put a legitimate new era below the old one about half the time.
        -- The ordering token is `policySequence`, minted by the desktop on policy
        -- writes and persisted here as a floor beside the exact semantic tuple for
        -- that floor. Legacy unsequenced APP_INFO remains valid only while no floor
        -- has ever been accepted; after that, stale/missing/invalid policy bytes are
        -- ignored. On a cold load that leaves no active APP_INFO; in process, the
        -- last accepted in-memory policy remains in force. A corrupt persisted floor
        -- fails closed too: AppData cannot decide how to repair its own rollback
        -- guard.
        if applyAppInfo(self, payload) then live.arrivals.APP_INFO = true end
    elseif dataType == "WORKFLOW_PLAN" then
        -- `key` is deliberately ignored, as APP_INFO's is: a plan is
        -- account-scoped and the renderer always writes "plan". This branch is
        -- the applyData fall-through the design doc names (§3.2) — the ONE
        -- place a plan enters the addon — and it inherits the shared prologue's
        -- decode, sandbox, fault report and payload type check above; the
        -- branch adds no redundant copy of any of them.
        if applyWorkflowPlan(self, payload) then live.arrivals.WORKFLOW_PLAN = true end
    end
end

-- Called by AppData.lua (written by the desktop helper).
--   dataType : "PRICES" | "APP_INFO" | "WORKFLOW_PLAN" | ...
--   key      : data key, e.g. "US/Atiesh-Alliance" or "Global"
--   chunk    : a Lua string "[[return {downloadTime=..,fields={..},data={..}}]]"
function BBB:LoadData(dataType, key, chunk)
    -- Contained PER CALL. AppData.lua is executed by WoW as ordinary addon code
    -- with no pcall around it, so an error raised in here aborts every REMAINING
    -- statement in that file — including a consent revocation the desktop wrote.
    -- The renderer happens to emit APP_INFO first, which hides that; a revocation's
    -- delivery must not depend on the emission order of a file we merely parse, so
    -- the ordering stays an optimization and this pcall is the guarantee.
    local ok, err = pcall(applyData, self, dataType, key, chunk)
    if not ok then reportFault(self, tostring(dataType), err) end
end

function BBB:ResolveAppInfoPolicy()
    if pendingAppInfo == nil then return end
    local queue = pendingAppInfo
    pendingAppInfo = nil
    for _, payload in ipairs(queue) do
        applyAppInfo(self, payload)
    end
end

-- Hold every chunk a live slot hands LoadData until `EndLiveReceive` (see `live`). A
-- second Begin before an End starts over: what the first slot held never lands.
function BBB:BeginLiveReceive()
    live.receive = {
        APP_INFO = {}, WORKFLOW_PLAN = {}, prices = {}, unreadable = {},
        priorRefusal = appInfoRefusal, priorPlanFault = workflowPlanFault,
    }
    return true
end

-- Apply what the slot held, and answer the kinds that landed (a list) and, when the
-- slot landed nothing, the one word `APP_INFO_REFUSALS` names for why. The slot must
-- carry a policy the floor accepts: every render the desktop app writes leads with
-- one, so a slot with none is refused as `unsequenced`, the word the placeholder's
-- empty policy earns. `discard` drops what was held unapplied (a load that failed),
-- answered as `unreadable`.
function BBB:EndLiveReceive(discard)
    local held = live.receive
    live.receive = nil
    if held == nil then return {}, "unsequenced" end
    local refused = nil
    if discard or held.unreadable.APP_INFO then refused = "unreadable" end
    if not refused and #held.APP_INFO == 0 then refused = "unsequenced" end
    for _, payload in ipairs(held.APP_INFO) do
        if refused then break end
        if not applyAppInfo(self, payload) then refused = appInfoRefusal or "unreadable" end
    end
    if refused then
        appInfoRefusal = held.priorRefusal
        workflowPlanFault = held.priorPlanFault
        return {}, refused
    end
    local kinds = { "APP_INFO" }
    local planAccepted = false
    for _, payload in ipairs(held.WORKFLOW_PLAN) do
        if applyWorkflowPlan(self, payload) then planAccepted = true end
    end
    if planAccepted then
        kinds[#kinds + 1] = "WORKFLOW_PLAN"
    else
        workflowPlanFault = held.priorPlanFault
    end
    local anyPrices = false
    for key, chunk in pairs(held.prices) do
        pendingPrices[key] = chunk
        anyPrices = true
    end
    if anyPrices then kinds[#kinds + 1] = "PRICES" end
    for _, kind in ipairs(kinds) do live.arrivals[kind] = true end
    return kinds, nil
end

-- The kinds LoadData has landed since the last `LiveResettle`, as a list, cleared.
function BBB:TakeLiveArrivals()
    local kinds = {}
    for _, kind in ipairs({ "APP_INFO", "WORKFLOW_PLAN", "PRICES" }) do
        if live.arrivals[kind] then kinds[#kinds + 1] = kind end
    end
    live.arrivals = {}
    return kinds
end

-- AppData.lua is arbitrary Lua run in the addon sandbox before any consumer, so
-- `BBB.appInfo` is whatever that file assigned — a number indexes fatally, inside
-- a safecalled bootstrap that swallows the error.
local function policy(self)
    local p = self.appInfo
    if type(p) ~= "table" then return nil end
    return p
end

--- The install's region as the HELPER read it (`.build.info`'s Branch row for this
--- install, written as `APP_INFO.clientRegion`), or nil. "US" and "EU" are the only
--- values the helper's `branch_to_region` produces, and anything else is refused.
---
--- INSTALL METADATA, NEVER AUTHORIZATION, and deliberately NOT in
--- `appInfoSemanticTuple`: it opens no lane and no consent predicate reads it, so an
--- equal-sequence re-render that names or corrects it is the same policy rather than
--- a fingerprint mismatch that disarms every lane. Its one reader is
--- Constants.lua's region resolution, as a Forever-only fallback for a region id the
--- client's own map leaves unmapped.
function BBB:HelperClientRegion()
    local p = policy(self)
    local region = p and p.clientRegion
    if region == "US" or region == "EU" then return region end
    return nil
end

--- The highest per-envelope `svSchema` the helper's SavedVariables parser reads
--- (`APP_INFO.maxSvSchema`, rendered from its own `MAX_SUPPORTED_SV_SCHEMA`), or 2.
---
--- It decides ONE thing: whether the scan export may be written in the packed shape
--- (`BBB.SCAN_SV_SCHEMA_PACKED`), which a helper that never advertised a reader for
--- it must never meet. So every unknown reads as 2 — the shape every shipped helper
--- reads and the one the addon wrote before the field existed: absent (a fresh
--- install, a helper that predates the field, the packaged placeholder), and every
--- value a hand-edited AppData.lua can carry where the helper can only write an i64 —
--- a string, a fraction, zero, a negative, a non-finite number, anything past 2^53.
---
--- A CAPABILITY, NEVER AUTHORIZATION, and deliberately NOT in `appInfoSemanticTuple`
--- (nor in the helper's policy fingerprint): it opens no lane and no consent predicate
--- reads it, so the equal-sequence re-render that adds it after a helper update — or
--- drops it after a downgrade — is the same policy rather than a mismatch that refuses
--- the whole payload and disarms every lane.
function BBB:HelperMaxSvSchema()
    local p = policy(self)
    local advertised = p and p.maxSvSchema
    if validSafeInteger(advertised) then return advertised end
    return 2
end

--- How many live slots the desktop app keeps beside this install (`APP_INFO.liveSlots`,
--- docs/superpowers/specs/2026-10-14-live-lanes.md § 2), or nil when it keeps none: a
--- desktop app that predates the lane writes no key, and the addon then never touches a
--- slot. Held to 1 .. `BBB.LIVE_SLOT_COUNT`, the slot names this build can spell.
---
--- A CAPABILITY like `maxSvSchema` and outside `appInfoSemanticTuple` for its reason: the
--- equal-sequence re-render that adds it after an update is the same policy.
function BBB:HelperLiveSlots()
    local p = policy(self)
    local count = p and p.liveSlots
    local most = tonumber(BBB.LIVE_SLOT_COUNT) or 24
    if validSafeInteger(count) and count <= most then return count end
    return nil
end

--- The seconds each live slot's window spans (`APP_INFO.liveSlotWindowSeconds`), or nil.
--- Held to one minute .. one day: outside that no window names a slot the desktop app
--- refreshes. Outside the semantic tuple, as `HelperLiveSlots` is.
function BBB:HelperLiveSlotWindowSeconds()
    local p = policy(self)
    local seconds = p and p.liveSlotWindowSeconds
    if validSafeInteger(seconds) and seconds >= 60 and seconds <= 86400 then
        return seconds
    end
    return nil
end

--- The desktop app install's paste token (`APP_INFO.pasteToken`, live-lanes spec § 4), or
--- nil: 32 lowercase hex characters the helper mints once and writes into every file it
--- renders and onto every price string it copies. `/bbb paste` admits a string only when
--- its token is this one, so text copied by another install of the desktop app imports
--- nothing, and a standalone install (no helper has written) admits no paste at all.
--- A CAPABILITY like `HelperLiveSlots`, outside `appInfoSemanticTuple` for its reason.
function BBB:HelperPasteToken()
    local p = policy(self)
    local token = p and p.pasteToken
    if type(token) == "string" and #token == 32 and not token:find("[^0-9a-f]") then
        return token
    end
    return nil
end

--- Whether the desktop app reads the screen-export strip off this game's window
--- (`APP_INFO.screenCapture`, docs/superpowers/specs/2026-10-14-live-lanes.md § 5): its
--- kill switch, a build that can capture, and the player's own Settings switch, all on.
--- Only an explicit `true` counts, so a desktop app that predates the key, or one whose
--- player turned reading off, gets no strip drawn for a reader that is not there.
--- A CAPABILITY like `liveSlots`, outside the semantic tuple for its reason.
function BBB:HelperScreenCapture()
    local p = policy(self)
    return p ~= nil and p.screenCapture == true
end

--- The newest scan stamp the desktop app has received off the game window for market
--- `key` (`APP_INFO.screenReceivedThrough[key]`), or nil. An acknowledgement of what
--- reached the desktop app, never an authorization, and outside the semantic tuple like
--- the upload acknowledgements.
function BBB:HelperScreenReceivedThrough(key)
    local p = policy(self)
    local received = p and p.screenReceivedThrough
    if type(key) ~= "string" or type(received) ~= "table" then return nil end
    local ok, stamp = pcall(function() return received[key] end)
    if ok and validSafeInteger(stamp) then return stamp end
    return nil
end

-- The wire contract is a positive SAFE integer (packages/protocol
-- positiveSafeInteger), and the desktop can only ever write an i64 — but a
-- hand-edited or corrupt AppData.lua can carry 1.5 or 1e999, which `> 0` alone
-- accepts. The value is copied verbatim onto every envelope, so a fraction or a
-- non-finite generation 422s the upload; the watermark then never advances and the
-- same rejected batch retries forever. Names.lua applies the same shape to item ids.
--
-- STORE AND COMPARE AS A NUMBER, NEVER AS TEXT. The generation is a random 48-bit
-- nonce, so it routinely needs 15 significant digits (max 281474976710655). WoW's
-- SavedVariables writer round-trips it exactly, but Lua's own number→string is
-- %.14g on both PUC 5.1 and LuaJIT: `tostring(281474976710655)` yields
-- "2.8147497671066e+14", which reparses as 281474976710660. So never tostring it,
-- concatenate it, print it, or build a string key from it — about two thirds of the
-- 48-bit space corrupts silently that way. The `g < 2 ^ 53` bound below is where
-- integer identity in a double actually ends and must not be tightened.
local function validGeneration(g)
    return validSafeInteger(g)
end

-- The validated account/consent epoch, or nil. Envelope writers stamp THIS rather
-- than reading appInfo.collectionGeneration directly, so an out-of-contract value
-- can never reach an upload envelope.
function BBB:CollectionGeneration()
    local p = policy(self)
    local g = p and p.collectionGeneration
    if validGeneration(g) then return g end
    return nil
end

-- Has the desktop app ever written its policy to THIS install? Distinct from "it
-- wrote one and every lane is off", and the difference is what a player is told.
--
-- The packaged AppData.lua omits every policy key ON PURPOSE (its own header argues
-- why: writing explicit falses would make the shipped file byte-indistinguishable
-- from a revocation, so a third-party addon manager that clobbers it would destroy
-- every unsynced capture on the next login). The helper's renderer, by contrast,
-- always emits `collectionGeneration=` and emits a lane key for every lane that has
-- anything to say — a REVOCATION is an explicit `false`. So "no generation AND not
-- one of the three lane keys present" is the packaged placeholder's signature, and
-- the discriminator already exists in the file format by design rather than needing
-- to be added to it.
--
-- Both halves are required. Generation alone would misread a helper write whose
-- generation fell out of contract (the renderer emits `nil` there while the lane keys
-- stand); lane keys alone would misread a helper that is withholding all three
-- lanes. Together they say only one thing: nothing from the app has landed here.
--
-- A missing or non-table appInfo answers the same way — AppData.lua absent, or a
-- LoadData that never ran — because it is the same situation for the player.
--
-- Consent is NOT decided here and must not be: every predicate above already fails
-- closed on exactly this state. This answers WHY, for the two status surfaces that
-- were telling the player to enable sharing in an app where it is already enabled.
function BBB:CollectionPolicyUnwritten()
    local p = policy(self)
    if p == nil then return true end
    if p.collectionGeneration ~= nil then return false end
    return p.marketCollectionEnabled == nil
        and p.characterCollectionEnabled == nil
        and p.localGoldCaptureEnabled == nil
end

-- Is this install running WITHOUT the desktop app — STANDALONE (owner 2026-09-29,
-- "the individual addons need to fully function without the desktop app"; built
-- 2026-10-09 with the website's own download)? True only where no helper has EVER
-- written here: no policy in AppData.lua (`CollectionPolicyUnwritten`) AND no
-- `appDataPolicySequenceFloor` in the account's SavedVariables.
--
-- BOTH HALVES, and the floor is the one that carries the weight. The placeholder's
-- signature alone is also what a HAND-REPLACED install reads: a player who extracts
-- the downloaded ZIP over a folder the helper manages loads the same `return {}` —
-- but there the floor the helper's first sequenced policy persisted is still on disk,
-- `applyAppInfo` refuses the placeholder as "unsequenced", and every lane stays shut
-- until the helper's next sync rewrites the file. That install is NOT standalone: the
-- player HAS the app, the wait is the honest sentence, and it keeps today's shut-lane
-- behaviour (`CMD_STATUS_POLICY_REFUSED_UNSTAMPED` names it). The floor is written
-- only by an accepted SEQUENCED policy, so its absence is the one fact on disk that
-- says no helper has ever been here.
--
-- FAIL CLOSED ON EVERY UNKNOWN: no database yet (AppData.lua runs at file load, before
-- AceDB opens the floor's store — the queue below), a `db.global` that cannot be read,
-- or a floor that is present but unreadable all answer false, because a floor this
-- function cannot read is still a floor somebody wrote.
--
-- WHAT IT OPENS is a LOCAL lane and nothing else: the scan sweep (`ScanSweepAllowed`
-- below) feeds the player's own scan-fresh prices into a store the helper never reads,
-- and nothing it captures is ever uploaded. It grants no consent — every predicate
-- above still answers false here, since none of them can hold without a generation —
-- and it is read at CALL time, never captured, so the install leaves standalone mode on
-- the first `/reload` after a helper writes its policy.
function BBB:IsStandalone()
    if not self:CollectionPolicyUnwritten() then return false end
    local g = appInfoStore(self)
    if not g then return false end
    return g.appDataPolicySequenceFloor == nil
end

-- Fetch a db.global sub-table, healing a corrupt one first. AceDB's copyDefaults
-- creates a MISSING key but leaves a pre-existing truthy non-table scalar (a
-- hand-edited or partially recovered SavedVariables file) uncoerced, so `t = t or
-- {}` does not heal it and the first index throws — inside a safecalled event
-- handler, which swallows it, so the lane simply stops with no error and no
-- in-game signal while the desktop keeps reporting a healthy sync. Mirrors
-- Names.lua bucketFor.
--
-- The `type(g)` guard is one level UP, and it is not the same defence: the SECTION
-- itself can be the scalar. Usually AceDB raises on that while `self.db.global` is
-- being evaluated — one call too early for this function, which is why every slash
-- handler reading it pcalls the call rather than the result (Core.lua's status arm,
-- Collectors.lua's globalSection). What this closes is the shape where the raise
-- does not happen: a db whose `global` was rawset to a scalar and cached, where
-- `g[name]` reads fine on a string and the HEAL below is the throw. Answering nil
-- rather than replacing it — a section is the whole account's data, and this
-- function's mandate stops at one sub-table.
function BBB:GlobalTable(name)
    local g = self.db and self.db.global
    if type(g) ~= "table" then return nil end
    if type(g[name]) ~= "table" then g[name] = {} end
    return g[name]
end

-- Fetch a db.profile sub-table, or nil where it cannot be read. GlobalTable's
-- sibling one section over, and deliberately NOT its twin: the three differences
-- below are the whole of what a PROFILE section is, and each one was a separate
-- local reader before this function existed (Core.lua's profileTable, Tooltip.lua's
-- tooltipLineEnabled, AuctionTab's two cells, Scanner's scannerPrefs and its inline
-- copy — six shapes for one contract, agreeing on nothing but their intent).
--
-- THE READ IS PCALL'D, because `db.profile` can RAISE where `db.global` cannot.
-- AceDB keeps the profile at `sv.profiles[profileKey]` and layers the defaults over
-- whatever the saved file holds, so a hand-edited or partially recovered section
-- throws while it is being EVALUATED — one call before any value exists to
-- type-check, which is why no chain of `type()` guards can stand in front of it.
-- `db.global` is reached through a reference the library rawset at first access, so
-- the function above needs no containment and has none.
--
-- THE WHOLE RESOLUTION IS INSIDE, `[name]` included. A pcall contains exactly the
-- read it wraps: with only `db.profile` contained, a section that IS a table but
-- carries a raising `__index` — a third-party layer over the saved variables — threw
-- anyway. It threw at the READ in five of the six local copies, and in the sixth
-- (Core's, the only one that pcall'd) at the CALLER's own `profile[name]`, one step
-- outside the containment: relocated rather than contained, which is the shape this
-- boundary is drawn to close. Leaves stay outside, so a caller reading `.enabled` off
-- what comes back still owns the containment for that last step (Tooltip.lua's hook
-- is the one that does, and says so).
--
-- IT HEALS NOTHING, and that is where the mirror deliberately stops. A `db.global`
-- sub-table is an addon-owned data container, so replacing a corrupt one with `{}`
-- loses nothing that was readable. A profile sub-table is the PLAYER'S STORED
-- CHOICE: `{}` reads back as `enabled = nil`, which is the addon deciding a
-- preference from a byte it could not read and then writing that decision to disk.
-- It would also erase the distinction every surface above this states out loud —
-- CMD_CLOSED_SCANNER_UNREADABLE and CMD_CLOSED_TOOLTIP_UNREADABLE say "unreadable",
-- and unreadable is not "off". The restraint one level up ("a section is the whole
-- account's data") is the same rule read one level down: a preference sub-table is
-- the whole of a preference.
--
-- `readProfileSection` is a shared upvalue rather than a closure built per call:
-- this runs on the status path and on the tooltip hook, which Retail re-enters
-- several times a second, and a pcall that allocates to protect a field read is a
-- worse trade than the one it is preventing. `db` is tested rather than left to the
-- pcall for the neighbouring reason — no database yet is a state every fresh install
-- passes through, and answering it plainly keeps the exceptional path exceptional.
-- THAT TEST IS NOT LOAD-BEARING, and saying so is the point: `pcall` already answers
-- false on `nil.profile`, so deleting the line leaves the whole suite green. It stays
-- for cost and for reading order, not for safety — defend it for that reason or not
-- at all.
--
-- CALLERS SPLIT ON THE GUARD, and both halves are deliberate: Core, Tooltip and
-- AuctionTab write `X.ProfileTable and X:ProfileTable(…)` because that is the idiom
-- those files already use for every cross-file read, while Scanner's six sites call
-- it bare, as they call every other Bridge method. Neither guard is exercised by any
-- test — this file is in every TOC, so there is no state a suite can build where
-- the method is missing. They describe the one state that could: a Bridge.lua that
-- failed to load, where the guarded three degrade to "preference unreadable" and
-- Scanner's six raise instead (two of them inside scheduleGuarded's pcall). That is
-- an addon already broken either way, which is why the split is not worth
-- normalising — and why the eight guards are not dead weight to be tidied away.
local function readProfileSection(db, name)
    return db.profile[name]
end

function BBB:ProfileTable(name)
    local db = self.db
    if not db then return nil end
    local ok, section = pcall(readProfileSection, db, name)
    if ok and type(section) == "table" then return section end
    return nil
end

function BBB:MarketCollectionConsented()
    local p = policy(self)
    return p ~= nil
        and p.marketCollectionEnabled == true
        and validGeneration(p.collectionGeneration)
end

function BBB:ScanCollectionAllowed(region)
    return self:MarketCollectionConsented() and self:IsScanUploadSupported(region)
end

-- May this client run an auction-house SWEEP at all? The scan-permission seam every
-- sweep entry asks (`Scanner.lua`'s automatic start, its `/bbb scan` and its retry;
-- `ReplicateScan.lua`'s visit and its write), and the one place the standalone lane
-- is opened.
--
-- TWO WAYS IN, and they are DISJOINT. A consented install sweeps for the upload, as it
-- always has (`ScanCollectionAllowed`). A STANDALONE install (`IsStandalone`) sweeps
-- for its own scan-fresh prices, and `StoreExport` writes that sweep into the local
-- store the helper never reads instead of the upload export — so nothing a
-- standalone sweep captures can be uploaded, by this helper or any later one. The two
-- cannot both hold: standalone requires no policy, and consent requires one.
--
-- THE SAME CAPABILITY on both arms, `IsScanUploadSupported`, which is the flavor gate
-- the scan lanes have always opened on: TBC, MoP Classic, Season of Discovery and WoW
-- Forever on US/EU. Retail is never in it — the Classic-only scan path — and neither
-- are plain Era and Hardcore, whose realms have no price pool for a sweep to fill.
--
-- An UPLOAD question is never this one. What a sweep may put on the wire, and the
-- Classic grant's renewal exemption in `StoreExport`, still ask `ScanCollectionAllowed`.
function BBB:ScanSweepAllowed(region)
    if self:ScanCollectionAllowed(region) then return true end
    return self:IsStandalone() and self:IsScanUploadSupported(region)
end

function BBB:BmahCollectionAllowed(region)
    return self:MarketCollectionConsented() and self:IsBmahUploadSupported(region)
end

-- The RAW character-sync consent bit, the twin of MarketCollectionConsented above and
-- published for the same reason: a SENTENCE about the player's own setting has to be
-- able to ask about the setting alone. `CharacterCollectionAllowed` ANDs capability
-- in, correctly — nothing may upload on a client with no lane whatever the player
-- consents to — but a readout that derived "character sync is off" from the folded
-- predicate told every Wrath, Cataclysm and plain-Era player that they had switched
-- off a lane they had switched ON, and sent them to change the one thing they cannot.
-- Never a gate: only `CharacterCollectionAllowed` authorizes an upload.
function BBB:CharacterCollectionConsented()
    local p = policy(self)
    return p ~= nil
        and p.characterCollectionEnabled == true
        and validGeneration(p.collectionGeneration)
end

function BBB:CharacterCollectionAllowed(region)
    return self:CharacterCollectionConsented() and self:IsCharacterUploadSupported(region)
end

-- Local-only gold capture (feature F2). Gated on the SEPARATE, weaker
-- localGoldCaptureEnabled flag the desktop writes from `local_gold_capture OR
-- character_sync_consent`. It authorizes ONLY the minimal gold capture (Gold.lua),
-- never inventory/auctions — and never any upload (the desktop drain stays gated on
-- character-sync consent).
--
-- Deliberately FLAVOR-AGNOSTIC: unlike the upload lanes it does NOT filter by
-- IsCharacterUploadSupported. Identity + gold is meaningful on every client the addon
-- runs on, so the offline net-worth view must cover Vanilla Classic Era and Hardcore
-- too — not just the upload-eligible Retail/TBC/MoP/SoD set. The only capability
-- requirement is a resolvable region (GetUploadRegionKey), which keys the record; the
-- HC-/SoD- special-mode prefix that region carries keeps isolated economies distinct.
-- Upload eligibility is enforced separately, downstream.
function BBB:LocalGoldCaptureAllowed(region)
    region = region or self:GetUploadRegionKey()
    local p = policy(self)
    return p ~= nil
        and p.localGoldCaptureEnabled == true
        and validGeneration(p.collectionGeneration)
        and region ~= nil
end

-- The FOURTH consent lane: task-sync/receipts (workflow-plans design §3.5). It
-- authorizes RECEIPT CAPTURE — the WorkflowReceipts collector (ECW-W1-10) writes
-- evidence rows only under it — and deliberately nothing else: plan DOWNLOAD and
-- the `/bbb tasks` display are delivery, not collection, and are not gated here
-- (the same axis split the price lane draws between consent and entitlement).
--
-- A payload without the key answers false — a missing lane is OFF, fail-closed,
-- which is exactly what a pre-v2 helper's four-field APP_INFO produces — and,
-- like every lane, it is never cross-gated: no other lane's consent opens it and
-- it opens no other lane.
--
-- Deliberately FLAVOR-AGNOSTIC, like LocalGoldCaptureAllowed minus even the
-- region requirement: plans deliver on every flavor (design §5), receipts are
-- evidence about those plans, and upload eligibility is the helper's decision at
-- drain time, not this predicate's.
function BBB:TaskSyncAllowed()
    local p = policy(self)
    return p ~= nil
        and p.taskSyncEnabled == true
        and validGeneration(p.collectionGeneration)
end

-- The FIFTH consent lane: `ledger` (ruling D-B.2), the player's own transaction
-- evidence. Its own purpose, its own policy version, its own key — never
-- `taskSyncEnabled` reused, which is the cross-gating ADR 0022 D5 forbids: a
-- money fact that is both a task receipt and ledger evidence is recorded on both
-- lanes independently, and revoking one must not close the other.
--
-- It authorizes the DRAIN and nothing else. `Ledger.lua` writes observations to
-- the player's own disk always (mail invoices are the one evidence source
-- destroyed by use — `GetInboxInvoiceInfo` answers only for an unread mail — so
-- gating capture would lose every sale between install and the player finding
-- the consent card), and this predicate decides only which of those rows the
-- helper may read. The in-game Ledger view reads local rows regardless.
--
-- Flavor-agnostic, like TaskSyncAllowed and for the same reason: the player's
-- own transactions happen on every client the addon runs on, and upload
-- eligibility is the helper's decision at drain time, not this predicate's.
function BBB:LedgerSyncAllowed()
    local p = policy(self)
    return p ~= nil
        and p.ledgerSyncEnabled == true
        and validGeneration(p.collectionGeneration)
end

-- The `ledger` lane's capture floor: the highest evidence stamp already on disk
-- when the lane was last GRANTED. Rows at or below it belong to a policy
-- interval nobody authorised and never drain.
--
-- ZERO IS THE ANSWER FOR EVERY UNKNOWN, and zero means "no floor" — the state a
-- lane granted before any row existed is in, and the state a pre-1.16.0 helper
-- that renders no such key leaves this at. An out-of-contract value reads as
-- zero rather than as a repaired number: a floor is what SUPPRESSES a drain, so
-- rounding junk into a floor would silently suppress more or less history than
-- the helper meant, and the honest reading of an unreadable stamp is that the
-- helper said nothing. Held to the same positive-safe-integer contract every
-- other stamped instant off this file is (`validSafeInteger`), because a hand
-- edited AppData.lua can carry 1.5 or `1/0` where the desktop can only write an
-- i64.
--
-- Read at CALL time from the accepted policy, exactly as the lane predicates
-- above read theirs — a floor advance must reach a store that is already
-- running, and there is no second copy to keep in step.
--
-- DELIBERATELY NOT IN `appInfoSemanticTuple`, for the reason the two
-- `*UploadedThrough` watermarks are not: the helper's own policy fingerprint
-- (sync.rs `app_data_policy_fingerprint`) sees the lane STATES and not this, and
-- the helper settles a swept floor in a SECOND settings write after the grant.
-- So a floor advance can arrive at an unchanged `policySequence`, and a floor in
-- the tuple would make that ordinary re-render a whole-payload refusal — every
-- lane disarming because a grant finished settling. The lane KEY belongs in the
-- tuple and is already there (v3); this does not.
function BBB:LedgerCaptureFloor()
    local p = policy(self)
    local floor = p and p.ledgerCaptureFloor
    if validSafeInteger(floor) then return floor end
    return 0
end

-- The `tasks` lane's capture floor: the same fact as the reader above about the
-- receipts queue — the highest receipt `clientObservedAt` already on disk when
-- that lane was last GRANTED. Rows at or below it belong to a policy interval
-- nobody authorised, and the helper's own send-time permit refuses them
-- (`sync.rs`'s `receipt_within_consent` sends only `observed_at > floor`, over a
-- floor `settings.rs` only ever RAISES), so they can never drain in any future
-- policy state. `WorkflowReceipts.lua` drops them once per floor advance.
--
-- Every clause of `BBB:LedgerCaptureFloor`'s contract holds here for the same
-- reasons: ZERO IS THE ANSWER FOR EVERY UNKNOWN and zero means "no floor" (the
-- state a lane granted before any row existed is in, and the state a helper that
-- renders no such key leaves this at); an out-of-contract value reads as zero
-- rather than as a repaired number, because a floor is what SUPPRESSES rows and
-- rounding junk into one would fence off more or less history than the helper
-- meant; the value is held to the same positive-safe-integer shape every other
-- stamped instant off this file is, because a hand-edited AppData.lua can carry
-- 1.5 or `1/0` where the desktop can only write an i64; and it is read at CALL
-- time from the accepted policy, so a floor advance reaches a store that is
-- already running with no second copy to keep in step.
--
-- DELIBERATELY NOT IN `appInfoSemanticTuple` (WIRE-33 D-2, and savedvars.rs says
-- the same on the field itself): the helper settles a swept floor in a SECOND
-- settings write after the grant, so it arrives at an UNCHANGED `policySequence`,
-- and a tuple member would turn that ordinary re-render into a whole-payload
-- refusal — every lane disarming because a grant finished settling. The lane KEY
-- (`taskSyncEnabled`) is the policy fact and is already in the tuple; this is not.
function BBB:ReceiptsCaptureFloor()
    local p = policy(self)
    local floor = p and p.receiptsCaptureFloor
    if validSafeInteger(floor) then return floor end
    return 0
end

-- Is this bucket's delivered window still open?
--
-- FAIL CLOSED on every unknown: a bucket that carries no expiry (an AppData.lua
-- written before the window existed, whose desktop will never come back to
-- revoke it), one whose expiry is out of contract, and a client that publishes
-- no clock at all — BBB:ServerNow answers nil there rather than 0, and an
-- unknown clock cannot show a window to be open. `now < expiresAt` and not `<=`:
-- the stamped instant is the first one the window is NOT open for.
--
-- A clock AT OR BELOW the epoch is that same unknown wearing a number, and it is
-- checked here rather than DELEGATED to ServerNow. That accessor now normalizes a
-- non-positive clock to nil itself (Constants.lua's `usableClock`), so this arm is
-- deliberate redundancy rather than the last line of defence it once was — and it
-- stays, because this is the one gate that stands between a file on disk and an
-- in-game price, and a gate that must never widen does not inherit its own
-- contract from a producer in another file. Without it, `now = 0` reads less than
-- every in-contract expiry ever written, i.e. every relic on disk open. The arm is
-- covered at ITS OWN level rather than through the accessor that can no longer
-- produce the value: test_entitlement's
-- `the_window_gate_refuses_a_non_positive_clock_of_its_own_accord` stubs
-- BBB:ServerNow directly, so deleting this line fails a test.
--
-- The clock is held to POSITIVITY only and not to validExpiry's full
-- contract: integer-ness and the 2^53 bound are promises the WIRE made about a
-- delivered stamp, and a client clock is not that value. What this cannot close is
-- a clock that is merely WRONG — a machine reading 2001 opens a window as readily
-- as one reading 0 — and nothing on this side can, since the addon has no second
-- source of time. That is why the STAMP, the half a file writer can choose, is the
-- half held to the strict rule.
--
-- AND A HORIZON, which `validExpiry` cannot supply: its bound is 2^53, roughly 286
-- million years, so a stamp that passes it is not thereby a plausible one. The gate
-- above holds "has this window ended"; this arm holds "could a conforming desktop
-- have written this window at all". Without it ONE hand edit of `expiresAt` in a
-- chunk the player legitimately received converted a three-hour entitlement into a
-- permanent one — the data goes stale but never goes away, so the surface silently
-- stops being time-boxed, which is the opposite of what `Constants.lua` claims about
-- a stale file. The DISTANCE is what is bounded and never the stamp as an absolute:
-- a stamp only means anything against the clock it is read at.
--
-- REFUSED rather than clamped, deliberately. A window past the horizon is evidence
-- the file was not written by a conforming desktop, and this lane's stated posture is
-- fail-closed on every unknown; a clamp would serve a chunk whose provenance is in
-- doubt and hide the evidence while doing it.
--
-- The distance comes from `BBB.PriceWindowMaxSeconds()` (Constants.lua) so this lane
-- and the scan-fresh lane cannot drift into two horizons; that accessor owns the
-- hard maximum a replaced `AppData.lua` cannot lift.
local function windowIsOpen(self, bucket)
    if type(bucket) ~= "table" then return false end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or now <= 0 then return false end
    local continuous = false
    if bucket.deliveryMode == "continuous" and bucket.gameVersion == "forever"
        and type(self.GetGameVersion) == "function"
    then
        local ok, version = pcall(self.GetGameVersion, self)
        continuous = ok and version == "forever"
    end
    -- Continuous delivery has no retraction instant.  An expiry beside the exact
    -- continuous provenance is a contradictory, malformed payload, not a finite
    -- fallback: accepting its open-ended half would let a writer bypass the finite
    -- gate, while accepting its finite half would silently repair a wire fault.
    if continuous then return bucket.expiresAt == nil end
    local expiresAt = bucket.expiresAt
    if not validExpiry(expiresAt) then return false end
    if not (now < expiresAt) then return false end
    local horizon = BBB.PriceWindowMaxSeconds and BBB.PriceWindowMaxSeconds()
    -- Feature-detected like every other cross-file read here: a build whose
    -- Constants.lua failed to publish the accessor keeps the pre-horizon behaviour
    -- rather than losing every price. A non-number answer is treated the same way.
    if type(horizon) ~= "number" or horizon ~= horizon then return true end
    return (expiresAt - now) <= horizon
end

-- Ceiling on a formattable copper amount: an order of magnitude past the
-- per-character gold cap (9,999,999g 99s 99c ≈ 1e11 copper), so no real price or
-- balance can reach it. Rejecting only the single value math.huge left every FINITE
-- absurdity through, and the "%d" conversion of an out-of-range double renders
-- exactly the nonsense the guard exists to stop — 1e300 comes out as
-- "9223372036854775807g 0s 0c", which reads like a real market price.
local MAX_COPPER = 10 ^ 12

-- ── The second source, and the rule that arbitrates between them ────────────
--
-- A player's own completed auction-house sweep is a reading of that market and it
-- is on this device the moment the sweep banks it (owner directive 2026-09-01).
-- Delivery cannot be: the desktop uploads, the server accepts, the desktop fetches
-- and rewrites AppData.lua, and WoW sources that file at addon LOAD and at no other
-- moment — so the soonest a scanned realm is priced through delivery is the next
-- /reload. Scanner.lua owns the snapshot and its own read-time window check
-- (`openScanPrices` there, a deliberate mirror of `currentBucket` rather than a
-- share of it); what lives HERE is which source a given item's given FIGURE is
-- drawn from.
--
-- IT LIVES IN THE SHARED ACCESSORS BECAUSE BOTH SURFACES READ THROUGH THEM. The
-- item tooltip and the bag total price the same item from the same call, so a rule
-- kept anywhere else is a rule the two can disagree about — and a bag total built
-- from delivered buyouts under a tooltip showing scanned ones is the addon
-- contradicting itself on one screen.
--
-- FEATURE-DETECTED AT CALL TIME. This file loads on every client and Scanner.lua on
-- four (Vanilla, TBC, Mists and WoW Forever); on Retail these
-- accessors are simply absent, which is the same structural discriminator
-- `StartScan`'s absence already provides.

-- When the delivered bucket's data was read, or nil when it cannot say.
--
-- `observedAt` and nothing else. The age row falls back to `downloadTime`
-- (addMetadataLine), and that is right for a sentence about age: it is the one stamp
-- the chunk still carries. It is wrong for arbitration, because the two are different
-- instants — `observedAt` is when the MARKET was observed and `downloadTime` when the
-- desktop FETCHED the payload — and on the Classic lane that fetch always follows the
-- upload of the sweep that earned the window. Counted as an observation, it made a
-- chunk with no observation stamp (an older helper, or one whose stamp the renderer
-- dropped as out of contract) the newer reading of every item it carried, however old
-- its data. Without `observedAt` the delivery cannot prove it is newer, so it yields
-- (arbitrateBuyout's provable-beats-unprovable rule).
--
-- Held to `validExpiry`'s shape, which is not a pun on the name: both are the same
-- class of value — a positive SAFE integer of epoch seconds, carried verbatim from a
-- file anyone can edit — and this one decides which of two sources a player reads,
-- so `1/0` (fresher than every stamp for ever) is exactly as inadmissible here as it
-- is there.
local function deliveredStamp(bucket)
    if validExpiry(bucket.observedAt) then return bucket.observedAt end
    return nil
end

-- The scan-fresh source's answer for one item: its figure (nil when the sweep did
-- not list it), the sweep's stamp, and when the source stops answering. The two
-- stamps come back whenever the source is OPEN, whether or not it holds the item —
-- the same separation of "no reading" from "not in the reading" the delivered
-- lane's own trailing returns draw.
-- The addon's own kill switch, read at CALL time and never captured, so a client
-- that throws it mid-session stops drawing on its next hover rather than at its next
-- /reload. It GRANTS NOTHING — with no delivered chunk and no banked sweep there is
-- nothing to draw either way — and it TAKES EVERYTHING, which is the half this
-- accessor exists to make true of the shared readers rather than only of the two
-- surfaces that draw through them.
--
-- Read HERE and at the render sites both. `Tooltip.lua` and `Bags.lua` keep their own
-- checks as defence in depth; what they cannot be is the ONLY reading, because then
-- "the switch severs every source" is a property of exactly the two files that
-- happen to consume these accessors today and stops being true the day a third one
-- does.
local function priceDeliveryEnabled(self)
    return self.IN_GAME_PRICE_DELIVERY_ENABLED and true or false
end

local function scanSource(self, itemId)
    if not priceDeliveryEnabled(self) then return nil end
    if type(self.ScanPriceFor) ~= "function" then return nil end
    local value, at, endsAt, open, continuous = self:ScanPriceFor(itemId)
    -- Backward compatibility for a co-resident/older Scanner implementation and
    -- for the narrow test seams that predate the explicit presence bit.
    if open == nil then open = endsAt ~= nil end
    return value, at, endsAt, open, continuous
end

local function scanWindowEnd(self)
    if not priceDeliveryEnabled(self) then return nil end
    if type(self.ScanPriceWindowExpiresAt) ~= "function" then return nil end
    return self:ScanPriceWindowExpiresAt()
end

local function scanSourceState(self)
    if not priceDeliveryEnabled(self) then return false, nil, false end
    if type(self.ScanPriceSourceOpen) == "function" then
        local open, continuous = self:ScanPriceSourceOpen()
        if open then return true, scanWindowEnd(self), continuous and true or false end
        return false, nil, false
    end
    local endsAt = scanWindowEnd(self)
    return endsAt ~= nil, endsAt, false
end

local function continuousDelivery(self, bucket)
    if type(bucket) ~= "table" or bucket.deliveryMode ~= "continuous"
        or bucket.gameVersion ~= "forever" or type(self.GetGameVersion) ~= "function"
    then
        return false
    end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "forever"
end

local function deliveredItemStamp(self, bucket, itemId)
    local stamps = type(bucket) == "table" and bucket.itemObservedAt or nil
    local stamp = type(stamps) == "table" and stamps[itemId] or nil
    if not validExpiry(stamp) then return nil end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or now <= 0 or stamp > now then return nil end
    return stamp
end

-- A copper amount a surface would actually render, or nil.
--
-- THE VALIDATION IS LOCAL AND NUMERIC — deliberately NOT a `FormatMoney` call, and
-- the reason is cost on the two hottest paths in the addon. This runs once per
-- arbitrated item: on Retail's tooltip, which `GameTooltip_OnUpdate` re-dispatches
-- five to ten times a second while a tooltip is up, and on every priced bag slot of
-- every `BAG_UPDATE_DELAYED`. `FormatMoney` allocates a `("%dg %ds %dc"):format(...)`
-- string it then throws away, and the caller re-formats the very same value through
-- `FormatMoneyIcons` — which calls `FormatMoney` again. Measured on this branch
-- before the change: 3 `FormatMoney` calls for ONE Retail dispatch that has no
-- scanner at all (main: 2), and 41 for a Classic 20-slot delivered-only bag walk
-- (main: 21) — a cost regression on the path this change's own acceptance criterion
-- calls byte-compatible.
--
-- IT IS THE SAME PREDICATE, arm for arm, and that is what keeps "this source HAS the
-- item" meaning the same thing here as at the surface that draws the result:
-- `tonumber` coercion, the NaN refusal, non-negative, the shared plausibility
-- ceiling, and the floor. `FormatMoney` stays the one renderer and the one validator
-- for anything that reaches a surface; this is an arithmetic pre-filter in front of
-- it, not a second copy of a rule that could drift — a value this admits and
-- `FormatMoney` would refuse cannot exist, because the tests below pin the pair.
--
-- Dropping the call also closes the fallback arm that stood here for a co-resident
-- addon replacing `BBB.FormatMoney` with a one-return formatter: that arm skipped
-- `FormatMoney`'s own sign and magnitude bounds and could return `math.huge`
-- (`math.floor(1/0)`), which then flowed into the bag total's `total + unit * stack`
-- before being refused at render. There is no formatter to degrade around any more.
local function drawableCopper(cell)
    local copper = tonumber(cell)
    if not copper or copper ~= copper then return nil end
    if copper < 0 or copper > MAX_COPPER then return nil end
    return math.floor(copper)
end

-- Item ids that stand for MANY items, so no figure keyed by the id alone describes
-- the one a player holds. Every caged battle pet lists and sits in a bag slot as the
-- Pet Cage, 82800, with its species only in the link (#174; AHSearch.lua's
-- AH_SEARCH_VARIANT_ITEM_IDS is the search's side of the same fact): the cheapest
-- listing of ANY pet was pricing a rare one. GetPriceRow and GetField answer for
-- these as for an item neither source lists, so the tooltip draws no row, the bag
-- line counts them unpriced and the menus' quote carries no figure.
local UNPRICEABLE_ITEM_IDS = { [82800] = true }

-- WHICH source's min buyout this item draws, and whether it came from the sweep.
--
-- PER ITEM AND PER FIGURE, and the granularity is the decision: a sweep of a large
-- realm is routinely partial and a delivery covers only what the canonical source
-- served, so neither is a superset of the other and switching between them
-- wholesale would drop coverage in both directions. An item only one open source
-- holds is drawn from that source.
--
-- THE NEWER READING WINS when both hold it, because that is the whole claim a price
-- makes. Two refusals shape the comparison. A delivered bucket that can state no
-- OBSERVATION stamp (deliveredStamp: the fetch instant is not one) yields to a sweep
-- that can — provable beats unprovable, the direction every
-- other refusal in this lane takes — and a sweep with no stateable stamp cannot
-- outrank a delivery that has one, which the choke in Scanner.lua already
-- guarantees by never opening without one.
--
-- MARKET VALUE IS NOT ARBITRATED and never can be: it is an aggregate over time and
-- a single sweep observes one instant, so the scan source offers no candidate.
-- The delivered min buyout for one item, validated to copper, and the stamp it can
-- prove, or nil for either.
local function deliveredReading(self, bucket, itemId)
    if not bucket then return nil, nil end
    local row = bucket.rows[itemId]
    local col = bucket.fieldCol.minBuyout
    local delivered = row and col and drawableCopper(row[col]) or nil
    if not delivered then return nil, nil end
    if continuousDelivery(self, bucket) then
        return delivered, deliveredItemStamp(self, bucket, itemId)
    end
    return delivered, deliveredStamp(bucket)
end

local function arbitrateBuyout(self, bucket, itemId, scanBuyout, scanAt)
    local delivered, deliveredAt = deliveredReading(self, bucket, itemId)
    local scanned = drawableCopper(scanBuyout)
    if not scanned then return delivered, false end
    if not delivered then return scanned, true end
    if deliveredAt == nil then return scanned, true end
    if scanAt == nil or scanAt <= deliveredAt then return delivered, false end
    return scanned, true
end

-- The PEER source (PeerPrices.lua, live lanes § 3): a guildmate's or groupmate's own
-- scan. Its answer for one item: the figure (nil when that scan did not list it), the
-- scan's stamp, when the source closes, and whose scan it was — the stamps whenever the
-- source is open, as the scan source answers. Contained, because what it reads arrived
-- from another client.
local function peerSource(self, itemId)
    if not priceDeliveryEnabled(self) then return nil end
    if type(self.OpenPeerPrices) ~= "function" then return nil end
    local ok, map, at, endsAt, from = pcall(self.OpenPeerPrices, self)
    if not ok or type(map) ~= "table" or not validExpiry(at) or not validExpiry(endsAt)
        or type(from) ~= "string" then
        return nil
    end
    return map[itemId], at, endsAt, true, from
end

-- The arbitrated buyout with the peer source folded in: `buyout, fromScan, fromPeer`.
--
-- A PEER FIGURE LEADS ONLY WHEN IT IS STRICTLY NEWER THAN EVERY OTHER SOURCE HOLDING
-- THE ITEM. The delivered/scan winner already carries the newer of those two stamps, so
-- beating the winner's stamp is beating both. A winner with no provable stamp (an
-- unstamped delivery nothing displaced) is never displaced by a stranger's reading it
-- cannot be compared against. An item only the peer holds is drawn from the peer.
local function arbitrateWithPeer(self, bucket, itemId, scanBuyout, scanAt, peerBuyout, peerAt)
    local buyout, fromScan = arbitrateBuyout(self, bucket, itemId, scanBuyout, scanAt)
    local peer = drawableCopper(peerBuyout)
    if not peer or peer <= 0 or not validExpiry(peerAt) then return buyout, fromScan, false end
    if buyout == nil then return peer, false, true end
    local standing
    if fromScan then
        standing = scanAt
    else
        local _, deliveredAt = deliveredReading(self, bucket, itemId)
        standing = deliveredAt
    end
    if not validExpiry(standing) or peerAt <= standing then return buyout, fromScan, false end
    return peer, false, true
end

-- Returns the price bucket for the current realm, or nil — decoding the desktop's
-- pending chunk on first use if Core:OnEnable never got to settle it (an addon
-- disabled at login, or a startup step that threw before the price step).
--
-- THE ONE READ-ELIGIBILITY AND EXPIRY CHOKE POINT. Every price surface reaches
-- the index through here — HasPrices, GetPriceRow, GetField and the two money
-- accessors over it,
-- PriceWindowExpiresAt and PriceWindowText, the tooltip line and metadata row
-- those feed, the `/bbb status` segment, and the bag window's total — so the
-- pool and window checks belong at the resolution, never at the surfaces. (Thirteen
-- routes, and the enumeration is kept exhaustive on purpose: test_entitlement's
-- every_price_surface_inherits_the_one_expiry_check is the executable copy of
-- this list, and it went two short of it for as long as this comment did. The
-- eleventh is PriceSurfaceExpiresAt, which reaches this bucket through
-- PriceWindowExpiresAt and its OTHER half through Scanner.lua's own choke — the
-- scan-fresh source has a separate enumeration, in test_scan_prices.lua, because
-- it is a separate gate. The twelfth and thirteenth are the in-game menus' quote
-- and value reads, ItemPriceQuote and ItemUnitValue, which reach it through
-- GetPriceRow.) It
-- sits AFTER resolution rather than before it for two reasons: the decision
-- needs the decoded bucket's own `expiresAt`, and the lazy decode must stay lazy —
-- resolvePending still runs for the CURRENT realm's key alone, so a file
-- covering every realm the account plays still compiles exactly one chunk.
--
-- An expired bucket stays resident and indexed. It is unreadable, not evicted:
-- dropping it would make the next hover re-decode a chunk that is already known
-- to be closed, and the desktop strips the lines from the file on its next
-- policy write anyway.
local function currentBucket(self)
    -- THE KILL SWITCH, at the choke rather than only at the surfaces. It was read at
    -- Tooltip.lua and Bags.lua alone, which happen to be the only two files that
    -- consume these accessors today — so "the switch severs every source" was a
    -- property of the CONSUMER SET rather than of the gate, and would have stopped
    -- being true the day a third surface asked. Read at CALL time and BEFORE the
    -- `pricePoolEligible` memo below, because that memo caches success: folded into
    -- it, a switch thrown mid-session would be short-circuited for the rest of the
    -- login.
    if not priceDeliveryEnabled(self) then return nil end
    -- A tracked AppData.lua is local input, not proof that this flavor/region has a
    -- canonical serving lane. Every TOC loads the shared renderer, so without this
    -- gate a stale or injected current-key chunk could price plain Era or Hardcore
    -- even while every command truthfully said no delivery can arrive.
    -- Cache only success: a temporarily unresolved region may become readable later;
    -- a real served session then pays the capability check once, not once per bag
    -- stack or Retail tooltip refresh.
    if not pricePoolEligible then
        if not self:HasPricePool() then return nil end
        pricePoolEligible = true
    end
    local key = dataKey(self)
    local bucket = priceIndex[key] or resolvePending(self, key)
    if not windowIsOpen(self, bucket) then return nil end
    return bucket
end

-- Can this realm's surfaces draw ANY figure right now — from either source?
--
-- The scan half needs no row test beside it: Scanner.lua refuses to install an
-- empty snapshot, so an open scan window and a snapshot that can price something
-- are one fact there. The delivered half keeps its own, because a delivered window
-- holding no rows is an ordinary state the desktop really does write.
function BBB:HasPrices()
    local bucket = currentBucket(self)
    if bucket ~= nil and next(bucket.rows) ~= nil then return true end
    local scanOpen = scanSourceState(self)
    if scanOpen then return true end
    local _, _, _, peerOpen = peerSource(self, nil)
    return peerOpen == true
end

-- Decode the current realm's pending price chunk and release every other one.
--
-- Called from Core:OnEnable, which AceAddon runs at PLAYER_LOGIN — the first point
-- at which GetNormalizedRealmName answers, and therefore the first point at which
-- this addon's key can match the one the desktop wrote. Doing it here also puts the
-- decode inside the loading screen instead of on the player's first tooltip hover,
-- and guarantees no foreign realm's chunk outlives login.
--
-- Deliberately NOT called from RecordRealm: that returns early without market
-- consent, while price delivery is an independent axis (test_entitlement pins that
-- independence). Tying the two would make a consent revocation silently disable a
-- lane it has no authority over.
function BBB:SettlePrices()
    local key = primeDataKey(self)
    resolvePending(self, key or dataKey(self))
    -- Release every OTHER realm's chunk — but ONLY once identity actually resolved.
    -- primeDataKey returns nil in the login window where the realm APIs still answer
    -- "" (and, on Classic, before a Pandaren picks a side), and the key computed
    -- there — "US/UnknownRealm-Alliance" — matches nothing the desktop wrote. Every
    -- component of the key is refused the same way, region included: a key whose
    -- region half came from the display fallback is a spelling this client is not
    -- in, so it is no more "resolved" than the placeholder realm beside it, and so is
    -- a key shaped before the client named its build.
    -- Wiping unconditionally therefore discarded every chunk in the file for the
    -- whole session, leaving currentBucket's documented lazy fallback with nothing
    -- to decode and only a /reload to recover it. Holding the stash costs one
    -- undecoded string per realm until the next lookup settles identity, which is
    -- what the residency invariant above already budgets for.
    if not key then return end
    -- ONE CHUNK SURVIVES THE RELEASE ON WoW FOREVER: this realm under the other
    -- ruleset. A resolved key there can still be CORRECTED after login — a client that
    -- reports Hardcore at login and a normal ruleset later re-settles under the normal
    -- key (Core.lua `ResetRulesetIdentity`), and the normal market's chunk was the one
    -- this release had just thrown away, so the session drew no delivered price until a
    -- /reload. The ruleset moves only between the two spellings `HC-` makes, so holding
    -- that twin — at most one string — is all a correction can need.
    local twin, held
    if self:GetGameVersion() == "forever" then
        twin = key:match("^HC%-(.+)$") or ("HC-" .. key)
        held = pendingPrices[twin]
    end
    pendingPrices = {}
    if held ~= nil then pendingPrices[twin] = held end
end

-- ── A PRICES chunk handed over as a TABLE (the paste lane, live-lanes spec § 4) ──
--
-- The desktop app's paste carries the same chunks it writes into AppData.lua, decoded
-- by Pack.lua into tables, and each is admitted HERE before LoadData stashes it, under
-- the window a file chunk is read under (windowIsOpen: an `expiresAt` in contract and
-- ahead of the clock, or a WoW Forever continuous chunk with none on a Forever client)
-- and two rules a file chunk is not asked at stash time: its `gameVersion` must be the
-- running client's, because a pasted string can come from any install's card, and its
-- `downloadTime` must be a safe integer no later than five minutes past ServerNow, so a
-- chunk dated in the future can never sit resident and refuse every real delivery after
-- it as "older" (resolvePending). The read-time checks in currentBucket still apply
-- after it, so admission adds refusals and opens nothing.
--
-- This realm's chunk is settled at once through resolvePending, the decode SettlePrices
-- runs, so the answer can say whether it is now the one the price surfaces read: a chunk
-- older than the delivery already resident stays out, as it would at the settle.
-- Answers true and whether the chunk is now this realm's resident one; or false and one
-- word: `kill_switch`, `shape`, `game_version` or `window`.
function BBB:AdmitPriceTable(key, payload)
    if not priceDeliveryEnabled(self) then return false, "kill_switch" end
    if type(key) ~= "string" or key == "" or type(payload) ~= "table"
        or type(payload.fields) ~= "table" or type(payload.data) ~= "table" then
        return false, "shape"
    end
    local okVersion, version = false, nil
    if type(self.GetGameVersion) == "function" then
        okVersion, version = pcall(self.GetGameVersion, self)
    end
    if not okVersion or type(version) ~= "string" or payload.gameVersion ~= version then
        return false, "game_version"
    end
    local now = self:ServerNow()
    if not validSafeInteger(payload.downloadTime) or type(now) ~= "number" or now ~= now
        or payload.downloadTime > now + 300 then
        return false, "window"
    end
    if not windowIsOpen(self, payload) then return false, "window" end
    self:LoadData("PRICES", key, payload)
    if key ~= dataKey(self) then return true, false end
    resolvePending(self, key)
    local bucket = priceIndex[key]
    return true, bucket ~= nil and bucket.fields == payload.fields
end

-- Something changed what the price surfaces would draw without a bag event or a
-- deadline: a delivered chunk arriving after login (a live slot, a paste). The bag line
-- and the pinned item window already answer the scan snapshot's notification (Bags.lua
-- `OnScanSnapshotChanged`, which re-arms through PriceSurfaceExpiresAt), so a delivered
-- change sends the same one, and the window's open section runs its own refresh edge.
-- A trigger that mints nothing: every redraw goes back through the accessors.
function BBB:NotifyPriceSourcesChanged()
    if type(self.OnScanSnapshotChanged) == "function" then
        pcall(self.OnScanSnapshotChanged, self)
    end
    local shell = self.UI
    if type(shell) == "table" and type(shell.RepaintOpenSection) == "function" then
        pcall(shell.RepaintOpenSection)
    end
end

-- Re-run the post-login steps for the kinds that arrived after PLAYER_LOGIN (a list
-- such as { "PRICES" }; nil takes what LoadData recorded since the last resettle):
--   APP_INFO      — the deferred policy queue, then ApplyCollectionPolicy (Core.lua), so
--                   a revocation in a live slot reaches the game at once, then the
--                   realm registry and the collector wiring OnEnable ran under the old
--                   policy (both idempotent; a grant wires what it newly allows). The
--                   upload watermarks were taken when the floor accepted the policy.
--   WORKFLOW_PLAN — the deferred plan queue, the receipts sweep `/bbb tasks` runs, and
--                   the Tasks section's repaint.
--   PRICES        — SettlePrices (this realm's chunk decoded, the rest released), then
--                   the surfaces' notification.
-- Every step under its own pcall: a raise in one costs that step, never the others.
-- Answers the kinds it ran.
function BBB:LiveResettle(kinds)
    local want = {}
    if type(kinds) == "table" then
        for _, kind in ipairs(kinds) do want[kind] = true end
        for _, kind in ipairs(kinds) do live.arrivals[kind] = nil end
    else
        for _, kind in ipairs(self:TakeLiveArrivals()) do want[kind] = true end
    end
    local ran = {}
    local function run(name)
        local fn = self[name]
        if type(fn) == "function" then pcall(fn, self) end
    end
    if want.APP_INFO then
        run("ResolveAppInfoPolicy")
        run("ApplyCollectionPolicy")
        run("RecordRealm")
        run("WireVersionGatedCollectors")
        ran[#ran + 1] = "APP_INFO"
    end
    if want.WORKFLOW_PLAN then
        run("ResolveWorkflowPlans")
        run("CaptureWorkflowPlanReceipts")
        run("TasksViewRefresh")
        ran[#ran + 1] = "WORKFLOW_PLAN"
    end
    if want.PRICES then
        run("SettlePrices")
        run("NotifyPriceSourcesChanged")
        ran[#ran + 1] = "PRICES"
    elseif want.WORKFLOW_PLAN then
        -- A task list feeds the local-first menus too, so the open section repaints.
        local shell = self.UI
        if type(shell) == "table" and type(shell.RepaintOpenSection) == "function" then
            pcall(shell.RepaintOpenSection)
        end
    end
    return ran
end

-- Residency of the price index — which keys are decoded and resident, which are
-- still held as an undecoded chunk — and DELIBERATELY nothing else. Returns:
-- whether `key` is resident, the Lua type of the undecoded chunk still held for it
-- (nil when none is), and the two totals.
--
-- This exists because moving the index into upvalues (see priceIndex) took away
-- the suite's direct reach, and the residency invariants it pins — a foreign
-- realm is never indexed, exactly one bucket survives login, the stash is held
-- while identity is unresolved and released only after — are internal states no
-- price accessor can distinguish: every one of them answers nil for a realm the
-- player is not on, whether or not that realm's bucket sits decoded in memory. The
-- suite is its only caller today, and naming it for the tests would be the more
-- honest label if it were not also the shape a future `/bbb status` diagnostic
-- would want.
--
-- Publishing it costs nothing the choke point was protecting, and the shape is
-- what keeps that true: it answers PRESENCE and TYPE, never a bucket, never a row,
-- never a chunk, and never the window an accessor would have to pass expiry to
-- read. "This account has a delivery for realm X" is already public in
-- BootyBayBrokerDB.global.realms, which is a SavedVariable any addon can read.
-- Never widen this to return the bucket or the chunk itself — that hands back the
-- exact bypass priceIndex was made local to close.
function BBB:PriceIndexResidency(key)
    local resident, pending = 0, 0
    for _ in pairs(priceIndex) do resident = resident + 1 end
    for _ in pairs(pendingPrices) do pending = pending + 1 end
    local isResident, heldType = false, nil
    if key ~= nil then
        isResident = priceIndex[key] ~= nil
        local held = pendingPrices[key]
        if held ~= nil then heldType = type(held) end
    end
    return isResident, heldType, resident, pending
end

-- Returns the raw row + a fields map for the current realm, or nil — plus the
-- three stamps of the bucket the row came from: when its window closes, when the
-- delivery was fetched, and when the market it describes was observed.
--
-- The three trailing returns exist so a surface that needs a figure AND the window
-- it was delivered under pays ONE resolution for both: the tooltip reads the
-- money columns, decides whether to warn that the window is nearly over, and
-- names the figures' age, and asking a separate accessor for each would
-- re-enter currentBucket (dataKey + windowIsOpen + ServerNow) every time.
--
-- `expiresAt` is already proved in contract for a finite delivery — currentBucket
-- returned a bucket, so windowIsOpen accepted it. A continuous delivery returns nil
-- there deliberately and identifies its open source with the trailing flags.
-- `downloadTime` and `observedAt` are NOT: both are carried verbatim from disk like
-- every other cell, so a caller that renders either validates it first — and
-- validates them SEPARATELY, because they arrive independently and one being corrupt
-- says nothing about the other. `observedAt` is additionally OPTIONAL: a chunk
-- written before the field existed carries none, which is a nil rather than a fault.
--
-- All three are answered even when this item has no row, deliberately: "this realm
-- has no window" and "this item is not in the window's data" are different states
-- and only the bucket can separate them.
-- FOUR MORE RETURNS SINCE 2026-09-01, purely ADDITIVE — Lua drops extra returns at
-- every narrower destructuring, so every existing caller keeps working byte for
-- byte and a client with no scan snapshot answers exactly what it answered before
-- this source existed. They are the ARBITRATED half, and they are here rather than
-- at the surfaces for the reason the five above are: one resolution per draw.
--
--   * `buyout` — the min buyout this item actually draws, already validated and
--     floored to copper, from whichever source won it (see arbitrateBuyout). A
--     caller renders this instead of walking the delivered row's own column, which
--     is what makes "the two surfaces cannot disagree" structural.
--   * `fromScan` — whether that figure is the player's own sweep, so the tooltip's
--     metadata row can name the source of the LEADING figure honestly.
--   * `scanAt` / `scanEndsAt` — the sweep's stamp and when this source stops
--     answering, both nil unless the scan window is open. Like `expiresAt` above
--     they come back whether or not this item is in the sweep, which is what lets a
--     caller tell "no source at all" (the closed-window cue's precondition) from
--     "neither source lists this item".
--   * `deliveredOpen` / `scanOpen` — explicit source presence. They are separate
--     from deadlines so an open-ended Forever source cannot be mistaken for closed.
--   * `itemObservedAt` / `deliveredContinuous` / `scanContinuous` — the delivered
--     item's validated own stamp and the open-ended provenance bits. Invalid or
--     future item stamps stay nil; a surface then says its age is unknown and the
--     arbitrator never substitutes payload-wide freshness.
--
-- A SCAN-ONLY DRAW RETURNS NO DELIVERED HALF AT ALL — five nils, then the figure.
-- That is the state this source exists for: the sweep has banked, and nothing has
-- been delivered for this realm (or the delivered window has lapsed) — so there is
-- no bucket, no fields and no delivered stamps to answer with.  A caller keys
-- "is anything open" on the explicit `deliveredOpen` / `scanOpen` trailing flags:
-- a continuous source deliberately has no expiry stamp to use as a presence proxy.
--
-- AN ITEM NO FIGURE CAN DESCRIBE answers like an item neither source lists: the
-- window returns stand and the row and the buyout are nil (see UNPRICEABLE_ITEM_IDS).
--
-- FIVE MORE RETURNS FOR THE PEER SOURCE (live lanes § 3), additive like the four
-- before them: `fromPeer` (the buyout is a guildmate's or groupmate's scan, so
-- `fromScan` is false), `peerAt` / `peerEndsAt` (that scan's stamp and when the source
-- closes, whenever it is open), `peerOpen`, and `peerFrom` (whose scan). A peer-only
-- draw answers no delivered half and `scanOpen` false.
function BBB:GetPriceRow(itemId)
    local bucket = currentBucket(self)
    local scanBuyout, scanAt, scanEndsAt, scanOpen, scanContinuous = scanSource(self, itemId)
    local peerBuyout, peerAt, peerEndsAt, peerOpen, peerFrom = peerSource(self, itemId)
    peerOpen = peerOpen == true
    local unpriceable = UNPRICEABLE_ITEM_IDS[itemId] == true
    if unpriceable then scanBuyout, peerBuyout = nil, nil end
    if not bucket then
        if not scanOpen and not peerOpen then return nil end
        local buyout, fromScan, fromPeer = arbitrateWithPeer(self, nil, itemId, scanBuyout,
            scanAt, peerBuyout, peerAt)
        return nil, nil, nil, nil, nil, buyout, fromScan, scanAt, scanEndsAt,
            false, scanOpen and true or false, nil, false, scanContinuous and true or false,
            fromPeer, peerAt, peerEndsAt, peerOpen, peerFrom
    end
    local buyout, fromScan, fromPeer, row = nil, false, false, nil
    if not unpriceable then
        buyout, fromScan, fromPeer = arbitrateWithPeer(self, bucket, itemId, scanBuyout, scanAt,
            peerBuyout, peerAt)
        row = bucket.rows[itemId]
    end
    local deliveredContinuous = continuousDelivery(self, bucket)
    local itemObservedAt = not unpriceable and deliveredContinuous
        and deliveredItemStamp(self, bucket, itemId) or nil
    local expiresAt = nil
    if not deliveredContinuous then expiresAt = bucket.expiresAt end
    return row, bucket.fields, expiresAt, bucket.downloadTime,
        bucket.observedAt, buyout, fromScan, scanAt, scanEndsAt, true,
        scanOpen and true or false, itemObservedAt, deliveredContinuous,
        scanContinuous and true or false, fromPeer, peerAt, peerEndsAt, peerOpen, peerFrom
end

-- When the current realm's delivered prices were observed, or nil: the stamp a peer ask
-- names as "what I already hold" (PeerPrices.lua). A stamp, never a figure.
function BBB:DeliveredObservedAt()
    local bucket = currentBucket(self)
    if not bucket then return nil end
    return deliveredStamp(bucket)
end

-- Value of a named column for an item on the current realm, or nil.
function BBB:GetField(itemId, fieldName)
    if UNPRICEABLE_ITEM_IDS[itemId] then return nil end
    local bucket = currentBucket(self)
    if not bucket then return nil end
    local row = bucket.rows[itemId]
    if not row then return nil end
    local col = bucket.fieldCol[fieldName]
    if not col then return nil end
    return row[col]
end

-- Convenience accessors (copper) for the current realm, or nil.
--
-- THE TWO ARE NO LONGER SYMMETRIC, and the asymmetry is the arbitration rather than
-- an oversight. The min buyout is the figure both sources can state, so it comes
-- through GetPriceRow's arbitrated return — validated and floored, from whichever
-- source holds the newer reading of this item. Market value stays the delivered
-- column verbatim, because one sweep cannot produce an aggregate.
function BBB:GetMinBuyout(itemId)
    local _, _, _, _, _, buyout = self:GetPriceRow(itemId)
    return buyout
end

function BBB:GetMarketValue(itemId)
    return self:GetField(itemId, "marketValue")
end

-- When the current realm's delivered price window closes (epoch seconds), or nil
-- when there is no open window. Through currentBucket like every other accessor,
-- so it can never disagree with HasPrices about whether the lane is open.
function BBB:PriceWindowExpiresAt()
    local bucket = currentBucket(self)
    if not bucket then return nil end
    if continuousDelivery(self, bucket) then return nil end
    return bucket.expiresAt
end

-- How long until `endsAt`, in this addon's one phrasing for a window's remainder.
-- Extracted only when a SECOND window arrived (the scan-fresh source's), on the
-- rule this file already applies to money: a hardened formatter that gets
-- duplicated is how two surfaces come to disagree about the same value.
--
-- The unit letters are the client's own (Constants.lua `BBB.DurationUnitText`, #164),
-- in the same spelling as the "updated 2 h ago" ages the same tooltip row carries
-- beside this one: one hour is written one way on the row, and in every menu.
local function remainingText(self, endsAt)
    local now = self:ServerNow()
    if type(now) ~= "number" then return nil end
    local minutes = math.ceil((endsAt - now) / 60)
    if minutes < 1 then minutes = 1 end
    local hours, rest = math.floor(minutes / 60), minutes % 60
    local unit = BBB.DurationUnitText
    if hours == 0 then return unit("minute", rest) end
    if rest == 0 then return unit("hour", hours) end
    return unit("hour", hours) .. " " .. unit("minute", rest)
end

-- How long the current realm's window has left, as "2 h 47 m" / "47 m" / "3 h", or
-- nil when no window is open. `/bbb status` is the caller; the subsystem owns the
-- phrasing for the same reason ScanOutcomeText does, so the panel and the slash
-- command cannot drift about what a window is.
--
-- Rounded UP, and floored at one minute: a window with forty seconds left would
-- otherwise read "0m", which a player reads as expired while their tooltips are
-- still drawing. Erring the other way is safe here because nothing gates on this
-- string — the window itself is enforced in currentBucket, to the second.
--
-- The SECOND return answers "does this window hold any rows", from the SAME bucket
-- the text describes. /bbb status needs both, and reading row presence through a
-- separate HasPrices call resolved the bucket twice — a window expiring between
-- the two reads rendered "open for another 1m" beside "nothing delivered", one
-- sentence contradicting itself about one bucket. A caller that wants only the
-- text drops the extra value for free.
function BBB:PriceWindowText()
    local bucket = currentBucket(self)
    if not bucket then return nil end
    if continuousDelivery(self, bucket) then
        return nil, next(bucket.rows) ~= nil, true
    end
    local text = remainingText(self, bucket.expiresAt)
    if not text then return nil end
    return text, next(bucket.rows) ~= nil
end

-- The same phrasing over the SCAN-FRESH source's window, or nil when none is open.
-- `/bbb status` is the caller, and it needs this in the same shape as the delivered
-- one so the two arms of that segment cannot describe a window differently.
--
-- Published from here rather than from Scanner.lua so the caller need not
-- feature-detect: it answers nil on Retail, the one client that loads no scanner,
-- which is the same answer it gives for "no scan window is open".
function BBB:ScanPriceWindowText()
    local open, endsAt, continuous = scanSourceState(self)
    if not open then return nil end
    if continuous then return nil, true, true end
    if not endsAt then return nil end
    return remainingText(self, endsAt), false
end

-- THE NEXT INSTANT THE DRAWABLE SET CAN CHANGE: the EARLIEST of the open windows'
-- deadlines, or nil when neither has a finite deadline. The second return is true
-- only for an explicit open-ended source, so Bags.lua can stand down without
-- confusing that state with an unreadable finite deadline.
--
-- Not "when the surface stops drawing" — that is a different question and this is
-- deliberately not it. With two independent sources, the instant a figure can change
-- and the instant the last figure disappears are different, and only the first is
-- computable in advance: which items each source holds decides the rest.
--
-- The bag line is why this exists. It is the addon's one PERSISTENT price surface —
-- its pixels outlive the read that authorized them, and the thing that ends a window
-- is the clock, which fires no event — so a successful draw schedules one callback.
-- THAT CALLBACK RECOMPUTES (`Bags.refresh` re-runs `BagValueText` and re-arms), which
-- is what makes EARLIEST the right answer and the LATEST the defect this accessor
-- shipped with: arming late let a total whose only open source had closed sit on
-- screen for hours (measured: 12,800 s of a stale scan-sourced figure under a longer
-- delivered window), while arming early costs one recompute that either re-draws the
-- same figure and re-arms on the remaining deadline, or hides. An early wake-up is
-- self-healing; a late one is the exact "pixels outlive the read that authorized
-- them" failure the retraction machinery exists to prevent.
--
-- Both halves resolve through their own choke, so this can never name an instant
-- either accessor has already refused.
function BBB:PriceSurfaceExpiresAt()
    local delivered = self:PriceWindowExpiresAt()
    local scanOpen, scanned, scanContinuous = scanSourceState(self)
    -- The peer source's window is always finite (live lanes § 3), so it is a third
    -- candidate for the earliest deadline on every edition, Forever included.
    local _, _, peerEnds = peerSource(self, nil)
    local earliest = delivered
    if scanned and (earliest == nil or scanned < earliest) then earliest = scanned end
    if peerEnds and (earliest == nil or peerEnds < earliest) then earliest = peerEnds end
    if earliest then return earliest end

    -- A second return tells the one persistent surface why it has no deadline.
    -- Nil can also mean a transiently unreadable finite source, which keeps that
    -- surface's conservative fallback poll. An explicit open-ended source has no
    -- future retraction event at all, so polling it would be an idle ticker.
    local bucket = currentBucket(self)
    local openEnded = continuousDelivery(self, bucket) or (scanOpen and scanContinuous)
    return nil, openEnded and true or false
end

-- ── The local-first surfaces' price read (owner 2026-09-25) ─────────────────
--
-- The owner lifted the "a task surface calls no price accessor" fence for the
-- in-game menus ("Yes, show prices"), and lifted it on ONE condition: every figure
-- those menus show comes through the arbitration the tooltip and the bag line
-- already share, under the same windows, the same scan-fresh source, the same
-- Forever continuous path and the same kill switch. The three functions below are
-- that condition made structural. Each is built on ONE `GetPriceRow` call, so a
-- menu inherits every gate this file and Scanner.lua already enforce and adds none
-- of its own — there is no second copy of an expiry rule to drift.
--
-- WHAT A MENU MAY PRICE is the surface's own business and the fence test's
-- (tests/support/price_fence.lua's per-file allowlist): these readers answer for any
-- item id they are handed, exactly as the tooltip does, and it is the CALLERS that
-- are held to the items the surface is already about — the player's lists, bags,
-- recipes and history, never an arbitrary lookup.

-- The market-value cell of a delivered row, or nil. Column lookup by NAME, LAST
-- occurrence winning, which is what the bucket's own column map does with a
-- duplicated column name and the rule Bags.lua's valuation always used — so a
-- header naming the column twice cannot make two surfaces read two cells. Validated
-- by `drawableCopper`, the renderer's own predicate (see its header), and above ZERO:
-- a zero passes the money validator and is truthy in Lua, but a zero is no more a
-- price than an absent cell is (PR #491 review).
local function marketCopper(fields, row)
    if type(fields) ~= "table" or type(row) ~= "table" then return nil end
    local column
    for index, name in ipairs(fields) do
        if name == "marketValue" then column = index end
    end
    local market = column and drawableCopper(row[column]) or nil
    if market and market > 0 then return market end
    return nil
end

-- A stamp a quote may carry: `validExpiry`'s shape (a positive safe integer of epoch
-- seconds), which is the class every price stamp in this file is held to.
local function quoteStamp(stamp)
    if validExpiry(stamp) then return stamp end
    return nil
end

-- A stamp that is readable AND not ahead of the clock, or nil: the test the
-- tooltip's `priceAge` applies to each of a finite delivery's two stamps on its own.
local function pastQuoteStamp(self, stamp)
    stamp = quoteStamp(stamp)
    if not stamp then return nil end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or stamp > now then return nil end
    return stamp
end

-- When the delivered half of a quote was observed: the item's own instant on a
-- continuous (WoW Forever) delivery (already refused ahead of the clock by
-- `deliveredItemStamp`), and on a finite one the bucket's `observedAt`, falling back
-- to `downloadTime` — the tooltip's own preference (addMetadataLine), and its own
-- per-stamp validation, so a corrupt or future observation instant still states the
-- delivery's age rather than none.
local function deliveredQuoteStamp(self, continuous, itemObservedAt, observedAt, downloadTime)
    if continuous then return quoteStamp(itemObservedAt) end
    return pastQuoteStamp(self, observedAt) or pastQuoteStamp(self, downloadTime)
end

--- One item's price, as the in-game menus read it: nil, or
---   { buyout, market, fromScan, asOf, source,
---     marketAsOf, marketSource, deliveredOpen, scanOpen }
---
--- * `buyout` — the ARBITRATED min buyout in copper (GetPriceRow's sixth return:
---   delivered or the player's own sweep, the newer reading per item), above zero or
---   nil;
--- * `market` — the DELIVERED market value in copper, above zero or nil (a sweep
---   observes one instant and cannot produce an aggregate);
--- * `fromScan`, `asOf`, `source` — the provenance of the LEADING figure, the buyout
---   where there is one and the market value otherwise, which is the figure the
---   tooltip's metadata row describes. `source` is "scan" (the player's sweep in a
---   finite window), "delivered" (a finite delivery) or "continuous" (a WoW Forever
---   source that has no window: the delivery, or the sweep when `fromScan`). `asOf`
---   is the sweep's `scanAt`, the continuous delivery's per-item `itemObservedAt`, or
---   a finite delivery's `observedAt` (its `downloadTime` when that stamp is
---   unreadable). All three are nil when the item has no figure;
--- * `marketAsOf` / `marketSource` — the market value's own provenance, which differs
---   from the leading figure's whenever the buyout came from a sweep;
--- * `deliveredOpen` / `scanOpen` / `peerOpen` — which sources were open for this
---   read, so a surface valuing many items can refuse a total when a source that was
---   open at its first item has closed at a later one (Bags.lua's rule);
--- * `fromPeer`, `peerFrom` — the leading buyout is a guildmate's or groupmate's scan
---   (`source` "peer", `asOf` that scan's stamp) and whose it was.
---
--- NIL EXACTLY WHEN NO SOURCE IS OPEN for this realm — the kill switch, a lapsed
--- window, no delivery and no sweep. An open source that prices neither figure
--- answers a quote with both figures nil: "no price for this item" and "no prices
--- here right now" are different sentences, and only this read can tell them apart.
function BBB:ItemPriceQuote(itemId)
    -- The kill switch first, at CALL time: a switched-off client makes no price call
    -- at all rather than one that answers nothing.
    if not priceDeliveryEnabled(self) then return nil end
    if type(self.GetPriceRow) ~= "function" then return nil end
    local row, fields, _, downloadTime, observedAt, buyout, fromScan, scanAt, _,
        deliveredOpen, scanOpen, itemObservedAt, deliveredContinuous, scanContinuous,
        fromPeer, peerAt, _, peerOpen, peerFrom = self:GetPriceRow(itemId)
    if not (deliveredOpen or scanOpen or peerOpen) then return nil end
    local quote = {
        deliveredOpen = deliveredOpen and true or false,
        scanOpen = scanOpen and true or false,
        peerOpen = peerOpen and true or false,
        fromScan = false,
        fromPeer = false,
    }
    if type(buyout) == "number" and buyout > 0 then quote.buyout = buyout end
    quote.market = marketCopper(fields, row)
    if quote.market then
        quote.marketSource = deliveredContinuous and "continuous" or "delivered"
        quote.marketAsOf = deliveredQuoteStamp(self, deliveredContinuous, itemObservedAt,
            observedAt, downloadTime)
    end
    if quote.buyout and fromPeer then
        quote.fromPeer = true
        quote.source = "peer"
        quote.asOf = quoteStamp(peerAt)
        quote.peerFrom = peerFrom
    elseif quote.buyout and fromScan then
        quote.fromScan = true
        quote.source = scanContinuous and "continuous" or "scan"
        quote.asOf = quoteStamp(scanAt)
    elseif quote.buyout or quote.market then
        quote.source = deliveredContinuous and "continuous" or "delivered"
        quote.asOf = deliveredQuoteStamp(self, deliveredContinuous, itemObservedAt,
            observedAt, downloadTime)
    end
    return quote
end

--- What one of this item is WORTH, in copper, and which figure said so: the owner's
--- value rule (2026-09-25, "value should go off current cheapest min buyout") — the
--- arbitrated min buyout above zero, else the delivered market value above zero,
--- else nil. Returns `copper, basis, quote`: basis "buyout" or "market", and the
--- quote it was read from (nil when no source is open, which is also when `copper`
--- is). An open source that prices neither figure answers `nil, nil, quote`.
---
--- ONE RULE FOR EVERY VALUE ON SCREEN: the bag line's total (Bags.lua), and the
--- menus' held-item, recipe and history values all read it here, so no two surfaces
--- can value one item differently.
function BBB:ItemUnitValue(itemId)
    local quote = self:ItemPriceQuote(itemId)
    if not quote then return nil end
    if quote.buyout then return quote.buyout, "buyout", quote end
    if quote.market then return quote.market, "market", quote end
    return nil, nil, quote
end

-- The CONTINUOUS source's age sentence — the tooltip's ticking form, hoisted out of
-- Tooltip.lua (`itemAgeText`) so every surface says it the same way.
--
-- Continuous rows never expire, so an observation of a rarely listed item can be
-- days or weeks old: past a day the age counts days and hours, past an hour hours
-- and minutes, and seconds only under an hour, where they still tick. Each count is
-- written in the CLIENT's own one-letter unit (#164) through Constants.lua's
-- `BBB.DurationUnitText` — "3 d 2 h" on enUS, "3 j 2 h" on frFR, "3 д. 2 ч." on ruRU.
-- An unreadable stamp or clock is stated as UNKNOWN rather than dropped: on a
-- surface with no expiry, the age is the only freshness claim the row makes.
local TICKING_AGE = { ticking = true }
-- The same age for a surface that paints it once and does not refresh it every
-- second (a list cell, a detail line): two units, never seconds, so a frozen line
-- can never read "16 m 0 s".
local STILL_AGE = { units = 2 }

local function continuousAgeText(self, stamp, fromScan, still)
    local unknown
    if fromScan then
        unknown = BBB.LocaleLabel("TOOLTIP_FOREVER_SCAN_ITEM_AGE_UNKNOWN",
            "your scan · age unknown")
    else
        unknown = BBB.LocaleLabel("TOOLTIP_FOREVER_ITEM_AGE_UNKNOWN", "last scanned unknown")
    end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or now <= 0 then return unknown, false end
    if type(stamp) ~= "number" or stamp ~= stamp or stamp <= 0 or stamp >= 2 ^ 53
        or stamp ~= math.floor(stamp) or stamp > now
    then
        return unknown, false
    end
    local seconds = math.floor(now - stamp)
    -- Under a minute the row says "just now" (and keeps ticking, so it turns into
    -- "1 m 0 s" on the second it should); past that, the shared ticking span
    -- (Constants.lua `BBB.AgeSpanText`): days and hours, hours and minutes, or minutes
    -- and seconds, a zero hour or minute dropped ("3 d", never "3 d 0 h").
    local age = BBB.AgeSpanText(seconds, still and STILL_AGE or TICKING_AGE)
    local ticking = not still
    if age == nil then
        if fromScan then
            return BBB.LocaleLabel("TOOLTIP_FOREVER_SCAN_ITEM_AGE_JUST_NOW",
                "your scan · just now"), ticking
        end
        return BBB.LocaleLabel("TOOLTIP_FOREVER_ITEM_AGE_JUST_NOW", "last scanned just now"),
            ticking
    end
    if fromScan then
        return BBB.FormatLabel("TOOLTIP_FOREVER_SCAN_ITEM_AGE",
            "your scan · %s ago", age), ticking
    end
    return BBB.FormatLabel("TOOLTIP_FOREVER_ITEM_AGE", "last scanned %s ago", age), ticking
end

-- A FINITE source's age, in `/bbb status`'s own ladder (Core.lua's ScanAgeText), or
-- nil when it cannot be stated. The tooltip's `priceAge` guard, restated for the
-- same reason: a NaN, a zero or a stamp dated ahead of the clock is refused here
-- rather than reaching a formatter that would call it "unknown" on a row whose only
-- job is a freshness claim.
local function finiteAge(self, stamp)
    if type(self.ScanAgeText) ~= "function" then return nil end
    if type(stamp) ~= "number" or stamp ~= stamp or stamp <= 0 then return nil end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or stamp > now then return nil end
    return self:ScanAgeText(stamp)
end

--- The source-and-age sentence for a quote from `ItemPriceQuote`, in the tooltip's
--- own wording, or nil when there is nothing to state. Returns `text, ticking`:
--- `ticking` is true for the continuous form while its stamp is readable, whose
--- seconds count up and which a surface refreshes once a second while it is shown
--- (the tooltip does exactly that).
---
--- `figure` picks which figure the sentence is about: nil or "buyout" for the
--- LEADING figure (`source`/`asOf`/`fromScan`), "market" for the market value's own
--- provenance (`marketSource`/`marketAsOf`).
---
---   continuous  "last scanned 3 m 12 s ago" / "from your scan · last scanned …"
---   scan        "from your scan · updated 3 h ago"
---   peer        "from Mizeguy's scan · 12 m ago" (`peerFrom` names the player)
---   delivered   "updated 3 h ago"
---
--- Every age in those sentences is the shared form (Constants.lua `BBB.AgeSpanText`):
--- "just now" under a minute, the client's own unit letters, no trailing zero unit.
---
--- `still` (optional, true) is for a surface that paints the sentence once and does
--- NOT refresh it every second: the continuous form then counts minutes at most
--- ("last scanned 16 m ago", never a frozen "16 m 0 s") and answers `ticking` false.
--- The tooltip and UI.SourceAgeChip tick, and pass nothing.
---
--- The countdown the tooltip shows in a delivered window's last half hour is the
--- tooltip's own row and is not composed here; a surface that wants a deadline reads
--- `PriceSurfaceExpiresAt`.
function BBB:PriceAgeText(quote, figure, still)
    if type(quote) ~= "table" then return nil end
    local source, asOf, fromScan
    if figure == "market" then
        source, asOf, fromScan = quote.marketSource, quote.marketAsOf, false
    else
        source, asOf, fromScan = quote.source, quote.asOf, quote.fromScan == true
    end
    if source == "continuous" then
        return continuousAgeText(self, asOf, fromScan, still == true)
    end
    local age
    if source == "scan" or source == "delivered" or source == "peer" then
        age = finiteAge(self, asOf)
    end
    if not age then return nil end
    if source == "peer" then
        -- Whose scan it was is part of the provenance: another player's reading, named.
        local from = type(quote.peerFrom) == "string" and BBB.SafeEcho(quote.peerFrom, 48) or ""
        if from == "" then return nil end
        return BBB.FormatLabel("TOOLTIP_PEER_AGED", "from %s's scan · %s", from, age), false
    end
    if source == "scan" then
        return BBB.FormatLabel("TOOLTIP_SCAN_AGED", "from your scan · updated %s", age), false
    end
    return BBB.FormatLabel("TOOLTIP_DELIVERY_AGED", "updated %s", age), false
end

-- The client's own localized unit mark for one denomination, or nil when it publishes
-- none that FormatMoney can use.
--
-- THE CLIENT'S FIRST (issue #164). Blizzard ships `GOLD_AMOUNT_SYMBOL`,
-- `SILVER_AMOUNT_SYMBOL` and `COPPER_AMOUNT_SYMBOL` in every locale's global strings —
-- "g"/"s"/"c" on enUS, "G"/"S"/"K" on deDE, "з"/"с"/"м" on ruRU — so a translated
-- client already names its own coins, and a second translation of three letters could
-- only disagree with the one the player reads everywhere else in the game.
-- Feature-detected rather than assumed, because a client or this suite's harness may
-- publish none, and a co-resident addon can overwrite a global: anything but a
-- non-empty string answers nil, and FormatMoney falls through to its locale key,
-- whose enUS value is the letter the string always carried — so an English client's
-- output is byte-identical on either path.
--
-- READ AT CALL TIME, like the locale key beside it: this file loads ahead of
-- Locales\enUS.lua, so a symbol captured here would be nil for the session.
local function clientMoneySymbol(globalName)
    local symbol = rawget(_G, globalName)
    if type(symbol) == "string" and symbol ~= "" then return symbol end
    return nil
end

-- Money formatting: copper → "12g 34s 56c" (caller colors it), or nil for anything
-- that is not a finite, non-negative, plausible number. The three unit letters are
-- the client's own (see clientMoneySymbol), so a translated client reads its own.
--
-- TOTAL by construction. Every value handed here comes off disk — a price cell in a
-- desktop-written AppData.lua, or a stored `gold` in SavedVariables — so it can be
-- a string, a table, NaN or 1e999. `math.floor` coerces a numeric string but THROWS
-- on anything else, and it threw from inside a tooltip hook (on every hover of that
-- item) and from inside an unwrapped AceConsole slash handler (`/bbb characters`
-- then printed nothing at all). Both call sites grew the same pre-validation
-- independently; doing it here means a THIRD call site cannot reintroduce the
-- throw. `copper or 0` went with it: it turned "no value" into a confident
-- "0g 0s 0c", which is a different claim.
--
-- The MAGNITUDE half of that validity test lives here for the same reason, and it
-- had to be moved to make the claim true: the ceiling shipped in Tooltip.lua alone,
-- so `/bbb characters` still printed the INT64_MAX string above as a balance.
-- `copper > MAX_COPPER` subsumes the old math.huge test.
--
-- FIVE RETURNS, and the four after the string are why this is the only place in the
-- addon that splits an amount into denominations. The tooltip renders money as coin
-- TEXTURES rather than as these letters (chat cannot carry inline textures, so this
-- string's readers are the chat read-outs: `/bbb characters`, `/bbb ledger` and
-- `/bbb dashboard`, plus the icon renderers' fallback), and it built
-- its icons from its own copy of the `/10000`, `%10000/100`, `%100` arithmetic —
-- two implementations of one rule, with nothing pinning that they agree. That is the
-- hazard `ScanAgeText`'s own header names from the other side: a hardened formatter
-- that gets duplicated is how two surfaces come to disagree about the same value.
--
-- So the split happens once, here, and every caller that wants the pieces takes them
-- instead of recomputing them: `copper` is the VALIDATED, FLOORED integer (useful on
-- its own to a caller that wants a number it can trust rather than a string), then
-- gold, silver and the copper remainder. Purely additive — Lua drops extra returns
-- at every narrower destructuring, so `local text = BBB:FormatMoney(x)` keeps
-- working byte for byte, and a nil first return still means "refused" for all five.
function BBB:FormatMoney(copper)
    copper = tonumber(copper)
    if not copper or copper ~= copper or copper < 0 or copper > MAX_COPPER then
        return nil
    end
    copper = math.floor(copper)
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local text = ("%d%s %d%s %d%s"):format(
        g, clientMoneySymbol("GOLD_AMOUNT_SYMBOL")
            or BBB.LocaleLabel("MONEY_GOLD_SYMBOL", "g"),
        s, clientMoneySymbol("SILVER_AMOUNT_SYMBOL")
            or BBB.LocaleLabel("MONEY_SILVER_SYMBOL", "s"),
        c, clientMoneySymbol("COPPER_AMOUNT_SYMBOL")
            or BBB.LocaleLabel("MONEY_COPPER_SYMBOL", "c"))
    return text, copper, g, s, c
end

-- One denomination, as the digits plus the client's own coin texture.
--
-- MARKUP, NOT AN API. `|T<path>:<h>:<w>:<x>:<y>|t` is a texture escape the client's
-- FontString parser expands wherever it appears, on every flavor this addon loads
-- on — so this needs no feature detection, no pcall, and no fallback: there is no
-- call here to fail. `:0:0:2:0` is the size-and-offset form Blizzard's own money
-- frames use (0 height/width means "match the line's font size", the 2-pixel x
-- offset is what keeps the icon off the digits).
--
-- GOLD IS DIGIT-GROUPED, in the client's own separator (Constants.lua's
-- `BBB.GroupDigits`), the rule the menus' money cells already follow
-- (`UI.CompactMoney`): "1,181g" on the bag line and the tooltip read "1181g" beside a
-- window that wrote the same balance grouped. Only here, the DISPLAY form:
-- FormatMoney's text is written back into money boxes and read by ParseMoneyText,
-- which takes a comma but not a German ".", so its digits stay ungrouped.
local function coin(value, denomination)
    local digits = ("%d"):format(value)
    if denomination == "Gold" and value >= 1000 and type(BBB.GroupDigits) == "function" then
        local ok, grouped = pcall(BBB.GroupDigits, digits)
        if ok and type(grouped) == "string" then digits = grouped end
    end
    return ("%s|TInterface\\MoneyFrame\\UI-%sIcon:0:0:2:0|t"):format(digits, denomination)
end

-- Money as an icon-bearing string THE ADDON builds, from the denominations
-- FormatMoney validated and split. FormatMoney's string spells its units as letters —
-- English ones until issue #164, so a deDE or ruRU player read "50g 0s 0c" on lines
-- whose labels the display files go to real trouble to translate, and the client's
-- own since — while coin textures are unit markers no locale has to translate at
-- all, which is why every money surface in the game shows them.
--
-- THE DISPLAY SURFACES USED TO DELEGATE TO `GetCoinTextureString`, and that
-- delegation is the bug the owner reported in game on 2026-08-20: the min buyout
-- line showed no copper. The client's renderer emits a denomination only when it is
-- NONZERO — FrameXML's `GetMoneyString` is the readable statement of the same rule,
-- appending copper only `if copper > 0 or moneyString == ""` — so it drops interior
-- and trailing zeros, not merely leading ones, and a whole-silver price came out
-- "1g 18s". That rule lives in the client, where no test in this repo can reach it;
-- owning the renderer is what makes the behaviour statable, testable, and identical
-- on every flavor.
--
-- THE RULE, uniform and deliberately not clever:
--   * leading zero denominations are DROPPED, which is the client convention a
--     player already reads everywhere else — 5099 is "50s 99c", 99 is "99c";
--   * copper is ALWAYS rendered, even at zero — 11800 is "1g 18s 0c". This is the
--     owner directive, and it is also the honest form: a price line that shows two
--     denominations leaves the reader to guess whether the third was zero or merely
--     omitted, and on an auction house that difference decides an undercut;
--   * an INTERIOR zero is never skipped — 10000 is "1g 0s 0c", never "1g 0c",
--     because dropping a middle denomination turns the remaining digits into a
--     different number to anyone reading left to right.
-- The branches below are the rule: the gold arm always emits silver, so the
-- interior-zero case cannot be lost to a condition someone tightens later. Note what
-- the second and third clauses cost — no native WoW money surface prints a trailing
-- "0c" or an interior "0s", so these strings are deliberately unlike the client's.
--
-- HOISTED HERE from two file-local copies (Tooltip.lua and Bags.lua each carried the
-- rule during parallel development) for the reason FormatMoney's own header names: a
-- hardened formatter that gets duplicated is how two surfaces come to disagree about
-- the same value. Value in, string out, no index read — this is a FORMATTER, not an
-- entitlement route; every caller passes a cell it already held under its own
-- window check.
--
-- FormatMoney runs FIRST and is the VALIDATOR, not a fallback. Every value handed
-- here comes off disk, so it can be a string, a table, NaN, a negative, or a finite
-- absurdity like 1e300 that renders as a plausible price; the split that produces
-- the numbers below happens INSIDE FormatMoney, past those checks, so a refused
-- value yields a nil first return and this function is done before any arithmetic
-- touches it. That ordering is the whole guard, and it is why the denominations are
-- taken from FormatMoney rather than recomputed here.
function BBB:FormatMoneyIcons(copper)
    -- The string is DISCARDED on the icon path — it is the chat read-outs' form, and
    -- chat is where the unit letters belong — but it is still what says
    -- "accepted": nil means the value was refused, and the three numbers after it
    -- are only meaningful past that.
    local text, _, gold, silver, coppers = self:FormatMoney(copper)
    if not text then return nil end
    -- CALLABILITY of the parts, not just presence of the string — #308's bar, one
    -- field over. `BBB.FormatMoney` is a namespace field a co-resident addon can
    -- overwrite, and a replacement that answers only the string would send three
    -- nils into `gold > 0`: a raise out of a tooltip hook on every hover, under the
    -- client's default of hidden Lua errors. The addon's OWN five-return contract
    -- cannot come apart from inside (the refusal case pins all five nil together),
    -- so this arm exists for the outside writer — and it degrades the way the
    -- delegating renderer used to: the caller keeps the validated plain string and
    -- loses only its icons.
    if type(gold) ~= "number" or type(silver) ~= "number" or type(coppers) ~= "number" then
        return text
    end
    local copperPart = coin(coppers, "Copper")
    if gold > 0 then
        return coin(gold, "Gold") .. " " .. coin(silver, "Silver") .. " " .. copperPart
    end
    if silver > 0 then
        return coin(silver, "Silver") .. " " .. copperPart
    end
    return copperPart
end

-- ── Money typed by the player: the formatter's inverse ─────────────────────
--
-- The in-game menus take money from the keyboard (a shopping line's cap, a post
-- price, a floor), and a money box that understood only bare copper would make a
-- player type 124005 for 12g 40s 5c. So the parser reads what the formatters above
-- WRITE, and what a player types:
--   * bare copper — "124005";
--   * denominations in any order, each at most once, spaces optional — "12g 40s 5c",
--     "12g5c", "40s";
--   * the CLIENT's own unit marks (`GOLD_AMOUNT_SYMBOL` and its two siblings, "G/S/K"
--     on deDE, "з/с/м" on ruRU), the locale table's, and the English letters on every
--     client, compared case-insensitively where they are ASCII;
--   * the coin textures `FormatMoneyIcons` renders, so an echoed figure parses back to
--     itself;
--   * digit grouping in the gold count — "1,234g", the table-cell spelling.
-- Everything else is REFUSED rather than guessed at: a decimal point (a comma is a
-- decimal mark on half the locales this addon ships), a negative, a unit twice, a
-- bare number beside a unit, and any amount past the shared plausibility ceiling.

-- The unit marks a denomination may be typed with, for one parse: the client's own,
-- the locale table's and the English letter, lower-cased where ASCII. Resolved at
-- CALL time — this file loads ahead of Locales\enUS.lua.
local function moneyUnitMarks()
    local marks = {}
    local function add(mark, scale)
        if type(mark) ~= "string" or mark == "" or mark:find("%d") then return end
        marks[#marks + 1] = { text = mark:lower(), scale = scale }
    end
    for _, unit in ipairs({
        { "GOLD_AMOUNT_SYMBOL", "MONEY_GOLD_SYMBOL", "g", 10000 },
        { "SILVER_AMOUNT_SYMBOL", "MONEY_SILVER_SYMBOL", "s", 100 },
        { "COPPER_AMOUNT_SYMBOL", "MONEY_COPPER_SYMBOL", "c", 1 },
    }) do
        add(clientMoneySymbol(unit[1]), unit[4])
        add(BBB.LocaleLabel(unit[2], unit[3]), unit[4])
        add(unit[3], unit[4])
    end
    -- Longest first, so a two-byte Cyrillic mark is never read as a prefix of a
    -- longer one and "k" never shadows a mark that begins with it.
    table.sort(marks, function(a, b) return #a.text > #b.text end)
    return marks
end

local COIN_SCALE = { gold = 10000, silver = 100, copper = 1 }

--- Copper for a string the player typed (or a number), or nil when it is not money
--- this parser can read with certainty. Never raises.
function BBB:ParseMoneyText(text)
    if type(text) == "number" then
        if text ~= text or text < 0 or text > MAX_COPPER or text ~= math.floor(text) then
            return nil
        end
        return text
    end
    if type(text) ~= "string" then return nil end
    local ok, copper = pcall(function()
        local source = text:lower()
        local marks = moneyUnitMarks()
        local total, seen, units, bare = 0, {}, 0, nil
        local at, n = 1, #source
        while at <= n do
            local space = source:match("^%s+", at)
            if space then at = at + #space end
            if at > n then break end
            local digits = source:match("^[%d,]+", at)
            if not digits then return nil end
            at = at + #digits
            -- A comma groups thousands; anything else about it is refused: one to
            -- three digits, then groups of exactly three.
            if digits:find(",", 1, true) then
                local head, rest = digits:match("^(%d+)(,.*)$")
                if not head or #head > 3 or rest:gsub(",%d%d%d", "") ~= "" then
                    return nil
                end
            end
            local value = tonumber((digits:gsub(",", "")))
            if not value then return nil end
            local between = source:match("^%s*", at)
            local scale
            local texture, rest = source:match("^|t[^|]-ui%-(%a+)icon[^|]*|t()", at + #between)
            if texture then
                scale = COIN_SCALE[texture]
                if not scale then return nil end
                at = rest
            else
                local from = at + #between
                for _, mark in ipairs(marks) do
                    if source:sub(from, from + #mark.text - 1) == mark.text then
                        scale = mark.scale
                        at = from + #mark.text
                        break
                    end
                end
            end
            if scale then
                if seen[scale] then return nil end
                seen[scale] = true
                units = units + 1
                total = total + value * scale
            else
                -- A bare number is copper only when it is the whole input.
                if bare ~= nil or units > 0 then return nil end
                if digits:find(",", 1, true) then return nil end
                bare = value
            end
        end
        if bare ~= nil then
            if units > 0 then return nil end
            total = bare
        elseif units == 0 then
            return nil
        end
        if total ~= total or total < 0 or total > MAX_COPPER then return nil end
        return math.floor(total)
    end)
    if not ok then return nil end
    return copper
end

-- Record the current character's region/realm/faction/version into SavedVariables
-- so the desktop helper can discover exactly which price keys to pull and write.
-- Called on PLAYER_LOGIN, from OnEnable, and on the faction pick (see Core.lua).
-- Safe to call repeatedly.
--
-- AND ON THE IDENTITY SETTLE, which is the caller this row cannot do without.
-- `gameVersion` below is the ONLY authority the desktop has for a Classic install's
-- price keys, and the three callers above all fire at LOAD — inside the window in
-- which a client that cannot name its build keys as classic-era. So this writes
-- nothing until the build is read (below), and Core re-runs it on the nil-to-answer
-- edge (BBB:OnIdentitySettled): the row the desktop reads at the logout flush carries
-- the version the client actually is rather than the one it could not deny.
--
-- The KEY has the same exposure, which is why the wait covers the whole row rather
-- than re-recording its version: a reading that changes the key writes a SECOND row
-- rather than overwriting this one, and this table is append-only apart from
-- PruneRealms' cap. A silent WoW Forever client (Retail until its build says otherwise)
-- keyed "US/<Realm>" as `retail`, which plans Retail prices into a Forever install,
-- and a silent Season of Discovery client keyed its base region. The other keys a
-- silent client can mint (the upload region itself) are kept from a false `SoD-` by
-- Constants.lua's season probe, which refuses on a client that named nothing.
function BBB:RecordRealm()
    if not (self.db and self.db.global) then return end
    -- THE RULESET RE-CHECK, AHEAD OF THE PRIME, because the prime below overwrites the
    -- one record of the ruleset this session was keyed under. On WoW Forever a reading
    -- that has changed since (the session keyed as a normal ruleset, the client now
    -- reporting Hardcore) resets the session and re-runs this function against the
    -- live reading from inside ConfirmRulesetKey — so this call writes nothing, and the
    -- re-run writes the row. Under the strict rule (Constants.lua
    -- `FOREVER_RULESET_FAIL_CLOSED`) an unreadable reading writes nothing either: the
    -- region it would key under is the one this client cannot confirm.
    if not self:ConfirmRulesetKey() then return end
    -- PLAYER_LOGIN is the first moment realm identity is reliable, and this is its
    -- handler, so refresh the session's memoized data key here too — before any of
    -- the consent/capability returns below, since the price path is a separate axis
    -- from the registry and must not inherit the registry's gates.
    primeDataKey(self)
    -- NOTHING IS WRITTEN UNTIL THE CLIENT HAS NAMED ITS BUILD, on the rule primeDataKey
    -- states for the price memo: the reading shapes this row's KEY (the faction suffix,
    -- and the `SoD-`/`HC-` region prefix) as well as its `gameVersion`, and a row written
    -- inside the silence stays in this table beside the one the heal writes. A WoW
    -- Forever client, Retail until its build says otherwise, left "US/<Realm>" as
    -- `retail`, and the helper plans Retail keys from any such row. Asked through
    -- GetGameVersion, which re-asks the client; Core's `OnIdentitySettled` re-runs this
    -- function on the answer.
    self:GetGameVersion()
    if BBB.INTERFACE == nil then return end
    -- Every other capture path re-asks consent at capture time (Scanner, BlackMarket,
    -- Collectors:EnsureCharacterEntry); this one wrote unconditionally, so
    -- region/realm/faction plus a refreshed lastSeen kept accruing after the player
    -- revoked — the one table a full revocation did not touch. The registry is a
    -- record of which markets this account plays, which makes it market-lane data
    -- whichever desktop consumer reads it: gated here and cleared by the same market
    -- revocation that clears exports/bmah (Core:ApplyCollectionPolicy).
    if not self:MarketCollectionConsented() then return end
    -- Bind the authoritative product region once. `GetRegionKey()` deliberately
    -- keeps a US display fallback for the key `/bbb status` dumps — and for that
    -- alone; the price lookup stopped resolving through it (see dataKey) — but a
    -- realm registry entry drives a network request in the desktop helper and
    -- therefore must fail closed when the client cannot resolve its region.
    local region = self:GetUploadRegionKey()
    if not region then return end
    -- And the key about to be written, on the same rule as every other persisted key.
    -- It is read live a line above, so it can only disagree with a reading that moved
    -- between the two calls; asked anyway, so no write path is exempt from the check.
    if not self:ConfirmRulesetKey(region) then return end
    -- DO NOT gate this write on a canonical price pool (Constants:HasPricePool).
    -- The price plan is not the registry's only consumer: the desktop also reads it
    -- through commands.rs `read_addon_realms`, deliberately neither entitlement- nor
    -- consent-gated, so it can answer "which markets does this device play?" for a
    -- player the price-served sources cannot describe. The flavors a pool gate removes
    -- — plain Classic Era, Hardcore, and TBC/MoP on KR/TW/CN — are
    -- EXACTLY the ones that reader exists to name, so gating here would make the
    -- answer wrong for them. (The Prices page that consumed it was removed in
    -- 2026-08; the reader and its rationale are unaffected, and re-gating the write
    -- would be far harder to undo than restoring a view.)
    --
    -- The 404-poll concern that motivated a gate is a DESKTOP-side polling question
    -- (what it does with an unserved entry), not a reason to withhold the
    -- observation; it is tracked as its own issue.

    -- Realm identity fails closed, and it is the axis that used to fail open:
    -- GetRealmName's display placeholder would enter this append-only registry as a
    -- real realm and be polled forever.
    local realm = self:GetUploadRealmName()
    if not realm then return end
    local faction = self:GetFactionKey()
    local realmKey = realm

    local realms = self:GlobalTable("realms")
    if not realms then return end
    if self.IS_CLASSIC then
        -- Classic auction houses are faction-split, so a price pool exists only for
        -- <Realm>-Alliance and <Realm>-Horde. A faction-neutral character (a Pandaren
        -- still on the Wandering Isle, or a client where UnitFactionGroup is
        -- unavailable, which GetFactionKey reports as "Neutral") has no pool at all.
        -- Recording one would make the desktop helper pull <Realm>-Neutral on every
        -- poll forever — a permanent 404 in the sync status — because this registry
        -- is append-only and nothing else ever removes an entry. Retail is unaffected:
        -- its key carries no faction suffix, so a neutral Pandaren keys correctly.
        if faction ~= "Alliance" and faction ~= "Horde" then return end
        realmKey = realm .. "-" .. faction
        -- Self-heal a registry poisoned before the faction pick.
        realms[region .. "/" .. realm .. "-Neutral"] = nil
    end
    local key = region .. "/" .. realmKey
    -- What this key held before THIS session first wrote it, so a WoW Forever re-key
    -- can put it back (RetractRulesetRealms). Recorded once per key per session: the
    -- first write is the one that replaced the row this session did not write.
    if sessionRealmPrior[key] == nil then sessionRealmPrior[key] = realms[key] or false end

    realms[key] = {
        region = region,
        realm = realm,
        faction = faction,
        gameVersion = self:GetGameVersion(),
        dataKey = key,
        -- The account/consent epoch every other lane's envelope carries. Without it a
        -- registry written under a previous account keeps steering the next one's price
        -- plan: ApplyCollectionPolicy clears this table only on an explicit market
        -- REVOCATION, so an account switch on its own leaves every entry in place.
        -- The desktop filters on it in `savedvars::read_realms` (one rule, applied at
        -- every consumer: the price plan, the SSE subscribe set and read_addon_realms).
        -- Its rule differs from the upload lanes' in ONE way, deliberately: a record
        -- with NO stamp — written by an addon predating this field — is admitted rather
        -- than dropped, because withholding it costs a realm the player really plays
        -- and, unlike an upload, publishes nothing. A stamp that is PRESENT but outside
        -- the validGeneration contract is dropped as incoherent.
        collectionGeneration = self:CollectionGeneration(),
        -- Omitted rather than 0 when the client publishes no clock, matching the
        -- rule the scan envelope's scannedAt already follows.
        lastSeen = self:ServerNow(),
    }
    self:PruneRealms(key)
end

-- Distinct realm keys retained in db.global.realms. This was the LAST table in
-- db.global with no eviction path: every realm, faction and special mode the
-- account ever logs into adds a key, and nothing but an explicit market revocation
-- ever removed one — so a multi-realm, multi-faction account accumulated price keys
-- the desktop then polls forever. 50 is generous against the account shapes that
-- exist (a handful of realms per flavor, two factions) and cheap against the shared
-- node budget Collectors.lua documents: 50 keys × ~8 nodes is negligible beside
-- characters and exports, so raising it spends almost nothing — but it is still the
-- same budget, so change it against the sum rather than on its own.
BBB.REALMS_MAX = BBB.REALMS_MAX or 50

-- Bound db.global.realms to BBB.REALMS_MAX keys, evicting the least-recently-seen
-- entry first and NEVER the key just written (`keepKey`). Runs on every RecordRealm,
-- the same shape PruneCharacters/PruneBmahKeys use on their own upserts. An entry
-- with a missing or corrupt lastSeen sorts oldest, so a poisoned row is evicted
-- before a healthy one.
--
-- MAKING THAT LAST SENTENCE TRUE COSTS ONE LINE, and it was false for the two shapes
-- that matter. `tonumber(nil) or 0` handles a MISSING stamp, but a non-finite one
-- survives its own `or`: `tonumber(0/0)` is NaN, which is truthy, and `at < oldestAt`
-- is false in BOTH directions, so a NaN row is selected only when `pairs` happens to
-- hand it back first — otherwise it is immortal and a real realm is evicted in its
-- place. `1/0` is the mirror: it compares NEWEST against everything, forever, with
-- the same result. Both are reachable from a hand-edited or partially recovered
-- SavedVariables, which is the threat model this file is written to throughout.
--
-- The cost lands OFF this device and says nothing in game: the registry is
-- append-only and capped, so every prune spends a slot on a realm the player really
-- plays, and a realm that leaves this table leaves the desktop's price plan and its
-- retail no-scan fetch set with it.
--
-- Zeroed as ONE rule over the whole non-finite set rather than as a NaN special
-- case. `-inf` already sorts oldest on its own and needs no help, but folding it in
-- costs nothing and leaves one predicate to read instead of two — and "a stamp that
-- is not a finite number is not a stamp" is the same sentence Constants.lua's
-- usableClock and this file's validExpiry already make about the values they accept.
function BBB:PruneRealms(keepKey)
    local realms = self:GlobalTable("realms")
    if not realms then return end
    local cap = BBB.StoredBound(BBB.REALMS_MAX, 50)
    local n = 0
    for _ in pairs(realms) do n = n + 1 end
    while n > cap do
        local oldestKey, oldestAt
        for k, v in pairs(realms) do
            if k ~= keepKey then
                local at = tonumber(type(v) == "table" and v.lastSeen) or 0
                if at ~= at or at <= -math.huge or at >= math.huge then at = 0 end
                if not oldestKey or at < oldestAt then
                    oldestKey, oldestAt = k, at
                end
            end
        end
        if not oldestKey then break end -- only the current realm remains
        realms[oldestKey] = nil
        n = n - 1
    end
end

-- ── WORKFLOW_PLAN read surface — the plan family's OWN choke point ───────────
--
-- THE ONE read-eligibility and expiry gate for the plan family (spec §5.2 step
-- 6). Every surface that renders task content reaches the accepted plan through
-- currentWorkflowPlan — WorkflowTasks, and the `/bbb tasks` printer over it —
-- and test_workflow_plan's accessor enumeration is the executable copy of that
-- list, exactly as test_entitlement's is for the price family. It is
-- deliberately NOT Bridge.currentBucket and consults none of it: a plan's
-- validity is sequence/expiry-shaped where a bucket's is delivery-window-shaped,
-- the price bucket's accessor enumeration is kept exhaustive for the price
-- family on purpose, and the plan is NOT gated by HasPricePool — it must render
-- on plain Era and Hardcore, the flavors with no price pool at all.
--
-- FAIL CLOSED on every unknown, the full windowIsOpen contract restated rather
-- than inherited: the stamp must pass validExpiry (a number, > 0, < 2^53,
-- integral — the upper bound and integrality refuse `1/0`, a window with no end
-- that anyone able to edit the file could write); the clock is re-checked for
-- positivity IN THE CHOKE ITSELF rather than delegated to ServerNow — deliberate
-- redundancy, because a gate that must never widen does not inherit its contract
-- from a producer in another file, and test_workflow_plan stubs BBB:ServerNow so
-- deleting that arm fails a test; and only then `now < expiresAt`, strict,
-- because the stamped instant is the first one the window is NOT open for.
-- `now ~= now` is NaN, the one clock value both comparisons admit (every comparison
-- against it is false), so it re-opened an EXPIRED plan; windowIsOpen and Scanner's
-- openScanPrices refuse it by name, and so does this choke.
--
-- An expired plan stays RESIDENT and unreadable, exactly as an expired price
-- bucket does: the state accessor below still names it, which is how `/bbb
-- tasks` explains the expiry and how the receipts collector (ECW-W1-10) learns
-- to write its once-per-sequence plan_rejected(expired) row. A stale plan may
-- explain itself; it drives nothing.
local function currentWorkflowPlan(self)
    local plan = acceptedWorkflowPlan
    if type(plan) ~= "table" then return nil end
    if not validExpiry(plan.expiresAt) then return nil end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or now <= 0 then return nil end
    if now >= plan.expiresAt then return nil end
    return plan
end

-- The choke's verdict as a WORD, for the surfaces that explain rather than
-- render. Closed vocabulary, addon-internal:
--   "none"      — no plan has ever been accepted (an absent chunk renders
--                 nothing and IS the fail-closed state; a revocation reaches
--                 this device as absence, deliberately not a sequence event)
--   "active"    — the choke passes; WorkflowTasks answers
--   "expired"   — an accepted plan whose stamp is absent/invalid, or whose
--                 window a positive clock proves closed — the exact span of the
--                 wire's plan_rejected(expired) reason
--   "clockless" — an accepted plan this client cannot date: no usable server
--                 clock, so an open window cannot be shown to be open. Distinct
--                 from "expired" on purpose — a clock hiccup must not read as
--                 the plan's own end, and the receipts collector maps only
--                 "expired" to a wire rejection.
local function workflowPlanStatus(self)
    local plan = acceptedWorkflowPlan
    if type(plan) ~= "table" then return "none" end
    if not validExpiry(plan.expiresAt) then return "expired" end
    local now = self:ServerNow()
    if type(now) ~= "number" or now ~= now or now <= 0 then return "clockless" end
    if now >= plan.expiresAt then return "expired" end
    return "active"
end

-- The current plan's validated, display-ordered task records, plus the count of
-- rows this build could not display (malformed + unsupported kind + blocked, the
-- three skip classes applyWorkflowPlan keeps distinct), or nil when the choke
-- refuses. The records are the bridge's own copies, built by workflowTaskRecord
-- — a caller holds validated data, never the decoded chunk, and never an
-- `action` block: those live in the side table the eligibility choke reads.
function BBB:WorkflowTasks()
    local plan = currentWorkflowPlan(self)
    if not plan then return nil end
    return plan.tasks, plan.malformedTasks + plan.unsupportedTasks + plan.blockedTasks
end

-- The bridge's own plan state, queryable — what the receipts collector
-- (ECW-W1-10) consumes and what `/bbb tasks` explains from. A FRESH table per
-- call, so no caller can reach the resident plan through it; it carries
-- metadata and verdicts, never task content.
--
--   status               — workflowPlanStatus's word, above
--   planSequence         — the accepted plan's sequence (nil for legacy
--                          unsequenced), whatever the status: an expired plan
--                          still names the sequence its rejection row is keyed
--                          by
--   deviceRef / accountGeneration / expiresAt / generatedAt — the accepted
--                          plan's own stamps, verbatim
--   taskCount            — displayable rows; undisplayableTasks — the rest
--   blockedTasks         — of those, the ones this build UNDERSTOOD and refused
--                          to arm (a missing, disagreeing, over-cap or
--                          unattributable `action`), as distinct from corruption
--                          and from version skew
--   actionTasks          — displayable rows carrying an admitted action block
--   schemaVersion        — the accepted chunk's own version
--   logisticsSections / logisticsMoves / logisticsBlockedMoves — the v3
--                          logistics block's counts; 0 below schema 3, which
--                          carries no block at all
--   acceptNodesVisited / acceptFieldsValidated / acceptActionEntries — what the
--                          accept-time walk cost, in the quantities the decode
--                          budget is stated in (spec §5.6)
--   acceptIdentityBytes  — the bytes the plan identity serialized and hashed on
--                          acceptance, 0 when the acceptance needed no identity
--   receiptQueueMax      — the plan's own declared queue ceiling, for the
--                          collector that sizes against it
--   lastRejectedReason / lastRejectedSequence — the most recent chunk REFUSED
--                          since the last acceptance, in the closed
--                          plan_rejected vocabulary (truncated,
--                          sequence_regression, account_mismatch,
--                          schema_unsupported, validation_failed). Cleared by
--                          an acceptance; never populated by mere expiry, which
--                          is a status, not a refusal.
function BBB:WorkflowPlanState()
    local state = { status = workflowPlanStatus(self) }
    local plan = acceptedWorkflowPlan
    if type(plan) == "table" then
        state.planSequence = plan.planSequence
        state.schemaVersion = plan.schemaVersion
        state.deviceRef = plan.deviceRef
        state.accountGeneration = plan.accountGeneration
        state.expiresAt = plan.expiresAt
        state.generatedAt = plan.generatedAt
        state.taskCount = #plan.tasks
        state.undisplayableTasks = plan.malformedTasks + plan.unsupportedTasks
            + plan.blockedTasks
        state.blockedTasks = plan.blockedTasks
        state.actionTasks = plan.actionTasks
        state.receiptQueueMax = plan.limits.receiptQueueMax
        state.logisticsSections = plan.logisticsSections
        state.logisticsMoves = plan.logisticsMoves
        state.logisticsBlockedMoves = plan.logisticsBlockedMoves
        state.acceptNodesVisited = plan.acceptNodesVisited
        state.acceptFieldsValidated = plan.acceptFieldsValidated
        state.acceptActionEntries = plan.acceptActionEntries
        state.acceptIdentityBytes = plan.acceptIdentityBytes
    end
    local fault = workflowPlanFault
    if type(fault) == "table" then
        state.lastRejectedReason = fault.reason
        state.lastRejectedSequence = fault.sequence
        state.lastRejectedDeviceRef = fault.deviceRef
    end
    return state
end

-- `/bbb tasks` — the Wave 1 read-only list. The subsystem owns the phrasing for
-- the reason PriceWindowText does: the slash arm and any later surface must not
-- drift about what a plan's state is. Every arm names what the player can do
-- next, and the two delivery sentences carry the /reload half because that is
-- the least intuitive fact in the product: AppData.lua is sourced at addon load
-- and at no other moment.
--
-- Titles are website-authored text arriving off disk, so they pass through
-- BBB.SafeEcho like every other file-borne string that reaches chat: `|` is
-- WoW's escape introducer, and an unstripped title could draw a coloured,
-- clickable link prefixed with this addon's own name (reportFault names the
-- rule; Constants.lua owns it). The display bound is the ADMISSION bound: a
-- stored title already proved it fits MAX_WORKFLOW_TITLE_BYTES, so echoing at
-- that same bound renders every accepted title whole — a smaller display cap
-- silently cut valid multibyte titles (120 CJK glyphs is 360 bytes).
function BBB:PrintWorkflowTasks()
    if not self.Print then return end
    local status = workflowPlanStatus(self)
    if status == "none" then
        -- A standalone install (`IsStandalone` above) waits on no delivery, so its
        -- sentence says where the player's own lists are instead.
        if self:IsStandalone() then
            self:Print(BBB.LocaleLabel("CMD_TASKS_NONE_STANDALONE",
                "No task list is on this device. The desktop app delivers them;"
                .. " your own lists are in Shopping, Auctioning and Crafting."))
            return
        end
        self:Print(BBB.LocaleLabel("CMD_TASKS_NONE",
            "No task list is on this device. /reload"
            .. " after the desktop app delivers one."))
        return
    end
    if status == "expired" then
        -- Exit-matrix row 1, the render half: the expired plan renders no task
        -- content and this sentence is the explanation. The receipt half —
        -- plan_rejected(expired), once per sequence — is the WorkflowReceipts
        -- collector's (ECW-W1-10), reading the same state this file surfaces.
        self:Print(BBB.LocaleLabel("CMD_TASKS_EXPIRED",
            "Your task list has expired. The desktop app"
            .. " fetches a fresh one; /reload picks it up."))
        return
    end
    if status == "clockless" then
        self:Print(BBB.LocaleLabel("CMD_TASKS_NO_CLOCK",
            "The game has not given a time yet, so the task list cannot be shown."))
        return
    end
    local plan = currentWorkflowPlan(self)
    if not plan then return end -- unreachable: "active" is the choke's own verdict
    if #plan.tasks == 0 then
        -- An EMPTY plan is a published fact — an explicit sequence-advanced
        -- removal — and reads as one; folding it into "none" would tell the
        -- player nothing arrived when something did.
        self:Print(BBB.LocaleLabel("CMD_TASKS_EMPTY",
            "Your task list is empty: nothing is published for this account right now."))
    else
        self:Print(BBB.FormatLabel("CMD_TASKS_HEADER",
            "Your task list: %d to do", #plan.tasks))
        for i, task in ipairs(plan.tasks) do
            self:Print("  " .. BBB.FormatLabel("CMD_TASKS_ROW", "%d. %s",
                i, BBB.SafeEcho(task.title, MAX_WORKFLOW_TITLE_BYTES)))
        end
    end
    -- The rows not shown, split into the two facts they are (Constants.lua's
    -- WorkflowUndisplayableText): an unreadable row needs a newer addon version, a
    -- row whose action this build refused at accept time does not.
    local lines = self:WorkflowUndisplayableText({
        undisplayableTasks = plan.malformedTasks + plan.unsupportedTasks + plan.blockedTasks,
        blockedTasks = plan.blockedTasks,
    })
    for _, line in ipairs(lines) do self:Print(line) end
end

-- ── The action-eligibility choke (spec section 9.3, ES-WIRE-20) ──────────────
--
-- `BBB:WorkflowActionTask(taskUid)` is the ONLY reachable route to an `action`
-- block, and the block it answers is a FRESH per-call copy built only after
-- every gate below has passed. The blocks themselves live in
-- `workflowActionBlocks`, the file-local side table applyWorkflowPlan fills --
-- deliberately NOT a field on the records `BBB:WorkflowTasks()` hands out,
-- because `BBB` is registered in the AceAddon registry every addon in the client
-- can read and `WorkflowTasks()` hands `plan.tasks` to any caller. A compiled
-- `action` is the only part of this wire that carries money, so storing it on
-- those records would answer
-- `LibStub("AceAddon-3.0"):GetAddon("BootyBayBroker"):WorkflowTasks()` with every
-- legend, every `maxUnitCopper` and every `cancel_scan.items[].min` in four
-- lines, past all eight gates. "No record from WorkflowTasks() contains a copper
-- key" is therefore a property of the SHAPE rather than of a reviewer's
-- attention, and the copy means a caller holds a snapshot rather than a route
-- back into the resident plan.
--
-- This file makes no economic write and calls no protected API. It reads,
-- validates and refuses; the adapters Actions.lua's registry declares are what
-- act, and every one of them reaches its task through here.

-- The `task_blocked` reason codes THIS choke can emit -- a subset of the wire's
-- own closed set (spec section 5.7c). The rest (`insufficient_funds`,
-- `revalidation_diff`, `action_forbidden`, the quote codes) name facts only an
-- adapter's live revalidation can observe, so they are emitted there and are
-- deliberately absent here: a vocabulary this file could spell but never reach
-- teaches the next reader that the choke observes things it does not.
--
-- Published as an ARRAY because the surfaces iterate it (Actions.lua's own
-- vocabularies state the same rule): a membership table alone gives a readout
-- nothing to walk.
BBB.WORKFLOW_ACTION_BLOCK_REASONS = {
    "plan_stale", "schema_unsupported", "validation_failed", "adapter_disabled",
    "adapter_unsupported", "wrong_generation", "wrong_realm", "wrong_character",
    "house_closed", "in_combat", "client_refused",
}

local WORKFLOW_BLOCK_REASON_SET = {}
for _, reason in ipairs(BBB.WORKFLOW_ACTION_BLOCK_REASONS) do
    WORKFLOW_BLOCK_REASON_SET[reason] = true
end

-- Every refusal leaves through here, so a code outside the closed set cannot
-- reach a surface. An unmappable token renders as nothing, which tells the
-- player the action did not arm without telling them why -- the one failure mode
-- "fail visibly" exists to prevent (Actions.lua's `refuse` states the same rule
-- for the registry's own vocabulary). Unreachable today: every call site below
-- passes a literal from the set.
local function refuseAction(reason)
    if not WORKFLOW_BLOCK_REASON_SET[reason] then reason = "validation_failed" end
    return nil, reason
end

-- Which client window a family's call needs open (gate 5). Named per FAMILY
-- rather than per kind because `vendor` splits into two families that share a
-- merchant frame, and because the registry keys everything else by family too.
--
-- Feature-detected by SHAPE at call time, never asserted: a Classic client
-- publishes `AuctionFrame` and no `AuctionHouseFrame`, a modern one the reverse,
-- and Vanilla/TBC publish `CraftFrame` beside `TradeSkillFrame`. Any ONE of a
-- family's candidates being shown answers "open"; none of them being shown --
-- including none of them EXISTING -- is `house_closed`, which is the fail-closed
-- direction: a family whose window this build cannot see is one whose call it
-- must not arm.
--
-- `move`, `destroy` and `gather` are absent on purpose. Bags are always
-- readable, so there is no window whose absence is the refusal; a bank leg's own
-- frame requirement is the move adapter's to state, at the granularity of the
-- endpoint it is moving to.
local WORKFLOW_ACTION_FRAMES = {
    buy         = { "AuctionHouseFrame", "AuctionFrame" },
    post        = { "AuctionHouseFrame", "AuctionFrame" },
    cancel      = { "AuctionHouseFrame", "AuctionFrame" },
    -- Three craft windows, because the client has had three: Retail's
    -- `ProfessionsFrame`, the Classic `TradeSkillFrame`, and the Vanilla/TBC
    -- `CraftFrame` that enchanting and a few others still open.
    craft       = { "ProfessionsFrame", "TradeSkillFrame", "CraftFrame" },
    mail        = { "MailFrame" },
    vendor_sell = { "MerchantFrame" },
    vendor_buy  = { "MerchantFrame" },
}

-- The families whose call is an AUCTION-HOUSE call, and which therefore have to
-- agree with the runtime generation verdict (gate 0b). Stated rather than
-- derived, because the alternative shape is a flavor-to-generation table, which
-- this addon does not have anywhere and a source guard keeps out.
local WORKFLOW_AH_FAMILIES = { buy = true, post = true, cancel = true }

-- How a family's commit is PERFORMED, which is what decides whether combat binds
-- it (gate 0). Matrix section 11.1's rule is about creating secure frames,
-- setting their attributes or reconfiguring them -- not about clicking a
-- pre-configured button -- so a blanket in-combat refusal would have refused
-- families that do not need one while missing the hazard it was aimed at.
--
--   ordinary_click    the call is hardware-event-only and any hardware-driven
--                     OnClick satisfies it (PlaceAuctionBid, PostAuction,
--                     PostItem, StartCommoditiesPurchase, BuyMerchantItem,
--                     SendMail, DoTradeSkill/CraftRecipe).
--   secure_forward    a Blizzard button exists and the client performs the call
--                     (the documented cancel shape).
--   secure_attribute  the `C_Container.UseContainerItem` paths -- vendor-sell,
--                     the destroy Model-B cast and the container move. These
--                     need ATTRIBUTES written before the click, which the client
--                     refuses in lockdown, so `InCombatLockdown()` true is
--                     `in_combat`, always.
--   checklist         no commit at all; nothing to arm and nothing combat binds.
--
-- Every family the registry declares WITH a task kind has a row here, and
-- test_workflow_actions asserts that completeness against `BBB.ACTION_FAMILIES`
-- so a family added later cannot silently default to "no combat gate".
local WORKFLOW_ACTION_EXECUTION_MODELS = {
    buy         = "ordinary_click",
    post        = "ordinary_click",
    cancel      = "secure_forward",
    craft       = "ordinary_click",
    mail        = "ordinary_click",
    vendor_buy  = "ordinary_click",
    vendor_sell = "secure_attribute",
    move        = "secure_attribute",
    destroy     = "secure_attribute",
    gather      = "checklist",
}

-- ── The deep validator's vocabulary ──────────────────────────────────────────
--
-- The enums below are the ones that SELECT BEHAVIOUR: a `direction`, a `method`,
-- a `from`/`to` endpoint or a `durationCode` each pick a client call or a
-- rendered label, so a member this build does not know is a member it cannot act
-- on and the task is refused rather than half-understood. The vocabularies that
-- are only DATA -- an absence `reason`, a faction, a game version, a profession
-- name -- stay bounded charset-restricted strings under MAX_WORKFLOW_VOCAB_BYTES,
-- exactly as the accept-time walk treats them: those belong to the server and
-- grow without this file, and a build that hard-refused a future member would
-- strand the whole lane instead of one row.
local function workflowEnum(...)
    local set = {}
    for _, name in ipairs({ ... }) do set[name] = true end
    return set
end

local WORKFLOW_BUY_MODES = workflowEnum("buyout", "bid")
local WORKFLOW_BUY_SOURCING = workflowEnum("ah", "vendor", "either")
local WORKFLOW_DURATION_CODES = workflowEnum("short", "medium", "long")
local WORKFLOW_CANCEL_RULES = workflowEnum("undercut", "below_min", "expiring", "all")
local WORKFLOW_CRAFT_TARGET_RULES = workflowEnum("none", "lowest_ilvl_match", "named_item")
local WORKFLOW_GATHER_VIA = workflowEnum("gather", "vendor", "craft", "buy")
local WORKFLOW_VENDOR_DIRECTIONS = workflowEnum("sell", "buy")
local WORKFLOW_VENDOR_SELL_REASONS = workflowEnum("below_vendor", "destroy_uneconomic",
    "restock_excess", "junk")
local WORKFLOW_VENDOR_BUY_REASONS = workflowEnum("restock_reagent", "restock_consumable",
    "cheaper_than_ah")
local WORKFLOW_VENDOR_REASONS = workflowEnum("below_vendor", "destroy_uneconomic",
    "restock_excess", "junk", "restock_reagent", "restock_consumable", "cheaper_than_ah")
local WORKFLOW_MOVE_ENDPOINTS = workflowEnum("bags", "bank", "reagent_bank",
    "warband_bank", "guild_bank")
local WORKFLOW_DESTROY_METHODS = workflowEnum("mill", "prospect", "disenchant")
local WORKFLOW_DESTROY_CONFIRM = workflowEnum("low", "high")

-- Numeric ceilings, mirroring the wire's own (packages/protocol/src/index.ts).
-- `ECONOMY_MAX_TASK_QTY` is `user_tasks.requested_qty`'s int4, and the same
-- number bounds every int4-backed field.
local WORKFLOW_MAX_INT4 = 2147483647
-- The structural money ceiling, echoed by the plan as `limits.maxTaskMoneyCopper`
-- so a deployment may LOWER it. Both apply and the lower wins -- the shape
-- `maxTasksPerPlan` and `maxActionTasks` already have.
local WORKFLOW_MAX_TASK_MONEY_COPPER = 50000000000
-- The Pet Cage item every caged battle pet auctions as. A `battlePetSpeciesID`
-- beside any other key names a pet that key cannot be.
local WORKFLOW_BATTLE_PET_CAGE_KEY = "i:82800"

-- A canonical item key: `i:<itemId>` or `i:<itemId>:<suffixId>` for a Classic
-- random-suffix variant, neither segment leading-zeroed. Written as two anchored
-- matches plus segment lengths rather than one pattern, because Lua patterns
-- have no bounded repetition and an unbounded `%d*` alone would admit a
-- forty-digit id.
local function workflowItemKeyOk(value)
    if type(value) ~= "string" or #value > MAX_WORKFLOW_IDENT_BYTES then return false end
    local id = value:match("^i:([1-9]%d*)$")
    if id then return #id <= 7 end
    local base, suffix = value:match("^i:([1-9]%d*):([1-9]%d*)$")
    if base then return #base <= 7 and #suffix <= 5 end
    return false
end

-- A Crockford base32 ULID: 26 characters, I/L/O/U excluded.
local function workflowUlidOk(value)
    return type(value) == "string" and #value == WORKFLOW_TASK_UID_LENGTH
        and value:find("^[0-9A-HJKMNP-TV-Z]+$") ~= nil
end

-- One money leaf, at the DEPTH the choke reaches rather than at the shape the
-- accept-time walk admitted. Three things are decided here that could not be
-- decided there: the SIGN (which field a leaf sits in is per-kind knowledge),
-- the CEILING (the plan's own echo, which the accept walk has no per-field map to
-- apply), and the legend RESOLUTION restated as the executable form of section
-- 4.2's property 1 -- a leaf whose source names no entry, or an entry with an
-- empty name or an unreadable stamp, has no provenance and no age, so the TASK is
-- blocked rather than rendered with one unattributed figure.
local function workflowMoneyOk(leaf, signed, legend, ceiling)
    if type(leaf) ~= "table" then return false end
    local keys = 0
    for _ in pairs(leaf) do keys = keys + 1 end
    local copper = leaf.copper
    if copper == nil then
        return keys == 1 and workflowTextOk(leaf.reason, MAX_WORKFLOW_VOCAB_BYTES)
    end
    if keys ~= 2 then return false end
    if type(copper) ~= "number" or copper ~= math.floor(copper) then return false end
    if not signed and copper < 0 then return false end
    if copper > ceiling or copper < -ceiling then return false end
    local source = leaf.source
    if type(source) ~= "number" or source ~= math.floor(source) then return false end
    if source < 0 or source >= #legend then return false end
    local entry = legend[source + 1]
    return type(entry) == "table"
        and workflowTextOk(entry.name, MAX_WORKFLOW_LEGEND_NAME_BYTES)
        and validExpiry(entry.asOf)
end

local validateWorkflowValue

-- One nested array: dense, within its declared cap, every element against the
-- element descriptor. Density is re-proved here for the reason the accept walk
-- proves it -- `ipairs` stops at a hole and would validate a prefix while the
-- copy below hands out the whole table.
local function validateWorkflowArray(node, spec, legend, ceiling, depth)
    if type(node) ~= "table" then return false end
    local declared = 0
    for key in pairs(node) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return false end
        declared = declared + 1
    end
    if declared > spec.cap then return false end
    for index = 1, declared do
        local value = node[index]
        if value == nil then return false end
        if not validateWorkflowValue(value, spec.of, legend, ceiling, depth + 1) then
            return false
        end
    end
    return true
end

-- One object: STRICT, exactly as the wire's own schema is. A key the descriptor
-- does not name is a key the renderer never wrote, so the block means something
-- this build cannot see and the task is refused rather than armed on the half of
-- it that parsed.
local function validateWorkflowObject(node, spec, legend, ceiling, depth)
    if type(node) ~= "table" then return false end
    for key, value in pairs(node) do
        local field = spec.fields[key]
        if not field then return false end
        if not validateWorkflowValue(value, field, legend, ceiling, depth + 1) then
            return false
        end
    end
    for key, field in pairs(spec.fields) do
        if field.req and node[key] == nil then return false end
    end
    return true
end

function validateWorkflowValue(value, spec, legend, ceiling, depth)
    if depth > MAX_WORKFLOW_ACTION_DEPTH then return false end
    local shape = spec.t
    if shape == "int" then
        return type(value) == "number" and value == math.floor(value)
            and value >= spec.min and value <= spec.max
    elseif shape == "bool" then
        return type(value) == "boolean"
    elseif shape == "text" then
        return type(value) == "string" and #value > 0 and #value <= spec.bytes
            and (not spec.nonBlank or value:find("%S") ~= nil)
    elseif shape == "utf16Text" then
        return workflowUtf16TextOk(value, spec.units)
            and (not spec.nonBlank or value:find("%S") ~= nil)
    elseif shape == "vocab" then
        return workflowTextOk(value, MAX_WORKFLOW_VOCAB_BYTES)
    elseif shape == "enum" then
        return type(value) == "string" and spec.set[value] == true
    elseif shape == "itemKey" then
        return workflowItemKeyOk(value)
    elseif shape == "ulid" then
        return workflowUlidOk(value)
    elseif shape == "money" then
        return workflowMoneyOk(value, false, legend, ceiling)
    elseif shape == "smoney" then
        return workflowMoneyOk(value, true, legend, ceiling)
    elseif shape == "array" then
        return validateWorkflowArray(value, spec, legend, ceiling, depth)
    elseif shape == "object" then
        return validateWorkflowObject(value, spec, legend, ceiling, depth)
    end
    return false
end

-- ── The per-kind field table (00-program.md 2.1, mirrored field for field) ────
--
-- Text bounds are BYTES where the wire's are UTF-16 units, at the times-four
-- rule the rest of this file already applies: a unit can cost four bytes here,
-- and a byte bound below the renderer's unit bound would refuse valid multibyte
-- text the helper deliberately wrote.
--
-- `kind` and `srcs` are absent from every row and skipped by the walk: the
-- discriminator is checked against the task at accept time, and the legend is
-- what every money leaf resolves AGAINST, validated once ahead of the walk
-- rather than once per leaf.
local WORKFLOW_VARIANT_SPEC = {
    t = "object",
    fields = {
        itemLevel = { t = "int", min = 1, max = WORKFLOW_MAX_INT4 },
        itemSuffix = { t = "int", min = 1, max = WORKFLOW_MAX_INT4 },
        battlePetSpeciesID = { t = "int", min = 1, max = WORKFLOW_MAX_INT4 },
        bonusIds = { t = "array", cap = 8,
            of = { t = "int", min = 1, max = WORKFLOW_MAX_INT4 } },
    },
}

local WORKFLOW_QTY = { t = "int", req = true, min = 1, max = WORKFLOW_MAX_INT4 }

local WORKFLOW_ACTION_FIELDS = {
    buy = {
        itemKey = { t = "itemKey", req = true },
        variant = WORKFLOW_VARIANT_SPEC,
        qty = WORKFLOW_QTY,
        mode = { t = "enum", req = true, set = WORKFLOW_BUY_MODES },
        maxUnitCopper = { t = "money", req = true },
        maxTotalCopper = { t = "money" },
        commodity = { t = "bool" },
        searchTerm = { t = "text", bytes = 63 },
        capMaxAgeSeconds = { t = "int", min = 3600, max = 2592000 },
        sourcing = { t = "enum", req = true, set = WORKFLOW_BUY_SOURCING },
        listName = { t = "text", req = true, bytes = 256 },
        blocked = { t = "object", fields = { reason = { t = "vocab", req = true } } },
    },
    post = {
        itemKey = { t = "itemKey", req = true },
        variant = WORKFLOW_VARIANT_SPEC,
        qty = WORKFLOW_QTY,
        stackSize = { t = "int", req = true, min = 1, max = 1000 },
        numStacks = { t = "int", req = true, min = 1, max = 1000 },
        keepQty = { t = "int", req = true, min = 0, max = WORKFLOW_MAX_INT4 },
        allowPartialStack = { t = "bool", req = true },
        unitBidCopper = { t = "money" },
        unitBuyoutCopper = { t = "money" },
        normalUnitCopper = { t = "money" },
        undercutCopper = { t = "money" },
        minUnitCopper = { t = "money" },
        maxUnitCopper = { t = "money" },
        durationCode = { t = "enum", req = true, set = WORKFLOW_DURATION_CODES },
        postCapQty = { t = "int", min = 0, max = WORKFLOW_MAX_INT4 },
        ignoreBelowTimeLeftBand = { t = "int", min = 1, max = 4 },
        excludeOwnListings = { t = "bool", req = true },
        postCapObservedCharacters = { t = "int", req = true, min = 0, max = WORKFLOW_MAX_INT4 },
        postCapTotalCharacters = { t = "int", req = true, min = 0, max = WORKFLOW_MAX_INT4 },
        -- The character a per-character post was selected for (the 2026-09-05
        -- ruling on ES-AUC-03's escalation). OPTIONAL: the realm-faction sweep
        -- and the cancel-freed repost omit it, and the post adapter refuses a
        -- mismatch at confirm time rather than here -- the task's own SCOPE stays
        -- realm-faction, so gate 4 has nothing to compare it against.
        character = { t = "utf16Text", units = MAX_WORKFLOW_REGION_CHARACTER_KEY_UNITS },
    },
    cancel_scan = {
        operationName = { t = "text", req = true, bytes = 256 },
        rule = { t = "object", req = true, fields = {
            kind = { t = "enum", req = true, set = WORKFLOW_CANCEL_RULES },
            minUnitCopper = { t = "money" },
            undercutCopper = { t = "money" },
            expiringWithinBand = { t = "int", min = 1, max = 4 },
        } },
        items = { t = "array", req = true, cap = 200, of = { t = "object", fields = {
            k = { t = "itemKey", req = true },
            min = { t = "money" },
            u = { t = "money" },
        } } },
        character = { t = "utf16Text", units = MAX_WORKFLOW_REGION_CHARACTER_KEY_UNITS },
    },
    craft = {
        recipe = { t = "object", req = true, fields = {
            spellId = { t = "int", min = 1, max = WORKFLOW_MAX_INT4 },
            reagentSignature = { t = "text", req = true, bytes = 512 },
            name = { t = "text", req = true, bytes = 256 },
            nameLocale = { t = "text", bytes = 32 },
            profession = { t = "text", req = true, bytes = 128 },
        } },
        qty = { t = "int", req = true, min = 1, max = 1000 },
        reagents = { t = "array", req = true, cap = 12, of = { t = "object", fields = {
            k = { t = "itemKey", req = true },
            q = { t = "int", req = true, min = 1, max = 1000 },
            s = { t = "int", min = 1, max = 12 },
            o = { t = "bool" },
            ql = { t = "int", min = 1, max = 3 },
        } } },
        outputItemKey = { t = "itemKey", req = true },
        outputQtyPerCraft = { t = "int", req = true, min = 1, max = 1000 },
        outputQuality = { t = "int", min = 1, max = 5 },
        applyConcentration = { t = "bool" },
        itemTargetRule = { t = "enum", req = true, set = WORKFLOW_CRAFT_TARGET_RULES },
        blockedByTaskUid = { t = "array", req = true, cap = 4, of = { t = "ulid" } },
        unitCostCopper = { t = "money", req = true },
        unitRevenueCopper = { t = "money", req = true },
        marginCopper = { t = "smoney", req = true },
        ahCutCopper = { t = "money", req = true },
        cutRateBps = { t = "int", req = true, min = 0, max = 10000 },
        coverageIncomplete = { t = "bool" },
    },
    gather = {
        itemKey = { t = "itemKey", req = true },
        variant = WORKFLOW_VARIANT_SPEC,
        qty = WORKFLOW_QTY,
        sources = { t = "array", req = true, cap = 6, of = { t = "object", fields = {
            via = { t = "enum", req = true, set = WORKFLOW_GATHER_VIA },
            est = { t = "money" },
        } } },
        note = { t = "text", req = true, bytes = 800 },
    },
    mail = {
        -- 128 UTF-16 units at four bytes per unit, the conversion every text bound
        -- in this table uses. MOVES WITH MailAdapter.lua's MAX_RECIPIENT_BYTES,
        -- which states the same 512 and spells the derivation out.
        recipient = { t = "text", req = true, bytes = 512, nonBlank = true },
        recipientIsOwnCharacter = { t = "bool", req = true },
        items = { t = "array", req = true, cap = 12, of = { t = "object", fields = {
            k = { t = "itemKey", req = true },
            q = { t = "int", req = true, min = 1, max = 1000 },
        } } },
        codCopper = { t = "money" },
        attachMoneyCopper = { t = "money" },
        subject = { t = "text", req = true, bytes = 256 },
        bodyText = { t = "text", bytes = 800 },
        recipientFaction = { t = "vocab", req = true },
        recipientGameVersion = { t = "vocab", req = true },
        recipientAssumed = { t = "bool", req = true },
        bindUnverified = { t = "bool", req = true },
    },
    vendor = {
        itemKey = { t = "itemKey", req = true },
        variant = WORKFLOW_VARIANT_SPEC,
        qty = WORKFLOW_QTY,
        direction = { t = "enum", req = true, set = WORKFLOW_VENDOR_DIRECTIONS },
        expectedUnitCopper = { t = "money" },
        maxUnitCopper = { t = "money" },
        reason = { t = "enum", req = true, set = WORKFLOW_VENDOR_REASONS },
        variantStrict = { t = "bool", req = true },
        thresholdCopper = { t = "money" },
    },
    move = {
        itemKey = { t = "itemKey", req = true },
        variant = WORKFLOW_VARIANT_SPEC,
        qty = WORKFLOW_QTY,
        from = { t = "enum", req = true, set = WORKFLOW_MOVE_ENDPOINTS },
        to = { t = "enum", req = true, set = WORKFLOW_MOVE_ENDPOINTS },
        character = { t = "utf16Text", units = MAX_WORKFLOW_CHARACTER_UNITS },
        variantStrict = { t = "bool", req = true },
        reservedQty = { t = "int", req = true, min = 0, max = WORKFLOW_MAX_INT4 },
        moveUid = { t = "ulid", req = true },
        bindUnverified = { t = "bool", req = true },
        guidedManual = { t = "bool", req = true },
    },
    destroy = {
        itemKey = { t = "itemKey", req = true },
        variant = WORKFLOW_VARIANT_SPEC,
        qty = WORKFLOW_QTY,
        method = { t = "enum", req = true, set = WORKFLOW_DESTROY_METHODS },
        expectedOutputs = { t = "array", req = true, cap = 6, of = { t = "object", fields = {
            k = { t = "itemKey", req = true },
            per100 = { t = "int", req = true, min = 1, max = 100000 },
        } } },
        inputValueCopper = { t = "money", req = true },
        outputValueCopper = { t = "money", req = true },
        marginCopper = { t = "smoney", req = true },
        confirmClass = { t = "enum", req = true, set = WORKFLOW_DESTROY_CONFIRM },
        spellId = { t = "int", min = 1, max = WORKFLOW_MAX_INT4 },
        spellName = { t = "text", req = true, bytes = 192 },
        minStack = { t = "int", req = true, min = 1, max = 1000 },
    },
}

-- The cross-field rules -- the ones the shapes alone cannot state, mirrored from
-- the wire's own superRefine so a task the compiler would have refused is a task
-- this build refuses too.
local WORKFLOW_ACTION_RULES = {
    buy = function(block)
        -- Legacy `PlaceAuctionBid` takes a bid; the modern commodity path has no
        -- bid stage, so a bid there names a transaction no client performs.
        return not (block.mode == "bid" and block.commodity == true)
    end,
    post = function(block)
        -- With none of the three there is no figure to resolve to at confirm
        -- time, and the confirm-time clamp has no operand.
        return block.unitBidCopper ~= nil or block.unitBuyoutCopper ~= nil
            or block.normalUnitCopper ~= nil
    end,
    craft = function(block)
        -- An auction-house cut is a fraction OF the revenue figure, so two
        -- different legend entries would render a margin composed of numbers
        -- captured at two different instants.
        local cut, revenue = block.ahCutCopper, block.unitRevenueCopper
        if type(cut) ~= "table" or type(revenue) ~= "table" then return false end
        if cut.copper == nil or revenue.copper == nil then return true end
        return cut.source == revenue.source
    end,
    mail = function(block)
        -- `SetSendMailCOD` and `SetSendMailMoney` are staging calls Blizzard's
        -- own send-mail UI treats as exclusive, so a plan carrying both is
        -- unfulfillable.
        return block.codCopper == nil or block.attachMoneyCopper == nil
    end,
    vendor = function(block)
        local allowed = block.direction == "sell"
            and WORKFLOW_VENDOR_SELL_REASONS or WORKFLOW_VENDOR_BUY_REASONS
        if not allowed[block.reason] then return false end
        -- Required on the buy arm so a vendor price change is a refusal the
        -- player sees rather than an overspend they do not.
        return block.direction ~= "buy" or block.maxUnitCopper ~= nil
    end,
    move = function(block)
        if (block.from == "guild_bank" or block.to == "guild_bank")
            and block.guidedManual ~= true then
            return false
        end
        if block.from == block.to then return false end
        -- `reservedQty` is the FLOOR the source retains, never a discount on the
        -- move: a reservation above the move quantity is arithmetic the compiler
        -- cannot have produced.
        return block.reservedQty <= block.qty
    end,
}

-- The one rule that spans two objects rather than two fields: a caged battle pet
-- auctions as the Pet Cage item, so `battlePetSpeciesID` beside any other key
-- names a pet that key cannot be. A block with a variant and no `itemKey` claims
-- nothing and is left alone, which is the wire's own reading.
local function workflowVariantAgrees(block)
    local variant = block.variant
    if type(variant) ~= "table" or variant.battlePetSpeciesID == nil then return true end
    if block.itemKey == nil then return true end
    return block.itemKey == WORKFLOW_BATTLE_PET_CAGE_KEY
end

-- Gate 6, whole: the block walked to a bounded depth, every field's type, range
-- and byte bound, every array within its mirror, every money leaf attributed --
-- and then the kind's own cross-field rules.
local function validateWorkflowActionBlock(kind, block, ceiling)
    local fields = WORKFLOW_ACTION_FIELDS[kind]
    if type(fields) ~= "table" or type(block) ~= "table" then return false end
    local legend = block.srcs
    if legend == nil then
        legend = {}
    elseif type(legend) ~= "table" then
        return false
    end
    for key, value in pairs(block) do
        if key ~= "kind" and key ~= "srcs" then
            local spec = fields[key]
            if not spec then return false end
            if not validateWorkflowValue(value, spec, legend, ceiling, 1) then return false end
        end
    end
    for key, spec in pairs(fields) do
        if spec.req and block[key] == nil then return false end
    end
    if not workflowVariantAgrees(block) then return false end
    local rule = WORKFLOW_ACTION_RULES[kind]
    return not rule or rule(block) == true
end

-- Gate 6b -- `durationCode` resolution, `post` only (spec section 9.3).
--
-- The semantic token is resolved against feature-detected client sources in
-- order, each pcall'd, and the RESOLVED HOURS are what a confirmation shows. The
-- ladder exists because the duration enum is a recorded SOURCE CONFLICT
-- (capability matrix section 3.1: `PostAuction` documents 2/8/24 h while
-- `StartAuction` and `C_AuctionHouse.PostItem` document 12/24/48 h, and the
-- flavor badges overlap), and the matrix's own directive is to read the table
-- from the client and never from a constant. Making `client_refused` the only
-- outcome -- which is what treating that directive as a documented capability
-- would do -- would have made every `post` task unexecutable on every flavor.
--
--   1. The client's duration constants (`AUCTION_DURATION_ONE`/`_TWO`/`_THREE`),
--      its own localized strings; the hours are the leading number in that text.
--      Legacy Blizzard_AuctionUI publishes them and the modern sell frame reads
--      them too. (A rung ahead of this one read a `durations` table off
--      `AuctionHouseFrame`; no client defines that field — Blizzard_AuctionHouseUI
--      on all six branches — so it answered only a harness double, and it is gone.)
--   2. `BBB.AUCTION_DURATIONS[generation]`, keyed by the RUNTIME generation
--      verdict and never by flavor. That table is ES-WIRE-24's; absent here it
--      simply does not answer. It carries a `modern` row ONLY: 12/24/48 is
--      documented for the modern posting call and is the same on every client that
--      has a modern house, while the `legacy` row it used to carry was the
--      pre-3.3.3 2/8/24 set — wrong for every legacy house from Wrath on, and
--      rendered on the confirm bar the player posts against. So a legacy client
--      publishing no duration constants falls through to the refusal below, which
--      is what this comment already said should happen.
--
-- Both failing is `client_refused` -- visible and specific, not the
-- `adapter_unsupported` bucket, because the family IS supported and one lookup is
-- what is missing.
local WORKFLOW_DURATION_BAND = { short = 1, medium = 2, long = 3 }
local WORKFLOW_LEGACY_DURATION_GLOBALS = {
    "AUCTION_DURATION_ONE", "AUCTION_DURATION_TWO", "AUCTION_DURATION_THREE",
}

local function workflowDurationHours(self, code)
    local band = WORKFLOW_DURATION_BAND[code]
    if not band then return nil end

    local legacy = _G[WORKFLOW_LEGACY_DURATION_GLOBALS[band]]
    if type(legacy) == "string" then
        local hours = tonumber(legacy:match("%d+"))
        if hours and hours > 0 then return hours end
    elseif type(legacy) == "number" and legacy > 0 then
        return legacy
    end

    local shipped = BBB.AUCTION_DURATIONS
    if type(shipped) == "table" and type(self.AuctionGeneration) == "function" then
        local ok, generation = pcall(self.AuctionGeneration, self)
        if ok and type(generation) == "string" then
            local row = shipped[generation]
            if type(row) == "table" and type(row[code]) == "number" and row[code] > 0 then
                return row[code]
            end
        end
    end
    return nil
end

-- A bounded deep copy. The side table holds what the sandbox decoded, and this is
-- the ONLY thing that leaves it: a caller holds a snapshot it may mutate freely
-- and a mutation reaches nothing.
--
-- `maxDepth` is a PARAMETER rather than the one constant it used to read,
-- because the two shapes this copies have two different deepest paths and one
-- bound could only fit the shallower: an `action` block's is four (capped at the
-- walk's six, the bound the accept-time validator already proved), and the
-- `logistics` block's is seven. Defaulting keeps the action call sites reading
-- exactly as they did.
local function copyWorkflowAction(node, depth, maxDepth)
    maxDepth = maxDepth or MAX_WORKFLOW_ACTION_DEPTH
    if depth > maxDepth then return nil end
    local out = {}
    for key, value in pairs(node) do
        if type(value) == "table" then
            out[key] = copyWorkflowAction(value, depth + 1, maxDepth)
        else
            out[key] = value
        end
    end
    return out
end

-- Is the family's window open (gate 5)? Any candidate frame shown answers yes;
-- an absent global, a frame that answers nothing, or a raise all read as CLOSED.
local function workflowFrameOpen(family)
    local candidates = WORKFLOW_ACTION_FRAMES[family]
    if not candidates then return true end
    for _, name in ipairs(candidates) do
        local frame = _G[name]
        if type(frame) == "table" and type(frame.IsShown) == "function" then
            local ok, shown = pcall(frame.IsShown, frame)
            if ok and shown then return true end
        end
    end
    return false
end

-- Whether attribute configuration is legal right now. An ABSENT predicate reads
-- as IN COMBAT -- the fail-closed half, and the same reading Actions.lua takes:
-- guessing "out of combat" writes attributes the client refuses, mid-fight, with
-- nothing to say so.
local function workflowInCombat()
    local fn = _G.InCombatLockdown
    if type(fn) ~= "function" then return true end
    local ok, value = pcall(fn)
    if not ok then return true end
    return value and true or false
end

-- ── One realm, two spellings ────────────────────────────────────────────────
--
-- Every identity key this addon builds runs through `GetUploadRealmName`, which
-- STRIPS spaces, hyphens and periods — so the addon's own spelling of the owner's
-- Forever beta realm is `ClassicBetaPvP2` while the client, and every surface that
-- reads the client, spells it `Classic Beta PvP 2`.
--
-- The website holds BOTH: the character upload sends `realm` (display) beside
-- `normalizedRealm`, and `economyScopeSet.ts` composes every task scope
-- `<Realm>-<Faction>` and every region-character key `<REGION>:<Name>-<Realm>-
-- <Faction>` from the DISPLAY one (its own fixtures pin `Kirin Tor-Alliance` and
-- `Bloodsail Buccaneers-Alliance`). Comparing only the normalized spelling
-- therefore refused every realm- and character-scoped task on every realm whose
-- name carries a separator — most Classic realms, and all of Forever's.
--
-- Answered as an ADDITIONAL accepted reading rather than as a replacement, the
-- same shape gate 4 already takes for the market/data key pair: the normalized
-- key stays the exact-match subject, so every plan already compiled against it and
-- every shipped fixture is untouched. Published here rather than in Constants.lua
-- because the two auction adapters need the character half and a resolver that
-- gets copied is how two surfaces come to disagree about one realm.

-- The realm as the CLIENT spells it, or nil. `GetDisplayRealmName` already answers
-- nil rather than a placeholder and already rejects the empty spelling the client
-- publishes before identity settles; both are re-checked here because a scoped copy
-- of the addon table may carry neither.
local function displayRealmSpelling(self)
    local ok, realm = pcall(self.GetDisplayRealmName, self)
    if not ok or type(realm) ~= "string" or realm:match("^%s*$") then return nil end
    return realm
end

-- `<DisplayRealm>-<Faction>`: the market key in the site's spelling, or nil when
-- this client cannot answer either half.
local function displayMarketKey(self)
    local realm = displayRealmSpelling(self)
    if not realm then return nil end
    local ok, faction = pcall(self.GetFactionKey, self)
    if not ok or type(faction) ~= "string" or faction == "" then return nil end
    return realm .. "-" .. faction
end

--- Does `scopeValue` name this character's market in the CLIENT's own spelling of
--- the realm?
---
--- Published because gate 4 below is not the only realm gate: AHPost's queue build
--- runs a second one whose own contract is to accept exactly the readings gate 4
--- accepts, and a reading it cannot reach would block the rows the choke had just
--- admitted. A predicate rather than a key accessor, for the reason
--- `MatchesPlayerRegionCharacterKey` is one — both callers ask this question and
--- neither wants a key it then has to nil-check — and because a public
--- `Get…Market…` symbol is a price-shaped name that reads no price.
function BBB:MatchesDisplayRealmScope(scopeValue)
    if type(scopeValue) ~= "string" or scopeValue == "" then return false end
    return displayMarketKey(self) == scopeValue
end

-- `<REGION>:<Name>-<DisplayRealm>-<Faction>`, or nil.
--
-- The NORMALIZED key is the gate and is built first, by its own accessor: every
-- identity question — a base region the account registry can carry, a hyphen-free
-- name, a resolved realm, a faction inside the closed set — is answered there, so a
-- client that cannot build it has no display reading either and an unresolved
-- identity still refuses. This only RE-SPELLS the realm segment of a key that
-- already exists, which is also what keeps the two readings from drifting apart if
-- the constructor moves: the tail it replaces is the one the constructor appended.
local function displayCharacterKey(self, normalized)
    local realmOk, realm = pcall(self.GetUploadRealmName, self)
    local factionOk, faction = pcall(self.GetUploadFaction, self)
    if not realmOk or type(realm) ~= "string" or realm == "" then return nil end
    if not factionOk or type(faction) ~= "string" or faction == "" then return nil end
    local display = displayRealmSpelling(self)
    if not display then return nil end
    local tail = "-" .. realm .. "-" .. faction
    -- The key was built with the normalized spelling appended; anything else is a
    -- constructor this file no longer mirrors, and guessing at the seam would
    -- re-spell the NAME on a realm that happens to end the same way.
    if #normalized <= #tail or normalized:sub(-#tail) ~= tail then return nil end
    return normalized:sub(1, #normalized - #tail) .. "-" .. display .. "-" .. faction
end

--- Does `candidate` name THIS character, in either spelling of its realm?
---
--- The predicate rather than a second key accessor, because both auction adapters
--- ask exactly this question and neither distinguishes "no key" from "another
--- character": an identity this client cannot resolve refuses, which is what the
--- exact-match comparison it replaces already did.
function BBB:MatchesPlayerRegionCharacterKey(candidate)
    if type(candidate) ~= "string" or candidate == "" then return false end
    local ok, normalized = pcall(self.GetPlayerRegionCharacterKey, self)
    if not ok or type(normalized) ~= "string" or normalized == "" then return false end
    if candidate == normalized then return true end
    return candidate == displayCharacterKey(self, normalized)
end

-- ── The four scope kinds a task can carry ───────────────────────────────────
--
-- The wire's `WorkflowTaskScope` enum is `account`, `game_version`, `realm_faction`
-- and `character`, and the server admits `assignedCharacter` ONLY on a `character`
-- scope (the `user_tasks` CHECK). Gate 4 used to know two of the four and refuse the
-- rest `wrong_realm`, so every character-scoped list — a restock, a crafting
-- deficit, one character's posts or cancels — was refused on the very character it
-- named, and so was every game-version list. One predicate answers all four, so the
-- choke, the adapters' own revalidations and the surfaces that filter at render time
-- cannot come to disagree about a scope.

-- `<Realm>-<Faction>` against this client's market in its THREE readings: the market
-- key, the data key (the same string on Classic; the bare realm on Retail) and the
-- site's display spelling of the realm ("One realm, two spellings" above). Gate 4's
-- realm_faction scope and the character scope's realm half both read it.
local function realmFactionScopeMatches(self, value)
    if type(value) ~= "string" or value == "" then return false end
    local marketOk, marketKey = pcall(self.GetMarketKey, self)
    if marketOk and marketKey == value then return true end
    local realmOk, realmKey = pcall(self.GetRealmKey, self)
    if realmOk and realmKey == value then return true end
    local displayKey = displayMarketKey(self)
    return displayKey ~= nil and displayKey == value
end

local CHARACTER_SCOPE_REGIONS = { US = true, EU = true, KR = true, TW = true }
local CHARACTER_SCOPE_FACTIONS = { Alliance = true, Horde = true, Neutral = true }

-- A character scope's value, `<REGION>:<Name>-<Realm>-<Faction>`, split into the
-- region, the name and the `<Realm>-<Faction>` remainder — or nil for any other
-- shape. The grammar is the backend's: the first `:` ends the region; a character
-- name carries no hyphen (a Forever first and last name join with a SPACE), so the
-- first hyphen after the colon ends the name; and the faction is the last hyphen's
-- tail, which is what lets the realm itself carry hyphens.
local function parseCharacterScope(value)
    if type(value) ~= "string" then return nil end
    local region, rest = value:match("^(%u%u):(.+)$")
    if not region or not CHARACTER_SCOPE_REGIONS[region] then return nil end
    local name, realmFaction = rest:match("^([^%-]+)%-(.+)$")
    if not name then return nil end
    local realm, faction = realmFaction:match("^(.+)%-(%a+)$")
    if not realm or not CHARACTER_SCOPE_FACTIONS[faction] then return nil end
    return region, name, realmFaction
end

-- true, or false and the axis that refused: "realm" (another region or market, or a
-- value this build cannot parse) or "character" (this market, another name).
local function characterScopeMatches(self, value)
    local region, name, realmFaction = parseCharacterScope(value)
    if not region then return false, "realm" end
    -- The addon's own UPLOAD region, base code: never the display fallback, so a
    -- client that cannot resolve its region has no key to compare and refuses.
    local regionOk, own = pcall(self.GetCharacterRegion, self)
    if not regionOk or own ~= region then return false, "realm" end
    if not realmFactionScopeMatches(self, realmFaction) then return false, "realm" end
    local nameOk, player = pcall(self.GetPlayerName, self)
    if not nameOk or type(player) ~= "string" or player ~= name then
        return false, "character"
    end
    return true
end

-- The game-version half of a compiled scope, in the wire's own vocabulary
-- (`WORKFLOW_SCOPE_GAME_VERSIONS`, position for position with `WORKFLOW_FLAVORS`),
-- which is NOT the addon's pool slug: MoP is `mop-classic` there, TBC `tbc-classic`
-- and Season of Discovery `sod-classic`.
local WORKFLOW_SCOPE_GAME_VERSION_BY_FLAVOR = {
    mainline = "retail", mists = "mop-classic", tbc = "tbc-classic",
    sod = "sod-classic", classic_era = "classic_era", wrath = "wrath",
    cata = "cata", forever = "forever",
}

-- This client's game-version scope value, or nil. Read through Ledger.lua's
-- `UploadFlavorAndRegion`, the one translation into the wire's flavour vocabulary
-- (it splits Season of Discovery off Era by the region prefix, refuses an unplaced
-- build, and holds Forever to its plain US/EU identities), so a second map of "what
-- is this client called" is not written here.
local function ownScopeGameVersion(self)
    if type(self.UploadFlavorAndRegion) ~= "function" then return nil end
    local ok, flavor = pcall(self.UploadFlavorAndRegion, self)
    if not ok then return nil end
    return WORKFLOW_SCOPE_GAME_VERSION_BY_FLAVOR[flavor]
end

--- This client's value for a `game_version` task scope, or nil when the client
--- cannot be placed. Published so a refusal can show the value it compared against.
function BBB:WorkflowScopeGameVersion()
    return ownScopeGameVersion(self)
end

--- Does a `character` scope value name THIS character: this client's base upload
--- region, this market in any realm-faction reading, and this character's full name?
--- true, or false and the axis that refused ("realm" or "character").
function BBB:MatchesCharacterScope(value)
    return characterScopeMatches(self, value)
end

--- Does a task scoped (`scopeKind`, `scopeValue`) belong on THIS client?
---
--- true, or false and the axis that refused: "realm" (another market or region, or a
--- character key this build cannot read), "character" (this market, another
--- character), "game_version" (another game version) or "scope" (a scope kind this
--- build does not know, refused because a row whose scope cannot be compared may
--- belong to another realm entirely). `assignedCharacter` is the caller's second
--- question and is not answered here.
---
--- `scopeGameVersion` is the task record's own `scopeGameVersion`, the game version
--- the plan compiled it for, and every caller passes it. A realm key does not name a
--- game version (Classic Era and the MoP Classic realms share names such as Mankrik
--- and Pagle), and the helper writes ONE account plan into every install, so a
--- `realm_faction` or `character` task compiled for one game version matched a
--- same-named realm of another and armed there at the other game's caps (WFLOW-03).
--- Where the task names a version, this client must be that version or the answer is
--- "game_version", whatever the scope kind; where it names none (a plan from a server
--- or helper that predates the field), the scope compares as it always has.
function BBB:MatchesWorkflowScope(scopeKind, scopeValue, scopeGameVersion)
    if scopeGameVersion ~= nil then
        local own = ownScopeGameVersion(self)
        if own == nil or own ~= scopeGameVersion then return false, "game_version" end
    end
    if scopeKind == "account" then return true end
    if scopeKind == "realm_faction" then
        if realmFactionScopeMatches(self, scopeValue) then return true end
        return false, "realm"
    end
    if scopeKind == "character" then return characterScopeMatches(self, scopeValue) end
    if scopeKind == "game_version" then
        local own = ownScopeGameVersion(self)
        if own ~= nil and own == scopeValue then return true end
        return false, "game_version"
    end
    return false, "scope"
end

-- The adapter family a task kind routes to. Answered by the REGISTRY
-- (Actions.lua's `kinds` map) rather than by a second table here, with one
-- exception the registry itself declares: `vendor` routes to two families and the
-- block's own `direction` is what picks between them. A direction outside the
-- closed pair names neither family, so the block is refused on shape.
local function workflowActionFamily(self, kind, block)
    if kind == "vendor" then
        local direction = type(block) == "table" and block.direction or nil
        if direction == "sell" then return "vendor_sell" end
        if direction == "buy" then return "vendor_buy" end
        return nil
    end
    if type(self.ActionFamiliesForKind) ~= "function" then return nil end
    local ok, families = pcall(self.ActionFamiliesForKind, self, kind)
    if not ok or type(families) ~= "table" then return nil end
    return families[1]
end

-- A task's block and its record in the resident plan, or nil for either. The ONE
-- index of the side table: the choke below and the identity half it shares its
-- block with (`WorkflowTaskIdentity`) both read it through here.
local function workflowTaskEntry(plan, taskUid)
    local block = workflowActionBlocks[taskUid]
    for _, candidate in ipairs(plan.tasks) do
        if candidate.taskUid == taskUid then return block, candidate end
    end
    return block, nil
end

-- Gate 6, memoized: the shape does not change while a plan is resident, and the
-- walk is the expensive half of the choke. ONE verdict per task for every reader
-- here, so the action block and its identity half cannot disagree about whether a
-- block validated.
local function workflowActionShapeOk(plan, record, block, taskUid)
    local verdict = workflowActionVerdicts[taskUid]
    if verdict == nil then
        local ceiling = WORKFLOW_MAX_TASK_MONEY_COPPER
        local echoed = plan.limits and plan.limits.maxTaskMoneyCopper
        if type(echoed) == "number" and echoed < ceiling then ceiling = echoed end
        verdict = validateWorkflowActionBlock(record.kind, block, ceiling) and "ok" or "failed"
        workflowActionVerdicts[taskUid] = verdict
    end
    return verdict == "ok"
end

-- The validated `action` block for `taskUid`, as a fresh per-call copy, once
-- every eligibility gate passes -- or nil and the `task_blocked` reason.
--
-- Gate order is spec section 9.3's, with ONE mechanical necessity: gate 1 (the
-- plan choke) is evaluated first, because a family cannot be named without a
-- task and a task cannot be named without a plan. Combat and the generation
-- latch still precede every adapter, scope and shape question, which is what
-- their numbering buys.
--
--   1  no readable plan (absent, expired, clockless)      plan_stale
--      or the task past its own `validUntil`
--   0  a secure-attribute family in combat lockdown       in_combat
--   0b an auction family with no settled generation       wrong_generation
--   2  the family's kill switch is off                    adapter_disabled
--   3  the capability probe refuses the family here       adapter_unsupported
--   4  the task's scope is another market, region or      wrong_realm
--      game version, or a scope this build cannot read,
--      or an auction task at a neutral auction house
--      its character scope or assignedCharacter names     wrong_character
--      another character
--   5  the window the family's call needs is shut         house_closed
--   6  the block fails deep validation                    validation_failed
--   6b `durationCode` resolves against no client source   client_refused
--
-- `taskUid` is the task's 26-character uid. The answer is a fresh deep copy of the
-- validated block, or the refusal from `BBB.WORKFLOW_ACTION_BLOCK_REASONS` instead
-- of it, plus -- on success -- the adapter family the task routes to.
--
-- ONE refusal carries a fourth answer: gate 4's neutral-house half answers
-- `nil, "wrong_realm", nil, "neutral_house"`. The wire word is the scope refusal's,
-- but the player is on the task's own realm, faction and character, so a surface
-- that renders the refusal says the house is neutral (`WorkflowNeutralHouseText`)
-- rather than that the task belongs to another realm.
function BBB:WorkflowActionTask(taskUid)
    if type(taskUid) ~= "string" then return refuseAction("validation_failed") end

    local plan = currentWorkflowPlan(self)
    if not plan then return refuseAction("plan_stale") end

    local block, record = workflowTaskEntry(plan, taskUid)

    if block == nil then
        -- The uid names a row this build will not arm, and the two ways that
        -- happens are different facts. A row that IS in the plan carries a note
        -- kind, which forbids an action block outright; a uid the plan does not
        -- carry at all was refused at accept (an unattributable leaf, a
        -- disagreeing discriminator, an over-cap block) or belongs to another
        -- plan, and `validation_failed` is the word that accept-time refusal
        -- already used for it.
        if record then return refuseAction("schema_unsupported") end
        return refuseAction("validation_failed")
    end
    -- Unreachable by construction: applyWorkflowPlan appends the record and the
    -- block together, or neither. Refused rather than asserted, because the one
    -- shape that would produce it is a future edit that separates them.
    if not record then return refuseAction("validation_failed") end

    -- Gate 1, the task's own half. A v3 task carries its own deadline beside the
    -- plan's (`validUntil`, the site's validity window for that one task), and a task
    -- past it is as stale as a plan past `expiresAt`, however long the plan's window
    -- still runs. Read against the same server clock the plan choke just proved
    -- positive; a clock that cannot answer now is stale, never open.
    if record.validUntil ~= nil then
        local now = self:ServerNow()
        if type(now) ~= "number" or now ~= now or now >= record.validUntil then
            return refuseAction("plan_stale")
        end
    end

    local family = workflowActionFamily(self, record.kind, block)
    if not family then return refuseAction("validation_failed") end

    -- Gate 0. Scoped to the families a reconfiguration actually binds: the
    -- container paths cannot write attributes in lockdown at all, while an
    -- ordinary hardware-driven OnClick is not what the matrix's rule is about.
    if WORKFLOW_ACTION_EXECUTION_MODELS[family] == "secure_attribute"
        and workflowInCombat() then
        return refuseAction("in_combat")
    end

    -- Gate 0b. `BBB:AuctionGeneration` is the sole discriminator and its first
    -- rung is the scanner's own predicate, which carries the
    -- AUCTION_HOUSE_SCRIPT_DEPRECATED latch -- so a realm the client has already
    -- told us is not running the legacy script answers `modern` here however the
    -- raw globals read, and an in-flight legacy action task blocks with a
    -- specific visible fact rather than in the `client_refused` bucket. Both or
    -- neither namespace present is `unknown`, which disarms every auction family.
    if WORKFLOW_AH_FAMILIES[family] then
        local generation
        if type(self.AuctionGeneration) == "function" then
            local ok, verdict = pcall(self.AuctionGeneration, self)
            if ok then generation = verdict end
        end
        if generation ~= "legacy" and generation ~= "modern" then
            return refuseAction("wrong_generation")
        end
    end

    -- Gate 2. One family per kind (the vendor split is resolved above), so one
    -- lookup answers all three of the registry's votes.
    if type(self.ActionFamilyEnabled) ~= "function" then
        return refuseAction("adapter_unsupported")
    end
    local enabledOk, enabled = pcall(self.ActionFamilyEnabled, self, family)
    if not enabledOk or enabled ~= true then return refuseAction("adapter_disabled") end

    -- Gate 3. The addon's own read-only capability probe for this family on this
    -- client. The registry answers in ITS vocabulary and this is where the two
    -- meet: a reason that names a fact the wire has a word for keeps that word,
    -- and everything else is `adapter_unsupported`.
    if type(self.DescribeAction) ~= "function" then
        return refuseAction("adapter_unsupported")
    end
    local describeOk, describe = pcall(self.DescribeAction, self, family)
    if not describeOk or type(describe) ~= "table" then
        return refuseAction("adapter_unsupported")
    end
    if describe.available ~= true then
        local reason = describe.reason
        if reason == "generation_mismatch" then return refuseAction("wrong_generation") end
        if reason == "frame_closed" then return refuseAction("house_closed") end
        if reason == "plan_absent" or reason == "plan_stale" then
            return refuseAction("plan_stale")
        end
        if reason == "kill_switch_off" then return refuseAction("adapter_disabled") end
        return refuseAction("adapter_unsupported")
    end

    -- Gate 4. The task's own scope against this client (`MatchesWorkflowScope`,
    -- all four scope kinds), then its assigned character against this character.
    -- Both fail CLOSED on a scope vocabulary this build does not know: a row whose
    -- scope cannot be compared is a row that may belong to another realm entirely.
    --
    -- THREE readings of a realm-faction key are accepted, and that is a divergence
    -- rather than indecision. The site scopes every task `<Realm>-<Faction>` on EVERY
    -- flavor, while `GetRealmKey()` is the DATA key and drops the faction suffix on a
    -- non-Classic client — so on a Retail realm the two accessors name the same
    -- market with different strings, and comparing against only the data key refused
    -- every Retail action task here. `GetMarketKey()` is the market identity and is
    -- the same string as the data key on Classic, so admitting both widens nothing
    -- there and separates the two factions everywhere. The THIRD reading is the
    -- site's own spelling of the realm (see "One realm, two spellings" above), a
    -- second SPELLING of this client's own market and never a wildcard. A character
    -- scope's realm half reads the same three.
    --
    -- A character scope that names this market and another character is
    -- `wrong_character`, the word the assignment check below uses for the same fact.
    --
    -- A task the plan compiled for another GAME VERSION is `wrong_realm` too, on
    -- every scope kind: the record's `scopeGameVersion`, where the plan names one.
    local scopeOk, inScope, axis = pcall(self.MatchesWorkflowScope, self,
        record.scopeKind, record.scopeValue, record.scopeGameVersion)
    if not scopeOk or inScope ~= true then
        return refuseAction(scopeOk and axis == "character" and "wrong_character"
            or "wrong_realm")
    end
    if record.assignedCharacter ~= nil then
        local nameOk, name = pcall(self.GetPlayerName, self)
        if not nameOk or type(name) ~= "string" or name ~= record.assignedCharacter then
            return refuseAction("wrong_character")
        end
    end
    -- A goblin auction house (Booty Bay, Gadgetzan, Everlook) is a market of its own
    -- with no wire key, so no task is scoped to it: an auction task compiled for this
    -- realm's faction house would post into it at the neutral deposit, or buy and
    -- cancel against the faction market's figures. Scanner.lua's fail-safe reading
    -- (`BBB:IsNeutralAuctionHouse`: true only on a POSITIVE neutral reading of the
    -- open house) is the one the scan lanes stand down on, and absent or raising it
    -- leaves the task as it was.
    if WORKFLOW_AH_FAMILIES[family] and type(self.IsNeutralAuctionHouse) == "function" then
        local neutralOk, neutral = pcall(self.IsNeutralAuctionHouse, self)
        if neutralOk and neutral == true then
            return nil, "wrong_realm", nil, "neutral_house"
        end
    end

    -- Gate 5.
    if not workflowFrameOpen(family) then return refuseAction("house_closed") end

    -- Gate 6, memoized (`workflowActionShapeOk`).
    if not workflowActionShapeOk(plan, record, block, taskUid) then
        return refuseAction("validation_failed")
    end

    -- Gate 6b.
    if record.kind == "post" and workflowDurationHours(self, block.durationCode) == nil then
        return refuseAction("client_refused")
    end

    return copyWorkflowAction(block, 1), nil, family
end

--- The sentence for the choke's neutral-house refusal (its fourth answer,
--- `neutral_house`): one home for the words, which the post row, the auctioning bar
--- and the buy lane all say. Resolved at call time, because `Locales\enUS.lua` loads
--- after this file.
function BBB:WorkflowNeutralHouseText()
    return BBB.LocaleLabel("AH_TASK_NEUTRAL_HOUSE",
        "this auction house is a neutral one; the task is for your faction's house")
end

--- The resolved posting duration in HOURS for a semantic `durationCode`, or nil
--- where no client source answers. Published so a confirmation surface renders
--- the same number gate 6b resolved rather than resolving a second one.
function BBB:WorkflowActionDurationHours(code)
    return workflowDurationHours(self, code)
end

-- ── A task's identity half, readable with its window shut ────────────────────
--
-- WHAT A ROW IS, without what it may DO. The choke above hands a block out only once
-- every gate passes, so a list painted while the family's window is shut (the
-- mailbox, the merchant, a profession window) or while the craft family is latched
-- was handed nothing and could not say which item, how many, for whom or which
-- recipe the task is about: a mail task read "Qty -" with an empty For cell, and a
-- craft task "loading... · 0/0" with its materials gone from the Materials tab. Those
-- words are what the row IS, never what it costs, and the task list already lists
-- the row, so they are answered here from the same validated block under gate 1 (a
-- readable plan) and gate 6 (the block validated) and none of the others: this arms
-- nothing and names no adapter family. The gates still decide what can be ACTED on —
-- every press reaches its task through `WorkflowActionTask`, never through this.
--
-- NO MONEY, BY SHAPE: the answer is built from a closed list of identity fields, so a
-- money leaf at any depth (a legend, a cap, a `cancel_scan` item's `min` beside its
-- `k`) has no path out through here, whatever a later schema adds to a block.
local WORKFLOW_IDENTITY = {
    -- Scalars, copied as they are.
    fields = { "itemKey", "qty", "direction", "recipient", "from", "to", "method",
        "moveUid", "outputItemKey", "outputQtyPerCraft", "coverageIncomplete" },
    -- The recipe object, and the two lists of objects, each cut to the keys named.
    recipe = { "spellId", "profession" },
    lists = { reagents = { "k", "q", "o", "s", "ql" }, items = { "k", "q" } },
}

function WORKFLOW_IDENTITY.pick(node, keys)
    local out = {}
    for _, key in ipairs(keys) do
        local value = node[key]
        if value ~= nil and type(value) ~= "table" then out[key] = value end
    end
    return out
end

--- A plan task's IDENTITY: `{ kind, itemKey?, qty?, direction?, recipient?, from?,
--- to?, method?, moveUid?, outputItemKey?, outputQtyPerCraft?, coverageIncomplete?,
--- recipe? = { spellId?, profession? }, reagents? = { { k, q, o?, s?, ql? } },
--- items? = { { k, q? } } }` — or nil where the plan is unreadable, the task carries no
--- action block, or its block failed validation. A fresh copy per call, with no money
--- key at any depth, answered whatever the task's window, scope or family switch say.
function BBB:WorkflowTaskIdentity(taskUid)
    if type(taskUid) ~= "string" then return nil end
    local plan = currentWorkflowPlan(self)
    if not plan then return nil end
    local block, record = workflowTaskEntry(plan, taskUid)
    if block == nil or record == nil then return nil end
    if not workflowActionShapeOk(plan, record, block, taskUid) then return nil end
    local out = WORKFLOW_IDENTITY.pick(block, WORKFLOW_IDENTITY.fields)
    out.kind = record.kind
    if type(block.recipe) == "table" then
        out.recipe = WORKFLOW_IDENTITY.pick(block.recipe, WORKFLOW_IDENTITY.recipe)
    end
    for name, keys in pairs(WORKFLOW_IDENTITY.lists) do
        local list = block[name]
        if type(list) == "table" then
            local copy = {}
            for index = 1, #list do
                local entry = list[index]
                copy[index] = type(entry) == "table" and WORKFLOW_IDENTITY.pick(entry, keys)
                    or {}
            end
            out[name] = copy
        end
    end
    return out
end

--- A LOCAL action block — one a menu built in game from the player's own list, rule
--- or bag row rather than read out of a delivered plan (owner 2026-09-25, "work on
--- their own") — held to every gate of the plan choke that is not ABOUT the plan.
--- Returns a fresh deep copy of the validated block, nil and the adapter family
--- `family`, or nil and the `task_blocked` reason from
--- `BBB.WORKFLOW_ACTION_BLOCK_REASONS`.
---
--- THE GATES, numbered as `WorkflowActionTask` numbers them, in its order:
---   0   a secure-attribute family in combat lockdown           in_combat
---   0b  an auction family with no settled house generation     wrong_generation
---   2   the family's kill switch is off                        adapter_disabled
---   3   the capability probe refuses the family here           adapter_unsupported
---                                                              (or its own word)
---   5   the window the family's call needs is shut             house_closed
---   6   the block fails deep validation under the ceiling      validation_failed
---       (`WORKFLOW_MAX_TASK_MONEY_COPPER`; no plan echo to lower it)
---   6b  a post's `durationCode` resolves against no source     client_refused
---
--- WHAT IS NOT HERE, and why each absence is correct rather than a gap: gate 1 (a
--- readable plan) — a local block has no plan; gate 4 (scope and assigned character)
--- — the block was built on THIS character from this client's own reads, which is
--- the scope by construction. The plan choke itself is untouched: this is a second
--- entry over the same file-local gates, not a path into the plan's blocks, and it
--- neither reads nor writes the plan's memo.
---
--- `family` is the adapter family (`buy`, `post`, `cancel`, `craft`, `mail`,
--- `vendor_buy`, `vendor_sell`, `move`, `destroy`); the block is validated as the
--- task kind the registry routes that family from, so a local post is held to the
--- post field table, and a vendor block's own `direction` must name the family it
--- was offered for. Money leaves are the plan's attributed shape
--- (`{ copper = n, source = i }` against the block's own `srcs` legend), which is how
--- a confirmation names where each figure came from.
function BBB:LocalActionTask(family, block)
    if type(family) ~= "string" or type(block) ~= "table" then
        return refuseAction("validation_failed")
    end
    local families = BBB.ACTION_FAMILIES
    local declared = type(families) == "table" and families[family] or nil
    local kinds = type(declared) == "table" and declared.kinds or nil
    local kind = type(kinds) == "table" and kinds[1] or nil
    if type(kind) ~= "string" or WORKFLOW_ACTION_FIELDS[kind] == nil then
        return refuseAction("validation_failed")
    end
    -- The one kind that routes to two families picks between them on the block's
    -- own `direction`; a block offered under the other family is refused on shape.
    if workflowActionFamily(self, kind, block) ~= family then
        return refuseAction("validation_failed")
    end

    -- Gate 0.
    if WORKFLOW_ACTION_EXECUTION_MODELS[family] == "secure_attribute"
        and workflowInCombat() then
        return refuseAction("in_combat")
    end

    -- Gate 0b.
    if WORKFLOW_AH_FAMILIES[family] then
        local generation
        if type(self.AuctionGeneration) == "function" then
            local ok, verdict = pcall(self.AuctionGeneration, self)
            if ok then generation = verdict end
        end
        if generation ~= "legacy" and generation ~= "modern" then
            return refuseAction("wrong_generation")
        end
    end

    -- Gate 2.
    if type(self.ActionFamilyEnabled) ~= "function" then
        return refuseAction("adapter_unsupported")
    end
    local enabledOk, enabled = pcall(self.ActionFamilyEnabled, self, family)
    if not enabledOk or enabled ~= true then return refuseAction("adapter_disabled") end

    -- Gate 3. The registry's own words map exactly as the plan choke maps them, bar
    -- the two that are about a plan: a local block has none to be absent or stale,
    -- so an adapter answering either is answering a question this block never asked.
    if type(self.DescribeAction) ~= "function" then
        return refuseAction("adapter_unsupported")
    end
    local describeOk, describe = pcall(self.DescribeAction, self, family)
    if not describeOk or type(describe) ~= "table" then
        return refuseAction("adapter_unsupported")
    end
    if describe.available ~= true then
        local reason = describe.reason
        if reason == "generation_mismatch" then return refuseAction("wrong_generation") end
        if reason == "frame_closed" then return refuseAction("house_closed") end
        if reason == "kill_switch_off" then return refuseAction("adapter_disabled") end
        return refuseAction("adapter_unsupported")
    end

    -- Gate 5.
    if not workflowFrameOpen(family) then return refuseAction("house_closed") end

    -- Gate 6. Not memoized: a local block has no uid to key a verdict by, and the
    -- surface rebuilds it on every edit.
    if not validateWorkflowActionBlock(kind, block, WORKFLOW_MAX_TASK_MONEY_COPPER) then
        return refuseAction("validation_failed")
    end

    -- Gate 6b.
    if kind == "post" and workflowDurationHours(self, block.durationCode) == nil then
        return refuseAction("client_refused")
    end

    return copyWorkflowAction(block, 1), nil, family
end

--- The readable plan's `logistics` block as a fresh per-call copy, or nil.
---
--- The FOURTH plan accessor, and it opens no second path: it reads through
--- `currentWorkflowPlan` like the other three, so a plan whose window has closed
--- has no logistics either — one expiry check, in one place, rather than a second
--- one somewhere that could disagree with the first. Below schema 3 there is no
--- block at all and this answers nil for that reason rather than for the choke's.
---
--- What comes back is the RAW admitted block: `applyWorkflowPlan` checked its
--- ENVELOPE (dense arrays of tables inside their own and the plan's echoed
--- ceilings) and deliberately not its fields, because validating 64 sections of
--- coverage and 2 000 moves on the login path is the cost the staging rule
--- exists to refuse. Per-entry validation belongs to the reader —
--- `Logistics.lua`'s `BBB:LogisticsAdmitSections`, on a move-sized budget — and
--- its drop count is what tells a surface a block was partly unreadable rather
--- than partly empty.
---
--- The copy is `copyWorkflowAction`, the plan family's one bounded copier,
--- shared rather than twinned so a caller cannot hold a route back into the
--- resident plan through whichever of the two was written second. It is given
--- this block's OWN depth cap: the deepest path the wire admits here is a move's
--- own refusal — block(1) -> sections(2) -> section(3) -> moves(4) -> move(5) ->
--- blocked(6) -> missing(7) — one level below the section-level `blocked[]`
--- beside `moves[]`, which bottoms out at six. Anything a hand-edited file nests
--- further comes back nil and is dropped by the reader's own per-entry checks,
--- which is the fail-closed end of that arithmetic.
function BBB:WorkflowLogistics()
    local plan = currentWorkflowPlan(self)
    if not plan then return nil end
    if type(plan.logistics) ~= "table" then return nil end
    return copyWorkflowAction(plan.logistics, 1, MAX_WORKFLOW_LOGISTICS_DEPTH)
end

-- ═══════════════════════════════════════════════════════════════════════════
-- THE CROSS-CUTTING RULES (spec section 9.3, plus the cancel-scan cursor of
-- section 5.4)
-- ═══════════════════════════════════════════════════════════════════════════
--
-- The choke above answers "may this task arm at all". These four rules answer the
-- questions that span EVERY lane, and each of them lives here rather than in the
-- adapters for one reason: eight families implementing one rule is eight answers
-- to it, and the three that are about ARBITRATION (a shared budget, a global
-- refusal event, one runtime verdict) would each have produced a different answer
-- per family with nothing to reconcile them.
--
--   1. The targeted-search budget, and the precedence contract it creates. Sixty
--      searches per AH VISIT, shared by every lane, lowered by the account's own
--      `limits.maxTargetedSearchesPerVisit` echo. A scan in flight outranks every
--      targeted search; exhaustion is `throttled` plus one printed sentence; and
--      NO TIMER RETRIES -- the player reopening the auction house is the next
--      event, which is invariant 1 restated for the retry path.
--   2. The `ADDON_ACTION_*` correlation rule. Both events fire for ANY addon's
--      violation, carry the offending addon and function, and arrive
--      asynchronously with no correlation to a specific in-flight call. So a
--      pending-action token is set immediately before the protected call and
--      cleared on the next frame, and an event is attributed to it ONLY when the
--      payload names this addon and the token is still live. Everything else is
--      counted apart and reads as `unknown` -- an honest absence rather than a
--      `task_blocked` another addon caused.
--   3. The generation verdict, consumed and never re-derived, with the client's
--      own deprecation latch final over every rung. An arm made under one
--      generation stops holding when the verdict moves, so an in-flight legacy
--      task is refused with `wrong_generation` -- the specific visible fact
--      rather than the `client_refused` bucket invariant 9 exists to prevent.
--   4. The cancel-scan cursor. Two hundred items against a sixty-search visit
--      cannot finish in one visit, and without a resume point items 61..200 are
--      unreachable forever. The cursor is CLIENT state, never plan data:
--      generation-scoped, keyed by the resident plan's own sequence, bounded by
--      the action-task ceiling, and dropped WHOLE when that sequence advances.
--
-- None of this reads the action side table: the cursor is keyed by task uid and
-- bounds itself against the plan's own echoed limits, so `BBB:WorkflowActionTask`
-- remains the single reader of a block, by construction rather than by review.

-- The `task_blocked` words THESE rules can emit -- a second subset of the wire's
-- closed set (spec section 5.7c), deliberately NOT appended to
-- `BBB.WORKFLOW_ACTION_BLOCK_REASONS`. That array is what an ELIGIBILITY question
-- can answer; these four name facts only a spend, a client refusal or a moved
-- verdict produces, and folding them together would tell the next reader the
-- choke observes things it never sees. `wrong_generation` is in both because both
-- halves genuinely reach it: the choke refuses a task whose generation is
-- unsettled, and these rules refuse an arm whose generation MOVED after it was
-- made.
--
-- Published as an ARRAY because the surfaces iterate it.
BBB.WORKFLOW_RULE_BLOCK_REASONS = {
    "throttled", "wrong_generation", "action_forbidden", "action_blocked",
}

-- ── Rule 1: the targeted-search budget ──────────────────────────────────────
--
-- The default is the wire's own `ECONOMY_MAX_TARGETED_SEARCHES_PER_VISIT`, which
-- exists because modern search is capped per minute and legacy has ONE shared
-- query slot whose gate reports contention rather than a countdown. Sixty legacy
-- queries at the polite floor is a minute of exclusive slot occupancy per visit,
-- against the sweep that earns the realm's three-hour price grant -- which is why
-- rule 1's first clause is the scanner's, not a lane's.
local WORKFLOW_SEARCH_BUDGET_DEFAULT = 60

-- Whether the exhaustion sentence has already been said for the current spend.
-- Cleared the moment the budget has room again, which is what makes it once per
-- VISIT: `AUCTION_HOUSE_SHOW` resets the coordinator's counter, so the next read
-- sees room and re-arms the sentence for the next visit.
local workflowSearchAnnounced = false

-- The resident plan's echo of a config ceiling, or nil. A local rather than a
-- method on purpose: every published accessor below reaches the plan through
-- here, so the plan choke keeps exactly the three accessors the enumeration guard
-- counts.
local function workflowPlanCeiling(self, name)
    local plan = currentWorkflowPlan(self)
    local limits = plan and plan.limits
    local value = limits and limits[name]
    if type(value) == "number" and value >= 0 then return value end
    return nil
end

-- The coordinator's own visit counter, feature-detected and pcall'd. `Bridge.lua`
-- loads BEFORE `AHCoordinator.lua` in every TOC, so this is read at CALL time and
-- its absence is a state answered rather than assumed away: nothing has been spent
-- through a counter that is not there.
local function workflowSearchSpend(self)
    if type(self.AHVisitSearchBudget) ~= "function" then return nil, nil end
    local ok, spent, ceiling = pcall(self.AHVisitSearchBudget, self)
    if not ok then return nil, nil end
    if type(spent) ~= "number" then spent = nil end
    if type(ceiling) ~= "number" then ceiling = nil end
    return spent, ceiling
end

-- Is the contribution sweep holding the slot right now? `Scanner.lua` ships on four
-- clients (Vanilla, TBC, Mists, WoW Forever), so on the fifth (Retail) this is
-- a read of a nil field and nothing else -- and "no scanner" is not "a
-- scanner that is idle", which is why the absence answers false rather than raising.
local function workflowScanInFlight(self)
    if type(self.GetScanProgress) ~= "function" then return false end
    local ok, progress = pcall(self.GetScanProgress, self)
    if not ok or type(progress) ~= "table" then return false end
    return progress.running == true
end

-- This visit's targeted-search budget: what every lane has spent, the ceiling
-- they share, and what is left.
--
-- Both ceilings apply and the LOWER wins -- the shape `maxTasksPerPlan` and
-- `maxTaskMoneyCopper` already have -- so an account that configured a smaller
-- budget gets the smaller one without this file carrying a second copy of the
-- number.
--
-- The three numbers come back in that order: spent, ceiling, remaining.
function BBB:WorkflowSearchBudget()
    local spent, hostCeiling = workflowSearchSpend(self)
    local ceiling = WORKFLOW_SEARCH_BUDGET_DEFAULT
    if type(hostCeiling) == "number" and hostCeiling >= 0 then ceiling = hostCeiling end
    local echoed = workflowPlanCeiling(self, "maxTargetedSearchesPerVisit")
    if echoed ~= nil and echoed < ceiling then ceiling = echoed end
    spent = spent or 0
    if spent < 0 then spent = 0 end
    local remaining = ceiling - spent
    if remaining < 0 then remaining = 0 end
    return spent, ceiling, remaining
end

-- May a lane spend one targeted search right now?
--
-- Two refusals, one word, and they are different facts the surface says
-- differently: a sweep in flight is CONTENTION (it passes, and the budget is
-- untouched), while an exhausted budget is a visit that is over and says so once.
-- Neither arms a timer: the player reopening the auction house is what restores
-- the budget, and a retry loop here would spend the next visit's allowance on the
-- same refusal.
--
-- Answers whether a search is allowed, and where it is not the reason word
-- `throttled`, from `BBB.WORKFLOW_RULE_BLOCK_REASONS`.
function BBB:WorkflowSearchAllowed()
    if workflowScanInFlight(self) then return false, "throttled" end
    local spent, ceiling, remaining = self:WorkflowSearchBudget()
    if remaining > 0 then
        workflowSearchAnnounced = false
        return true, nil
    end
    if not workflowSearchAnnounced then
        workflowSearchAnnounced = true
        if type(self.Print) == "function" then
            pcall(self.Print, self, BBB.FormatLabel("CMD_TASKS_SEARCH_BUDGET_SPENT",
                "This visit's auction house searches are spent (%d of %d)."
                .. " Close and reopen the auction house to continue.",
                spent, ceiling))
        end
    end
    return false, "throttled"
end

-- ── Rule 2: the `ADDON_ACTION_*` correlation ────────────────────────────────
--
-- Which event carries which client fact. They stay apart because they map to two
-- distinct refusals -- "you may not do that right now" versus "tainted code may
-- not do that at all" -- and one word for both would lose the half a player can
-- act on.
local WORKFLOW_REFUSAL_EVENTS = {
    ADDON_ACTION_BLOCKED = "action_blocked",
    ADDON_ACTION_FORBIDDEN = "action_forbidden",
}
local WORKFLOW_REFUSAL_EVENT_ORDER = {
    "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN",
}

-- The tie-break, in frame-clock seconds, and the SECONDARY half of attribution:
-- the primary half is the payload plus a live token, and this is what stops a
-- refusal reaching a client with no timer facility (where the token cannot be
-- cleared on the next frame) from being read as the current call's minutes later.
-- A client with no clock at all falls back to liveness alone rather than a guess.
local WORKFLOW_REFUSAL_WINDOW = 1

local workflowActionToken = nil
local workflowRefusalChannel = nil
local workflowForeignRefusals = 0
local workflowUnattributedRefusals = 0

-- Is this payload naming US? Equality, never a prefix:
-- `BootyBayBrokerInventoryExport` is a real sibling addon this project already
-- shares a slash namespace with. Case-folded as well as exact, because the client
-- publishes no contract for the form it reports and a miss here falls through to
-- `unknown` SILENTLY -- the one failure mode invariant 9 exists to prevent.
local function workflowOwnAddon(name)
    if type(name) ~= "string" then return false end
    local trimmed = name:match("^%s*(.-)%s*$")
    if trimmed == ADDON_NAME then return true end
    return trimmed:lower() == ADDON_NAME:lower()
end

-- The blocked call's bare name. The client reports the function's own name and
-- nothing says whether it carries its namespace (`Probe.lua` records the triple
-- verbatim without asserting a form), so both spellings normalise to the same
-- token and an adapter may arm with either.
local function workflowCallName(value)
    if type(value) ~= "string" then return nil end
    local trimmed = value:match("^%s*(.-)%s*$")
    if trimmed == "" then return nil end
    return trimmed:match("([%w_]+)$")
end

local function workflowFrameClock()
    local fn = _G.GetTime
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn)
    if ok and type(value) == "number" then return value end
    return nil
end

local function workflowTokenInWindow(token)
    local at = token.at
    if type(at) ~= "number" then return true end
    local now = workflowFrameClock()
    if now == nil then return true end
    return (now - at) <= WORKFLOW_REFUSAL_WINDOW
end

-- Arm the session's refusal listener. Idempotent, and never raises.
--
-- Through the Collectors fan-out at priority 10, never a bare `RegisterEvent`:
-- AceEvent binds ONE callback per (addon, event), so a bare registration here
-- would silently replace whichever module registered first -- and the failure
-- would be another lane going quiet rather than anything visible on this one.
-- ONE pcall PER registration, because `RegisterEvent` raises on an event the
-- client does not publish and a single protected block around the pair would lose
-- the second whenever the first was unknown.
--
-- Answers `{ [event] = "armed"|"unknown" }`, or nil where this client publishes no
-- fan-out to register through.
function BBB:ArmWorkflowRefusalChannel()
    if workflowRefusalChannel then return workflowRefusalChannel end
    if type(self.AddEventListener) ~= "function" then return nil end
    local armed = {}
    for _, event in ipairs(WORKFLOW_REFUSAL_EVENT_ORDER) do
        local ok = pcall(self.AddEventListener, self, event,
            "OnWorkflowActionRefusal", 10)
        armed[event] = ok and "armed" or "unknown"
    end
    workflowRefusalChannel = armed
    return armed
end

-- Set the pending-action token, immediately before a protected call.
--
-- One token is live at a time -- a second arm replaces the first, exactly as one
-- click performs one call -- and it is cleared on the NEXT FRAME where the client
-- publishes a timer facility. The token is what a caller holds to ask, after the
-- call, whether the client refused THIS one.
--
-- `taskUid` is the task the call belongs to and `call` the client function about
-- to be called, in either spelling; the answer is that token.
function BBB:ArmWorkflowAction(taskUid, call)
    self:ArmWorkflowRefusalChannel()
    local token = {
        taskUid = type(taskUid) == "string" and taskUid or nil,
        call = workflowCallName(call),
        generation = self:WorkflowActionGeneration(),
        at = workflowFrameClock(),
        live = true,
    }
    workflowActionToken = token
    local timer = _G.C_Timer
    local after = type(timer) == "table" and timer.After or nil
    if type(after) == "function" then
        pcall(after, 0, function()
            token.live = false
            if workflowActionToken == token then workflowActionToken = nil end
        end)
    end
    return token
end

-- Clear a token by hand, for an adapter that knows its call is over before the
-- frame ends. Idempotent. Answers whether this token was the live one.
function BBB:DisarmWorkflowAction(token)
    if type(token) ~= "table" then return false end
    token.live = false
    if workflowActionToken == token then
        workflowActionToken = nil
        return true
    end
    return false
end

--- The fan-out handler. Records at most one refusal per token and acts on none.
function BBB:OnWorkflowActionRefusal(event, addonName, action)
    local word = WORKFLOW_REFUSAL_EVENTS[event]
    if not word then return end
    if not workflowOwnAddon(addonName) then
        -- Another addon's violation. Counted so "somebody is being blocked in this
        -- session" stays reportable, and never allowed to change our verdict.
        workflowForeignRefusals = workflowForeignRefusals + 1
        return
    end
    local token = workflowActionToken
    if type(token) ~= "table" or token.live ~= true
        or not workflowTokenInWindow(token) then
        workflowUnattributedRefusals = workflowUnattributedRefusals + 1
        return
    end
    local named = workflowCallName(action)
    if token.call ~= nil and named ~= nil and named ~= token.call then
        -- Our addon, our frame, another call: still not this one. Attributing it
        -- would convert a purchase that may have succeeded into a refusal.
        workflowUnattributedRefusals = workflowUnattributedRefusals + 1
        return
    end
    token.refusal = {
        reason = word,
        event = event,
        call = named,
        at = workflowFrameClock(),
    }
end

-- What the client said about the call the token `BBB:ArmWorkflowAction` returned
-- armed: the verdict `action_blocked`, `action_forbidden` or `unknown`, with
-- `{ event, call, at }` beside it for an attributed refusal.
function BBB:WorkflowActionRefusal(token)
    if type(token) ~= "table" then return "unknown", nil end
    local refusal = token.refusal
    if type(refusal) ~= "table" then return "unknown", nil end
    return refusal.reason, {
        event = refusal.event, call = refusal.call, at = refusal.at,
    }
end

-- The refusals this session saw that were not this addon's call: those blamed on
-- another addon, and our own that no live token could claim. Diagnostics, never
-- an input to a verdict. The two counts come back in that order: foreign, then
-- unattributed.
function BBB:WorkflowRefusalCounts()
    return workflowForeignRefusals, workflowUnattributedRefusals
end

-- ── Rule 3: the generation verdict, consumed and latched ────────────────────

-- The auction-house generation the action lanes act on.
--
-- CONSUMED, never re-derived: `BBB:AuctionGeneration()` in `Constants.lua` is the
-- sole discriminator (three rungs, each answering both ways, which is the six
-- client shapes there are), and `AHCoordinator.lua` adds the session latch --
-- the client's own `AUCTION_HOUSE_SCRIPT_DEPRECATED`, which is final over every
-- rung and is the only source of that fact on Retail, the one client that loads
-- no `Scanner.lua`. So the coordinator's view is preferred where that file ships and
-- the ladder answers where it does not. A third reading here would be a third
-- answer to the one question every auction family routes on, and there is no
-- flavor-to-generation table anywhere -- a source guard keeps it that way.
--
-- The generation is `legacy`, `modern` or `unknown`, and the source beside it
-- names which copy answered.
function BBB:WorkflowActionGeneration()
    if type(self.AHGeneration) == "function" then
        local ok, verdict = pcall(self.AHGeneration, self)
        if ok and type(verdict) == "string" then return verdict, "coordinator" end
    end
    if type(self.AuctionGeneration) == "function" then
        local ok, verdict = pcall(self.AuctionGeneration, self)
        if ok and type(verdict) == "string" then return verdict, "ladder" end
    end
    return "unknown", "unreadable"
end

-- Does an arm still describe this client?
--
-- The in-flight half of the latch: a task armed while the realm answered `legacy`
-- is refused once the client has told us the legacy auction script is not what
-- this realm runs, with the specific word rather than the `client_refused`
-- bucket. A token that never recorded a verdict holds -- absence is not a
-- disagreement.
--
-- Asked of one arm token; answers whether it holds, and where it does not the
-- reason word `wrong_generation`.
function BBB:WorkflowActionArmHolds(token)
    if type(token) ~= "table" then return false, nil end
    if token.generation == nil then return true, nil end
    if self:WorkflowActionGeneration() ~= token.generation then
        return false, "wrong_generation"
    end
    return true, nil
end

-- ── Rule 4: the cancel-scan cursor ──────────────────────────────────────────
--
-- `db.global.workflowScanCursor = { generation, sequences = { [planSequence] =
-- { [taskUid] = { nextIndex, lastVisitAt } } } }`. Exactly ONE sequence is ever
-- resident: an advance drops the table whole rather than adding a key, which is
-- both the spec's rule and what keeps the store's node cost bounded by the
-- action-task ceiling instead of by how many plans this install has seen.
local MAX_WORKFLOW_SCAN_CURSOR_TASKS = MAX_WORKFLOW_ACTION_TASKS

-- The structural twin of the wire's `ECONOMY_CANCEL_SCAN_MAX_ITEMS`, and the same
-- arrangement every other ceiling in this file has: the account's own echo
-- (`limits.maxCancelScanItems`) applies too and the LOWER wins, so a deployment
-- that narrows the worklist narrows the cursor with it while a build that never
-- received an echo still bounds the index.
local MAX_WORKFLOW_CANCEL_SCAN_ITEMS = 200

-- The scope token for a client whose account generation is not readable (no
-- APP_INFO has landed, or it was refused). Zero is outside the wire's own
-- positive-integer contract, so it can never collide with a real generation, and
-- the store is dropped the moment a real one arrives.
local WORKFLOW_CURSOR_UNSCOPED = 0

-- The resident plan's sequence, and whether the uid names a task on it -- or nil.
-- A cursor belongs to a task on the plan that is resident NOW: a uid this plan
-- does not carry has no worklist to resume, and an expired plan has no worklist
-- at all.
local function workflowCursorScope(self, taskUid)
    if type(taskUid) ~= "string" then return nil end
    local plan = currentWorkflowPlan(self)
    if not plan then return nil end
    local sequence = plan.planSequence
    if not validSafeInteger(sequence) then return nil end
    for _, task in ipairs(plan.tasks) do
        if task.taskUid == taskUid then return plan, sequence end
    end
    return nil
end

-- The cursor rows for `sequence`, dropping the whole table on a generation
-- rotation or a sequence change. A recompiled plan is a different worklist under
-- the same uid -- its head may have been trimmed by the progress the last visit
-- reported -- so resuming at item 61 of it would skip work the player asked for.
--
-- The drop happens at the FIRST TOUCH after the advance, read or write, which is
-- why a read reaches this function at all: an accessor that answered 1 without
-- clearing would leave the superseded rows on disk for the next generation of this
-- code to trip over, and there is no event on which to do it earlier (a plan
-- arrives while the player is anywhere at all).
local function workflowCursorRows(self, sequence)
    local store = self:GlobalTable("workflowScanCursor")
    if type(store) ~= "table" then return nil end
    local generation = self:CollectionGeneration() or WORKFLOW_CURSOR_UNSCOPED
    if store.generation ~= generation or type(store.sequences) ~= "table" then
        store.generation = generation
        store.sequences = {}
    end
    local rows = store.sequences[sequence]
    if type(rows) ~= "table" then
        store.sequences = {}
        rows = {}
        store.sequences[sequence] = rows
    end
    return rows
end

-- Where the sweep for `taskUid` resumes, and when it last ran: the next index --
-- 1 for an unvisited worklist, nil with no plan -- and the server clock at the
-- last advance.
function BBB:WorkflowScanCursor(taskUid)
    local plan, sequence = workflowCursorScope(self, taskUid)
    if not plan then return nil end
    local rows = workflowCursorRows(self, sequence)
    local row = rows and rows[taskUid]
    if type(row) ~= "table" or not validSafeInteger(row.nextIndex) then return 1, nil end
    local lastVisitAt = row.lastVisitAt
    return row.nextIndex, type(lastVisitAt) == "number" and lastVisitAt or nil
end

-- Record where the next visit resumes.
--
-- Monotonic WITHIN a sequence: a lower index is a re-scan rather than a resume,
-- and honouring one would let a lane loop over the same head forever while items
-- past the budget stayed unreachable. A recompile is how a worklist legitimately
-- restarts, and that arrives as a new sequence, which drops the cursor whole.
--
-- `nextIndex` runs 1..(items + 1), where the ceiling means "swept through". The
-- answer is the index now recorded, or the refusal instead of it: `plan_stale`,
-- `out_of_range`, `regression`, `cursor_full` or `unwritable`.
function BBB:AdvanceWorkflowScanCursor(taskUid, nextIndex)
    local plan, sequence = workflowCursorScope(self, taskUid)
    if not plan then return nil, "plan_stale" end
    if not validSafeInteger(nextIndex) or nextIndex < 1 then
        return nil, "out_of_range"
    end
    local ceiling = MAX_WORKFLOW_CANCEL_SCAN_ITEMS
    local echoed = plan.limits and plan.limits.maxCancelScanItems
    if type(echoed) == "number" and echoed < ceiling then ceiling = echoed end
    if nextIndex > ceiling + 1 then return nil, "out_of_range" end
    local rows = workflowCursorRows(self, sequence)
    if not rows then return nil, "unwritable" end
    local row = rows[taskUid]
    if type(row) == "table" and validSafeInteger(row.nextIndex)
        and nextIndex < row.nextIndex then
        return nil, "regression"
    end
    if type(row) ~= "table" then
        local held = 0
        for _ in pairs(rows) do held = held + 1 end
        if held >= MAX_WORKFLOW_SCAN_CURSOR_TASKS then return nil, "cursor_full" end
        row = {}
        rows[taskUid] = row
    end
    row.nextIndex = nextIndex
    row.lastVisitAt = self:ServerNow()
    return nextIndex, nil
end
