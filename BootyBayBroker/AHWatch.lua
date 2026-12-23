-- Watch (WoW Forever only): after the player's Start press it searches the items on their Watch
-- list one at a time and shows a listing at or under the max price. Buying is always the player's
-- own press. Watch never buys, posts, cancels or asks for more results, never saves or shares a
-- result, and yields to every other auction call.
local _, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────

BBB.AHW_ENABLED = BBB.AHW_ENABLED ~= false
BBB.AHW_MAX_LINES = BBB.AHW_MAX_LINES or 10
-- Seconds between searches at the full rate, and the rates, in searches a minute, that the back-off
-- steps through.
BBB.AHW_SPACING = BBB.AHW_SPACING or 3.0
BBB.AHW_RATES = BBB.AHW_RATES or { 20, 10 }
-- How long the client's gate must read open before a send.
BBB.AHW_GATE_OPEN_GAP = BBB.AHW_GATE_OPEN_GAP or 0.1
-- The trailing window both counts use, and how many messages the whole client (every addon) may
-- send in it before Watch holds back.
BBB.AHW_WINDOW = BBB.AHW_WINDOW or 60
BBB.AHW_CLIENT_SENT_CEILING = BBB.AHW_CLIENT_SENT_CEILING or 90
-- An unanswered search is passed over after the first; one the client neither queued nor sent
-- within the second was never sent.
BBB.AHW_ANSWER_TIMEOUT = BBB.AHW_ANSWER_TIMEOUT or 3
BBB.AHW_SENT_WAIT = BBB.AHW_SENT_WAIT or 0.5
-- Seconds between two reads of the hold conditions.
BBB.AHW_HOLD_READ_EVERY = BBB.AHW_HOLD_READ_EVERY or 0.1
-- After the response to our own search, how long a results event may still come before the answer
-- is read from the client's memory of the key.
BBB.AHW_RESULTS_GRACE = BBB.AHW_RESULTS_GRACE or 0.25
-- Seconds with no throttle sign that step the rate back up one level.
BBB.AHW_CLEAN_MINUTE = BBB.AHW_CLEAN_MINUTE or 60
-- This many refusals (a dropped message or a busy answer) within the window stop Watch.
BBB.AHW_REFUSAL_STOP = BBB.AHW_REFUSAL_STOP or 3
BBB.AHW_REFUSAL_WINDOW = BBB.AHW_REFUSAL_WINDOW or 300
-- A throttle sign this long after the slowest rate was reached stops Watch.
BBB.AHW_SLOWEST_GRACE = BBB.AHW_SLOWEST_GRACE or 120
-- Watch stops when the client's gate stays shut this long with nothing else holding it.
BBB.AHW_GATE_SHUT_STOP = BBB.AHW_GATE_SHUT_STOP or 60
-- Watch stops after this long with no mouse or character movement.
BBB.AHW_IDLE_STOP = BBB.AHW_IDLE_STOP or 300
-- Watch stops when a found listing is neither pressed nor dismissed for this long.
BBB.AHW_HIT_UNANSWERED_STOP = BBB.AHW_HIT_UNANSWERED_STOP or 60
-- The most one Start may last and send.
BBB.AHW_SESSION_SECONDS = BBB.AHW_SESSION_SECONDS or 1800
BBB.AHW_SESSION_SEARCHES = BBB.AHW_SESSION_SEARCHES or 1800
-- How long Watch waits after an auction call it did not send.
BBB.AHW_FOREIGN_HOLD = BBB.AHW_FOREIGN_HOLD or 10
-- This many searches in a row that the client never sent take a line out for the visit.
BBB.AHW_NEVER_SENT_SKIP = BBB.AHW_NEVER_SENT_SKIP or 3
-- This many presses of the auction bar key in a row with nothing to buy stop Watch.
BBB.AHW_DEAD_PRESS_STOP = BBB.AHW_DEAD_PRESS_STOP or 3
-- This many commodity purchases in one Start that fail with no error code stop Watch.
BBB.AHW_LOST_RACE_STOP = BBB.AHW_LOST_RACE_STOP or 3
-- Seconds a found listing stands before its press acts. A listing at or under the market value
-- divided by the second number counts as far below it.
BBB.AHW_DWELL = BBB.AHW_DWELL or 1.0
BBB.AHW_FAR_BELOW_DIVISOR = BBB.AHW_FAR_BELOW_DIVISOR or 3

local label = BBB.LocaleLabel

local RESPONSE_EVENT = "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED"
local NEW_RESULTS_EVENT = "AUCTION_HOUSE_NEW_RESULTS_RECEIVED"
-- Heard while the auction house is open, so the first Start of a visit counts the traffic before
-- it.
local SENT_EVENT = "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT"

local SESSION_EVENTS = {
    "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED",
    RESPONSE_EVENT, "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED",
    "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", NEW_RESULTS_EVENT, "AUCTION_HOUSE_SHOW_ERROR",
    "PLAYER_FLAGS_CHANGED", "GLOBAL_MOUSE_DOWN", "MODIFIER_STATE_CHANGED",
    "PLAYER_STARTED_MOVING", "PLAYER_STARTED_TURNING", "PLAYER_REGEN_DISABLED",
}
local STANDING_EVENTS = { "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED" }

-- Every auction call another addon or the player can make. A post-hook on each starts the foreign
-- hold; `W.issuing` marks our own.
local FOREIGN_CALLS = {
    "SendSearchQuery", "SendSellSearchQuery", "SendBrowseQuery",
    "RequestMoreItemSearchResults", "RequestMoreCommoditySearchResults",
    "RequestMoreBrowseResults", "RefreshItemSearchResults", "RefreshCommoditySearchResults",
    "SearchForItemKeys", "PlaceBid", "StartCommoditiesPurchase", "ConfirmCommoditiesPurchase",
    "PostItem", "PostCommodity", "ConfirmPostItem", "ConfirmPostCommodity", "CancelAuction",
    "QueryOwnedAuctions", "ReplicateItems", "SearchForFavorites", "QueryBids",
    "RequestOwnedAuctionBidderInfo", "CancelCommoditiesPurchase",
}

-- ── State, one table ────────────────────────────────────────────────────────

-- A fixed ring of numbers, so hearing a message allocates nothing.
local SENT_RING = math.max(128, math.floor(tonumber(BBB.AHW_CLIENT_SENT_CEILING) or 90))

-- Pacing lasts for the whole visit: a Stop and a new Start do not reset it.
local function newPace()
    return { ledger = {}, ring = {}, ringHead = 0, ringSize = 0, lastSendAt = nil,
        rateLevel = 1, lastSignAt = nil, lastRelaxAt = nil, slowestSince = nil }
end

local W = {
    pace = newPace(),
    session = nil,         -- the running record, or nil
    lastStop = nil,        -- { reason, at } for the pane, the strip and /bbb watch
    lastOut = nil,         -- the lines the last session lost, for /bbb watch
    sessionBarred = nil,   -- a stop word that holds Watch off until /reload
    visitMemory = {},      -- [listingKey] = "dismissed" | "ignored" | "alerted"
    visitFloor = {},       -- [line key] = the unit price an item with no max price was let go at
    frame = nil,           -- the driver and the event frame, one frame
    hooked = setmetatable({}, { __mode = "k" }),
    issuing = false,       -- true only around our own search call
    lastForeignAt = nil,
}

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

local function ask(self, name, a, b, c)
    local fn = self[name]
    if not callable(fn) then return nil end
    local ok, value, second, third = pcall(fn, self, a, b, c)
    if not ok then return nil end
    return value, second, third
end

-- Never subtract this from the confirm button's `GetTime` stamps: the client's precise clock is
-- another series.
local function clock()
    local precise = _G.GetTimePreciseSec
    if callable(precise) then
        local ok, value = pcall(precise)
        if ok and type(value) == "number" then return value end
    end
    local frame = _G.GetTime
    if callable(frame) then
        local ok, value = pcall(frame)
        if ok and type(value) == "number" then return value end
    end
    return 0
end

local function number(value, fallback)
    return tonumber(value) or fallback
end

local function productSafe(a, b)
    local ceiling = number(BBB.MAX_EXACT_PRODUCT, 2 ^ 53)
    local left, right = tonumber(a) or 0, tonumber(b) or 0
    if left < 0 or right < 0 then return false end
    if left == 0 or right == 0 then return true end
    return left <= ceiling / right
end

-- A gate that is absent or unreadable counts as open.
local function gateOpen()
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" or not callable(ns.IsThrottledMessageSystemReady) then
        return true
    end
    local ok, ready = pcall(ns.IsThrottledMessageSystemReady)
    if not ok then return true end
    return ready ~= false
end

-- Drops the stamps older than the trailing window and returns how many are left.
local function trailing(list, now)
    local edge = now - number(BBB.AHW_WINDOW, 60)
    while list[1] ~= nil and list[1] <= edge do table.remove(list, 1) end
    return #list
end

local function stampSent(pace, now)
    local head = pace.ringHead % SENT_RING + 1
    pace.ring[head] = now
    pace.ringHead = head
    if pace.ringSize < SENT_RING then pace.ringSize = pace.ringSize + 1 end
end

local function sentInWindow(pace, now)
    local edge = now - number(BBB.AHW_WINDOW, 60)
    local count, index = 0, pace.ringHead
    for _ = 1, pace.ringSize do
        local at = pace.ring[index]
        if at == nil or at <= edge then break end
        count = count + 1
        index = index > 1 and index - 1 or SENT_RING
    end
    return count
end

local function fullRate()
    return 60 / number(BBB.AHW_SPACING, 3.0)
end

local function rates()
    local list = BBB.AHW_RATES
    if type(list) ~= "table" or #list == 0 then return { fullRate() } end
    return list
end

local function refresh(self)
    ask(self, "ShoppingRefresh")
end

-- ── Sentences, one home each ────────────────────────────────────────────────

local STOP_TEXT = {
    player = function() return label("SHOP_WATCH_STOPPED_PLAYER", "You stopped Watch.") end,
    closed = function()
        return label("SHOP_WATCH_STOPPED_CLOSED", "The auction house closed.")
    end,
    combat = function()
        return label("SHOP_WATCH_STOPPED_COMBAT", "You entered combat.")
    end,
    buy_off = function()
        return label("SHOP_WATCH_STOPPED_BUY_OFF", "Buying is paused.")
    end,
    kill = function()
        return label("SHOP_WATCH_STOPPED_KILL", "Auction-house actions are switched off.")
    end,
    afk = function()
        return label("SHOP_WATCH_STOPPED_AFK", "The game marked you away.")
    end,
    idle = function()
        return label("SHOP_WATCH_STOPPED_IDLE",
            "No mouse or character movement for 5 minutes.")
    end,
    unanswered = function()
        return label("SHOP_WATCH_STOPPED_UNANSWERED",
            "You did not buy or skip a found listing for a minute.")
    end,
    time = function()
        return label("SHOP_WATCH_STOPPED_TIME", "It reached its 30-minute limit.")
    end,
    searches = function()
        return label("SHOP_WATCH_STOPPED_SEARCHES", "It reached its limit of 1,800 searches.")
    end,
    refusals = function()
        return label("SHOP_WATCH_STOPPED_REFUSALS",
            "The auction house refused its searches three times in 5 minutes.")
    end,
    slow = function()
        return label("SHOP_WATCH_STOPPED_SLOW", "The auction house kept slowing it down.")
    end,
    gate = function()
        return label("SHOP_WATCH_STOPPED_GATE",
            "The auction house took no search for a minute: close and reopen it.")
    end,
    key = function()
        return label("SHOP_WATCH_STOPPED_KEY", "The buy key was pressed with nothing to buy.")
    end,
    refused_buy = function()
        return label("SHOP_WATCH_STOPPED_REFUSED_BUY", "The auction house refused a purchase.")
    end,
    refused_press = function()
        return label("SHOP_TRY_REFUSED", "The game refused Buy next on this visit; buy in the"
            .. " auction house's own window.")
    end,
    nothing = function()
        return label("SHOP_WATCH_STOPPED_NOTHING", "Nothing is left to buy.")
    end,
    not_sent = function()
        return label("SHOP_WATCH_STOPPED_NOT_SENT", "The game did not send its searches.")
    end,
    error = function()
        return label("SHOP_WATCH_STOPPED_ERROR", "The addon hit an error.")
    end,
    pane = function()
        return label("SHOP_DEALS_STOPPED_PANE", "Deals runs only inside the auction house's window.")
    end,
}
BBB.AHW_STOP_WORDS = {}
for word in pairs(STOP_TEXT) do BBB.AHW_STOP_WORDS[#BBB.AHW_STOP_WORDS + 1] = word end
table.sort(BBB.AHW_STOP_WORDS)

local HOLD_TEXT = {
    hidden = function()
        return label("SHOP_WATCH_HELD_HIDDEN", "Watch waits while its tab is out of sight.")
    end,
    selected = function()
        return label("SHOP_WATCH_HELD_SELECTED", "Watch waits while an item is selected.")
    end,
    press = function()
        return label("SHOP_WATCH_HELD_PRESS",
            "Watch waits while a Post, Buy next or Cancel next is ready.")
    end,
    shopping = function()
        return label("SHOP_WATCH_HELD_SHOPPING", "Watch waits while an item is selected in Shopping.")
    end,
    typing = function() return label("SHOP_WATCH_HELD_TYPING", "Watch waits while you type.") end,
    ours = function()
        return label("SHOP_WATCH_HELD_OURS", "Watch waits for another search of yours to finish.")
    end,
    buy = function()
        return label("SHOP_WATCH_HELD_BUY", "Watch waits until your purchase is settled.")
    end,
    post = function()
        return label("SHOP_WATCH_HELD_POST", "Watch waits while a post or a cancel is under way.")
    end,
    page = function()
        return label("SHOP_WATCH_HELD_PAGE",
            "Watch waits until it can see the auction house's browse page.")
    end,
    scan = function()
        return label("SHOP_WATCH_HELD_SCAN", "Watch waits while the scan reads the auction house.")
    end,
    owned = function()
        return label("SHOP_WATCH_HELD_OWNED", "Watch waits while your own auctions are read.")
    end,
    foreign = function()
        return label("SHOP_WATCH_HELD_FOREIGN",
            "Watch waits a few seconds after you or an addon uses the auction house.")
    end,
    gate = function()
        return label("SHOP_WATCH_GATE", "Waiting for the auction house.")
    end,
}
-- In the order `holdReason` asks them.
BBB.AHW_HOLD_WORDS = { "hidden", "selected", "press", "shopping", "typing", "ours", "buy",
    "post", "page", "scan", "owned", "foreign" }

local REFUSAL_TEXT = {
    barred = function()
        return label("SHOP_WATCH_BARRED",
            "Watch stays off until you type /reload or log in again.")
    end,
    ah_closed = function()
        return label("SHOP_WATCH_NEEDS_HOUSE", "Open the auction house to start Watch.")
    end,
    none_marked = function()
        return label("SHOP_WATCH_NONE_MARKED", "Add an item above to start Watch.")
    end,
    run_running = function()
        return label("SHOP_WATCH_AFTER_RUN",
            "Watch can start once Run the list on the Shopping tab ends.")
    end,
    needs_typed = function()
        return label("SHOP_WATCH_MARK_NEEDS_TYPED", "Type your own max price to watch this item.")
    end,
    done = function()
        return label("SHOP_WATCH_MARK_DONE",
            "Nothing left to buy: raise its quantity or press Reset bought.")
    end,
    ambiguous = function()
        return label("SHOP_WATCH_MARK_AMBIGUOUS", "Pets cannot be watched because Watch cannot"
            .. " tell them apart.")
    end,
    needs_version = function()
        return label("SHOP_WATCH_MARK_NEEDS_VARIANT", "Remove it and add a variant.")
    end,
    version_unknown = function()
        return label("SHOP_WATCH_VARIANT_UNKNOWN", "This addon does not know that variant.")
    end,
    phrase_needs_cap = function()
        return label("SHOP_WATCH_PHRASE_NEEDS_CAP", "Type a max price to watch it.")
    end,
    pane = function()
        return label("SHOP_WATCH_PHRASE_PANE", "Watch looks for it only inside the auction house's own window.")
    end,
    versions_many = function()
        return label("SHOP_WATCH_VARIANTS_MANY", "That link names more than one variant.")
    end,
    full = function()
        return label("SHOP_WATCH_MARK_FULL",
            "Watch takes at most 10 items. Remove one to add another.")
    end,
    fixed = function()
        return label("SHOP_WATCH_MARK_FIXED", "Stop Watch to change its list.")
    end,
    duplicate = function()
        return label("SHOP_WATCH_MARK_DUPLICATE",
            "This item is on the list twice; only the first is watched.")
    end,
    changed = function()
        return label("SHOP_WATCH_LINE_CHANGED", "You changed this item, so Watch stopped watching it.")
    end,
    unconfirmed = function()
        return label("SHOP_WATCH_LINE_UNCONFIRMED",
            "Watch skips this item until your last purchase of it is confirmed.")
    end,
    none_ticked = function()
        return label("SHOP_DEALS_NONE_TICKED", "Tick a category to start.")
    end,
    unreadable = function()
        return label("SHOP_DEALS_UNREADABLE",
            "Your Watch settings could not be read. Type /reload, then try again.")
    end,
}

local OUT_TEXT = {
    changed = function(name)
        return BBB.FormatLabel("CMD_WATCH_OUT_CHANGED", "No longer watched: %s. You changed it.",
            name)
    end,
    not_sent = function(name)
        return BBB.FormatLabel("CMD_WATCH_OUT_NOT_SENT",
            "No longer watched: %s. The game did not send its searches three times in a row.", name)
    end,
    ambiguous = function(name)
        return BBB.FormatLabel("CMD_WATCH_OUT_AMBIGUOUS",
            "No longer watched: %s. The search cannot tell its variants apart.", name)
    end,
    version_unknown = function(name)
        return BBB.FormatLabel("CMD_WATCH_OUT_VARIANT_UNKNOWN",
            "No longer watched: %s. The game cannot search for that variant.", name)
    end,
}

local function itemName(self, itemId, suffix)
    if suffix ~= nil then
        local full = ask(self, "ItemVersionName", itemId, suffix)
        if type(full) == "string" and full ~= "" then return full end
    end
    local name = ask(self, "AHSearchItemName", itemId)
    if type(name) == "string" and name ~= "" then return name end
    return "#" .. tostring(itemId)
end

-- The name of a line, a phrase in its quotes.
local function lineName(self, line)
    if line.phrase ~= nil then return ('"%s"'):format(tostring(line.phrase)) end
    return itemName(self, line.itemId, line.suffix)
end

-- ── Lines ───────────────────────────────────────────────────────────────────

-- The reader a phrase on the list needs (AHWatchDeals.lua), lent to the list's own session: nil where the
-- house's own browse cannot be asked here.
local function phraseMode(self)
    local modes = BBB._watchModes
    local mode = type(modes) == "table" and modes.phrases or nil
    if type(mode) ~= "table" or ask(self, "WatchDealsOffered") ~= true then return nil end
    return mode
end

-- What makes two lines one: the item alone for a line that names no variant, else the item
-- and its suffix. A saved phrase is its own.
local function identity(line)
    if line.phrase ~= nil then return "p:" .. string.lower(tostring(line.phrase)) end
    if line.suffix == nil then return line.itemId end
    return tostring(line.itemId) .. ":" .. tostring(line.suffix)
end

-- Why the house cannot be searched for this item, or nil. Gear the addon knows is decided before
-- any house read, because the key info of an id-only key nobody listed may never arrive. `known`
-- reads only what the client has already answered, for a repaint.
local function addressWord(self, itemId, suffix, known)
    local okId, addressable = pcall(self.AHSearchIdentityRefusal, self,
        { itemId = itemId, houseSuffix = suffix })
    if not okId or addressable ~= true then return "ambiguous" end
    local kind = ask(self, "ItemVersionKind", itemId)
    if suffix == nil and (kind == "versions" or kind == "plain") then return "needs_version" end
    if suffix == 0 and kind == "versions" then return "needs_version" end
    if suffix ~= nil and suffix > 0 and ask(self, "ItemSuffixBonus", itemId, suffix) == nil then
        return "version_unknown"
    end
    local verdict, reason = ask(self, "AHSearchKeyVerdict", itemId, suffix, known)
    if verdict == "refuse" and reason == "item_key_ambiguous" then return "ambiguous" end
    return nil
end

-- Returns the word (nil when the line is watched) and whether a Start still takes the line. A max
-- price is the player's own or absent; a line without one is watched at any price.
local function lineVerdict(self, line)
    if type(line) ~= "table" then return "changed", false end
    if tonumber(line.capCopper) ~= nil and line.capBasis ~= "manual" then
        return "needs_typed", false
    end
    if (tonumber(line.remaining) or 0) <= 0 then return "done", false end
    -- A phrase finds many items: without a max price every one of them would be a hit.
    if line.phrase ~= nil then
        if tonumber(line.capCopper) == nil then return "phrase_needs_cap", false end
        if phraseMode(self) == nil then return "pane", false end
        return nil, true
    end
    if line.itemId == nil then return "version_unknown", false end
    -- Asked on every repaint, so it reads only known keys. An unknown one is read in Watch's own
    -- send slot.
    local word = addressWord(self, line.itemId, line.suffix, true)
    if word ~= nil then return word, false end
    if ask(self, "AHBuyRenderState", line.key) == "unconfirmed" then return "unconfirmed", true end
    return nil, true
end

-- Before a Start, each line carries what is typed in its editor, as Start would save it.
local function watchLines(self)
    local list = ask(self, "ShoppingLocalWatchList")
    if type(list) ~= "table" or type(list.lines) ~= "table" then return {} end
    local drafts = W.session == nil and ask(self, "ShoppingDraftFigures") or nil
    for _, line in ipairs(type(drafts) == "table" and list.lines or {}) do
        local draft = drafts[line.key]
        if type(draft) == "table" and draft.capCopper ~= nil then
            line.capCopper, line.capBasis = draft.capCopper or nil, "manual"
        end
        if type(draft) == "table" and draft.qty ~= nil then
            line.qty = draft.qty
            line.remaining = math.max(0, draft.qty - (tonumber(line.bought) or 0))
        end
    end
    return list.lines
end

-- Units of the purchases still unconfirmed, by line. Each may have gone through, so it counts in
-- full.
local function pendingUnits(self)
    local out = {}
    local rows = ask(self, "AHBuyPending", { market = true })
    for _, held in ipairs(type(rows) == "table" and rows or {}) do
        if type(held) == "table" and type(held.taskUid) == "string" then
            out[held.taskUid] = (out[held.taskUid] or 0) + math.max(0, tonumber(held.count) or 0)
        end
    end
    return out
end

-- Returns the lines, the spend bound, whether the bound overflowed, the units each line may still
-- buy, and how many lines have no max price (the bound leaves those out).
local function eligibleLines(self)
    local lines, spend, overflow, wanted, open = {}, 0, false, {}, 0
    local pending = pendingUnits(self)
    local seen = {}
    for _, line in ipairs(watchLines(self)) do
        local word, markable = lineVerdict(self, line)
        local id = identity(line)
        local first = not seen[id]
        seen[id] = true
        if first and markable and (word == nil or word == "unconfirmed") then
            lines[#lines + 1] = line
            local cap = tonumber(line.capCopper)
            local left = math.max(0, (tonumber(line.remaining) or 0) - (pending[line.key] or 0))
            wanted[line.key] = left
            -- A phrase is never bought out, so no bound over it would hold.
            if cap == nil or line.phrase ~= nil then
                open = open + 1
            elseif not productSafe(cap, left) then
                overflow = true
            else
                spend = spend + cap * left
                if spend > number(BBB.MAX_EXACT_PRODUCT, 2 ^ 53) then overflow = true end
            end
        end
    end
    return lines, spend, overflow, wanted, open
end

local function forever(self)
    return ask(self, "GetGameVersion") == "forever"
end

-- Nil means Watch's own list. `AHWatchDeals.lua` registers Deals in `BBB._watchModes`.
local function modeOf(self)
    if ask(self, "WatchMode") ~= "deals" then return nil end
    local modes = BBB._watchModes
    local mode = type(modes) == "table" and modes.deals or nil
    if type(mode) ~= "table" then return nil end
    return mode
end

-- Returns the refusal word, or nil and what the start needs: the lines, or the mode's own plan.
local function startChecks(self, mode)
    if BBB.AHW_ENABLED == false or not forever(self) then return "adapter_disabled" end
    if W.sessionBarred ~= nil then return "barred" end
    if W.session ~= nil then return "running" end
    local run = ask(self, "ShoppingRunState")
    if type(run) == "table" and run.running == true then return "run_running" end
    if ask(self, "ActionFamilyEnabled", "buy") ~= true or BBB.AH_COORDINATOR_ENABLED ~= true
        or BBB.AH_SEARCH_ENABLED ~= true then
        return "adapter_disabled"
    end
    -- Does not ask for a buy mechanism: Watch only searches, and on a client that has not yet taken
    -- Buy next a found listing offers the same try as the item's pane.
    local ready, why = ask(self, "AHReady", "buy", true)
    if ready ~= true then return why or "adapter_disabled" end
    if mode ~= nil then
        local okMode, word, plan = pcall(mode.startChecks, self)
        if not okMode then return "client_error" end
        if word ~= nil then return word end
        return nil, plan
    end
    if #watchLines(self) > number(BBB.AHW_MAX_LINES, 10) then return "full" end
    local lines, spend, overflow, wanted = eligibleLines(self)
    if #lines == 0 then return "none_marked" end
    if overflow then return "client_error" end
    return nil, lines, spend, wanted
end

-- ── The session ─────────────────────────────────────────────────────────────

local stop, onAnswer

local function liveCount(s)
    local live = 0
    for _, line in ipairs(s.lines) do
        if line.out == nil and line.committed < line.wanted then live = live + 1 end
    end
    return live
end

-- A line leaves the session for the visit.
local function leave(line, why)
    if line.out ~= nil then return end
    line.out, line.status = why, why
end

-- A sign that the house is throttling us. Taken only when exactly one message was sent since our
-- call; with more, it may be another sender's.
local function sign(s, kind, record, now)
    if type(record) ~= "table" or record.cycleSent ~= 1 or record.signed then return false end
    record.signed = true
    local pace, levels = W.pace, #rates()
    if pace.rateLevel >= levels and pace.slowestSince ~= nil
        and now - pace.slowestSince >= number(BBB.AHW_SLOWEST_GRACE, 120) then
        s.slowStop = true
    end
    pace.rateLevel = math.min(levels, pace.rateLevel + 1)
    pace.lastSignAt = now
    s.stats.signs = s.stats.signs + 1
    if kind == "dropped" or kind == "busy" then s.refusalStamps[#s.refusalStamps + 1] = now end
    if pace.rateLevel >= levels and pace.slowestSince == nil then pace.slowestSince = now end
    return true
end

local function relax(pace, now)
    if pace.rateLevel <= 1 or pace.lastSignAt == nil then return end
    local since = math.max(pace.lastSignAt, pace.lastRelaxAt or pace.lastSignAt)
    if now - since >= number(BBB.AHW_CLEAN_MINUTE, 60) then
        pace.rateLevel = pace.rateLevel - 1
        pace.lastRelaxAt = now
        pace.slowestSince = nil
    end
end

local function spacingFor(pace)
    local list = rates()
    return 60 / (tonumber(list[pace.rateLevel]) or tonumber(list[#list]) or fullRate())
end

local function due(s, now)
    if s.gateOpenSince == nil or now - s.gateOpenSince < number(BBB.AHW_GATE_OPEN_GAP, 0.1) then
        return false
    end
    local pace = W.pace
    -- A message passed over unanswered is still in flight until its answer comes or the
    -- coordinator's own timeout passes; then it counts as a throttle sign.
    local late = pace.late
    if late ~= nil then
        if now - late.at < number(BBB.AHC_RESPONSE_TIMEOUT, 8) then return false end
        pace.late = nil
        sign(s, "slow", late.record, now)
    end
    local rate = tonumber(rates()[pace.rateLevel]) or fullRate()
    if pace.lastSendAt ~= nil and now - pace.lastSendAt < 60 / rate then return false end
    if trailing(pace.ledger, now) >= rate then return false end
    if sentInWindow(pace, now) >= number(BBB.AHW_CLIENT_SENT_CEILING, 90) then return false end
    return true
end

local function stamp(at)
    W.pace.lastSendAt = at
end

local function bookSent(s, now)
    s.searches = s.searches + 1
    s.stats.sent = s.stats.sent + 1
    local ledger = W.pace.ledger
    ledger[#ledger + 1] = now
    if s.firstSendAt == nil then s.firstSendAt = now end
    s.lastIssuedAt = now
end

-- A message that is no search (a key read, an item-data ask) counts against the limits but not
-- toward the measured pace.
local function bookMessage(s, stat, now)
    s.searches = s.searches + 1
    s.stats[stat] = s.stats[stat] + 1
    local ledger = W.pace.ledger
    ledger[#ledger + 1] = now
end

-- The client's gate is shut for a message's whole round trip, and a money press needs it open at
-- the click, so Watch waits while one is on offer. An unreadable answer waits too.
local PRESS_FAMILIES = { buy = true, post = true, cancel = true }

local function pressOnOffer()
    local shell = BBB.UI
    local read = type(shell) == "table" and shell.ConfirmPressOnOffer or nil
    if not callable(read) then return false end
    local ok, offered = pcall(read, PRESS_FAMILIES)
    return not ok or offered == true
end

-- A lane this client did not load holds nothing; one that cannot be read holds Watch.
local function laneState(self, name)
    local fn = self[name]
    if not callable(fn) then return false, nil end
    local ok, state = pcall(fn, self)
    if not ok then return true, nil end
    return false, state
end

-- The client's listing pages, except browse, act on any search's results while shown; a nil mode
-- means another tab hid them. A secret mode raises in a comparison, so `issecretvalue` is asked
-- first. Whatever cannot be read holds Watch.
local function displayModeHeld()
    local frame, modes = _G.AuctionHouseFrame, _G.AuctionHouseFrameDisplayMode
    if type(frame) ~= "table" or type(modes) ~= "table" or modes.Buy == nil
        or not callable(frame.GetDisplayMode) then
        return true
    end
    local ok, mode = pcall(frame.GetDisplayMode, frame)
    if not ok then return true end
    local isSecret = rawget(_G, "issecretvalue")
    if callable(isSecret) then
        local okSecret, secret = pcall(isSecret, mode)
        if not okSecret or secret then return true end
    end
    return mode ~= nil and mode ~= modes.Buy
end

-- The first reason that applies wins, so the order of these checks decides which word the player
-- sees.
local function holdReason(self, now)
    local fn = self.ShoppingWatchView
    if not callable(fn) then return "hidden" end
    local okView, view = pcall(fn, self)
    if not okView or type(view) ~= "table" or view.shown ~= true then return "hidden" end
    if view.selected ~= nil then return "selected" end
    if pressOnOffer() then return "press" end
    -- The player's own selection on a visible Shopping list.
    if view.shoppingSelected == true then return "shopping" end
    if view.typing == true then return "typing" end
    if view.running == true then return "ours" end
    -- The Scan tab's page-by-page read.
    local broken, state = laneState(self, "BrowseWalkState")
    if broken or (type(state) == "table" and (state.phase == "asked" or state.phase == "reading")) then
        return "scan"
    end
    broken, state = laneState(self, "AHActiveRequest")
    if broken or state ~= nil then return "ours" end
    broken, state = laneState(self, "AHCoordinatorState")
    if broken or (type(state) == "table" and (state.gateWaiting or state.gateParked)) then
        return "ours"
    end
    broken, state = laneState(self, "AHSearchState")
    if broken or (type(state) == "table" and state.active == true) then return "ours" end
    broken, state = laneState(self, "AHBuyState")
    if broken or (type(state) == "table" and (state.observing == true or state.purchase ~= nil)) then
        return "buy"
    end
    broken, state = laneState(self, "AHPostQueueState")
    if broken or (type(state) == "table" and (state.observing == true or state.building == true
        or (tonumber(state.pricing) or 0) > 0)) then
        return "post"
    end
    broken, state = laneState(self, "AHCancelScanState")
    if broken or (type(state) == "table" and (state.running == true or state.pending == true
        or state.searchWait ~= nil)) then
        return "post"
    end
    if displayModeHeld() then return "page" end
    broken, state = laneState(self, "ReplicateScanState")
    if broken or state ~= nil then return "scan" end
    broken, state = laneState(self, "OwnedAuctionsState")
    if broken or (type(state) == "table" and (state.outstanding or state.parked or state.deferred
        or state.settling or state.confirming)) then
        return "owned"
    end
    if W.lastForeignAt ~= nil and now - W.lastForeignAt < number(BBB.AHW_FOREIGN_HOLD, 10) then
        return "foreign"
    end
    return nil
end

-- These stops read other modules, so they are asked on the hold cadence and not every frame.
local function slowStopWord(self, s)
    local ready, why = ask(self, "AHReady", "buy", true)
    if ready ~= true then
        if why == "ah_closed" then return "closed" end
        if why == "combat" then return "combat" end
        if ask(self, "ActionFamilyReleaseOff", "buy") == true then return "buy_off" end
        return "kill"
    end
    if s.mode ~= nil then
        local ok, word = pcall(s.mode.stopWord, self, s)
        if not ok then return "error" end
        if word ~= nil then return word end
    end
    local state = ask(self, "AHCoordinatorState")
    if type(state) == "table" and s.epoch ~= nil and state.epoch ~= s.epoch then return "closed" end
    return nil
end

-- Runs every frame, so it reads plain values only.
local function stopCheck(self, s, now)
    if BBB.AHW_ENABLED == false or BBB.AH_COORDINATOR_ENABLED ~= true
        or BBB.AH_SEARCH_ENABLED ~= true or BBB.ACTION_ADAPTERS_ENABLED ~= true
        or (s.mode ~= nil and BBB.AHW_DEALS_ENABLED == false) then
        return stop(self, "kill")
    end
    local away = _G.UnitIsAFK
    if callable(away) then
        -- The flag can be secret (chat-messaging lockdown) and would raise in a comparison; it then
        -- reads as not away.
        local ok, flagged = pcall(away, "player")
        if ok and BBB.PlainValue(flagged) == true then return stop(self, "afk") end
    end
    if now - s.lastInputAt >= number(BBB.AHW_IDLE_STOP, 300) then return stop(self, "idle") end
    if now - s.startedAt >= number(BBB.AHW_SESSION_SECONDS, 1800) then return stop(self, "time") end
    if s.searches >= number(BBB.AHW_SESSION_SEARCHES, 1800) then return stop(self, "searches") end
    local stamps, edge = s.refusalStamps, now - number(BBB.AHW_REFUSAL_WINDOW, 300)
    while stamps[1] ~= nil and stamps[1] <= edge do table.remove(stamps, 1) end
    if #stamps >= number(BBB.AHW_REFUSAL_STOP, 3) then return stop(self, "refusals") end
    if s.slowStop then return stop(self, "slow") end
    if s.gateFreeSince ~= nil and now - s.gateFreeSince >= number(BBB.AHW_GATE_SHUT_STOP, 60) then
        return stop(self, "gate")
    end
    return false
end

-- A record of a mode's own, or of a phrase's, hears how it ended, whatever ended it.
local function settleMode(self, s, record, ok, result, reason, now)
    local mode = s.mode or s.phrases
    if record.deals and mode ~= nil and W.session == s then
        return mode.answer(self, s, record, ok, result, reason, now)
    end
end

-- Closes a pending record once: on an answer, the timeout, or a refusal after the call went out.
local function close(self, s, record, ok, result, reason, now)
    if s.pending ~= record then return end
    s.pending = nil
    local stats, line = s.stats, record.line
    local millis = math.floor((now - record.issuedAt) * 1000 + 0.5)
    if millis > stats.slowestMillis then stats.slowestMillis = millis end
    if reason == "timeout" then
        stats.passedOver = stats.passedOver + 1
        if record.responseAt ~= nil then
            stats.passedOverAfterResponse = stats.passedOverAfterResponse + 1
        else
            sign(s, "slow", record, now)
        end
        return settleMode(self, s, record, false, nil, reason, now)
    end
    if not ok and ask(self, "AHSearchPreempted", reason) == true then
        return settleMode(self, s, record, false, nil, reason, now)
    end
    if not ok and reason == "adapter_disabled" then return stop(self, "kill") end
    if not ok and record.deals then return settleMode(self, s, record, false, nil, reason, now) end
    if not ok and reason == "item_key_ambiguous" then return leave(line, "ambiguous") end
    -- The coordinator ended it without an answer (the visit closed, combat, or our own cancel).
    if not ok then
        for _, word in ipairs(BBB.AHC_CANCEL_REASONS or {}) do
            if word == reason then return end
        end
    end
    stats.answered = stats.answered + 1
    if ok and type(result) == "table" then
        stats.versionDropped = stats.versionDropped + (tonumber(result.versionDropped) or 0)
        stats.versionUnread = stats.versionUnread + (tonumber(result.versionUnread) or 0)
    end
    if record.via == "new_results" then
        stats.byNewResults = stats.byNewResults + 1
    elseif record.via == "response" then
        stats.byResponse = stats.byResponse + 1
    else
        stats.byResults = stats.byResults + 1
    end
    if ok and type(result) == "table" then
        return onAnswer(self, s, record, result, now)
    end
    return settleMode(self, s, record, false, nil, reason, now)
end

-- The client never sent this search, so it is no throttle sign.
local function neverSent(self, s, record)
    if s.pending ~= record then return end
    s.pending = nil
    s.stats.neverSent = s.stats.neverSent + 1
    local line = record.line
    line.neverSent = line.neverSent + 1
    if line.neverSent >= number(BBB.AHW_NEVER_SENT_SKIP, 3) then leave(line, "not_sent") end
    if record.requestId ~= nil then pcall(self.AHCancel, self, record.requestId, "cancelled") end
end

local function watchPending(self, s, now)
    local record = s.pending
    if not record.sentSeen then
        if not record.queued and now - record.issuedAt >= number(BBB.AHW_SENT_WAIT, 0.5) then
            return neverSent(self, s, record)
        end
        if record.queued and ((record.gateShutSeen and s.gateShutSince == nil)
            or now - record.issuedAt >= number(BBB.AHW_ANSWER_TIMEOUT, 3)) then
            return neverSent(self, s, record)
        end
    end
    if record.responseAt ~= nil and not record.memoryAsked and record.requestId ~= nil
        and not record.browse
        and now - record.responseAt >= number(BBB.AHW_RESULTS_GRACE, 0.25) then
        record.memoryAsked, record.via = true, "response"
        local taken = ask(self, "AHRequestAnswered", record.requestId, RESPONSE_EVENT, nil)
        if s.pending ~= record then return end
        if taken ~= true then record.via = nil end
    end
    if now - record.issuedAt >= number(BBB.AHW_ANSWER_TIMEOUT, 3) then
        if record.sentSeen and record.responseAt == nil then
            W.pace.late = { at = record.issuedAt, record = record }
        end
        close(self, s, record, false, nil, "timeout", now)
        if record.requestId ~= nil then pcall(self.AHCancel, self, record.requestId, "timeout") end
    end
end

-- A token that is no longer pending belongs to a late answer, which is ignored. `issued` false
-- means a refusal before the client call: nothing was sent.
local function onDone(self, token, ok, result, reason, issued)
    local s = W.session
    if s == nil then return end
    local record = s.pending
    if record == nil or record.token ~= token then return end
    record.issued = issued == true
    if issued ~= true then
        s.pending = nil
        record.refused = reason or "client_error"
        if reason == "adapter_disabled" then return stop(self, "kill") end
        if record.deals then return settleMode(self, s, record, false, nil, record.refused, clock()) end
        if reason == "item_key_ambiguous" then
            leave(record.line, "ambiguous")
        elseif reason == "search_shape_unverified" and record.line.suffix ~= nil then
            -- The game cannot make this variant's key. Trying again would take a send slot from the
            -- other lines every round.
            leave(record.line, "version_unknown")
        elseif reason == "item_info_unavailable" then
            record.line.skipRound = s.round
        elseif reason == "adapter_disabled" then
            stop(self, "kill")
        end
        return
    end
    close(self, s, record, ok, result, reason, clock())
end

local function pickLine(self, s)
    local count = #s.lines
    for step = 1, count do
        local index, round = s.cursor + step, s.round
        if index > count then index, round = index - count, round + 1 end
        local line = s.lines[index]
        if line.out == nil and line.committed < line.wanted
            and (line.skipRound == nil or line.skipRound < round) then
            local current = ask(self, "ShoppingLocalLine", line.key)
            if type(current) ~= "table" or current.rev ~= line.rev
                or current.suffix ~= line.suffix then
                leave(line, "changed")
            elseif (tonumber(current.remaining) or 0) <= 0 then
                -- Bought out outside Watch, which does not change the line's revision.
                leave(line, "done")
            elseif ask(self, "AHBuyRenderState", line.key) == "unconfirmed" then
                line.status = "unconfirmed"
            else
                line.status = "watching"
                s.cursor, s.round = index, round
                return line
            end
        end
    end
    return nil
end

-- `line` is a line of Watch's list, or a mode's record of the same shape.
local function sendLine(self, s, line, now)
    -- Every attempt spends the send slot, refused or not.
    stamp(now)
    local token = s.nextToken
    s.nextToken = token + 1
    local record = { token = token, line = line, issuedAt = now, queued = false,
        sentSeen = false, cycleSent = 0, deals = line.deals == true }
    s.pending = record
    W.issuing = true
    local request = {
        itemId = line.itemId, houseSuffix = line.suffix, capCopper = line.capCopper,
        qty = line.wanted - line.committed, taskUid = line.key, family = "buy",
        onIssued = function(id)
            if s.pending == record then record.requestId = id end
        end,
        onDone = function(ok, result, reason, issued)
            return onDone(self, token, ok, result, reason, issued)
        end,
    }
    local okCall, started, _, requestId = pcall(self.AHSearchWatch, self, request)
    W.issuing = false
    if W.session ~= s then return end
    if record.keyInfoMissed then bookMessage(s, "keyReads", now) end
    if record.itemDataAsked then bookMessage(s, "itemAsks", now) end
    if not okCall or started ~= true then
        if s.pending == record then s.pending = nil end
        -- A raised call counts toward the refusal stop, so it is never retried without limit.
        if not okCall or record.issued then
            s.searches = s.searches + 1
            s.stats.neverSent = s.stats.neverSent + 1
            s.refusalStamps[#s.refusalStamps + 1] = now
        end
        return
    end
    bookSent(s, now)
    if s.pending == record then record.requestId = requestId end
    if request.keyUnread then
        s.keyOwed = { itemId = line.itemId, suffix = line.suffix, line = line }
    end
end

-- Reads the key a search went out without, in a send slot of its own. Returns whether the slot is
-- spent: a read that is answered at once sent nothing.
local function readOwedKey(self, s, now)
    local owed = s.keyOwed
    s.keyOwed = nil
    local line = owed.line
    if not line.deals and line.out ~= nil then return false end
    local ok, verdict, reason = pcall(self.AHSearchWatchKeyRead, self, owed.itemId, owed.suffix)
    if not ok then return false end
    if verdict == "missed" then
        stamp(now)
        bookMessage(s, "keyReads", now)
        return true
    end
    if verdict == "refuse" and not line.deals then
        leave(line, reason == "item_key_ambiguous" and "ambiguous" or "version_unknown")
    end
    return false
end

local function send(self, s, now)
    if s.keyOwed ~= nil and readOwedKey(self, s, now) then return end
    if s.mode ~= nil then return s.mode.next(self, s, now) end
    -- What a phrase's page led to is confirmed before the next line's turn.
    if s.phrases ~= nil and s.phrases.confirm(self, s, now) then return end
    local line = pickLine(self, s)
    if line == nil then
        if liveCount(s) > 0 then return end
        for _, each in ipairs(s.lines) do
            if each.out == "not_sent" then return stop(self, "not_sent") end
        end
        return stop(self, "nothing")
    end
    if line.phrase ~= nil then return s.phrases.read(self, s, line, now) end
    return sendLine(self, s, line, now)
end

-- One auction's price for an item row, one unit's price for a commodity tier.
local function unitOf(row)
    local each = tonumber(row.perAuctionCopper)
    if each ~= nil then return each end
    local count = tonumber(row.count) or 0
    if count <= 0 then return nil end
    return math.floor((tonumber(row.buyoutCopper) or 0) / count)
end

-- For an item with no max price, a listing the player let go was too dear: only a cheaper one is
-- offered again this visit.
local function letGo(hit)
    if hit.open ~= true or hit.unit == nil then return end
    local key = hit.floorKey or hit.line.key
    local floor = W.visitFloor[key]
    if floor == nil or hit.unit < floor then W.visitFloor[key] = hit.unit end
end

local function endHit(self, s, how, deselect)
    local hit = s.hit
    if hit == nil then return end
    s.hit = nil
    if how ~= nil then W.visitMemory[hit.listingKey] = how end
    if how == "dismissed" then letGo(hit) end
    ask(self, "ShoppingWatchEnd", hit.line.key, not deselect)
    local mode = s.mode or s.phrases
    if hit.deal and mode ~= nil then pcall(mode.hitEnded, self, s, hit, how) end
end

local function watchHit(self, s, now)
    local hit = s.hit
    local dwell = hit.dwell
    if type(dwell) == "table" and dwell.pressedAt ~= hit.pressSeen then
        hit.pressSeen = dwell.pressedAt
        hit.answeredAt = now
        s.deadPresses = 0
    end
    if now - (s.hitReadAt or -math.huge) >= number(BBB.AHW_HOLD_READ_EVERY, 0.1) then
        s.hitReadAt = now
        local word = slowStopWord(self, s)
        if word ~= nil then return stop(self, word) end
        local view = ask(self, "ShoppingWatchView")
        if type(view) ~= "table" or view.selected ~= hit.line.key then
            return endHit(self, s, "dismissed", false)
        end
    end
    local since = math.max(hit.shownAt, hit.answeredAt or hit.shownAt)
    if now - since >= number(BBB.AHW_HIT_UNANSWERED_STOP, 60) then
        if hit.answeredAt ~= nil then
            -- Pressed, and nothing came of it: its purchase may still be on its way.
            W.visitMemory[hit.listingKey] = "ignored"
            letGo(hit)
        else
            -- Nobody was there to answer: the next Start finds it as if for the first time.
            W.visitMemory[hit.listingKey] = nil
            local mode = s.mode or s.phrases
            if hit.deal and mode ~= nil then pcall(mode.unanswered, hit) end
        end
        return stop(self, "unanswered")
    end
end

-- The pane that would explain the wait is out of sight, so it is said in chat, unless the player
-- turned Watch's chat lines off.
local function sayHidden(self)
    local chat = ask(self, "ProfileTable", "chat")
    if not (type(chat) == "table" and chat.watch == false) and callable(self.Print) then
        pcall(self.Print, self, HOLD_TEXT.hidden())
    end
end

-- One frame: the gate, the stops, then the pending search or the hit, then at most one send.
local function step(self)
    local s = W.session
    if s == nil then return end
    local now = clock()
    local cursor = _G.GetCursorPosition
    if callable(cursor) then
        local ok, x, y = pcall(cursor)
        if ok and (x ~= s.cursorX or y ~= s.cursorY) then
            s.cursorX, s.cursorY, s.lastInputAt = x, y, now
        end
    end
    local shut = not gateOpen()
    if not shut then
        if s.gateShutSince ~= nil then
            s.stats.gateShutSeconds = s.stats.gateShutSeconds + (now - s.gateShutSince)
            s.gateShutSince = nil
        end
        s.gateFreeSince = nil
        if s.gateOpenSince == nil then s.gateOpenSince = now end
    else
        if s.gateShutSince == nil then s.gateShutSince = now end
        s.gateOpenSince = nil
        if s.pending ~= nil then s.pending.gateShutSeen = true end
    end
    if stopCheck(self, s, now) then return end
    -- The gate's minute runs only while Watch is otherwise free to send.
    if s.pending ~= nil then
        s.gateFreeSince = nil
        return watchPending(self, s, now)
    end
    if s.hit ~= nil then
        s.gateFreeSince = nil
        return watchHit(self, s, now)
    end
    relax(W.pace, now)
    -- A mode's own work between messages (Deals judges a page over several frames). Nothing is sent
    -- meanwhile.
    if s.mode ~= nil and s.mode.work(self, s, now) then return end
    if not shut and not due(s, now) then return end
    if now - s.holdReadAt < number(BBB.AHW_HOLD_READ_EVERY, 0.1) then return end
    s.holdReadAt = now
    local word = slowStopWord(self, s)
    if word ~= nil then return stop(self, word) end
    s.hold = holdReason(self, now)
    if s.hold == "hidden" and not s.saidHidden then
        s.saidHidden = true
        sayHidden(self)
    end
    if s.hold ~= nil then
        s.gateOpenSince, s.gateFreeSince = nil, nil
        return
    end
    if shut then
        if s.gateFreeSince == nil then s.gateFreeSince = now end
        return
    end
    return send(self, s, now)
end

local function alert(self, line)
    local section = ask(self, "ProfileTable", "watch")
    local shell = BBB.UI
    if not (type(section) == "table" and section.sound == false)
        and type(shell) == "table" and callable(shell.Sound) then
        pcall(shell.Sound, "alert")
    end
    if callable(_G.FlashClientIcon) then pcall(_G.FlashClientIcon) end
    local chat = ask(self, "ProfileTable", "chat")
    if not (type(chat) == "table" and chat.watch == false) and callable(self.Print) then
        pcall(self.Print, self, BBB.FormatLabel("SHOP_WATCH_CHAT_HIT", "Watch found %s.",
            itemName(self, line.itemId, line.suffix)))
    end
end

-- The player is told only once Shopping has taken the listing. Refused while the player has a
-- Shopping item selected, or while a money press is on offer that the listing's own press would
-- stand beside.
local function takeHit(self, s, hit, result, quiet, now)
    local view = ask(self, "ShoppingWatchView")
    if type(view) == "table" and view.shoppingSelected == true then return false end
    if pressOnOffer() then return false end
    local okHit, taken, dwell = pcall(self.ShoppingWatchHit, self, {
        taskUid = hit.line.key, revision = hit.line.rev, result = result, quiet = quiet,
    })
    if not okHit or taken ~= true then return false end
    hit.shownAt, hit.quiet = now, quiet
    hit.dwell = type(dwell) == "table" and dwell or nil
    hit.pressSeen = hit.dwell and hit.dwell.pressedAt or nil
    s.hit = hit
    s.deadPresses = 0
    if not quiet then
        alert(self, hit.line)
        W.visitMemory[hit.listingKey] = "alerted"
    end
    return true
end

-- The buy lane's read-only check decides a hit. When it refuses the cheapest listing, the line
-- keeps the `refusal`, so the list can say why nothing was offered.
onAnswer = function(self, s, record, result, now)
    if record.deals then return settleMode(self, s, record, true, result, nil, now) end
    local line = record.line
    local view = ask(self, "ShoppingWatchView")
    -- The list run owns the pane while it runs; this line is searched again later.
    if type(view) ~= "table" or view.shown ~= true or view.running == true then return end
    local had = line.refusal
    line.refusal, line.refusalDetail = nil, nil
    local rows = ask(self, "AHSearchBuyRows", result.rows)
    local winner = type(rows) == "table" and rows[1] or nil
    local listingKey
    if type(winner) == "table" then
        if winner.commodity == true then
            local count = tonumber(winner.count) or 0
            if count > 0 then
                listingKey = line.key .. "|c"
                    .. tostring(math.floor((tonumber(winner.buyoutCopper) or 0) / count))
            end
        else
            listingKey = line.key .. "|a" .. tostring(winner.auctionId)
        end
    end
    local memory = listingKey and W.visitMemory[listingKey] or nil
    local passed = listingKey == nil or memory == "dismissed" or memory == "ignored"
    local unit = not passed and unitOf(winner) or nil
    if not passed and line.capCopper == nil then
        local floor = W.visitFloor[line.key]
        passed = floor ~= nil and unit ~= nil and unit >= floor
    end
    if passed then
        if had ~= nil then refresh(self) end
        return
    end
    local okTest, prepared, why, detail = pcall(self.AHBuyRevalidate, self, {
        lane = "local", taskUid = line.key, row = winner, taskRevision = line.rev,
        lineCap = line.capCopper, lineQty = line.qty, readOnly = true,
    })
    if not okTest or type(prepared) ~= "table" then
        line.refusal = okTest and why or "client_error"
        line.refusalDetail = okTest and type(detail) == "table" and detail or nil
        if had ~= line.refusal then refresh(self) end
        return
    end
    if had ~= nil then refresh(self) end
    local left = line.wanted - line.committed
    if (tonumber(prepared.count) or 0) > left then return end
    -- A commodity press fills the line's whole remainder, so a line with less than that left in
    -- Watch is not offered one.
    if winner.commodity == true then
        local current = ask(self, "ShoppingLocalLine", line.key)
        if type(current) ~= "table" or (tonumber(current.remaining) or 0) > left then return end
    end
    local memoryRead = record.via == "response"
    local quiet = memoryRead or memory == "alerted"
    if not takeHit(self, s, { line = line, listingKey = listingKey, unit = unit,
        open = line.capCopper == nil }, result, quiet, now) then
        return
    end
    if memoryRead then s.stats.memoryHits = s.stats.memoryHits + 1 end
end

stop = function(self, word)
    local s = W.session
    if s == nil then return false end
    W.session = nil
    local record = s.pending
    s.pending = nil
    if record ~= nil and record.requestId ~= nil then
        pcall(self.AHCancel, self, record.requestId, "cancelled")
    end
    endHit(self, s, nil, false)
    local mode = s.mode or s.phrases
    if mode ~= nil then pcall(mode.stop, self, s) end
    local frame = W.frame
    if frame ~= nil then
        pcall(frame.SetScript, frame, "OnUpdate", nil)
        for _, event in ipairs(SESSION_EVENTS) do pcall(frame.UnregisterEvent, frame, event) end
    end
    local out = {}
    for _, line in ipairs(s.lines) do
        if OUT_TEXT[line.out] then
            out[#out + 1] = { itemId = line.itemId, suffix = line.suffix, phrase = line.phrase,
                out = line.out }
        end
    end
    W.lastOut = out
    W.lastStop = { reason = word, at = clock() }
    refresh(self)
    return true
end

-- ── Events ──────────────────────────────────────────────────────────────────

local function listenToVisit(self, on)
    local frame = W.frame
    if frame == nil then return end
    if on and BBB.AHW_ENABLED ~= false and forever(self) then
        pcall(frame.RegisterEvent, frame, SENT_EVENT)
    else
        pcall(frame.UnregisterEvent, frame, SENT_EVENT)
    end
end

local function newVisit()
    W.visitMemory, W.visitFloor = {}, {}
    local modes = BBB._watchModes
    for _, mode in pairs(type(modes) == "table" and modes or {}) do
        if type(mode) == "table" and callable(mode.newVisit) then pcall(mode.newVisit) end
    end
end

local function onEvent(self, event, first)
    if event == SENT_EVENT then
        local now = clock()
        stampSent(W.pace, now)
        local s = W.session
        local record = s and s.pending
        if record ~= nil then
            record.cycleSent = record.cycleSent + 1
            if not record.sentSeen then
                record.sentSeen = true
                record.line.neverSent = 0
            end
        elseif s == nil then
            -- No session runs, so another sender's.
            W.lastForeignAt = now
        end
        return
    end
    if event == "AUCTION_HOUSE_SHOW" then
        newVisit()
        if W.session == nil and W.sessionBarred == nil then W.lastStop, W.lastOut = nil, nil end
        listenToVisit(self, true)
        return
    end
    if event == "AUCTION_HOUSE_CLOSED" then
        newVisit()
        if not stop(self, "closed") and W.sessionBarred == nil then
            W.lastStop, W.lastOut = nil, nil
        end
        listenToVisit(self, false)
        W.pace = newPace()
        return
    end
    local s = W.session
    if s == nil then return end
    local now = clock()
    local record = s.pending
    if event == "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED" then
        s.stats.queued = s.stats.queued + 1
        if record ~= nil then record.queued = true end
    elseif event == RESPONSE_EVENT then
        if record ~= nil and record.sentSeen and record.cycleSent == 1 and record.responseAt == nil then
            record.responseAt = now
        end
        -- Nothing else of ours was out, so this answers the message that was passed over.
        if record == nil then W.pace.late = nil end
    elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
        s.stats.drops = s.stats.drops + 1
        sign(s, "dropped", record, now)
    elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
        s.stats.ready = s.stats.ready + 1
    elseif event == NEW_RESULTS_EVENT then
        -- Another variant's late event names the same item, so the suffix must match too.
        if record ~= nil and record.requestId ~= nil and type(first) == "table"
            and tonumber(first.itemID) == record.line.itemId
            and (record.line.suffix == nil
                or (tonumber(first.itemSuffix) or 0) == record.line.suffix) then
            record.via = "new_results"
            local taken = ask(self, "AHRequestAnswered", record.requestId, event, first)
            if taken ~= true and s.pending == record then record.via = nil end
        end
    elseif event == "AUCTION_HOUSE_SHOW_ERROR" then
        local enum = type(_G.Enum) == "table" and _G.Enum.AuctionHouseError or nil
        if type(enum) == "table" and enum.IsBusy ~= nil and first == enum.IsBusy then
            s.stats.busy = s.stats.busy + 1
            sign(s, "busy", record, now)
        end
    elseif event == "PLAYER_FLAGS_CHANGED" then
        if first == "player" then stopCheck(self, s, now) end
    elseif event == "PLAYER_REGEN_DISABLED" then
        stop(self, "combat")
    else
        s.lastInputAt = now
    end
end

local function noteForeign()
    if not W.issuing then W.lastForeignAt = clock() end
end

local function installHooks()
    local ns, hook = _G.C_AuctionHouse, _G.hooksecurefunc
    if type(ns) ~= "table" or W.hooked[ns] or not callable(hook) then return end
    W.hooked[ns] = true
    for _, name in ipairs(FOREIGN_CALLS) do
        if callable(ns[name]) then
            pcall(hook, ns, name, function() pcall(noteForeign) end)
        end
    end
end

local function ensureFrame(self)
    if W.frame ~= nil then return W.frame end
    if not callable(_G.CreateFrame) then return nil end
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if not ok or type(frame) ~= "table" or not callable(frame.SetScript)
        or not callable(frame.RegisterEvent) then
        return nil
    end
    frame:SetScript("OnEvent", function(_, event, first)
        if not pcall(onEvent, self, event, first) then pcall(stop, self, "error") end
    end)
    for _, event in ipairs(STANDING_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    W.frame = frame
    return frame
end

-- What a mode gets at its Start, so that it sends through the same clock, ledger and holds as
-- Watch's list.
local SHARED = {
    clock = clock,
    stamp = stamp,
    bookSent = bookSent,
    sendLine = function(self, s, line, now) return sendLine(self, s, line, now) end,
    onDone = function(self, token, ok, result, reason, issuedCall)
        return onDone(self, token, ok, result, reason, issuedCall)
    end,
    takeHit = function(self, s, hit, result, quiet, now)
        return takeHit(self, s, hit, result, quiet, now)
    end,
    endHit = function(self, s, how, deselect) return endHit(self, s, how, deselect) end,
    sign = function(s, kind, record, now) return sign(s, kind, record, now) end,
    stop = function(self, word) return stop(self, word) end,
    session = function() return W.session end,
    issuing = function(on) W.issuing = on == true end,
    lastForeignAt = function() return W.lastForeignAt end,
    visitMemory = function(key) return W.visitMemory[key] end,
    visitFloor = function(key) return W.visitFloor[key] end,
    forgetFloor = function(key) W.visitFloor[key] = nil end,
    -- For a message of the mode's own (a browse or a page).
    open = function(s, now, fields)
        local token = s.nextToken
        s.nextToken = token + 1
        local record = { token = token, issuedAt = now, queued = false, sentSeen = false,
            cycleSent = 0, deals = true }
        for key, value in pairs(fields) do record[key] = value end
        s.pending = record
        return record
    end,
}

-- ── Public ──────────────────────────────────────────────────────────────────

--- Returns true, or false and the refusal word.
function BBB:WatchStart()
    -- Saves the typed figures first, because that changes the line revision copied below.
    ask(self, "ShoppingSettleDrafts")
    local mode = modeOf(self)
    local refusal, lines, _, wanted = startChecks(self, mode)
    if refusal ~= nil then return false, refusal end
    local frame = ensureFrame(self)
    if frame == nil then return false, "adapter_disabled" end
    ask(self, "ShoppingSelect", nil)
    local now = clock()
    local copies, phrases = {}, nil
    for _, line in ipairs(mode == nil and lines or {}) do
        local commodity = nil
        if line.phrase ~= nil then
            phrases = phraseMode(self)
        else
            _, _, commodity = ask(self, "AHSearchKeyVerdict", line.itemId, line.suffix)
        end
        copies[#copies + 1] = { key = line.key, itemId = line.itemId, suffix = line.suffix,
            phrase = line.phrase, capCopper = line.capCopper, rev = line.rev, qty = line.qty,
            wanted = wanted[line.key] or 0, committed = 0, commodity = commodity,
            status = "watching", neverSent = 0 }
    end
    local state = ask(self, "AHCoordinatorState")
    local cursorX, cursorY
    if callable(_G.GetCursorPosition) then
        local ok, x, y = pcall(_G.GetCursorPosition)
        if ok then cursorX, cursorY = x, y end
    end
    W.session = {
        startedAt = now, searches = 0, lines = copies, cursor = 0, round = 1, mode = mode,
        pending = nil, nextToken = 1, hit = nil, hold = nil,
        holdReadAt = -math.huge, refusalStamps = {}, gateOpenSince = nil,
        gateShutSince = nil, lastInputAt = now, cursorX = cursorX, cursorY = cursorY,
        deadPresses = 0, lostRaces = 0, epoch = type(state) == "table" and state.epoch or nil,
        stats = { sent = 0, answered = 0, passedOver = 0, passedOverAfterResponse = 0,
            neverSent = 0, byResults = 0, byNewResults = 0, byResponse = 0, memoryHits = 0,
            slowestMillis = 0, gateShutSeconds = 0, drops = 0, busy = 0, signs = 0,
            queued = 0, ready = 0, versionDropped = 0, versionUnread = 0, keyReads = 0,
            itemAsks = 0 },
    }
    W.session.phrases = phrases
    if (mode ~= nil and not pcall(mode.start, self, W.session, lines, SHARED))
        or (phrases ~= nil and not pcall(phrases.start, self, W.session, SHARED)) then
        W.session = nil
        return false, "client_error"
    end
    W.lastStop, W.lastOut = nil, nil
    installHooks()
    listenToVisit(self, true)
    for _, event in ipairs(SESSION_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    frame:SetScript("OnUpdate", function()
        if not pcall(step, self) then pcall(stop, self, "error") end
    end)
    refresh(self)
    return true
end

function BBB:WatchRunning()
    return W.session ~= nil
end

--- `word` is a stop word (`player` for the player's own press). Returns whether a session ran.
function BBB:WatchStop(word)
    if STOP_TEXT[word] == nil then word = "player" end
    return stop(self, word)
end

--- Why a line on Watch's list is not watched, or nil where it would be.
function BBB:WatchLineVerdict(key)
    local earlier = {}
    for _, line in ipairs(watchLines(self)) do
        if line.key == key then
            local word = lineVerdict(self, line)
            if word ~= nil then return word end
            return earlier[identity(line)] and "duplicate" or nil
        end
        earlier[identity(line)] = true
    end
    return "changed"
end

--- Every line's verdict in one walk: `{ [key] = word or false }`.
function BBB:WatchLineVerdicts()
    local out, earlier = {}, {}
    for _, line in ipairs(watchLines(self)) do
        local word = lineVerdict(self, line)
        local id = identity(line)
        if word == nil and earlier[id] then word = "duplicate" end
        out[line.key] = word or false
        earlier[id] = true
    end
    return out
end

--- Why an item cannot go on Watch's list, or nil (`listed` also returns the line key). `suffix`
--- names a variant, 0 for plain gear. It reads the house's own key, so ask it only on the player's
--- pick.
function BBB:WatchItemVerdict(itemId, suffix)
    local id = tonumber(itemId)
    if id == nil or id <= 0 or id ~= math.floor(id) then return "invalid" end
    if suffix ~= nil and (type(suffix) ~= "number" or suffix < 0 or suffix ~= math.floor(suffix)) then
        return "invalid"
    end
    local wanted = identity({ itemId = id, suffix = suffix })
    local lines = watchLines(self)
    for _, line in ipairs(lines) do
        if identity(line) == wanted then return "listed", line.key end
    end
    local word = addressWord(self, id, suffix)
    if word ~= nil then return word end
    if W.session ~= nil then return "fixed" end
    if #lines >= number(BBB.AHW_MAX_LINES, 10) then return "full" end
    return nil
end

--- The same for a phrase ("of the bear"): nil where it can go on the list, else the word (and the line
--- key for "listed"). A phrase takes one of the list's ten places.
function BBB:WatchPhraseVerdict(text)
    local phrase, held = ask(self, "ShoppingLocalWatchPhraseOf", text)
    if phrase == nil then return "invalid" end
    if held ~= nil then return "listed", held end
    if W.session ~= nil then return "fixed" end
    if #watchLines(self) >= number(BBB.AHW_MAX_LINES, 10) then return "full" end
    return nil
end

--- The line's word in this session, or nil outside one. `blocked` also returns the buy lane's
--- refusal and detail, for `BBB:AHBuyRefusalText`.
function BBB:WatchLineStatus(key)
    local s = W.session
    if s == nil then return nil end
    for _, line in ipairs(s.lines) do
        if line.key == key then
            if line.out ~= nil then return line.out end
            if line.committed >= line.wanted then return "done" end
            if line.status ~= "unconfirmed" and line.refusal ~= nil then
                return "blocked", line.refusal, line.refusalDetail
            end
            return line.status or "watching"
        end
    end
    return nil
end

--- `spendCopper` covers only the items with a max price; `openLines` counts those without one.
function BBB:WatchPreview()
    local lines, spend, _, _, open = eligibleLines(self)
    local mode = modeOf(self)
    local refusal = startChecks(self, mode)
    return { listed = #watchLines(self), lines = #lines, spendCopper = spend,
        openLines = open, refusal = refusal, mode = mode ~= nil and "deals" or "list" }
end

function BBB:WatchDismiss()
    local s = W.session
    if s == nil or s.hit == nil then return false end
    endHit(self, s, "dismissed", true)
    return true
end

--- The pane holds no found listing for this line any more (gone, over the max price, or the line
--- changed). The line stays selected.
function BBB:WatchHitGone(uid)
    local s = W.session
    if s == nil or s.hit == nil or s.hit.line.key ~= uid then return false end
    endHit(self, s, nil, false)
    return true
end

--- Takes the buy lane's result. `overHit` means the press was made over Watch's listing, which may
--- have been let go since: the purchase still counts against the item, and a refusal still stops
--- Watch.
function BBB:WatchPurchaseSettled(uid, outcome, overHit)
    if type(outcome) ~= "table" then return false end
    local s = W.session
    local standing = s ~= nil and s.hit ~= nil and s.hit.line.key == uid
    if not standing and overHit ~= true then return false end
    local line = standing and s.hit.line or nil
    if line == nil and s ~= nil then
        for _, each in ipairs(s.lines) do
            if each.key == uid then line = each end
        end
    end
    local kind = outcome.outcome
    local count = math.max(0, tonumber(outcome.count) or 0)
    -- A deal's line belongs to the mode, which does its own counting.
    local modes = BBB._watchModes
    local deals = type(modes) == "table" and modes.deals or nil
    local dealt = type(deals) == "table" and callable(deals.settled)
        and deals.settled(self, uid, kind, count) == true
    if kind == "confirmed" or kind == "unknown" then
        -- After a purchase the next cheapest is wanted again, whatever was let go before.
        W.visitFloor[uid] = nil
        -- An unknown purchase may have gone through, so it counts in full and is never given back:
        -- the spend bound stated at Start must hold either way.
        if line ~= nil and not dealt then
            line.committed = line.committed + count
            if kind == "unknown" then
                line.status = "unconfirmed"
            elseif line.committed >= line.wanted then
                line.status = "done"
            end
        end
        -- A line of the list waits for an unconfirmed purchase. A deal has none, so its auction, which may be bought,
        -- is not offered again this visit.
        if standing then endHit(self, s, dealt and kind == "unknown" and "ignored" or nil, kind == "confirmed") end
        return true
    end
    local enum = type(_G.Enum) == "table" and _G.Enum.AuctionHouseError or {}
    local code = outcome.clientError
    if outcome.failure == "purchase_failed" and code ~= nil then
        if code == enum.IsBusy then
            if standing then endHit(self, s, nil, true) end
            return true
        end
        if code == enum.ItemNotFound or code == enum.ItemNotAvailable then
            if standing then endHit(self, s, "ignored", true) end
            return true
        end
    end
    -- `COMMODITY_PURCHASE_FAILED` carries no code, and the game's own dialog reads it as the price
    -- being gone. It counts as a lost race unless it keeps coming.
    if outcome.failure == "purchase_failed" and outcome.commodity == true and code == nil then
        local lost = 1
        if s ~= nil then
            s.lostRaces = s.lostRaces + 1
            lost = s.lostRaces
        end
        if lost < number(BBB.AHW_LOST_RACE_STOP, 3) then
            if standing then endHit(self, s, nil, true) end
            return true
        end
    end
    -- The game's own protection refused the press, not the house, so Watch is not barred and the
    -- stop says where the player can still buy.
    if outcome.failure == "protection_refused" then
        stop(self, "refused_press")
        return true
    end
    W.sessionBarred = "refused_buy"
    if not stop(self, "refused_buy") then
        W.lastStop = { reason = "refused_buy", at = clock() }
        refresh(self)
    end
    return true
end

--- `AHSearch.lua` calls this when a key read inside Watch's search got no answer, which cost a
--- message.
function BBB:WatchKeyInfoMissed()
    local s = W.session
    if s == nil or not W.issuing or s.pending == nil then return false end
    s.pending.keyInfoMissed = true
    return true
end

--- `AHSearch.lua` calls this when Watch's search asked the client for item data, which cost a
--- message.
function BBB:WatchItemDataAsked()
    local s = W.session
    if s == nil or not W.issuing or s.pending == nil then return false end
    s.pending.itemDataAsked = true
    return true
end

--- The auction bar key was pressed with nothing to press.
function BBB:WatchDeadPress()
    local s = W.session
    if s == nil or s.hit ~= nil then return false end
    s.deadPresses = s.deadPresses + 1
    if s.deadPresses >= number(BBB.AHW_DEAD_PRESS_STOP, 3) then stop(self, "key") end
    return true
end

--- The auction bar key was pressed; `acted` says whether that pressed something.
function BBB:WatchNoteInput(acted)
    local s = W.session
    if s == nil then return false end
    s.lastInputAt = clock()
    if acted == true then s.deadPresses = 0 end
    return true
end

function BBB:WatchStopText(word)
    local text = STOP_TEXT[word]
    return text and text() or nil
end

function BBB:WatchHoldText(word)
    local text = HOLD_TEXT[word]
    return text and text() or nil
end

function BBB:WatchRefusalText(word)
    if word == "adapter_disabled" then
        local release = ask(self, "ActionFamilyReleaseOffText", "buy", true)
        if type(release) == "string" then return release end
    end
    local text = REFUSAL_TEXT[word]
    if text then return text() end
    if word == "client_error" then return ask(self, "AHSearchRefusalText", word) end
    return ask(self, "AHReadyText", word)
end

local function lineCount(self, s, mode)
    if mode ~= nil then return mode.lineCount(self, s) end
    if s ~= nil then return liveCount(s) end
    return #(eligibleLines(self))
end

-- The shipped gear table may come from another game build than this client's; its proofs then leave
-- out what the game retuned.
local function dataBuildLine(self)
    local made = ask(self, "ItemSuffixDataBuild")
    local read = _G.GetBuildInfo
    if type(made) ~= "string" or not callable(read) then return nil end
    local ok, version, build = pcall(read)
    if not ok or version == nil or build == nil then return nil end
    local client = tostring(version) .. "." .. tostring(build)
    if client == made then return nil end
    return BBB.FormatLabel("CMD_WATCH_DATA_BUILD", "Gear data is from game build %s; this game is %s.",
        made, client)
end

local function phaseOf(self, mode)
    local s = W.session
    if s ~= nil then
        if s.hit ~= nil then return "hit" end
        if s.pending ~= nil then return "inflight" end
        if s.hold ~= nil then return "held" end
        return "waiting"
    end
    if W.lastStop ~= nil then return "stopped" end
    if mode ~= nil then return mode.lineCount(self, nil) == 0 and "off" or "ready" end
    if #watchLines(self) == 0 then return "off" end
    return "ready"
end

--- Carries no price and no item list.
function BBB:WatchState()
    local s, now = W.session, clock()
    local stats = {}
    if s ~= nil then
        for key, value in pairs(s.stats) do stats[key] = value end
        stats.clientSentMinute = sentInWindow(W.pace, now)
        stats.rateLevel = W.pace.rateLevel
        if s.gateShutSince ~= nil then
            stats.gateShutSeconds = stats.gateShutSeconds + (now - s.gateShutSince)
        end
    end
    -- Measured between searches only: a key read or an item-data ask counts against the limits, and
    -- moves neither end of the span.
    local pace, sent = 0, s ~= nil and s.stats.sent or 0
    if sent > 1 and s.firstSendAt ~= nil and s.lastIssuedAt ~= nil then
        pace = math.floor((s.lastIssuedAt - s.firstSendAt) / (sent - 1) * 1000 + 0.5)
    end
    local lastStop = W.lastStop
    local mode
    if s ~= nil then mode = s.mode else mode = modeOf(self) end
    return {
        phase = phaseOf(self, mode),
        running = s ~= nil,
        mode = mode ~= nil and "deals" or "list",
        deals = mode ~= nil and s ~= nil and mode.state(s) or nil,
        lines = lineCount(self, s, mode),
        hold = s and s.hold or nil,
        gateWaiting = s ~= nil and s.pending == nil and s.hit == nil and s.gateShutSince ~= nil,
        hitUid = s and s.hit and s.hit.line.key or nil,
        quiet = s ~= nil and s.hit ~= nil and s.hit.quiet == true,
        paceMillis = pace,
        spacingMillis = s and math.floor(spacingFor(W.pace) * 1000 + 0.5) or 0,
        secondsLeft = s and math.max(0, number(BBB.AHW_SESSION_SECONDS, 1800) - (now - s.startedAt)) or 0,
        searchesLeft = s and math.max(0, number(BBB.AHW_SESSION_SEARCHES, 1800) - s.searches) or 0,
        lastStop = lastStop and { reason = lastStop.reason, at = lastStop.at } or nil,
        barred = W.sessionBarred ~= nil,
        stats = stats,
    }
end

--- Counts and times only, never a figure from a listing.
function BBB:WatchReadout()
    local state = self:WatchState()
    local out = {}
    local s = W.session
    if s == nil then
        out[1] = label("CMD_WATCH_OFF", "Watch is not running.")
        if state.lastStop ~= nil then
            out[#out + 1] = BBB.FormatLabel("CMD_WATCH_LAST_STOP", "Last stop: %s",
                self:WatchStopText(state.lastStop.reason) or "")
        end
        if W.sessionBarred ~= nil then out[#out + 1] = REFUSAL_TEXT.barred() end
        for _, line in ipairs(W.lastOut or {}) do
            out[#out + 1] = OUT_TEXT[line.out](lineName(self, line))
        end
        out[#out + 1] = dataBuildLine(self)
        return out
    end
    local stats = state.stats
    if s.mode ~= nil then
        for _, line in ipairs(s.mode.readout(self, s, state)) do out[#out + 1] = line end
    else
        out[#out + 1] = state.lines == 1 and label("CMD_WATCH_RUNNING_ONE", "Watching 1 item.")
            or BBB.FormatLabel("CMD_WATCH_RUNNING", "Watching %d items.", state.lines)
    end
    out[#out + 1] = BBB.FormatLabel("CMD_WATCH_COUNTS",
        "Searches: %d. Answered: %d. Given up after 3 seconds: %d (%d of them reached the"
        .. " auction house but had no results yet). Not sent by the game: %d.",
        stats.sent, stats.answered, stats.passedOver, stats.passedOverAfterResponse,
        stats.neverSent)
    out[#out + 1] = BBB.FormatLabel("CMD_WATCH_PACE",
        "Spacing: %d ms measured, %d ms allowed. Slowest answer: %d ms. Auction house busy: %d s"
        .. " in all.", state.paceMillis, state.spacingMillis, stats.slowestMillis,
        math.floor(stats.gateShutSeconds + 0.5))
    out[#out + 1] = BBB.FormatLabel("CMD_WATCH_MEMORY_HITS",
        "Listings found from the game's memory, shown without a sound: %d.", stats.memoryHits)
    out[#out + 1] = BBB.FormatLabel("CMD_WATCH_TRAFFIC",
        "Auction house requests from your clicks and every addon: %d in the last minute. Since"
        .. " Watch started, the game dropped %d and the auction house refused %d because"
        .. " it was busy.", stats.clientSentMinute, stats.drops, stats.busy)
    out[#out + 1] = BBB.FormatLabel("CMD_WATCH_LEFT",
        "Watch stops in %d min or after %d more searches.", math.floor(state.secondsLeft / 60),
        state.searchesLeft)
    if stats.versionDropped > 0 then
        out[#out + 1] = BBB.FormatLabel("CMD_WATCH_OTHER_VARIANTS",
            "Listings set aside as another variant: %d.", stats.versionDropped)
    end
    if stats.versionUnread > 0 then
        out[#out + 1] = BBB.FormatLabel("CMD_WATCH_UNREAD_VARIANTS",
            "Listings set aside as an unknown variant: %d.", stats.versionUnread)
    end
    for _, line in ipairs(s.lines) do
        if OUT_TEXT[line.out] then
            out[#out + 1] = OUT_TEXT[line.out](lineName(self, line))
        end
    end
    if state.hold ~= nil and s.pending == nil and s.hit == nil then
        out[#out + 1] = BBB.FormatLabel("CMD_WATCH_HELD", "Waiting: %s", self:WatchHoldText(state.hold))
    end
    out[#out + 1] = dataBuildLine(self)
    return out
end

ensureFrame(BBB)
