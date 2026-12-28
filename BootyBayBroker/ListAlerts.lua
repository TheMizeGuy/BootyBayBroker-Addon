-- ListAlerts.lua — a max price typed on a Shopping or Watch line rings by itself, on Retail and WoW
-- Forever: a delivery, or the player's own whole scan, that brings the item down to it raises the
-- note of PriceAlerts.lua, which lends this file its readings and asks it about that note. Once a
-- day an item, and in silence for one first met on a market. No sound, no search, no money moved.

local _, BBB = ...

local A = BBB._alertsShared
BBB._alertsShared = nil
if type(A) ~= "table" then return end
local shared = A.shared

-- The kill switch, read at call time. PriceAlerts.lua's stops these too.
BBB.LIST_ALERTS_ENABLED = BBB.LIST_ALERTS_ENABLED ~= false

-- The store, `db.global.listAlerts`, made on the first write and gone with the last item a line
-- waits on: `{ v = 1, markets = { [<market>] = "<written>;<key>,<copper>,<at>,<told>;.." } }`,
-- one string a market: when it was last written, then for each item (AlertItemKey) the last min
-- buyout read there (0: nobody listed it; empty: the prices held none for it), when that was read,
-- and when its note last came. Its bounds, file locals so AppData.lua cannot raise them: the bytes
-- of its text over every market together, and its markets.
local MAX_BYTES = 200000
local MAX_MARKETS = 20

-- The file's private functions and state. SLICE: how many prices one frame reads.
local L = { STORE = "listAlerts", VERSION = 1, SLICE = 50 }

-- BBB's answer to a call another file makes, or nil where it has none.
local function ask(name, ...)
    local fn = BBB[name]
    if not A.callable(fn) then return nil end
    local ok, answer = pcall(fn, BBB, ...)
    if ok then return answer end
    return nil
end

-- The auction house the lists are met at, by its name in the store: the realm, with the faction where each has a
-- house of its own, of this character or of another there; nil while it is not known.
function L.market()
    local market, store = ask("KnownRealmKey"), L.store()
    if type(market) ~= "string" or store == nil then return market end
    return A.nameIn(BBB, store.markets, market, L.newer)
end

-- Of what two names of one house keep, what was written last.
function L.newer(mine, theirs)
    local function at(raw) return tonumber(type(raw) == "string" and raw:match("^%d+")) or 0 end
    return at(theirs) > at(mine) and theirs or mine
end

function L.on() return BBB.LIST_ALERTS_ENABLED == true and A.live(BBB) end

function L.now()
    local now = BBB:ServerNow()
    return type(now) == "number" and A.stamp(math.floor(now)) or nil
end

-- ── The lines ───────────────────────────────────────────────────────────────

-- The alert key and the price variant of a stored line's item, or nil. A line naming a version is
-- that version's where the version table loaded; elsewhere Shopping hides it, and so it rings for none.
function L.keyOf(line)
    if line.retailKey ~= nil then
        if line.suffix ~= nil or type(line.retailKey) ~= "string" then return nil end
        local key = BBB:AlertItemKey(line.itemId, line.retailKey)
        if key == line.retailKey then return key, key end
        return nil
    end
    local suffix, variant = tonumber(line.suffix), nil
    if suffix ~= nil then
        if not A.callable(BBB.ItemSuffixBonus) then return nil end
        if suffix > 0 then
            variant = ask("ItemSuffixBonus", line.itemId, suffix)
            if variant == nil then return nil end
        end
    end
    return BBB:AlertItemKey(line.itemId, variant), variant
end

-- The items the lists wait on, each once and in the player's order, and their lines by key: a max
-- price the player typed on a line not bought out, and on Watch a line with none. The deals of another
-- auction house wait on nothing here. Read again only once a list was written, or the house got its name.
function L.items()
    local generation, house = ask("ShoppingLocalGeneration"), ask("KnownRealmKey")
    local memo = L.memo
    if memo ~= nil and generation ~= nil and memo.generation == generation and memo.house == house then
        return memo.items, memo.lines
    end
    local items, byKey, lines = {}, {}, {}
    local function take(line, place)
        local cap, left = line.capCopper, tonumber(line.remaining) or 0
        local waits = cap == nil and place == "watch" or cap ~= nil and ask("ShoppingCapIsTyped", line) == true
        local key, variant
        if waits and left > 0 then key, variant = L.keyOf(line) end
        if key == nil then return end
        local item = byKey[key]
        if item == nil then
            item = { key = key, id = line.itemId, variant = variant, lines = {} }
            byKey[key] = item
            items[#items + 1] = item
        end
        local entry = { uid = line.key, key = key, listId = line.listId, cap = cap, left = left, place = place }
        item.lines[#item.lines + 1] = entry
        lines[line.key] = entry
    end
    for _, list in ipairs(ask("ShoppingLocalLists") or {}) do
        local elsewhere = list.others and list.origin == "deals"
        for _, line in ipairs(elsewhere and {} or list.lines) do take(line, "shopping") end
    end
    -- Where Watch did not load nothing shows its list.
    local watch = A.callable(BBB.WatchState) and ask("ShoppingLocalWatchList") or nil
    for _, line in ipairs(watch ~= nil and watch.lines or {}) do take(line, "watch") end
    L.memo = { generation = generation, house = house, items = items, lines = lines }
    return items, lines
end

-- Whether units of a line are left to buy now: less what the player took off as held, and none
-- while a purchase of it is not confirmed.
function L.wants(line)
    return line.left > (tonumber(ask("ShoppingStockOffset", line.uid)) or 0)
        and ask("AHBuyRenderState", line.uid) ~= "unconfirmed"
end

-- Whether Watch is searching for its own list's items now, and tells of what it finds itself: not while it
-- waits with its tab out of sight.
function L.watching()
    if ask("WatchRunning") ~= true then return false end
    local state = ask("WatchState")
    return type(state) ~= "table" or state.mode ~= "deals" and state.hold ~= "hidden"
end

-- ── The store ───────────────────────────────────────────────────────────────

-- The store, or nil; second, what stands in its place where it is of another shape.
function L.store()
    local db = BBB.db
    local ok, global = pcall(function() return db and db.global end)
    if not ok or type(global) ~= "table" then return nil, false end
    local store = rawget(global, L.STORE)
    if type(store) == "table" and store.v == L.VERSION and type(store.markets) == "table" then
        return store
    end
    return nil, store
end

-- A market's items off its string, `{ [key] = { copper, at, told } }`: `at` nil where only the note's
-- day is kept. What does not read is left out.
function L.unpack(raw)
    local states = {}
    for key, copper, at, told in (type(raw) == "string" and raw or ""):gmatch(";([gp%d:]+),(%d*),(%d*),(%d*)") do
        copper, at, told = A.whole(copper, 0, A.STAMP_MAX - 1), A.stamp(at), A.stamp(told)
        if at == nil then copper = nil end
        if A.parseKey(key) ~= nil and (at ~= nil or told ~= nil) then
            states[key] = { copper = copper, at = at, told = told }
        end
    end
    return states
end

function L.pack(states, now)
    local function cell(n) return n == nil and "" or ("%.0f"):format(n) end
    local out = { cell(now) }
    for key, state in pairs(states) do
        out[#out + 1] = ("%s,%s,%s,%s"):format(key, cell(state.copper), cell(state.at), cell(state.told))
    end
    return table.concat(out, ";")
end

-- What this market keeps: read once, and again only where another hand wrote the string.
function L.states(market)
    local store = L.store()
    local raw = store ~= nil and store.markets[market] or nil
    local held = L.held
    if held == nil or held.market ~= market or held.raw ~= raw then
        held = { market = market, raw = raw, states = L.unpack(raw) }
        L.held = held
    end
    return held.states
end

function L.save(market, states, now)
    local store, other = L.store()
    -- Another shape is a newer build's: what is kept lasts this session.
    if store == nil and other ~= nil then return end
    if next(states) == nil then
        if store == nil then return end
        store.markets[market] = nil
        if next(store.markets) == nil then BBB.db.global[L.STORE] = nil end
        return
    end
    if store == nil then
        store = { v = L.VERSION, markets = {} }
        BBB.db.global[L.STORE] = store
    end
    local raw = L.pack(states, now)
    store.markets[market] = raw
    L.held = { market = market, raw = raw, states = states }
    L.bound(store, market)
end

-- Past the store's bounds the market written longest ago goes, never `market`, just written.
function L.bound(store, market)
    while true do
        local bytes, count, oldest, since = 0, 0, nil, nil
        for key, raw in pairs(store.markets) do
            raw = type(raw) == "string" and raw or ""
            bytes, count = bytes + #raw, count + 1
            local written = tonumber(raw:match("^%d+")) or 0
            if key ~= market and (since == nil or written < since) then oldest, since = key, written end
        end
        if oldest == nil or (bytes <= MAX_BYTES and count <= MAX_MARKETS) then return end
        store.markets[oldest] = nil
    end
end

-- Whether `at` is no newer than the item's last figure. One kept ahead of the clock holds back nothing.
function L.known(state, at) return BBB:HasPassed(state.at) and at <= state.at end

-- Whether an item's note came within the last day.
function L.today(state, now)
    return state.told ~= nil and now >= state.told and now - state.told < A.DAY
end

-- ── Judging ─────────────────────────────────────────────────────────────────

-- Whether an item's new min buyout `now` comes down to `line` from `was`, the last one read (0
-- where nobody listed it, nil where the prices held none for it).
function L.reaches(line, was, now)
    if line.cap == nil then return was == 0 end
    return now <= line.cap and (was == nil or was == 0 or was > line.cap)
end

-- What a reading keeps of an item: its min buyout, 0 where nobody lists it, nil where that is not known.
function L.copper(reading)
    if reading.unknown then return nil end
    return reading.copper or 0
end

-- The first of an item's lines its new min buyout `now` comes down to from `was`, with units to buy; none of
-- Watch's while it searches for them (`watching`).
function L.reached(item, was, now, watching)
    for _, line in ipairs(item.lines) do
        if not (watching and line.place == "watch") and L.reaches(line, was, now) and L.wants(line) then
            return line
        end
    end
    return nil
end

-- One item met by its own figure where that is newer than the last: the note it raises onto the
-- pass, for the first of its lines the price came down to.
function L.meet(pass, item, states, now)
    if A.mixed(item.id, item.variant) then return end
    local state = states[item.key]
    local met = state ~= nil and state.at ~= nil
    local under, _, lacks = A.own(BBB, item.id, item.variant)
    if under == nil and lacks ~= nil and (lacks.sure or not met) then under = lacks end
    if under == nil or (met and L.known(state, under.at)) then return end
    if state == nil then
        state = {}
        states[item.key] = state
    end
    local copper, line = L.copper(under), nil
    if met and (copper or 0) > 0 and pass.shown then
        line = L.reached(item, state.copper, copper, pass.watching)
    end
    state.at, pass.changed = under.at, true
    -- A fall that the day's note holds back is judged again from the price before it.
    if line ~= nil and L.today(state, now) then return end
    state.copper = copper
    if line == nil then return end
    state.told = now
    -- The star's own alert has said this very reading.
    if A.rang[item.key] ~= under.at then
        pass.batch[#pass.batch + 1] = { key = item.key, itemId = item.id, variant = item.variant,
            side = "below", line = line.cap, figure = copper, at = under.at, view = under.view,
            basis = under.basis, place = line.place, uid = line.uid }
    end
end

-- A delivery landed, the player's own scan was taken up, or a login's prices stand: every item is
-- met, a few a frame. A second one while the first is under way begins anew with what it found.
function L.judge()
    local market = L.on() and L.market() or nil
    if market == nil then return end
    local was = L.pass
    local same = was ~= nil and was.market == market
    L.pass = { market = market, items = (L.items()), index = 1, changed = same and was.changed,
        batch = same and was.batch or {} }
    if was == nil then L.turn() end
end

-- The pass is let go of while a turn works on it, so one that raises stops no later delivery's.
function L.turn()
    local pass, now = L.pass, L.now()
    L.pass = nil
    if pass == nil or now == nil or not L.on() then return end
    local states = L.states(pass.market)
    local last = math.min(#pass.items, pass.index + L.SLICE - 1)
    pass.shown, pass.watching = shared.shown(), L.watching()
    for i = pass.index, last do L.meet(pass, pass.items[i], states, now) end
    pass.index = last + 1
    if last < #pass.items then
        L.pass = pass
        if not BBB.ClientAfter(0, L.turn) then L.turn() end
        return
    end
    if L.leave(states, now) or pass.changed then L.save(pass.market, states, now) end
    if #pass.batch > 0 and pass.shown and A.callable(shared.onFire) then pcall(shared.onFire, pass.batch) end
end

-- An item no line waits on any more is let go of, all but the day its note came in. Answers whether
-- one was.
function L.leave(states, now)
    local waited, gone = {}, false
    for _, item in ipairs((L.items())) do waited[item.key] = true end
    for key, state in pairs(states) do
        if not waited[key] and not L.today(state, now) then
            states[key], gone = nil, true
        elseif not waited[key] and state.at ~= nil then
            state.copper, state.at, gone = nil, nil, true
        end
    end
    return gone
end

-- The auction house showed the player what an item costs, `copper` at `at` (0: nobody lists it): they
-- have seen it, so it raises no note, and the next delivery is judged from there.
function L.saw(itemId, variant, copper, at)
    local market, now = L.on() and L.market() or nil, L.now()
    if market == nil or now == nil or at == nil then return end
    local states = L.states(market)
    local state = states[BBB:AlertItemKey(itemId, variant) or ""]
    if state == nil or state.at == nil or L.known(state, at) then return end
    state.copper, state.at = copper, at
    L.save(market, states, now)
end

--- AHSearch.lua's hand-off: the answer to a search of ours for `itemId`, `suffix` the version it was
--- searched under (nil or 0 for the item's own), at its cheapest listing, within the max price or over it.
--- `kept`: the session holds its figure (AHSeen.lua), which the stars' alerts have been told of.
function BBB:ListAlertsNoteSearch(itemId, suffix, result, kept, retailKey)
    -- WoW Forever's goblin houses are a market of their own, and one the addon cannot name may be.
    if ask("OwnListAtHome") == false then return end
    local variant
    if retailKey ~= nil or result.retailKey ~= nil then
        if retailKey ~= result.retailKey or (suffix or 0) ~= 0 or type(retailKey) ~= "string"
            or A.parseKey(retailKey) ~= itemId then return end
        variant = retailKey
    elseif (tonumber(suffix) or 0) > 0 then
        variant = ask("ItemSuffixBonus", itemId, suffix)
        if variant == nil then return end
    end
    local cheapest
    for _, rows in ipairs({ result.rows, result.overCap }) do
        for _, row in ipairs(rows) do
            if retailKey ~= nil and row.retailKey ~= retailKey then return end
            local unit = row.perAuctionCopper or math.floor(row.buyoutCopper / row.count)
            if cheapest == nil or unit < cheapest then cheapest = unit end
        end
    end
    if cheapest == nil and result.soldOut then cheapest = 0 end
    if cheapest == nil then return end
    if not kept then A.saw(BBB:AlertItemKey(itemId, variant), cheapest, L.now()) end
    L.saw(itemId, variant, cheapest, L.now())
end

-- The lists were written: the next frame, once for all of a press's writes.
function L.wrote()
    if L.due or not L.on() then return end
    L.due = BBB.ClientAfter(0, L.place)
end

-- An item new to the lists takes its place at the newest price held now, in silence, a few a frame;
-- and a note whose line went goes with it.
function L.place()
    L.due = nil
    local market, now = L.on() and L.market() or nil, L.now()
    if market ~= nil and now ~= nil then
        local items, states = L.items(), L.states(market)
        local walk = L.walk
        if walk == nil or walk.items ~= items then walk = { items = items, index = 1 } end
        local read, changed = 0, false
        while walk.index <= #items and read < L.SLICE do
            local item = items[walk.index]
            local state = states[item.key]
            walk.index = walk.index + 1
            if (state == nil or state.at == nil) and not A.mixed(item.id, item.variant) then
                read = read + 1
                local under, _, lacks = A.current(BBB, item.id, item.variant)
                under = under or lacks
                if under ~= nil then
                    state = state or {}
                    state.copper, state.at = L.copper(under), under.at
                    states[item.key], changed = state, true
                end
            end
        end
        if changed then L.save(market, states, now) end
        L.walk = nil
        if walk.index <= #items then
            L.walk, L.due = walk, BBB.ClientAfter(0, L.place)
        end
    end
    if A.callable(shared.moved) then pcall(shared.moved) end
end

-- ── The note's questions ────────────────────────────────────────────────────

-- Whether a note's line still stands as it rang: on its list, at that max price, with units to buy.
function L.stands(crossing)
    if BBB.LIST_ALERTS_ENABLED ~= true then return false end
    local _, lines = L.items()
    local line = lines[crossing.uid]
    return line ~= nil and line.key == crossing.key and line.cap == crossing.line and L.wants(line)
end

-- Our dock at an open auction house, which holds both lists; nil elsewhere.
function L.dock()
    local UI = BBB.UI
    if ask("IsAuctionHouseOpen") ~= true or type(UI) ~= "table" or not A.callable(UI.DockById) then
        return nil
    end
    local dock = UI.DockById("auction")
    return type(dock) == "table" and A.callable(dock.Show) and dock or nil
end

-- Whether the press has a page to open: Watch stands at an open house alone, Shopping also in our
-- window, where the player did not hide it.
function L.reachable(crossing)
    if L.dock() ~= nil then return true end
    local UI = BBB.UI
    return crossing.place == "shopping" and type(UI) == "table" and A.callable(UI.SectionReachable)
        and UI.SectionReachable("shopping") == true
end

-- Why the press to Watch would not show its item now, or nil: "house", the game's own purchase or post holds
-- our tab off, or "deals", Watch searches for deals and its list is out of the way. Shopping has our
-- window to go to then.
function L.heldOff(crossing)
    local dock = crossing.place == "watch" and L.dock() or nil
    if dock == nil then return nil end
    if A.callable(dock.HeldOff) and dock:HeldOff() then return "house" end
    local state = ask("WatchState")
    return type(state) == "table" and state.running and state.mode == "deals" and "deals" or nil
end

-- Watch's page on that item: its list in the place of its Deals, and a listing it holds of another one let
-- go of without calling it refused.
function L.pickOnWatch(uid)
    if ask("WatchMode") == "deals" then ask("SetWatchMode", "list") end
    local state = ask("WatchState")
    local hit = type(state) == "table" and state.hitUid or nil
    if hit ~= nil and hit ~= uid then ask("WatchHitGone", hit) end
    ask("ShoppingSelect", uid)
end

-- The press: the line picked and its page brought up, on our tab at an open house, else in our
-- window. Buy next there checks the price live. Answers whether it is on screen.
function L.show(crossing)
    if not L.stands(crossing) then return false end
    local _, lines = L.items()
    local shopping = crossing.place == "shopping"
    -- Read there and then where Shopping is on screen at an open house, else as it comes up.
    if shopping and ask("ShoppingShowList", lines[crossing.uid].listId, { { uid = crossing.uid } }) ~= true then
        return false
    end
    local dock = L.dock()
    if dock ~= nil then
        local ok, up = pcall(dock.Show, dock, crossing.place)
        if ok and up == true then
            pcall(dock.Select, dock, crossing.place)
            -- Watch's only now: while a purchase or a post on the game's own page holds our tab off,
            -- the press changes nothing.
            if not shopping then L.pickOnWatch(crossing.uid) end
            ask("HideUIWindow")
            return true
        end
    end
    return shopping and ask("ShowUIWindow") == true and BBB.UI.ShowSection("shopping") == true
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

-- PriceAlerts.lua asks these of a note a list raised, and at a login. `kept`: whether a login has
-- anything to meet, a line typed before the store was made among it.
A.lists = { judge = L.judge, stands = L.stands, reachable = L.reachable, heldOff = L.heldOff, show = L.show,
    kept = function() return L.store() ~= nil or #(L.items()) > 0 end }

if A.callable(BBB.RegisterShoppingListsListener) then BBB:RegisterShoppingListsListener(L.wrote) end
-- After PriceAlerts.lua's own, so a star's alert on the same reading has been said.
if A.callable(BBB.RegisterPriceSourcesListener) then
    BBB:RegisterPriceSourcesListener(function() L.judge() end)
end
if A.callable(BBB.RegisterScanSnapshotListener) then
    BBB:RegisterScanSnapshotListener(function(key)
        if key ~= nil then L.judge() end
    end)
end
if A.callable(BBB.RegisterAHSeenListener) then
    -- The game's own pages.
    BBB:RegisterAHSeenListener(function(itemId, variant)
        local under = A.seen(BBB, itemId, variant)
        if under ~= nil then L.saw(itemId, variant, under.copper, under.at) end
    end)
end
