-- Actions.lua — the action-adapter registry, and the only place an economically
-- consequential call becomes reachable.
--
-- WHAT THIS FILE IS. Nine adapter modules are written against this contract by nine
-- different stories. Each of them owns the client calls of ONE family; none of them
-- owns the rule that a commit runs once, only after a live revalidation, only from
-- a player's own click, and never from a timer. That rule lives here, once, so it
-- cannot be re-decided nine times in nine spellings — and so a family that got it
-- wrong fails a registry test rather than a player's gold.
--
-- FIVE LEVELS OF FUNCTION (spec 08 §9.2). An adapter declares eight fields and the
-- five middle ones are a ladder, each with a narrower licence than the last:
--
--   describe()        capability only — kill switch, API presence, generation.
--                     Pure client reads; anything may call it, /bbb verify included.
--   dryRun(task)      everything describe may, plus frame state, plan freshness,
--                     funds and already-delivered results. Never a server request,
--                     and it answers a CLOSED CODE, never a number.
--   prepare(task)     the full live revalidation — item, variant, quantity, unit
--                     and total price, realm, listing, funds, cap, plan freshness —
--                     returning a refusal carrying the diff when any input moved.
--   arm(prepared)     configures the secure frame's attributes and opens a bounded
--                     window. OUT OF COMBAT ONLY: the client refuses an attribute
--                     write in lockdown, so an addon that armed mid-fight would be
--                     proving a mechanism it does not have.
--   commit(prepared)  the single protected call, or the action the player's own
--                     secure click performs. Reachable from a real OnClick and
--                     from nowhere else.
--
-- WHY `arm` IS A LEVEL OF ITS OWN, and not a paragraph inside `prepare`. A
-- SecureActionButtonTemplate acts on attributes written BEFORE the player's click,
-- by insecure code. So "revalidate immediately before the commit" and "the commit
-- IS the player's secure click" cannot both hold: the revalidation would always be
-- one gesture older than the write. `arm` is where that gap is made explicit and
-- bounded — a window, a one-shot token, and a disarm on anything that could move an
-- input.
--
-- FIVE LEVELS OF STATE, which are a different ladder about the same families:
--
--   declared   the family exists and no adapter has registered — the readout prints
--              the row rather than omitting it, and the reason keeps "this client
--              does not ship it" (`not_loaded`) apart from "this run never reached
--              it" (`not_registered`), which are different facts with different next
--              moves for the player.
--   probed     describe() answered available on this (flavor, generation).
--   armed      a prepared action's attributes are configured and the window is open.
--   degraded   the client refused this family's call here, so the mechanism fell
--              back to guided-manual and that fallback is persisted.
--   disabled   a kill switch is off, or the client cannot support the family.
--
-- WHAT GATES A FAMILY, AND WHAT DOES NOT (conductor ruling B.10, against spec 08
-- §9.6's original wording). No owner-recorded evidence file gates an adapter. Each
-- family self-arms from the read-only capability probe on the client it is actually
-- running on; the write semantics a read-only probe cannot settle are verified by
-- the first player-confirmed attempt, which fails VISIBLY if the assumption was
-- wrong. `BBB.ACTION_EVIDENCE` therefore reports which KIND of evidence stands
-- behind a family here and switches nothing off: a product that waited for a docs
-- commit would ship every money-moving family switched off on release day. Ruling
-- B.6's third verdict `harness_only` was written for Wrath, the flavor with no
-- client anyone here could run; its manifest was retired on 2026-09-24 (owner: China
-- only, not supported), and the verdict stays in the closed set with no flavor that
-- produces it.
--
-- CLIENT SURFACE: this file calls `InCombatLockdown` (feature-detected, pcall'd,
-- an ABSENT one read as in-combat) and nothing else. Every other client fact comes
-- through this addon's own accessors — `BBB:AuctionGeneration`, `BBB:ServerNow`,
-- `BBB:GetGameVersion`, `BBB:UnmappedInterface`, `BBB:GlobalTable` — each of which
-- already owns its own feature detection. It registers no event, creates no frame,
-- and schedules nothing: a registry that could schedule would be a second path to
-- an action nobody clicked, which is the one thing this contract exists to forbid.

local _, BBB = ...

local label = BBB.LocaleLabel

-- ── The closed vocabularies (spec 08 §5.1) ──────────────────────────────────
--
-- Arrays, not sets, because the readout ITERATES them: HVR-08's acceptance is that
-- every token it prints is asserted to be a member of a declared set by walking the
-- set, and a membership table alone gives nothing to walk.

-- What a family's surface can be. A family that prepares a list and commits nothing
-- is neither "unavailable" nor "available with a dry-run verdict"; `checklist` is
-- the third answer, and `read_only` is a surface with no task kind at all.
BBB.ACTION_MODES = { "full", "checklist", "read_only" }

-- Why a family is or is not available. `consent_off` is deliberately NOT here: lane
-- consent governs RECORDING, not acting, and a family whose availability changed
-- with a lane would make revoking the receipts lane stop the player buying.
--
-- `not_loaded` and `not_registered` are the two halves of what one code used to
-- carry. The file's own five-levels block below has always said they are different
-- facts — "this client does not ship it" against "this run never reached it" — and
-- for as long as there was one token there was one sentence, which asserted the
-- first: a Cataclysm player read "this game version does not ship that action" about
-- five families whose files every TOC ships. They also have different next moves:
-- nothing at all against opening the surface, which is the same argument the ten arm
-- refusals make for having ten sentences.
BBB.ACTION_REASONS = {
    "ok", "kill_switch_off", "api_absent", "generation_mismatch", "frame_closed",
    "plan_absent", "plan_stale", "unverified_client", "not_loaded", "not_registered",
}

-- What a dry run answers. Closed, and never a number: a verdict that carried a
-- price would make an idle panel a price surface.
BBB.ACTION_DRY_RUN_CODES = {
    "ready", "no_task", "revalidation_diff", "funds_short", "cap_reached",
    "throttled", "blocked_protection", "listing_unknown", "panel_not_opened",
    "unknown",
}

BBB.ACTION_STATES = { "declared", "probed", "armed", "degraded", "disabled" }

-- HOW a family's commit is performed on this client (ruling B.3).
--   insecure-call    our own ConfirmButton's OnClick carries the hardware event.
--   secure-forward   a SecureActionButtonTemplate whose attributes declare the
--                    action; the CLIENT performs it and our functions are not on
--                    the stack. The widget catalog can build one, and no family
--                    declares one: none ships the attributes it would need.
--   player-executes  guided manual: this addon identifies, values, orders and
--                    tracks; the player clicks in Blizzard's own UI.
BBB.ACTION_MECHANISMS = { "insecure-call", "secure-forward", "player-executes" }

-- Why an arm or a commit was refused. Registry-local and closed: these are handed
-- to a surface, which maps them to the receipt vocabulary the wire owns. Every
-- refusal is checked against this set on the way out (see `refuse`), because a
-- token a surface cannot map renders as nothing — the player is told the click did
-- not happen without being told why, which is the one failure mode "fail visibly"
-- exists to prevent.
BBB.ACTION_ARM_REFUSALS = {
    "not_armed", "arm_superseded", "arm_expired", "in_combat", "no_clock",
    "kill_switch_off", "not_probed", "player_executes", "arm_failed",
    "commit_failed",
}

-- The verify record holds one row per registered family and is a fixed-arity table
-- charged against the SavedVariables constant budget. Fourteen families today; the
-- headroom is stated so a fifteenth does not silently truncate a readout.
BBB.MAX_ACTION_ADAPTER_ROWS = 16

-- How long an arm may stand. Short enough that a player who walked away re-enters
-- the revalidation rather than committing yesterday's numbers, long enough to read
-- a diff panel and decide. Written `X or default`, the form every sibling tunable
-- uses: a test that pins a short window keeps it, and a build that loads this file
-- twice does not put a standing arm back on the shipped thirty seconds.
BBB.ACTION_ARM_WINDOW_SECONDS = BBB.ACTION_ARM_WINDOW_SECONDS or 30

local function membership(list)
    local set = {}
    for _, name in ipairs(list) do set[name] = true end
    return set
end

-- What a `generation` cell may say. Written as keys rather than as a quoted array
-- deliberately: `test_flavor_matrix.lua`'s X7 guard flags any LINE that pairs a
-- quoted generation with a flavor token, and a vocabulary that had to be spelled
-- around a guard is a vocabulary the next author spells differently.
local GENERATIONS = { legacy = true, modern = true, unknown = true, ["n/a"] = true }

local MODES = membership(BBB.ACTION_MODES)
local REASONS = membership(BBB.ACTION_REASONS)
local DRY_RUN_CODES = membership(BBB.ACTION_DRY_RUN_CODES)
local MECHANISMS = membership(BBB.ACTION_MECHANISMS)
local ARM_REFUSALS = membership(BBB.ACTION_ARM_REFUSALS)

local STATE_RANK = {}
for index, level in ipairs(BBB.ACTION_STATES) do STATE_RANK[level] = index end

-- ── The declared families ───────────────────────────────────────────────────
--
-- DECLARED here, REGISTERED by the adapter files. The two are separate on purpose:
-- §9.4 requires the verify readout to print a `not_loaded` row rather than omit a
-- family, which needs a set that exists before any adapter has loaded — and a
-- registry that WAS the family set would answer "no such family" on exactly the
-- client where a file failed to load.
--
-- `kinds` is the map from the wire's task kinds to families, quoted from one
-- authority (`packages/protocol`'s `WORKFLOW_TASK_KINDS`). Two rows are not the
-- identity map and both are deliberate:
--   * `cancel_scan` routes to `cancel` — the kind names the operation the site
--     compiled, the family names the client call.
--   * `vendor` routes to TWO families. Selling is a checklist wherever the client
--     reserves the container call to secure code, and buying is a real write
--     through `BuyMerchantItem`; one family would have needed one kill switch for
--     two different risks.
--
-- `evidence` names the row in `BBB.ACTION_EVIDENCE` that reports the kind of
-- evidence behind this family. Both vendor arms share the one `vendor` row, so a
-- cell cannot open for the buy arm while the sell arm stays unverified.
--
-- `mechanism` is the DEFAULT for a family that commits, taken from the protection
-- class the capability matrix gives its call: a bare protected "Yes" (the container
-- calls, the cast) cannot be reached from our own OnClick at all, so those families
-- start guided-manual. `tryMechanism` is what the "try the button" affordance
-- attempts once, with the player's consent: the plain call, for every family.
--
-- `move` STARTS ON THE PLAIN CALL by the owner's decision of 2026-09-25 (the in-game
-- local-first overhaul, F8), with UI/Widgets.lua's MECHANISM_DEFAULTS in the same
-- commit: the container pickup is "AllowedWhenUntainted" rather than protected, and a
-- warehouse that works on its own should try the button before asking for a manual
-- drag. The degrade ladder is what makes that safe: a refusal on the player's press
-- degrades the family here, the stored record holds it, and every surface builds the
-- guided row after it. The evidence cell stays unverified until the owner's in-game
-- checks (IC26, LOG-25 W2) record the answer.
--
-- `destroy` DECLARED `secure-forward` HERE, and no longer does. The capability matrix
-- documents a SecureActionButtonTemplate route for the protected container use (the
-- `item` action, `/use`), but a rung is a promise that something can build it, and
-- nothing did: DestroyAdapter.lua publishes no attributes, the logistics surface that
-- presses destroy is barred from a secure forward (test_source_guards_logistics GREP
-- 3) and was already offering the plain call in the rung's place, and the matrix's
-- §10 destroy model — which spell, which client, whether disenchant raises a
-- confirmation — is unverified in any client. So destroy tries what the surface
-- actually attempts, like every other protected family; a stored forward from the
-- earlier rung reads as no record (see `StoredActionMechanism`).
--
-- `house` marks the three families whose call IS an auction-house call. Their
-- mechanism records are scoped by the house generation as well as the flavor (a
-- refusal on the legacy house says nothing about the modern one); every other
-- family's record is scoped by the flavor alone (see `mechanismKey`).
local FAMILIES = {
    buy = { mode = "full", kinds = { "buy" }, evidence = "buy", house = true,
            mechanism = "insecure-call", tryMechanism = "insecure-call" },
    post = { mode = "full", kinds = { "post" }, evidence = "post", house = true,
             mechanism = "insecure-call", tryMechanism = "insecure-call" },
    cancel = { mode = "full", kinds = { "cancel_scan" }, evidence = "cancel", house = true,
               mechanism = "insecure-call", tryMechanism = "insecure-call" },
    craft = { mode = "full", kinds = { "craft" }, evidence = "craft",
              mechanism = "insecure-call", tryMechanism = "insecure-call" },
    mail = { mode = "full", kinds = { "mail" }, evidence = "mail",
             mechanism = "insecure-call", tryMechanism = "insecure-call" },
    vendor_sell = { mode = "checklist", kinds = { "vendor" }, evidence = "vendor" },
    vendor_buy = { mode = "full", kinds = { "vendor" }, evidence = "vendor",
                   mechanism = "insecure-call", tryMechanism = "insecure-call" },
    move = { mode = "full", kinds = { "move" }, evidence = "move",
             mechanism = "insecure-call", tryMechanism = "insecure-call" },
    destroy = { mode = "full", kinds = { "destroy" }, evidence = "destroy",
                mechanism = "player-executes", tryMechanism = "insecure-call" },
    gather = { mode = "checklist", kinds = { "gather" } },
    search = { mode = "read_only", kinds = {}, evidence = "search" },
    ledger = { mode = "read_only", kinds = {} },
    dashboard = { mode = "read_only", kinds = {} },
    shopping = { mode = "read_only", kinds = {} },
}
BBB.ACTION_FAMILIES = FAMILIES

-- The task kinds that carry no `action` block and route to no family. Named rather
-- than derived, so a kind that stops being a note has to be moved here by hand and
-- the set-equality test names it either way.
BBB.ACTION_NOTE_KINDS = { "acknowledge", "manual_note", "restock_note" }

-- The families that render and never write, named as a list. NO READOUT READS IT:
-- `/bbb tasks adapters` (Constants.lua's `PrintWorkflowAdapters`) and `/bbb verify`
-- (Verify.lua) both iterate `BBB.ACTION_FAMILIES` above, where each of these is a
-- `mode = "read_only"` row with no task kind, so that table is what gives them a row.
-- The one reader is test_action_adapter_contract's declared-surface check
-- (`no_declared_action_family_is_unreachable_from_a_task_kind`), which holds every
-- read_only family in this list and every writing family out of it, so a new surface
-- has to be declared in both places.
--
-- What a surface's row SAYS comes from the file that carries it, which registers it
-- at load through `BBB:RegisterReadOnlySurface` below: `search` from AHSearch.lua,
-- `ledger` from UI/ViewLedger.lua, `dashboard` from UI/ViewDashboard.lua and
-- `shopping` from UI/Shopping.lua. So a client whose TOC carries the file reads the
-- surface available, and one whose TOC does not keeps `not_loaded`, which is the one
-- reason reserved for a family this build does not carry.
BBB.ACTION_READ_ONLY_SURFACES = { "search", "ledger", "dashboard", "shopping" }

-- The idempotent entry point each LAZILY-registering adapter publishes, by family.
--
-- Registration itself stays lazy and this table does not change that: these are the
-- published "register if you have not already" doors, each of which asks the registry
-- first, performs nothing and never raises. What the table adds is that the two
-- read-only surfaces — `/bbb verify` and `/bbb probe` — can knock on all of them
-- before describing a family, so their readout reports the families this CLIENT has
-- rather than the ones whose window the player happened to open this session. Before
-- it existed only `UI/Shopping.lua` knocked, and a fresh login's verify readout called
-- buy, move, vendor_sell and destroy `not_loaded` on a client that supports all four.
--
-- Named HERE rather than in each surface, because a second copy is a second answer to
-- "which families register lazily" and the surface holding the stale copy is the one
-- that reports a shipped family as absent. `vendor_buy` and `vendor_sell` share the
-- one entry point, exactly as they share an evidence row.
BBB.ACTION_ENSURE_METHODS = {
    buy = "AHBuyEnsureAdapter",
    craft = "CraftEnsureAdapter",
    destroy = "DestroyEnsureAdapter",
    mail = "MailEnsureAdapter",
    move = "MoveEnsureAdapter",
    vendor_buy = "VendorEnsureAdapter",
    vendor_sell = "VendorEnsureAdapter",
}

local KIND_TO_FAMILIES = {}
for family, declared in pairs(FAMILIES) do
    for _, kind in ipairs(declared.kinds) do
        KIND_TO_FAMILIES[kind] = KIND_TO_FAMILIES[kind] or {}
        local row = KIND_TO_FAMILIES[kind]
        row[#row + 1] = family
    end
end

-- ── Kill switches (D-H, spec 08 §9.3) ───────────────────────────────────────
--
-- Two levels and both ship ON. The master is one flip for a support conversation;
-- the per-family table is what lets one misbehaving family be switched off on a
-- live client without taking the other thirteen with it. An adapter's own
-- `enabled()` is a third, narrower vote — a family may switch itself off for a
-- reason only it can see — and all three have to agree.
BBB.ACTION_ADAPTERS_ENABLED = true

local FAMILY_ENABLED = {}
for family in pairs(FAMILIES) do FAMILY_ENABLED[family] = true end
BBB.ACTION_FAMILY_ENABLED = FAMILY_ENABLED

-- ── The evidence table (§9.6, ruling B.6) ───────────────────────────────────
--
-- Eight WRITE families by the four TOC flavors and WoW Forever, plus `search` on the
-- two flavors where a legacy call can raise `AUCTION_HOUSE_SCRIPT_DEPRECATED` and
-- put a modal in front of the player on every auction-house visit. `gather` is a
-- checklist and sits outside with the read-only surfaces, which is C-10's
-- reconciliation: the write families are 8, never 9.
--
-- FOREVER IS A COLUMN OF ITS OWN. It rides the `_Mainline` manifest under its own
-- game type, runs its workflow lanes live (0.31.0), and is a client an owner can
-- run and record a session on — so its cells are a statement about THAT client, not
-- Retail's. Without the column every Forever family read `unverified_client` with no
-- cell that could ever say otherwise.
--
-- Every cell ships FALSE and a cell flips in the SAME commit that lands
-- `docs/verification/in-client-evidence-<flavor>-<yyyymmdd>.md` (the checklist a
-- session runs is `in-client-<flavor>-<yyyymmdd>.md`). A `false` cell does not
-- disable anything (ruling B.10) — it reports `unverified_client`, and that is a
-- sentence in a diagnostic rather than a switch.
local EVIDENCE_WRITE_FAMILIES = {
    "buy", "post", "cancel", "craft", "mail", "vendor", "move", "destroy",
}
local EVIDENCE_FLAVORS = {
    "Vanilla", "TBC", "Mists", "Mainline", "Forever",
}

-- Vanilla is outside the search gate for a stated reason: no build of Blizzard's
-- `Blizzard_AuctionHouseUI_Classic.toc` read so far lets the modern house load on
-- the Era game type, so Era is the one Classic client where a legacy call cannot be
-- wrong for the realm. The other two are gated WHATEVER a given build says, because
-- that line is not a constant: the 2026-09-22 exports read `## AllowLoadGameType:
-- tbc, wrath, cata, mists` on MoP 5.5.4.69934 and `cata, mists` on Era 1.15.9.69722,
-- Anniversary 2.5.6.69795 and Titan 3.80.2.69874, and the runtime API dumps show no
-- `C_AuctionHouse` member at all on Era or Anniversary while MoP 5.5.4 runs the
-- modern house. A flavor list cannot follow a line that moves between builds, so it
-- names where a deprecation modal is POSSIBLE, and `IsUsingLegacyAuctionClient`
-- (read through `BBB:AuctionGeneration`) stays the discriminator for which house a
-- realm actually runs. Retail and WoW Forever have no legacy call to deprecate.
local SEARCH_GATED_FLAVORS = { "TBC", "Mists" }

local EVIDENCE = {}
for _, family in ipairs(EVIDENCE_WRITE_FAMILIES) do
    local row = {}
    for _, flavor in ipairs(EVIDENCE_FLAVORS) do row[flavor] = false end
    EVIDENCE[family] = row
end
do
    local row = {}
    for _, flavor in ipairs(SEARCH_GATED_FLAVORS) do row[flavor] = false end
    EVIDENCE.search = row
end
BBB.ACTION_EVIDENCE = EVIDENCE

-- Which KIND of evidence a flavor can ever produce: a fact about which clients
-- exist to be run, not a property of any code. Every flavor that ships a manifest
-- has a client an owner can run, so every row is `live`. The `harness` kind, and
-- ruling B.6's `harness_only` verdict it maps to, were written for Wrath, the one
-- flavor whose client nobody here could run; its manifest was retired on 2026-09-24
-- (owner: China only, not supported), so it has no row, and neither has Cataclysm,
-- whose manifest went on 2026-09-23 (#177).
BBB.ACTION_EVIDENCE_KIND = {
    Vanilla = "live", TBC = "live",
    Mists = "live", Mainline = "live", Forever = "live",
}

BBB.ACTION_EVIDENCE_VERDICTS = { "available", "unverified_client", "harness_only" }

-- The client a game-version slug belongs to. An unmapped build gets NO key rather
-- than the nearest one: a Classic client the interface map cannot place would
-- otherwise inherit Era's evidence cells, which are a statement about a client
-- nobody ran it on.
--
-- WoW Forever is a PLACED build, not an unmapped one: `GetGameVersion` answers
-- `forever` for it, and it gets its own key rather than Retail's (the two share a
-- manifest, not a client). Everything scoped by this key — the evidence cells, the
-- persisted mechanism records, the mail lane's guided mode, the search shape
-- proofs — then lands under `Forever` instead of an `unplaced` bucket.
--
-- `wrath` and `cata` are deliberately NOT here. The version map still answers them
-- for majors 3 and 4, because the wire enum keeps both slugs, but no manifest ships
-- for either: Wrath's was retired on 2026-09-24 (owner: China only, not supported)
-- and no client carries a 4.x build (#177). A slug with no evidence column takes the
-- unplaced answer rather than a key nothing reads, so a 3.x or 4.x build reports
-- `unverified_client` for every gated family.
local FLAVOR_KEY_BY_VERSION = {
    ["classic-era"] = "Vanilla",
    tbc = "TBC",
    mists = "Mists",
    retail = "Mainline",
    forever = "Forever",
}

-- ── Session state ───────────────────────────────────────────────────────────
--
-- The registry, the state rows and the standing arm are per SESSION, not saved:
-- a registry that survived a reload would answer `available` for an adapter whose
-- file this client no longer loads, and a saved arm would let yesterday's numbers
-- be committed by today's click.
local ADAPTERS = {}
BBB.ACTION_ADAPTERS = ADAPTERS

local states = {}
local armed = {}
local degraded = {}
local sessionMechanisms = {}
local armSequence = 0

local REQUIRED_FIELDS = {
    "family", "enabled", "describe", "dryRun", "prepare", "arm", "commit", "observe",
}

-- The one place the identifier is CALLED, written as a call rather than passed to
-- pcall as a value — which is deliberate, because `pcall(entry.commit, prepared)`
-- would launder the call past the source guard that keeps every other file's commit
-- behind a click. One named upvalue instead of a closure per confirmation.
local function runCommit(entry, prepared)
    return entry.commit(prepared)
end

-- ── Small helpers ───────────────────────────────────────────────────────────

local function refuse(code)
    -- Every call site below passes a literal from the set, so this fallback is
    -- unreachable today and exists for the edit that adds a refusal and forgets the
    -- vocabulary: an unmappable token renders as nothing on the surface, which
    -- tells the player the click did not happen and not why.
    if not ARM_REFUSALS[code] then
        code = "commit_failed"
    end
    return false, code
end

local function callable(value)
    return type(value) == "function"
end

-- A protected call into an adapter. Returns ok plus the value, never a raise: one
-- family's broken build may not take the surface down with it, and every path here
-- is reached from a click handler the client does not wrap.
local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, value = pcall(fn, ...)
    if not ok then return false, nil end
    return true, value
end

-- The clock, or nil. An arm window with no clock has no expiry, and an arm that
-- never expires is exactly the staleness the confirmation doctrine forbids.
local function serverNow(self)
    if not callable(self.ServerNow) then return nil end
    local ok, value = pcall(self.ServerNow, self)
    if not ok or type(value) ~= "number" then return nil end
    return value
end

-- Whether attribute configuration is legal right now. An ABSENT predicate reads as
-- IN COMBAT, which is the fail-closed half: guessing "out of combat" writes
-- attributes the client refuses, in the middle of a fight, with nothing to say so.
local function inCombat()
    local f = _G.InCombatLockdown
    if not callable(f) then return true end
    local ok, value = pcall(f)
    if not ok then return true end
    return value and true or false
end

local function setState(family, level, reason)
    states[family] = { level = level, reason = reason }
end

-- ── Registration ────────────────────────────────────────────────────────────

--- Register one family's adapter. Raises on every malformed entry, because the only
--- caller is an addon file at load: a silent rejection there would leave the family
--- reporting `not_loaded` on a client that ships the file, which reads to the owner
--- as a packaging failure rather than as a bug in the adapter. `entry` is the
--- adapter table: the eight declared fields, or seven for a family with no commit.
function BBB:RegisterActionAdapter(entry)
    assert(type(entry) == "table", "an adapter is a table of the declared fields")
    local family = entry.family
    assert(type(family) == "string" and FAMILIES[family],
        ("%s is not a declared action family"):format(tostring(family)))
    assert(ADAPTERS[family] == nil,
        ("%s already has an adapter; two for one family is a load-order bug")
            :format(family))
    -- An adapter may not re-declare its family's mode. The mode decides whether a
    -- commit is even legal, so a file that could set it could grant itself one.
    assert(entry.mode == nil,
        ("%s must not declare a mode; the family table owns it"):format(family))

    local declared = FAMILIES[family]
    assert(MODES[declared.mode],
        ("%s declares the mode %q, which is not one of the three")
            :format(family, tostring(declared.mode)))
    -- `family` is skipped here and only here: it is what found the declared row
    -- above, so an entry that omits it never reaches this loop at all.
    for _, field in ipairs(REQUIRED_FIELDS) do
        if field == "commit" then
            if declared.mode == "full" then
                assert(callable(entry.commit),
                    ("%s is a write family and needs a commit"):format(family))
            else
                assert(entry.commit == nil,
                    ("%s is a %s family and must not carry a commit")
                        :format(family, declared.mode))
            end
        elseif field ~= "family" then
            assert(callable(entry[field]),
                ("%s needs a %s function"):format(family, field))
        end
    end

    ADAPTERS[family] = entry
    setState(family, "declared", "ok")
    return entry
end

--- The registered adapter for `family`, or nil where no file registered one.
function BBB:ActionAdapter(family)
    return ADAPTERS[family]
end

--- Register a READ-ONLY surface's row, from the file that carries the surface. The
--- registry's one door for the `mode = "read_only"` families, and it exists so the
--- four of them answer from their own files without four copies of a seven-field
--- table nothing ever acts through.
---
--- WHY A REGISTRATION AT ALL, for a family with no task kind and no commit. Without
--- one, `DescribeAction` has nothing to ask and `absentReason` answers `not_loaded`,
--- the reason that means "this build does not carry it", about a surface every TOC
--- ships — the same wrong sentence the lazy write families printed before they
--- published their doors. A registration made at the surface file's load is the
--- signal that the file is in this build, and it is the only one: a client whose TOC
--- does not list the file never makes the call and keeps `not_loaded`.
---
--- WHAT IT CANNOT DO is reach an execution path, and every gate that keeps a read-only
--- family out of one stays where it was. The family has to be DECLARED read_only
--- (asserted here, so this door cannot register a write family), the entry carries no
--- `commit` (which `RegisterActionAdapter` refuses on a read_only family anyway),
--- `ArmAction` and `CommitAction` refuse any family whose declared mode is not
--- `full` before they call the adapter, and no wire task kind routes to a read-only
--- family. `arm` answers false all the same, so an edit that ever made it reachable
--- fails loudly instead of opening a window over a surface.
---
--- `opts` is optional: `enabled`, the surface file's own kill switch, read at CALL
--- time (the registry's master and per-family switches still vote first); and
--- `generation`, which answers the house generation the surface routes by — anything
--- outside the four generation tokens is reported as `n/a` by `DescribeAction`.
--- Raises on a family that is not read_only and on a second registration, like
--- `RegisterActionAdapter`, so a caller at file scope wraps it in a pcall.
function BBB:RegisterReadOnlySurface(family, opts)
    local declared = FAMILIES[family]
    assert(declared and declared.mode == "read_only",
        ("%s is not a declared read-only surface"):format(tostring(family)))
    opts = type(opts) == "table" and opts or {}
    local enabledFn, generationFn = opts.enabled, opts.generation
    return self:RegisterActionAdapter({
        family = family,
        enabled = function()
            if not callable(enabledFn) then return true end
            return enabledFn() ~= false
        end,
        -- Capability only, like every descriptor: the surface's file is here, so it
        -- is available, and the generation is the one its own lane routes by.
        describe = function()
            local generation = "n/a"
            if callable(generationFn) then
                local ok, value = pcall(generationFn)
                if ok and type(value) == "string" then generation = value end
            end
            return { available = true, reason = "ok", generation = generation }
        end,
        -- A read-only surface has no task kind, so there is never a task to judge.
        dryRun = function() return "no_task" end,
        prepare = function() return nil end,
        arm = function() return false end,
        observe = function() return nil end,
    })
end

--- Knock on every published `*EnsureAdapter` once, so a read-only readout describes
--- the families this client HAS rather than the ones whose surface the player has
--- opened. Answers how many entry points were reached, which is what a diagnostic
--- needs to say "nothing registered" honestly.
---
--- Each door is feature-detected and pcall'ed on its own: a family whose entry point
--- raised is left exactly as it was and costs its own row, never the whole readout.
--- One method may serve two families (`vendor_*`), so each is knocked on once.
function BBB:EnsureActionAdapters()
    local knocked, reached = {}, 0
    for _, method in pairs(BBB.ACTION_ENSURE_METHODS) do
        if not knocked[method] then
            knocked[method] = true
            if callable(self[method]) then
                reached = reached + 1
                pcall(self[method], self)
            end
        end
    end
    return reached
end

--- Whether this family's adapter FILE is in the running build, decided from the one
--- signal this file already has: the family's own published `*EnsureAdapter`, which
--- exists exactly where its file loaded. A family whose adapter registers at file
--- load publishes no such door, so it answers false and keeps `not_loaded` — the
--- honest reading, since for those files "loaded" and "registered" are one event.
local function familyFileLoaded(self, family)
    local method = BBB.ACTION_ENSURE_METHODS[family]
    return method ~= nil and callable(self[method])
end

-- Which of the two absences this is, for a declared family with no adapter in the
-- registry. THE PROBE IS THE ENTRY POINT, and stating it is the point: a family whose
-- `*EnsureAdapter` is published has a file in this build that simply has not been
-- asked yet (`not_registered` — the player opens the surface, or any read-only
-- readout knocks for them), while a family with no door visible is one this file
-- cannot distinguish from an absent file and reports as `not_loaded`. That is a
-- narrower claim than the old single token made, and it is the honest one: for a
-- family that registers at file load, "loaded" and "registered" are one event.
local function absentReason(self, family)
    return familyFileLoaded(self, family) and "not_registered" or "not_loaded"
end

--- The families a wire task kind routes to, as a fresh array. Empty for the note
--- kinds and for anything the wire does not ship.
function BBB:ActionFamiliesForKind(kind)
    local out = {}
    for index, family in ipairs(KIND_TO_FAMILIES[kind] or {}) do out[index] = family end
    return out
end

--- Where `level` sits on the state ladder, or nil for a level outside the five.
function BBB:ActionStateRank(level)
    return STATE_RANK[level]
end

-- ── Kill switches ───────────────────────────────────────────────────────────

--- Whether every switch above `family` is on. Three votes, all of which have to
--- agree, and the adapter's own is asked LAST so a switched-off family costs no
--- client read at all.
function BBB:ActionFamilyEnabled(family)
    if not FAMILIES[family] then return false end
    if BBB.ACTION_ADAPTERS_ENABLED ~= true then return false end
    if FAMILY_ENABLED[family] ~= true then return false end
    local entry = ADAPTERS[family]
    if entry == nil then return true end
    local ok, value = guarded(entry.enabled)
    if not ok then return false end
    return value ~= false
end

-- ── Evidence ────────────────────────────────────────────────────────────────

--- The TOC flavor this client is, or nil where its build cannot be placed.
function BBB:ActionFlavorKey()
    if callable(self.UnmappedInterface) then
        local ok, unmapped = pcall(self.UnmappedInterface, self)
        if ok and unmapped then return nil end
    end
    if not callable(self.GetGameVersion) then return nil end
    local ok, version = pcall(self.GetGameVersion, self)
    if not ok then return nil end
    return FLAVOR_KEY_BY_VERSION[version]
end

--- The verdict a family's evidence cell resolves to, for the declared `family`, the
--- TOC flavor `flavorKey` (nil for a client whose build cannot be placed) and that
--- cell's own value `cell`. Explicit arguments rather than a read of the shipped
--- table, so a caller can ask the question about a client it is not running on —
--- which is what the release notes and the flavor matrix do.
function BBB:ActionEvidenceVerdict(family, flavorKey, cell)
    local declared = FAMILIES[family]
    local row = declared and declared.evidence and EVIDENCE[declared.evidence]
    -- Ungated: a family with no commit, or one whose flavor is outside the gate,
    -- has nothing an evidence file could say about it.
    if not row then return "available" end
    if flavorKey == nil then return "unverified_client" end
    if row[flavorKey] == nil then return "available" end
    if cell ~= true then return "unverified_client" end
    local kind = BBB.ACTION_EVIDENCE_KIND[flavorKey]
    -- No shipped row is `harness` since Wrath's retirement. The arm stays because
    -- `harness_only` stays in the closed verdict set the wire and the site share,
    -- and a verdict with no mapping would be a token nothing could ever explain.
    if kind == "harness" then return "harness_only" end
    if kind == "live" then return "available" end
    return "unverified_client"
end

--- The verdict for `family` on the client this session is running on.
function BBB:ActionEvidence(family)
    local declared = FAMILIES[family]
    if not declared then return nil end
    local flavorKey = self:ActionFlavorKey()
    local row = declared.evidence and EVIDENCE[declared.evidence]
    local cell = row and flavorKey and row[flavorKey] or false
    return self:ActionEvidenceVerdict(family, flavorKey, cell)
end

-- ── Mechanism records (ruling B.3) ──────────────────────────────────────────
--
-- THE ONE STORE. `UI\Widgets.lua` builds the button and this file gates the arm, so
-- a mechanism each of them remembered separately was two answers to one question:
-- an adapter's refusal degraded the registry while the surface kept building the
-- call the client had just refused, and every click then dead-ended in `ArmAction`'s
-- `player_executes`. The widget catalog reads and writes THIS table through
-- `BBB:StoredActionMechanism`, `BBB:RememberActionMechanism` and
-- `BBB:DegradeActionMechanism`; it keeps its own per-generation DEFAULT table for a
-- family nothing has been observed about yet, and that default is never more
-- permissive than the one declared here (pinned in test_ui_confirm.lua), so the
-- unobserved state cannot produce a button the arm gate will refuse.
--
-- Keyed in ONE flat string rather than nested tables, which costs one node per
-- observed row instead of a tree of them against the SavedVariables constant budget.
-- The same saved file travels between a Classic and a Retail install of one account,
-- so the scope is load-bearing, and it is scoped by what the call depends on:
--
--   * an auction-house family (`house` in the family table) by flavor, house
--     generation and family — a refusal observed on the legacy house says nothing
--     about the modern one;
--   * every other family by flavor and family ALONE. The generation can flip
--     mid-session when the deprecation latch fires, and it says nothing about a
--     craft, a mail, a merchant, a bank move or a destroy: a key carrying it
--     FORGOT a recorded refusal at the flip and re-ran the refused call. The mail
--     lane's own guided-mode record argues the same scope for the same reason.
local function mechanismKey(self, family)
    local flavorKey = self:ActionFlavorKey() or "unplaced"
    local declared = FAMILIES[family]
    if not (declared and declared.house) then
        return flavorKey .. "/" .. family
    end
    local generation = "unknown"
    if callable(self.AuctionGeneration) then
        local ok, value = pcall(self.AuctionGeneration, self)
        if ok and type(value) == "string" then generation = value end
    end
    return flavorKey .. "/" .. generation .. "/" .. family
end

-- The persisted store, or nil where the saved variables are unreadable. A session
-- table stands in for it there, so a degradation still holds for THIS session
-- rather than being re-attempted on every click.
local function mechanismStore(self)
    if not callable(self.GlobalTable) then return nil end
    local ok, store = pcall(self.GlobalTable, self, "actionMechanism")
    if not ok or type(store) ~= "table" then return nil end
    return store
end

local function rememberMechanism(self, family, mechanism)
    local key = mechanismKey(self, family)
    sessionMechanisms[key] = mechanism
    local store = mechanismStore(self)
    if store then store[key] = mechanism end
end

--- What has been OBSERVED about this family on this client, or nil where nothing
--- has. Separate from `ActionMechanism` because the two halves of the ladder answer
--- an unobserved family differently — this file falls back to the family's
--- protection class, the widget catalog to the matrix's per-generation row — and a
--- reader that could not tell "remembered" from "defaulted" would have to pick one
--- of those defaults for the other half.
function BBB:StoredActionMechanism(family)
    local declared = FAMILIES[family]
    if not declared or declared.mechanism == nil then return nil end
    local key = mechanismKey(self, family)
    local store = mechanismStore(self)
    local remembered = (store and store[key]) or sessionMechanisms[key]
    -- A stored forward for a family that declares no forward is not a mechanism this
    -- build can perform: the store outlives the code that wrote it (destroy's earlier
    -- rung wrote one) and travels between installs of one account. It reads as no
    -- record, which is the widget catalog's own rule for the same record, so the two
    -- halves of the ladder answer one question once.
    if remembered == "secure-forward" and declared.tryMechanism ~= "secure-forward" then
        return nil
    end
    if MECHANISMS[remembered] then return remembered end
    return nil
end

--- How this family's commit is performed on this client: the persisted answer where
--- one has been observed, the declared default otherwise, and nil for a family that
--- commits nothing.
function BBB:ActionMechanism(family)
    local declared = FAMILIES[family]
    if not declared or declared.mechanism == nil then return nil end
    local remembered = self:StoredActionMechanism(family)
    if remembered ~= nil then return remembered end
    return declared.mechanism
end

--- Record a mechanism the client did NOT refuse. The writer the widget catalog's
--- own upgrade half delegates to, so one clean outcome is remembered once rather
--- than in two tables that can disagree.
---
--- It refuses `player-executes` on purpose: a step DOWN the ladder also has to
--- disarm the family and say why, and that is `DegradeActionMechanism`. A writer
--- that accepted both would let a caller degrade a family silently, leaving a
--- standing arm over a call the client just refused.
function BBB:RememberActionMechanism(family, mechanism)
    local declared = FAMILIES[family]
    if not declared or declared.mechanism == nil then return false end
    if not MECHANISMS[mechanism] or mechanism == "player-executes" then return false end
    rememberMechanism(self, family, mechanism)
    degraded[family] = nil
    return true
end

--- The client refused this family's call here. Fall back to guided manual, persist
--- it, and disarm — the next click must not re-run a call the client just refused.
--- `reason` is the client's own word for the refusal, kept as the state's reason.
function BBB:DegradeActionMechanism(family, reason)
    local declared = FAMILIES[family]
    if not declared or declared.mechanism == nil then return false end
    rememberMechanism(self, family, "player-executes")
    degraded[family] = true
    armed[family] = nil
    setState(family, "degraded", reason)
    return true
end

--- The player asked for the button back. Take the family up to the mechanism its
--- family table says is worth trying, persist that too — a working client should not
--- be asked again on every login — and RE-PROBE, because a degrade also parked the
--- family at the `degraded` level and `ArmAction` only arms a `probed` one. Without
--- the re-probe the affordance would restore the mechanism and the very next click
--- would still refuse `not_probed`, which is the same dead button in a new spelling.
function BBB:UpgradeActionMechanism(family)
    local declared = FAMILIES[family]
    if not declared or declared.tryMechanism == nil then return false end
    rememberMechanism(self, family, declared.tryMechanism)
    degraded[family] = nil
    -- Asks the adapter again rather than asserting `probed`: between the refusal and
    -- this press the kill switch may have gone off or the auction house closed, and
    -- the honest answer to "can this family act now" is the descriptor's, not ours.
    if ADAPTERS[family] ~= nil then self:DescribeAction(family) end
    return true
end

-- ── The lifecycle ───────────────────────────────────────────────────────────

-- The standing arm, or nil once it has expired. Expiry is decided at READ time and
-- the expired record is KEPT: a click that arrives one second late has to be able
-- to say "your window closed" rather than "you never armed", which are different
-- things to a player watching a button.
local function currentArm(self, family)
    local arm = armed[family]
    if arm == nil then return nil end
    if arm.expired then return arm end
    local now = serverNow(self)
    if now == nil or now >= arm.expiresAt then
        arm.expired = true
        if states[family] and states[family].level == "armed" then
            setState(family, "probed", "arm_expired")
        end
    end
    return arm
end

--- This family's state row: `{ level, reason }`, or nil for an undeclared family.
--- Reading it is what expires a standing arm, so every caller inherits the same
--- read-time window check rather than each one re-implementing it.
function BBB:ActionState(family)
    if not FAMILIES[family] then return nil end
    currentArm(self, family)
    local row = states[family]
    if row == nil then
        if ADAPTERS[family] then return { level = "declared", reason = "ok" } end
        return { level = "declared", reason = absentReason(self, family) }
    end
    return { level = row.level, reason = row.reason }
end

--- Capability only: what this family can do on this client right now. Never a
--- server request and never a number — anything, `/bbb verify` included, may call it.
--- Answers the row `{ family, available, reason, mode, generation, evidence }`, or
--- nil for a family this file does not declare.
function BBB:DescribeAction(family)
    local declared = FAMILIES[family]
    if not declared then return nil end
    local row = {
        family = family,
        mode = declared.mode,
        generation = "n/a",
        evidence = self:ActionEvidence(family),
    }

    if not self:ActionFamilyEnabled(family) then
        row.available, row.reason = false, "kill_switch_off"
        setState(family, "disabled", "kill_switch_off")
        return row
    end

    local entry = ADAPTERS[family]
    if entry == nil then
        local reason = absentReason(self, family)
        row.available, row.reason = false, reason
        setState(family, "declared", reason)
        return row
    end

    local ok, answer = guarded(entry.describe)
    -- A descriptor that raised, answered a non-table, or answered a reason outside
    -- the closed nine is treated the same way: the registry reports a member of its
    -- own vocabulary and FLAGS that the adapter is why. Passing the adapter's token
    -- through would put free text into a record whose whole contract is that it
    -- holds none.
    if not ok or type(answer) ~= "table" or not REASONS[answer.reason]
        or (answer.mode ~= nil and answer.mode ~= declared.mode) then
        row.available, row.reason, row.describeFailed = false, "api_absent", true
        setState(family, "disabled", "api_absent")
        return row
    end

    row.available = answer.available == true
    row.reason = answer.reason
    -- The generation the adapter says it routed by, and only where that is one of
    -- the four the discriminator can answer. A free-text cell here would reach the
    -- verify record, whose whole contract is that it holds none.
    if GENERATIONS[answer.generation] then row.generation = answer.generation end
    if not row.available then
        setState(family, "disabled", row.reason)
    elseif degraded[family] then
        setState(family, "degraded", row.reason)
    else
        setState(family, "probed", row.reason)
    end
    return row
end

--- The idle verdict for a task, as a closed code. Anything the adapter cannot say
--- in that vocabulary — a raise, a number, a sentence — becomes `unknown`, which is
--- in the set precisely so no other answer has to be invented.
function BBB:DryRunAction(family, task)
    if not FAMILIES[family] then return nil end
    if not self:ActionFamilyEnabled(family) then return "unknown" end
    local entry = ADAPTERS[family]
    if entry == nil then return "unknown" end
    local ok, code = guarded(entry.dryRun, task)
    if not ok or not DRY_RUN_CODES[code] then return "unknown" end
    return code
end

--- The full live revalidation. Answers whatever the adapter answers — a prepared
--- action or a refusal carrying its diff — because only the family knows what its
--- own inputs are. The registry's job is that nothing reaches `commit` except
--- through an arm this returned value opened.
function BBB:PrepareAction(family, task)
    if not FAMILIES[family] then return nil end
    if not self:ActionFamilyEnabled(family) then return nil end
    local entry = ADAPTERS[family]
    if entry == nil then return nil end
    local ok, prepared = guarded(entry.prepare, task)
    if not ok then return nil end
    return prepared
end

--- Configure the family's secure attributes and open the arm window. Answers the
--- one-shot token a commit has to present; on a refusal it answers false and a
--- reason from the closed arm-refusal set.
function BBB:ArmAction(family, prepared)
    local declared = FAMILIES[family]
    if not declared then return refuse("not_probed") end
    if not self:ActionFamilyEnabled(family) then return refuse("kill_switch_off") end
    local entry = ADAPTERS[family]
    if entry == nil then return refuse("not_probed") end
    if declared.mode ~= "full" then return refuse("not_probed") end

    local state = self:ActionState(family)

    -- Guided manual is not a degraded arm, it is a different mechanism: the addon
    -- never writes attributes for a call this client performs for the player in
    -- Blizzard's own UI, because a button that looked armed and did nothing is
    -- worse than no button.
    --
    -- It is answered BEFORE the level, and `degraded` is admitted here alongside
    -- `probed` for that answer alone. `DegradeActionMechanism` writes ONE durable
    -- fact — the mechanism `player-executes`, persisted — and sets a session flag
    -- beside it, so the level reads `degraded` in the session that observed the
    -- refusal and `probed` again after a `/reload` over the same stored record.
    -- Checking the level first made that one fact refuse with two different words,
    -- and the word the design minted for guided manual was the one the degraded
    -- session never said (BBB-430-121). A `disabled` family still refuses
    -- `not_probed`: the adapter is missing, which is not the same fact as the
    -- player performing the action.
    if self:ActionMechanism(family) == "player-executes"
        and (state.level == "probed" or state.level == "degraded") then
        return refuse("player_executes")
    end
    if state.level ~= "probed" then return refuse("not_probed") end
    if inCombat() then return refuse("in_combat") end

    local now = serverNow(self)
    if now == nil then return refuse("no_clock") end

    -- BOTH halves of the answer. `guarded`'s first value says only that the call did
    -- not raise; the second is the family's own verdict that its attributes are
    -- configured and the window may open. A registry that read the first alone would
    -- mint a token for an adapter that had just declined, and the click after it
    -- would commit against a frame nothing armed. Any falsy verdict — `false`, or a
    -- `nil` from an adapter that forgot to answer — is a refusal.
    --
    -- An adapter's own SECOND return value is deliberately not consumed: the
    -- arm-refusal set is closed here precisely so a surface can always map what it
    -- renders, and a token from a family's private vocabulary renders as nothing.
    local ok, verdict = guarded(entry.arm, prepared)
    if not ok or not verdict then return refuse("arm_failed") end

    armSequence = armSequence + 1
    local token = ("%s:%d:%d"):format(family, armSequence, now)
    armed[family] = {
        token = token,
        prepared = prepared,
        expiresAt = now + BBB.ACTION_ARM_WINDOW_SECONDS,
        expired = false,
    }
    setState(family, "armed", "ok")
    return token
end

--- Drop a standing arm and say why. Every input that could move a fingerprint —
--- an auction list update, a bag update, an item lock, a money change, a plan
--- refresh, entering combat — calls this, and the surface then renders the diff
--- instead of silently re-arming.
function BBB:DisarmAction(family, reason)
    if not FAMILIES[family] then return false end
    if armed[family] == nil then return false end
    armed[family] = nil
    local state = states[family]
    if state and (state.level == "armed" or state.level == "probed") then
        setState(family, "probed", reason)
    end
    return true
end

--- Perform the family's single protected call. Reachable from a real OnClick and
--- from nowhere else, and it CONSUMES the arm: one confirmation performs one
--- action, at the granularity the client enforces, however many the task asked for.
--- Answers true and the adapter's own result, or false and the refusal code.
function BBB:CommitAction(family, token)
    local declared = FAMILIES[family]
    if not declared or declared.mode ~= "full" then return refuse("not_armed") end
    if not self:ActionFamilyEnabled(family) then return refuse("kill_switch_off") end

    local arm = currentArm(self, family)
    if arm == nil then return refuse("not_armed") end
    if arm.expired then
        if arm.token == token then return refuse("arm_expired") end
        return refuse("arm_superseded")
    end
    if arm.token ~= token then return refuse("arm_superseded") end

    -- Consumed BEFORE the call, not after: a commit that raised half way through
    -- would otherwise leave the arm standing and let the next click run it again.
    armed[family] = nil
    setState(family, "probed", "ok")

    local entry = ADAPTERS[family]
    if entry == nil then return refuse("not_probed") end
    local ok, result = pcall(runCommit, entry, arm.prepared)
    if not ok then return refuse("commit_failed") end
    return true, result
end

--- The post-action reads that say what the client actually did. Reads only, and the
--- result vocabulary belongs to the receipt lane rather than to this file, so the
--- code is passed through unvalidated and a raise answers nil.
function BBB:ObserveAction(family, prepared)
    if not FAMILIES[family] then return nil end
    local entry = ADAPTERS[family]
    if entry == nil then return nil end
    local ok, code = guarded(entry.observe, prepared)
    if not ok then return nil end
    return code
end

-- ── Words for the closed reason set ─────────────────────────────────────────
--
-- One sentence per reason, declared once here and consumed by id everywhere else —
-- which is what stops five action surfaces minting five parallel keys for one
-- refusal. Each is a one-line FUNCTION rather than a value because `Locales\enUS.lua`
-- loads after this file: a label resolved at load is nil for the session.
local REASON_TEXT = {
    ok = function() return label("ACTION_REASON_OK", "ready") end,
    kill_switch_off = function()
        return label("ACTION_REASON_KILL_SWITCH_OFF", "this action is switched off")
    end,
    api_absent = function()
        return label("ACTION_REASON_API_ABSENT", "the game does not offer that action")
    end,
    generation_mismatch = function()
        return label("ACTION_REASON_GENERATION_MISMATCH",
            "this realm's auction house is not the one this action speaks to")
    end,
    frame_closed = function()
        return label("ACTION_REASON_FRAME_CLOSED", "open the window this action needs")
    end,
    plan_absent = function()
        return label("ACTION_REASON_PLAN_ABSENT", "no task list is loaded")
    end,
    plan_stale = function()
        return label("ACTION_REASON_PLAN_STALE", "your task list is out of date; reload once the desktop app has fetched a new one")
    end,
    unverified_client = function()
        return label("ACTION_REASON_UNVERIFIED_CLIENT",
            "nobody has confirmed this action on this game version yet")
    end,
    -- NOT "this game version does not ship that action", which was the sentence for
    -- as long as one code carried both absences: every declared family's adapter file
    -- is in every TOC, so there was no client and no family for which it was true.
    not_loaded = function()
        return label("ACTION_REASON_NOT_LOADED",
            "the addon has not loaded this action")
    end,
    not_registered = function()
        return label("ACTION_REASON_NOT_REGISTERED",
            "this action has not been set up yet on this login")
    end,
    -- THE ONE ARM REFUSAL WITH WORDS HERE, and it is here because it is the only one
    -- that reaches a player as a durable client FACT rather than as a moment: the
    -- other nine (`in_combat`, `arm_expired`, …) describe a click that can simply be
    -- made again, while `player_executes` says this client will not let the addon
    -- make the call at all. `AHPostRowText` already falls through to this map, and
    -- the confirmation's own failure path renders whatever it answers — so a family
    -- that fell to guided manual says so instead of leaving a disabled button and
    -- silence.
    player_executes = function()
        return label("ACTION_REASON_PLAYER_EXECUTES",
            "the game will not let the addon make that call, so"
            .. " do it yourself; the addon keeps track")
    end,
}

--- The player-facing sentence for a reason, or nil for a token outside the closed
--- set. Nil rather than the token itself: a surface that rendered `plan_stale` is a
--- surface nobody proof-read, and one that renders nothing is a test failure.
function BBB:ActionReasonText(reason)
    local entry = type(reason) == "string" and REASON_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

-- ── Words for the closed ARM-REFUSAL set ────────────────────────────────────
--
-- A SECOND MAP, over a different question. The reason set above answers "can this
-- family act on this client"; these ten answer "why did the click you just made not
-- happen", and the two are read at different moments by a player with different
-- options. So every sentence here names the NEXT MOVE — press it again, leave the
-- fight, wait for a clock, run `/bbb verify`, do it in Blizzard's own window —
-- rather than restating the refusal, which is what the greyed button already said.
--
-- Nine of the ten had no words anywhere (issue #431). `ArmAction` refuses
-- `not_probed` the moment a family degrades, `UI/Widgets.lua` renders nothing for a
-- code it cannot name, and the player was left with a button that greyed in
-- silence — the exact failure "unsupported actions fail VISIBLY" exists to prevent.
--
-- One-line FUNCTIONS, like the map above and for the same reason: `Locales\enUS.lua`
-- loads after this file, so a label resolved at load is nil for the session.
local REFUSAL_TEXT = {
    -- The arm was consumed by a commit, or dropped by an input that moved. Nothing
    -- is recoverable in place: the action restarts at the button, which re-runs the
    -- whole revalidation.
    not_armed = function()
        return label("ACTION_ARM_REFUSAL_NOT_ARMED",
            "nothing is set up to confirm; press the button again to start this action.")
    end,
    -- One arm per family. A second row armed after this one, so the click the
    -- player is making now belongs to the row they armed last.
    arm_superseded = function()
        return label("ACTION_ARM_REFUSAL_ARM_SUPERSEDED",
            "another action was set up after this one; press this row's button again.")
    end,
    -- The window is deliberately short, so a player who walked away re-enters the
    -- revalidation instead of committing yesterday's numbers. Pressing again is the
    -- whole fix, and it is what re-reads the numbers.
    arm_expired = function()
        return label("ACTION_ARM_REFUSAL_ARM_EXPIRED",
            "this confirmation ran out of time; press the button again to re-check the numbers.")
    end,
    -- The client refuses an attribute write in lockdown. The fight ends by itself,
    -- so the instruction is a wait and a second press, not a setting.
    in_combat = function()
        return label("ACTION_ARM_REFUSAL_IN_COMBAT",
            "you are in combat; leave the fight and press the button again.")
    end,
    -- No clock means no expiry, and an arm that never expires is the staleness the
    -- confirmation doctrine forbids. It is a moment rather than a state: the clock
    -- answers within seconds of a login.
    no_clock = function()
        return label("ACTION_ARM_REFUSAL_NO_CLOCK",
            "the game has not given a time yet; wait a moment, then press the button again.")
    end,
    -- A switch, not a fault, so the honest instruction is diagnostic: `/bbb verify`
    -- is the readout that says which families are on and why the rest are not.
    kill_switch_off = function()
        return label("ACTION_ARM_REFUSAL_KILL_SWITCH_OFF",
            "this action is switched off; /bbb verify lists what is switched on.")
    end,
    -- THE CATCH-ALL, and the reason this map exists. Every other member names its
    -- own cause; this one covers a family whose adapter never loaded, whose probe
    -- has not run since the window opened, or which the client refused earlier in
    -- the session. Both of the player's moves are named, in the order they cost:
    -- reopen the surface, then read the diagnostic.
    not_probed = function()
        return label("ACTION_ARM_REFUSAL_NOT_PROBED",
            "this action is not ready here; open the"
            .. " window again, and /bbb verify says why.")
    end,
    -- BOTH SETS NAME THIS ONE, and it keeps the single sentence and single key it
    -- already shipped in the reason map. Two spellings of one sentence is exactly
    -- what a single resolver over the closed set exists to prevent.
    player_executes = REASON_TEXT.player_executes,
    -- The adapter declined to configure its own frame. Nothing was written and
    -- nothing was spent, so a second press is safe — and a family that keeps
    -- declining is a capability question the readout answers.
    arm_failed = function()
        return label("ACTION_ARM_REFUSAL_ARM_FAILED",
            "this action could not be set up; press the button"
            .. " again, and /bbb verify if it keeps failing.")
    end,
    -- THE ONE REFUSAL THAT DOES NOT END IN "PRESS IT AGAIN". The call was made and
    -- raised, so whether the client acted on it is unknown; inviting a second press
    -- here is inviting a second purchase. The player is sent to look first.
    commit_failed = function()
        return label("ACTION_ARM_REFUSAL_COMMIT_FAILED",
            "the game did not answer that action; check whether"
            .. " it went through before pressing again.")
    end,
}

--- The player-facing sentence for an arm refusal. ALWAYS words: a member of the
--- closed set answers its own, and anything else — a token from a surface's private
--- vocabulary, a nil, a value that is not a token at all — answers the generic one.
---
--- THE OPPOSITE OF `ActionReasonText`, deliberately. That map answers nil outside
--- its set because a surface that rendered `plan_stale` is a surface nobody
--- proof-read. Here the caller is a click that already failed, and nil is what it
--- had before: a caller handed nil has nothing to show. The two answers stay
--- different because the questions are, and the surface that renders both decides
--- which one it may print (`UI/Widgets.lua`'s `failureSentence`).
function BBB:ActionArmRefusalText(code)
    local entry = type(code) == "string" and REFUSAL_TEXT[code] or nil
    if not entry then
        return label("ACTION_ARM_REFUSAL_UNKNOWN",
            "that action did not happen; press the button again to try it.")
    end
    return entry()
end
