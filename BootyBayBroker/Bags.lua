-- Bags.lua — what the player is CARRYING, priced, at the foot of the bag window.
--
-- The SECOND sanctioned in-game price surface (owner directive 2026-08-20), beside
-- the item tooltip and under the identical gates. `BBB.IN_GAME_PRICE_DELIVERY_ENABLED`
-- (Constants.lua) is a KILL SWITCH rather than a grant, and every figure this file
-- COMPUTES is read through Bridge's PUBLIC accessors — which resolve the delivered
-- bucket through the one expiry choke point (`Bridge.currentBucket`) and the player's
-- own banked sweep through the one Scanner.lua owns. A relic AppData.lua can therefore
-- never price a bag, and that property is pinned for every surface at once by
-- test_entitlement's accessor enumeration and test_scan_prices's, which this file's
-- entry point is listed in.
--
-- TWO SOURCES SINCE 2026-09-01, ONE RULE. Which of them a given item's buyout comes
-- from is decided in Bridge's shared accessors, not here — the tooltip reads the same
-- call, so a bag total built from delivered figures under a tooltip showing scanned
-- ones is a disagreement this file is not in a position to have.
--
-- COMPUTING IS ONLY HALF OF IT, and the half that is easy to mistake for the whole.
-- Every other price surface in this addon is REDRAWN from scratch on the action that
-- shows it — a tooltip is rebuilt on every hover, `/bbb status` on every invocation —
-- so for those, "gated at read time" and "gated on screen" are the same sentence.
-- This one is a FontString that stays on screen until something takes it down, and
-- the thing that ends a window is the passage of time, which fires no event. A line
-- drawn at 2:59 of a three-hour window would otherwise sit there for as long as the
-- player left their bags open, stating a market they were no longer entitled to see.
-- So a successful draw ARMS ITS OWN RETRACTION at the next instant the drawable set
-- can change (`retract` below), read through `BBB:PriceSurfaceExpiresAt()` — the
-- EARLIEST of the open windows, each resolved through the same choke point as the
-- figure it withdraws. The callback RECOMPUTES rather than blanking, so waking early
-- costs one redraw and re-arms, while waking late leaves a closed source's figure on
-- screen.
--
-- SELF-CONTAINED, and that is why the container shim below is a COPY of
-- Inventory.lua's rather than a call into it. Every TOC ships Inventory.lua, but it
-- is an upload collector, and a build whose copy did not load reaches this code with
-- none of its symbols in memory. Sharing the shim would make the bag line's
-- existence depend on a collector having loaded.
--
-- ONE LINE, and only while the bag UI is actually on screen. NO IDLE TICKER: the
-- total is recomputed when a bag frame is shown or hidden, when the client says the
-- bags settled (BAG_UPDATE_DELAYED), when the player flips `/bbb bags`, and once more
-- at the surface's own deadline. That last one is a SINGLE scheduled
-- callback per draw rather than a poll — `C_Timer.After(deadline - now)` — so a
-- client with nothing drawn runs nothing at all, which is the property the "no
-- ticker" rule was protecting. The throttled OnUpdate below it is the fallback for a
-- client that publishes no C_Timer, and it is installed only while the line is shown.

local ADDON_NAME, BBB = ...

-- ── Container API shim ──────────────────────────────────────────────────────
-- Prefer `C_Container.*`, fall back to the pre-10.0 positional globals. Returns raw
-- itemID / stackCount (unscrubbed) so the walk below can apply the tonumber scrub
-- uniformly — the same division of labour Inventory.lua's copy of this makes.
--
-- `isBound` is deliberately NOT read here, and the omission is a decision rather
-- than a trim. Two reasons, either sufficient. The delivered index only ever carries
-- items an auction house actually lists, so a soulbound copy of a listed item is
-- priced at what the player would otherwise have paid for one — a substitution
-- value, which is the honest reading of "what is in my bags worth". And the legacy
-- branch's isBound is the one field that arm cannot answer reliably: a client old
-- enough to lack C_Container may predate the eleventh return entirely, which is why
-- Inventory.lua's copy fails it toward BOUND. Filtering on it here would silently
-- drop most of a bag on exactly those clients, with no error and no tell.
local Container = {}
do
    -- FILE SCOPE, so the type test matters more here than anywhere else in this file:
    -- a raise at load takes the whole module with it rather than one container, and
    -- a namespace poisoned by an addon loading BEFORE ours is exactly when that
    -- happens. Same rule as every call-time read below.
    local C = _G.C_Container
    if type(C) == "table" and C.GetContainerNumSlots and C.GetContainerItemInfo then
        function Container.numSlots(bag)
            return tonumber(C.GetContainerNumSlots(bag)) or 0
        end
        function Container.itemInfo(bag, slot)
            local info = C.GetContainerItemInfo(bag, slot)
            if not info then return nil end
            return info.itemID, info.stackCount
        end
    else
        local gNum, gInfo = _G.GetContainerNumSlots, _G.GetContainerItemInfo
        function Container.numSlots(bag)
            return (gNum and tonumber(gNum(bag))) or 0
        end
        function Container.itemInfo(bag, slot)
            if not gInfo then return nil end
            -- icon,count,locked,quality,readable,lootable,link,isFiltered,noValue,itemID,isBound
            local _, count, _, _, _, _, link, _, _, itemID = gInfo(bag, slot)
            if not itemID and type(link) == "string" then
                itemID = tonumber(link:match("item:(%d+)"))
            end
            return itemID, count
        end
    end
end

-- Ceilings on what the CLIENT is allowed to claim, so a corrupt or hooked global
-- cannot turn a bag walk into a hang or a nonsense figure. None of the three is
-- reachable on a shipping client: no flavor equips more than four bag slots, no
-- container has more than 36 slots, and no stack exceeds 1000 — each bound sits
-- several times clear of the real limit, so a future patch widens INTO the headroom
-- rather than through the guard.
--
-- NUM_BAG_SLOTS and NUM_REAGENTBAG_SLOTS are ordinary globals any addon in the
-- client can assign, and `for i = 1, 1e9` is not a slow loop, it is a frozen client
-- — on a code path the player reaches by pressing B.
local MAX_BAG_SLOTS = 20
local MAX_CONTAINER_SLOTS = 400
local MAX_STACK = 10000
-- The widest container id any supported client publishes is retail's account-bank
-- tab 16; -1 is the Classic main bank (retail's keyring). Nothing this file reads is
-- outside 0..16, and the bound exists only so a poisoned `Enum.BagIndex` cannot put a
-- non-index into the walk list.
local MAX_CONTAINER_INDEX = 32
-- Retail's published reagent-bag id, and the fallback when the client's own enum
-- cannot be trusted. Hardcoding it here is the LESSER duplication: the alternative is
-- dropping the container entirely, which on a crafter's retail client silently omits
-- most of what their bags are worth.
local REAGENT_BAG_INDEX = 5

-- Carried containers: backpack (0), the equipped bag slots, and the reagent bag when
-- this client has one. Derived arithmetically so a reagent bag shifts nothing.
--
-- CARRIED ONLY. The bank, the reagent bank, the warband/account tabs and the keyring
-- are all excluded, and the exclusion is the point of the line rather than an
-- oversight: this figure answers "what am I carrying", it is drawn on the bag
-- window, and the bank is not readable outside a bank session anyway — a total that
-- silently grew by the bank's contents while the player stood at a banker, then
-- shrank when they walked away, would read as a bug in the addon.
local function bagsToScan()
    local bags = { 0 }
    local numBagSlots = tonumber(_G.NUM_BAG_SLOTS) or 4
    if numBagSlots ~= numBagSlots or numBagSlots < 0 or numBagSlots > MAX_BAG_SLOTS then
        numBagSlots = 4
    end
    for i = 1, math.floor(numBagSlots) do bags[#bags + 1] = i end
    local numReagent = tonumber(_G.NUM_REAGENTBAG_SLOTS)
    if numReagent and numReagent == numReagent and numReagent > 0 then
        -- THE ENUM IS VALIDATED LIKE EVERY OTHER CLIENT CLAIM, and it was the one
        -- read here that was not. `Enum.BagIndex.ReagentBag` is an ordinary global
        -- reachable by any addon in the chain, and a non-numeric value appended here
        -- reaches `Container.numSlots` as a container id — where `C_Container` raises
        -- and the whole total is lost, rather than one container. Every other hostile
        -- value in this file costs exactly its own slot; this one cost the line.
        -- (Inventory.lua validates the same read through Containers.containerIndex;
        -- this file states the ceiling inline because it has no Containers dependency
        -- at that point.)
        -- The NAMESPACE's type as well as the value's. `tonumber` scrubs what the
        -- enum published; it cannot scrub the namespace it was read from, and
        -- `_G.Enum and _G.Enum.BagIndex` reaches the index for every truthy value.
        -- Inventory.lua's twin walk states the same rule.
        local enum = _G.Enum
        local bagIndex = type(enum) == "table" and enum.BagIndex or nil
        local published = type(bagIndex) == "table" and tonumber(bagIndex.ReagentBag) or nil
        local reagentBag = REAGENT_BAG_INDEX
        if published and published == published and published == math.floor(published)
            and published >= 0 and published <= MAX_CONTAINER_INDEX then
            reagentBag = published
        end
        bags[#bags + 1] = reagentBag
    end
    return bags
end

-- The copper a delivered price cell is worth, or nil for everything that is not a
-- plausible price.
--
-- BBB:FormatMoney (Bridge.lua) is the VALIDATOR here, not merely a formatter, and
-- that is deliberate: every cell comes off disk, so it can be a string, a table, NaN,
-- a negative, or a finite absurdity like 1e300 that would render as a real market
-- price. FormatMoney already answers nil unless the value is a finite, non-negative
-- number inside the shared plausibility ceiling, and Tooltip.lua leans on exactly
-- that reading of it. Asking the one hardened accessor rather than restating its
-- ceiling here is what keeps a second copy of that rule from drifting away from it.
local function copperOf(addon, cell)
    if not addon:FormatMoney(cell) then return nil end
    local copper = tonumber(cell)
    if not copper then return nil end
    return math.floor(copper)
end

-- How many of this item the slot holds, or nil when the client's answer is not a
-- count. The NaN test runs BEFORE math.floor on purpose: `math.floor(0/0)` is NaN on
-- the 5.1-family VMs this project runs, and every comparison against a NaN is false,
-- so both bounds below would pass it straight through into the multiplication.
local function stackOf(count)
    local n = tonumber(count)
    if not n or n ~= n then return nil end
    n = math.floor(n)
    if n < 1 or n > MAX_STACK then return nil end
    return n
end

-- What one of this item is worth: the delivered market value, falling back to the
-- min buyout when the market cell is absent, out of contract or ZERO. A zero passes
-- the money validator (FormatMoney renders it) and 0 is truthy in Lua, so without
-- the `> 0` a zero market cell was returned as the item's worth, where a zero is no
-- more a price than an absent cell is (PR #491 review).
--
-- Column lookup by NAME, LAST occurrence winning, which is what the bucket's own
-- column map does with a duplicated column name — the same rule Tooltip.lua's price
-- row resolves its two figures by, so the two surfaces cannot disagree about which
-- cell a header names.
--
-- MARKET FIRST and buyout second, which is the opposite emphasis to the tooltip's
-- rows and the right one here. The tooltip is read while deciding what to LIST at,
-- where the competing buyout is the actionable number; a bag total is an estimate of
-- what the contents are worth, and the market value is the figure that does not
-- swing with whoever happened to undercut this hour.
-- THE BUYOUT IS NOT READ HERE ANY MORE. It arrives already arbitrated between the
-- delivered chunk and the player's own banked sweep, and already validated to
-- copper, from the one call this walk makes per slot (Bridge.arbitrateBuyout) —
-- which is what makes this surface and the item tooltip structurally incapable of
-- disagreeing about one item, rather than merely careful to agree. The MARKET half
-- stays a column read because it stays delivered-only: a single sweep observes one
-- instant and cannot honestly produce an aggregate.
local function unitPrice(addon, fields, row, buyout)
    local market
    if type(fields) == "table" and type(row) == "table" then
        local marketCol
        for i, name in ipairs(fields) do
            if name == "marketValue" then marketCol = i end
        end
        market = marketCol and copperOf(addon, row[marketCol])
    end
    if market and market > 0 then return market end
    return buyout
end

-- The whole carried total, in copper, then how many of the carried ITEMS no open
-- source could price and how many were carried — or nil when there is nothing to
-- state because no source is open at all.
--
-- THE WINDOW IS RE-ASKED ON EVERY ITEM, and the bucket is deliberately never held
-- across the walk. `GetPriceRow` answers its stamps whenever a window is OPEN,
-- whether or not the item is in it, which is what separates "no window" from "this
-- item is not priced" — so a window that closes mid-walk is caught at the very next
-- slot and REFUSES THE WHOLE TOTAL rather than rendering a figure that is short by
-- however many slots were left. Holding the bucket would have been cheaper and would
-- have made this file the one price surface that decides expiry for itself.
--
-- That same separation is what the two counts are made of (owner decision
-- 2026-09-23, issue #360 item 2). A slot whose read found no open source ends the
-- walk in nil — the silence `/bbb status` explains — so every item that reaches the
-- counts was asked while a source was live for this realm, and an item counted as
-- unpriced is one that source does not price. An empty bag answers 0 of 0.
--
-- THE UNIT IS THE DISTINCT ITEM, not the bag slot and never the unit count. A price
-- belongs to an item id: every stack of one item is one lookup with one answer, so a
-- slot count would name one missing price once per stack, and six stacks of one
-- unlisted item would read as six. (Units lose for the reason they always did: a
-- stack of 200 is one lookup, and counting it as 200 would let one large priced
-- stack hide many wholly unpriced ones.) An item is priced when any of its stacks
-- priced, and within one walk all of them answer alike — the arbitration reads only
-- the item id and the open sources, and a source closing part-way refuses the total.
local function carriedValue(addon)
    if type(addon.GetPriceRow) ~= "function" then return nil end
    if type(addon.FormatMoney) ~= "function" then return nil end
    local total = 0
    -- Item id -> true, for every carried item and for every one that priced. Bounded
    -- by the slot ceilings above like everything else this walk touches.
    local carried, priced = {}, {}
    local carriedItems, pricedItems = 0, 0
    -- Which sources were open at the FIRST priced slot, so a source closing part-way
    -- through can be told from one that was never in this total. Nil until that slot.
    local openSources = nil
    for _, bag in ipairs(bagsToScan()) do
        local slots = tonumber(Container.numSlots(bag)) or 0
        if slots ~= slots or slots < 0 then slots = 0 end
        if slots > MAX_CONTAINER_SLOTS then slots = MAX_CONTAINER_SLOTS end
        for slot = 1, math.floor(slots) do
            local rawId, rawCount = Container.itemInfo(bag, slot)
            local itemId = tonumber(rawId)
            local stack = itemId and stackOf(rawCount)
            if itemId and stack then
                if not carried[itemId] then
                    carried[itemId] = true
                    carriedItems = carriedItems + 1
                end
                -- EACH SOURCE THAT WAS OPEN MUST STILL BE OPEN. Refusing only when
                -- BOTH have closed is not the same rule and is not enough: with a
                -- scan window open, a delivered window lapsing between two slots
                -- leaves the earlier slots priced from the delivered market value
                -- and the later ones from the scan buyout — a figure that is wrong
                -- about no single item and wrong about the bag, which is exactly
                -- what refusing the whole total exists to prevent. Measured before
                -- this rule was restored: 13500 + 11800 rendered where the contract
                -- says nil.
                --
                -- The comparison is against what the FIRST priced slot found, not
                -- against a constant: a source that was already closed when the walk
                -- began is simply not part of this total, and requiring it would
                -- refuse every ordinary scan-only or delivery-only bag.
                local row, fields, _, _, _, buyout, _, _, _, deliveredOpen, scanOpen =
                    addon:GetPriceRow(itemId)
                if not (deliveredOpen or scanOpen) then return nil end
                if openSources == nil then
                    openSources = { delivered = deliveredOpen, scanned = scanOpen }
                elseif (openSources.delivered and not deliveredOpen)
                    or (openSources.scanned and not scanOpen)
                then
                    return nil
                end
                local unit = unitPrice(addon, fields, row, buyout)
                -- A ZERO unit is no price either: a buyout of zero arrives from the
                -- arbitration as readily as a market value of zero does, and counting
                -- it would add nothing to the figure while taking the item out of the
                -- unpriced count, or draw "0c" for a bag nothing prices.
                if unit and unit > 0 then
                    total = total + unit * stack
                    if not priced[itemId] then
                        priced[itemId] = true
                        pricedItems = pricedItems + 1
                    end
                end
            end
        end
    end
    return total, carriedItems - pricedItems, carriedItems
end

-- Money rendering lives in Bridge.lua as `BBB:FormatMoneyIcons` — validated by
-- FormatMoney, icons this addon builds itself (never `GetCoinTextureString`, whose
-- zero-dropping is the D2b missing-copper bug), copper always rendered. This file
-- carried a deliberate second copy of that rule during parallel development, because
-- Tooltip.lua's was a file-local in a file this lane did not own; the hoist its
-- comment promised happened at integration, and the rule's full statement moved to
-- Bridge with it.

-- Is the player's bag line switched on? A plain boolean, and `false` for every way
-- the preference cannot be read.
--
-- The read goes through Bridge:ProfileTable for the reason Tooltip.lua's
-- `tooltipLineEnabled` states at length: `BBB.db.profile` is a read that can RAISE,
-- because AceDB layers the defaults over whatever the saved file holds and a
-- hand-edited or partially recovered `profile` scalar throws while the section is
-- being evaluated — one call before any value exists to type-check. ProfileTable
-- contains the section read and the `[name]` index; `.enabled` is one dereference
-- further in than any shared helper can reach, which is why the CALL is contained
-- rather than this function's first step.
--
-- Returns a BOOLEAN rather than the table, so a pcall that fails cannot hand the
-- caller a truthy error object (a chunk is free to `error({enabled = true})`).
local function bagLineEnabled(addon)
    local preference = addon.ProfileTable and addon:ProfileTable("bags")
    if not preference then return false end
    return preference.enabled and true or false
end

-- The rendered line, or nil when there is nothing this client may say.
--
-- TOTAL BY CONSTRUCTION. The container walk reads client APIs any addon in the chain
-- may have hooked, and this is called from frame scripts the client runs with errors
-- hidden by default — a raise there stops the bag window being decorated with no
-- error, no chat line and no way for the player to tell. The pcall is what makes the
-- public method safe to call from anywhere, tests included.
--
-- PUBLIC, and the only entry point this file publishes: the frame plumbing below is
-- file-local, so nothing outside can reach a figure except through the gates here.
function BBB:BagValueText()
    -- KILL SWITCH (Constants.lua). Read at CALL time, never captured at load, so a
    -- client that throws it stops drawing on the next refresh. It grants nothing —
    -- the walk below answers nil unless the desktop delivered this realm's prices
    -- under a window that is still open.
    --
    -- It also stands in front of every cross-file call this function makes, which is
    -- what lets the rest of them be read bare: the flag lives in Constants.lua, the
    -- first file in every TOC, so an addon whose Constants.lua did not load reads
    -- nil here and returns before anything else is asked for.
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    -- The player's own switch, resolved whole inside one containment. Every refusal
    -- it can make means one thing: the preference standing in front of this line is
    -- unreadable, so the line fails closed.
    local readable, enabled = pcall(bagLineEnabled, self)
    if not (readable and enabled) then return nil end
    -- NO OPEN SOURCE, NO LINE: the walk answers nil, and the silence is deliberate —
    -- `/bbb status` is the surface that explains a closed window, and a bag line
    -- saying so would be a second report of it drawn on every bag open.
    local ok, total, unpriced, carried = pcall(carriedValue, self)
    if not ok or type(total) ~= "number" or total ~= total then return nil end
    if type(unpriced) ~= "number" or type(carried) ~= "number" then return nil end
    -- Nothing carried, nothing to say: an empty bag has no figure and no count.
    if carried < 1 then return nil end
    -- A SOURCE IS OPEN AND IT PRICES NONE OF THIS (owner decision 2026-09-23, issue
    -- #360 item 2). The line used to vanish here exactly as it does with no window at
    -- all, so a player inside an open window saw no line and no reason. It names the
    -- count instead of a figure, under the line's usual label; a zero figure would be
    -- a claim about the market rather than about the bag.
    if unpriced >= carried then
        local none
        if carried == 1 then
            none = BBB.LocaleLabel("BAG_NONE_PRICED_ONE", "no price for this item")
        else
            none = BBB.FormatLabel("BAG_NONE_PRICED_MANY", "no prices for these %d items",
                carried)
        end
        return BBB.FormatLabel("BAG_TOTAL_LABEL", "BootyBay · bag value: %s", none)
    end
    -- The same callability posture carriedValue takes with GetPriceRow and
    -- FormatMoney: `FormatMoneyIcons` is a namespace field, this runs from frame
    -- scripts with errors hidden, and a clobbered field must cost the line, not
    -- raise silently mid-decorate.
    if type(self.FormatMoneyIcons) ~= "function" then return nil end
    local text = self:FormatMoneyIcons(total)
    if not text then return nil end
    local line = BBB.FormatLabel("BAG_TOTAL_LABEL", "BootyBay · bag value: %s", text)
    -- A complete subtotal needs no qualification. An incomplete one does: without
    -- this suffix, one priced item beside twenty absent ones reads as the value of
    -- the whole bag. The count discloses only aggregate local coverage — never names,
    -- item ids or market rows — and stays behind the same open-window walk above.
    if unpriced == 1 then
        line = line .. BBB.FormatLabel("BAG_UNPRICED_ONE", " (%d item unpriced)", unpriced)
    elseif unpriced > 1 then
        line = line .. BBB.FormatLabel("BAG_UNPRICED_MANY", " (%d items unpriced)", unpriced)
    end
    return line
end

-- ── The line itself ─────────────────────────────────────────────────────────

-- CreateFrame publishes a named frame as a global, which is the whole reason this
-- name matters: run.lua's cross-suite frame sweep tolerates exactly `^BootyBayBroker`
-- and `^AuctionFrame[A-Z]`, so a frame named anything else leaks into every later
-- test file under the shuffled order with nothing to catch it.
local FRAME_NAME = "BootyBayBrokerBagValue"

local line = nil     -- our frame, once built; nil while it has not been
local built = false  -- one build attempt per session, whatever its outcome
local refresh        -- forward declaration: the OnEvent script closes over it

-- How many pooled container frames a client can have, and the number to assume when
-- it does not publish its own count. The Classic clients ship `NUM_CONTAINER_FRAMES =
-- 13`; Retail's is `NUM_TOTAL_BAG_FRAMES + 1` (live `Mainline/ContainerFrame.lua`), 6
-- today, so the default over-covers there and a frame that does not exist is simply
-- skipped. The ceiling exists for the same reason the bag ceilings above do — the
-- global is writable by any addon in the chain, and this one bounds a loop.
local CONTAINER_FRAMES_DEFAULT = 13
local MAX_CONTAINER_FRAMES = 32

-- How often the fallback tick re-asks, on a client that publishes no C_Timer. Coarse
-- on purpose: its only job is retracting a line whose window has closed, and thirty
-- seconds of slack on a three-hour window is the cheapest form of that promise. It is
-- installed only while the line is SHOWN (see `retract`).
local FALLBACK_TICK_SECONDS = 30

-- The ONE retraction this surface keeps pending: `{ deadline = <epoch>, live = <bool> }`
-- while a callback is queued, nil once it has run. C_Timer.After cannot be cancelled,
-- so arming one per draw left a callback pending per bag change until the deadline —
-- on Retail's 24-hour TTL, for the whole session (measured: 200 bag events, 205
-- pending closures). A redraw against the same or a later deadline keeps the pending
-- one instead; a hide STANDS IT DOWN (`live = false`) rather than orphaning it, so the
-- callback that comes due walks no bags, and the next draw stands it back up.
local retraction = nil

-- The figure this surface last walked, and the instant it walked it: the client's
-- frame clock (`GetTime`, which does not move within one frame) and the server clock.
-- OpenAllBags shows five pooled frames in one frame and each OnShow walked every slot
-- (measured: 5 walks, 400 price reads for 80 slots); a show or hide in the SAME
-- instant, while the line is up, re-anchors the figure it already has. Anything that
-- can change the figure walks again: a bag event, `/bbb bags`, a retraction, a later
-- frame, a hide.
local lastDraw = nil

local function containerFrameCount()
    local published = tonumber(_G.NUM_CONTAINER_FRAMES)
    if not published or published ~= published or published < 1 then
        return CONTAINER_FRAMES_DEFAULT
    end
    published = math.floor(published)
    if published > MAX_CONTAINER_FRAMES then return MAX_CONTAINER_FRAMES end
    return published
end

local function isShown(frame)
    if type(frame) ~= "table" or type(frame.IsShown) ~= "function" then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and shown and true or false
end

-- Every frame this file will hook, in precedence order: retail's merged bag frame
-- first, then the pooled container frames by index.
local function anchorCandidates()
    local candidates = {}
    candidates[#candidates + 1] = _G.ContainerFrameCombinedBags
    for i = 1, containerFrameCount() do
        candidates[#candidates + 1] = _G["ContainerFrame" .. i]
    end
    return candidates
end

-- Where the line belongs, or nil when no bag window is on screen.
--
-- POOLED, NOT BAG-BOUND, and this is the correction that matters most in this file.
-- `ContainerFrame1` is NOT "the backpack" on the five Classic flavors: Classic
-- FrameXML allocates container frames from a pool — `ToggleBag(id)` →
-- `ContainerFrame_OpenBag(id)` → `ContainerFrame_GenerateFrame(ContainerFrame_GetOpenFrame(), …)`,
-- where `GetOpenFrame` answers the first frame that is not currently shown. The
-- frame→bag binding is ALLOCATION ORDER, not bag id. So a player who right-clicks
-- bag 4 alone puts that bag in frame 1, and a player who then closes their backpack
-- leaves frames 2..5 on screen with frame 1 hidden. Anchoring to frame 1 alone got
-- both cases wrong: the second one hid the line while four bag windows were still
-- open.
--
-- THE RULE: the merged frame when it exists AND is shown (retail's own bag window,
-- which supersedes the pool), else the LOWEST-INDEXED SHOWN container frame. Lowest
-- index is not arbitrary — Classic's `ContainerFrame_SetPosition` lays the cluster out
-- from index 1 at the bottom-right, so the lowest shown frame is the bottom of the
-- stack, which is where a line that hangs beneath the bags belongs.
--
-- Re-asked on every draw, because the answer changes while the player is logged in:
-- retail's merged bag is a setting they can flip without reloading, and the pool
-- reshuffles every time a bag is opened or closed. No shown frame — the ordinary
-- state of a player who simply has their bags closed — anchors nothing and draws
-- nothing.
local function bagAnchor()
    for _, frame in ipairs(anchorCandidates()) do
        if isShown(frame) then return frame end
    end
    return nil
end

-- Stop the fallback tick. Separate from `hideLine` because a draw that switches from
-- the tick to a real timer has to take it down too.
local function stopTick(frame)
    if type(frame) == "table" and type(frame.SetScript) == "function" then
        pcall(frame.SetScript, frame, "OnUpdate", nil)
    end
end

local function standDownRetraction()
    if retraction then retraction.live = false end
end

local function hideLine()
    -- Stand down the retraction still in flight. CORRECTNESS does not rest on this —
    -- a callback that ran anyway re-enters `refresh`, whose gates refuse and hide
    -- again — but with the bags still open past a lapsed window it would walk the
    -- slots just to refuse. Standing it down is what makes a queued callback free
    -- after ANY hide; `a_retraction_due_after_an_event_driven_hide_walks_no_bags` is
    -- red without it. The remembered figure goes with the line: a hide is the one
    -- state after which nothing may be re-anchored without a walk.
    standDownRetraction()
    lastDraw = nil
    if not line then return end
    stopTick(line)
    if type(line.Hide) == "function" then pcall(line.Hide, line) end
end

-- A bag event means the figure may have changed, so it always walks.
local function onBagEvent()
    if refresh then refresh(true) end
end

-- Build the line, once. Answers nil — permanently — on every client shape that
-- cannot carry it.
--
-- COOPERATE OR STAND DOWN, the same discipline AuctionTab.lua applies to its panel
-- and its indicator. The name is checked BEFORE the frame is created, so an addon
-- that already owns it keeps it; and again AFTER, because `CreateFrame` publishing
-- the global is the property being relied on rather than one this file gets to
-- assume. A frame we created but could not claim is hidden and dropped: a visible
-- orphan no handle can reach would be worse than no line.
local function buildLine()
    if type(_G.CreateFrame) ~= "function" then return nil end
    if _G[FRAME_NAME] ~= nil then return nil end
    local ok, frame = pcall(_G.CreateFrame, "Frame", FRAME_NAME, _G.UIParent)
    if not ok or type(frame) ~= "table" then return nil end
    if _G[FRAME_NAME] ~= frame then
        if type(frame.Hide) == "function" then pcall(frame.Hide, frame) end
        return nil
    end
    if type(frame.SetSize) == "function" then pcall(frame.SetSize, frame, 1, 1) end
    if type(frame.Hide) == "function" then pcall(frame.Hide, frame) end
    if type(frame.CreateFontString) == "function" then
        local okFs, fs = pcall(frame.CreateFontString, frame, nil, "ARTWORK", "GameFontNormalSmall")
        if okFs and type(fs) == "table" then
            if type(fs.SetPoint) == "function" then pcall(fs.SetPoint, fs, "CENTER", frame, "CENTER", 0, 0) end
            if type(fs.SetJustifyH) == "function" then pcall(fs.SetJustifyH, fs, "CENTER") end
            -- WRAPPING IS DECLARED OFF, and the honest reading is that it changes
            -- nothing today: this FontString has one CENTER anchor and no width, so
            -- the client sizes it to its content — it neither wraps nor truncates, it
            -- extends. The call is the standing DECLARATION that this row is one line,
            -- so the day somebody gives it a width (to bound a long translation, say)
            -- the string truncates rather than silently growing a second line into
            -- whatever sits under the player's bags. Feature-detected and pcall'd like
            -- every other client call here.
            if type(fs.SetWordWrap) == "function" then pcall(fs.SetWordWrap, fs, false) end
            frame.text = fs
        end
    end
    -- KEPT ON THE SCREEN BY THE CLIENT. The line is wider than the bag it hangs under
    -- (a money figure, and since #360 a count beside it), and every flavor's default
    -- bag cluster sits against the screen's right edge, so a line centred under the
    -- backpack ran off that edge. The client's own clamp is the robust fix rather than
    -- an offset worked out here: the client applies it whenever it lays the frame out,
    -- which is AFTER Blizzard has placed and scaled the bags — Retail shows a bag
    -- before UpdateContainerFrameAnchors moves it, so a position read in the OnShow
    -- hook can be stale. A line that fits stays centred; one that does not is moved
    -- the least distance that puts it back on screen. The clamp moves the FRAME, which
    -- is why `fitToText` sizes the frame to its text on every draw.
    if type(frame.SetClampedToScreen) == "function" then
        pcall(frame.SetClampedToScreen, frame, true)
    end
    -- BAG_UPDATE_DELAYED ON THE FRAME, never through AceEvent, and that is a
    -- correctness requirement rather than a style choice: AceEvent stores exactly one
    -- callback per (addon, event), and Inventory.lua already holds this one with a
    -- bare RegisterEvent. A second addon-level registration would REPLACE it — the
    -- inventory capture would silently stop on every flavor,
    -- or this line would, depending only on which Init ran last. A frame carries its
    -- own event registry, so the two subscriptions cannot collide.
    --
    -- The client delivers events to HIDDEN frames (unlike OnUpdate), which is what
    -- makes the cheap early-out in `refresh` the whole cost of a bag change made
    -- while the bag window is shut.
    if type(frame.RegisterEvent) == "function" then
        pcall(frame.RegisterEvent, frame, "BAG_UPDATE_DELAYED")
    end
    if type(frame.SetScript) == "function" then
        pcall(frame.SetScript, frame, "OnEvent", onBagEvent)
    end
    return frame
end

local function ensureLine()
    if built then return line end
    built = true
    line = buildLine()
    return line
end

-- One measurement of the line's text, or nil for anything that is not a usable size:
-- a missing method, a raise, NaN, an infinity or a non-positive answer.
local function textSize(fs, method)
    if type(fs) ~= "table" or type(fs[method]) ~= "function" then return nil end
    local ok, value = pcall(fs[method], fs)
    value = ok and tonumber(value) or nil
    if not value or value ~= value or value <= 0 or value == math.huge then return nil end
    return value
end

-- Room left around the text inside its frame, per side. Glyph ink can run a fraction
-- of a unit past the string's measured box, and the clamp stops the FRAME at the
-- screen's edge, so without it a clamped line could still lose that fraction.
local TEXT_PAD = 1

-- The line's frame, sized to its text, so the screen clamp (buildLine) moves the whole
-- line and not a 1x1 point in the middle of it. The text is centred on the frame, so it
-- sits inside the frame's box with TEXT_PAD to spare — which also hangs it just BELOW
-- the bag's bottom edge, where the 1x1 frame's centre put it straddling that edge. A
-- client that cannot measure keeps the 1x1 frame and the placement this line always
-- had.
local function fitToText(frame)
    if type(frame.SetSize) ~= "function" then return end
    local width = textSize(frame.text, "GetStringWidth")
    if not width then return end
    local height = textSize(frame.text, "GetStringHeight") or 1
    pcall(frame.SetSize, frame, width + 2 * TEXT_PAD, height + 2 * TEXT_PAD)
end

-- Under the bag window rather than inside it. Blizzard's own frames already own every
-- pixel of their art — the combined bag puts a money frame in its bottom-left, and the
-- Classic backpack its own — so a row placed INSIDE would sit on top of one of them on
-- some client. Anchoring beneath the frame avoids that collision.
--
-- WHAT IS NOT VERIFIED, stated plainly because the previous wording claimed it was:
-- this does NOT establish that the row hangs clear of everything. On every flavor's
-- DEFAULT UI the bag cluster sits at the bottom-right, immediately above the action
-- bars — Classic derives `CONTAINER_OFFSET_Y` from the visible bar count — so the band
-- two pixels below the bag frame is the band that holds the main menu bar, the bag bar
-- and the micro menu. The line inherits the container frame's strata rather than
-- setting its own, so on a default layout it would draw OVER that art: readable, and
-- sitting on the player's own bag buttons. No WoW client is reachable from CI or from
-- a development machine here, so this is an OWNER VISUAL VERIFICATION item on one
-- Classic and one Retail client, carried in the PR body. The remedies if it lands
-- badly are all one-liners (anchor BOTTOM→TOP above the frame, or move inside above
-- the money row); none is worth guessing at blind.
--
-- The HORIZONTAL half is settled: the frame is clamped to the screen (buildLine) and
-- sized to its text (fitToText), so a line wider than a bag at the screen's edge is
-- moved back on screen rather than cut off at it.
--
-- Re-parented on every draw because the anchor can change between draws (see
-- bagAnchor). Parenting is what makes the line vanish with the window it belongs to
-- even on a path that never dispatched OnHide.
local function place(frame, anchor)
    if type(frame.SetParent) == "function" then pcall(frame.SetParent, frame, anchor) end
    if type(frame.ClearAllPoints) == "function" then pcall(frame.ClearAllPoints, frame) end
    if type(frame.SetPoint) == "function" then
        pcall(frame.SetPoint, frame, "TOP", anchor, "BOTTOM", 0, -2)
    end
end

-- The fallback retraction, for a client that publishes no C_Timer: re-ask on a coarse
-- tick, and only while the line is up. An OnUpdate on a SHOWN frame is the one shape
-- that cannot become an idle ticker — the client stops dispatching it the moment the
-- frame is hidden, and `hideLine` takes the script off as well.
local function installTick(frame)
    if type(frame.SetScript) ~= "function" then return end
    local elapsed = 0
    pcall(frame.SetScript, frame, "OnUpdate", function(_, delta)
        elapsed = elapsed + (tonumber(delta) or 0)
        if elapsed < FALLBACK_TICK_SECONDS then return end
        elapsed = 0
        refresh(true)
    end)
end

-- Arm the withdrawal of the figure that was just drawn, at the deadline of the window
-- that authorized it.
--
-- THIS IS THE HALF A PER-DRAW GATE DOES NOT GIVE YOU. `BagValueText` refuses outside
-- the window, and every accessor under it refuses too — but refusing is only visible
-- when something asks, and the four things that ask here are all player actions. The
-- one event that ends a window is the clock reaching a number, and the client sends
-- nothing when it does.
--
-- The deadline comes from `BBB:PriceSurfaceExpiresAt()`, whose two halves route
-- through their own choke exactly as the figure does — so the schedule cannot outlive
-- either window by reading a stamp a choke point would have refused, and a surface that
-- somehow drew without an open window schedules nothing and falls to the tick. An
-- explicitly open-ended source is different: it has no retraction event, so this
-- surface must not replace the absent deadline with an idle fallback poll.
--
-- THE EARLIEST OPEN DEADLINE, and the reason is that this callback RECOMPUTES rather
-- than blanks. `refresh` below re-runs `BagValueText` and re-arms, so waking at the
-- first instant the drawable set can change (Bridge.PriceSurfaceExpiresAt) either
-- re-draws the same figure against the source that is still open — and schedules the
-- next wake-up — or hides. Waking LATE cannot be repaired the same way: a total whose
-- only open source has closed simply stays on screen until something else asks, which
-- is the "pixels outlive the read that authorized them" failure this machinery exists
-- to prevent. Measured before the correction: a scan-sourced total held for 12,800 s
-- past its source under a longer delivered window.
--
-- ONE pending callback, never a repeating ticker: nothing runs while nothing is drawn.
-- C_Timer.After cannot be cancelled, so the pending one (`retraction` above) is REUSED
-- by every redraw whose deadline is the same or later — it wakes first, and the redraw
-- it performs re-arms for whatever deadline then holds. Only an EARLIER deadline arms
-- a new callback, and the one it supersedes is stood down so it walks no bags.
local function armRetraction(frame)
    local deadline, openEnded
    if BBB.PriceSurfaceExpiresAt then
        deadline, openEnded = BBB:PriceSurfaceExpiresAt()
    end
    if openEnded then
        standDownRetraction()
        stopTick(frame)
        return
    end
    local now = BBB.ServerNow and BBB:ServerNow()
    -- Through the shared arm (Constants.lua's BBB.ClientAfter), which is this shape
    -- hoisted: it resolves C_Timer at call time, tests the namespace and the member,
    -- bounds the delay and pcalls the arm, and answers whether the client took it.
    -- The two tests that stay here are this surface's own and not the arm's — a
    -- deadline or a clock the accessors could not answer is not a delay at all, and
    -- a non-positive one means the window closed between the compute and this line,
    -- which the TICK picks up rather than a timer that would fire in the past.
    if type(deadline) == "number" and type(now) == "number" then
        local delay = deadline - now
        -- `delay ~= delay` is NaN, which passes both comparisons below on its own.
        if delay == delay and delay > 0 then
            stopTick(frame)
            if retraction and retraction.deadline <= deadline then
                retraction.live = true
                return
            end
            local mine = { deadline = deadline, live = true }
            if BBB.ClientAfter(delay, function()
                if retraction == mine then retraction = nil end
                if mine.live then refresh(true) end
            end) then
                standDownRetraction()
                retraction = mine
                return
            end
        end
    end
    standDownRetraction()
    installTick(frame)
end

-- The two clocks a remembered figure is stamped with, or nil when either cannot answer
-- (no reuse is then possible and every trigger walks, as it always did).
local function drawInstant()
    local frameTime = BBB.ClientCall(rawget(_G, "GetTime"))
    local serverNow = BBB.ServerNow and BBB:ServerNow() or nil
    if type(frameTime) ~= "number" or frameTime ~= frameTime
        or type(serverNow) ~= "number" then
        return nil
    end
    return frameTime, serverNow
end

-- The figure walked in THIS instant while the line is up, or nil.
local function reusableText(frame)
    if not lastDraw or not isShown(frame) then return nil end
    local frameTime, serverNow = drawInstant()
    if frameTime == nil or frameTime ~= lastDraw.frameTime
        or serverNow ~= lastDraw.serverNow then
        return nil
    end
    return lastDraw.text
end

-- Recompute and draw, or hide. The ONE render path: every trigger funnels through
-- here, so "the line is only ever what the accessors answered a moment ago" is a
-- property of one function rather than of every caller. `force` is every trigger
-- that can change the figure (a bag event, `/bbb bags`, a retraction, the fallback
-- tick); a bag window shown or hidden cannot, so within one instant it re-anchors
-- the figure already walked (see `lastDraw`).
--
-- `ensureLine` runs BEFORE the walk, not after it. On a client where the name is
-- squatted or CreateFontString is unavailable there is permanently nowhere to draw,
-- and computing a total for that client meant walking up to a few hundred slots and
-- throwing the answer away on every bag open and every bag change.
refresh = function(force)
    local anchor = bagAnchor()
    if not anchor then return hideLine() end
    local frame = ensureLine()
    if not (frame and frame.text) then return end
    local text = not force and reusableText(frame) or nil
    local walked = text == nil
    if walked then
        text = BBB:BagValueText()
        if not text then return hideLine() end
        local frameTime, serverNow = drawInstant()
        lastDraw = frameTime and { text = text, frameTime = frameTime, serverNow = serverNow }
            or nil
    end
    place(frame, anchor)
    if type(frame.text.SetText) == "function" then pcall(frame.text.SetText, frame.text, text) end
    fitToText(frame)
    if type(frame.Show) == "function" then pcall(frame.Show, frame) end
    if walked then armRetraction(frame) end
end

-- Redraw on demand, for a caller that just changed something this line depends on and
-- that the client will not tell us about — today that is `/bbb bags` (Core.lua), which
-- otherwise printed "bag value line off" over a line still on the screen.
--
-- IT MINTS NOTHING. Every path out of here runs `BagValueText`, so this is a trigger
-- rather than an accessor: it cannot produce a figure the gates would have refused,
-- which is why it is not a new route in the choke-point enumeration.
function BBB:RefreshBagValue()
    if refresh then refresh(true) end
end

-- Which hooks this session has landed, per frame and per script. HookScript CHAINS
-- rather than replaces, so a second pass over the same frame would run the refresh
-- twice per show; keyed by the frame itself so the guard survives the pool
-- reallocating ids. A script is recorded only once its hook is in place, so a
-- HookScript that raised is retried by the next sweep instead of being skipped for
-- the rest of the session (#360 item 4).
local hooked = {}

-- Forward-declared as LOCALS. `function onBagFrameShown()` would publish a global —
-- an addon namespace leak, and one run.lua's cross-suite sweep does not pattern-match.
local onBagFrameShown, onBagFrameHidden

local function hookAnchor(frame)
    if type(frame) ~= "table" or type(frame.HookScript) ~= "function" then return end
    local landed = hooked[frame]
    if not landed then
        landed = {}
        hooked[frame] = landed
    end
    if not landed.OnShow then
        landed.OnShow = pcall(frame.HookScript, frame, "OnShow", onBagFrameShown) or nil
    end
    if not landed.OnHide then
        landed.OnHide = pcall(frame.HookScript, frame, "OnHide", onBagFrameHidden) or nil
    end
end

local function hookBagFrames()
    for _, frame in ipairs(anchorCandidates()) do hookAnchor(frame) end
end

-- The bag window opened. This is where the frame is BUILT rather than at InitBags,
-- and the reason is the global CreateFrame publishes: a client that never opens its
-- bags — and every test file that never installs a bag window — should not carry a
-- named frame of ours at all.
onBagFrameShown = function()
    -- A SECOND CHANCE at the wiring, and it costs one idempotent sweep. Everything
    -- reachable from here exists because a hook fired, so a container frame that was
    -- not present at InitBags would otherwise stay unhooked for the session with no
    -- path back: the frame that carries BAG_UPDATE_DELAYED is itself built by these
    -- hooks, so the event cannot bootstrap the wiring either. FrameXML declares all of
    -- them before any addon loads, so this is a belt rather than a fix — but a
    -- structure with no second chance by construction is worth one line to remove.
    hookBagFrames()
    ensureLine()
    refresh()
end

onBagFrameHidden = function()
    -- Deliberately NOT ensureLine: a hide has nothing to draw, and building the frame
    -- here would publish the global on the one transition that cannot need it. It DOES
    -- still refresh, because a hidden frame 1 may leave a lower-indexed sibling on
    -- screen for the line to move to.
    if line then refresh() end
end

function BBB:InitBags()
    -- AceAddon calls OnInitialize once, but a disable/enable cycle can run the wiring
    -- again. The per-frame `hooked` guard above is what actually makes a second pass
    -- free; this flag keeps the whole function idempotent as well.
    if self._bagsInited then return end
    self._bagsInited = true
    -- Every candidate is hooked, not just the one this client will use: retail's
    -- player switches between the merged bag and the pool from the bag settings
    -- without reloading, and on the Classic flavors the pool means ANY of the frames
    -- can be the one a bag lands in. A frame that does not exist is skipped, which is
    -- what keeps this total on every flavor and silent where there is no bag window.
    hookBagFrames()
    -- Enabled mid-session with the bags already open: no OnShow is coming, and the
    -- player would see nothing until they closed and reopened them.
    if bagAnchor() then onBagFrameShown() end
end
