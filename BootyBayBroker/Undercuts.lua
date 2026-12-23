-- Undercuts.lua — Retail and WoW Forever (_Mainline.toc alone lists this file): which of the
-- player's own auctions are undercut, counted one way for every surface that says a number: the
-- Undercuts tab, the head of its list, the My auctions row of the sidebar and the minimap hover.
-- At the house a verdict of this visit's check (AHCancel.lua) stands in for the held prices'
-- (UI/Auctioning.lua HeldAuctionVerdicts); away from it the list as last read is judged by prices
-- read since. It also holds what the check asks first, which auctions the player left alone and
-- what cancelling one loses. It asks the game nothing and arms no press.

local _, BBB = ...

local U = {
    -- The auctions the player left alone, by auction number: until logout or a /reload, so
    -- neither a Rescan nor the next visit proposes them again.
    skipped = {},
    -- What the last count found (U.count), and whether anything moved since.
    count = 0, live = false, countedAt = nil, dirty = true,
    houseOpen = false, queued = false, watchers = {},
    -- What the last look at the house said of each auction, by number, for the session:
    -- `{ word, lowestCopper, age }` (U.wordOf).
    words = {},
}

-- How long a count away from the house stands before the clock alone asks for another: an
-- auction can end, and a held price can grow too old to judge by.
U.STANDS_SECONDS = 60
-- How far back a booked post can be that of an auction still up: the longest one runs.
U.POST_SECONDS = 2 * 86400
-- How long an auction that ended is still listed as ended.
U.ENDED_SECONDS = 86400

local function callable(value) return type(value) == "function" end

local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b
end

local function frameNow()
    local read = rawget(_G, "GetTime")
    local ok, at = false, nil
    if callable(read) then ok, at = pcall(read) end
    return ok and type(at) == "number" and at or nil
end

-- ── One rule for what counts ────────────────────────────────────────────────

--- Leave one of the player's auctions alone for the session; answers whether it was named.
function BBB:UndercutSkip(auctionId)
    if auctionId == nil then return false end
    U.skipped[auctionId] = true
    self:UndercutsChanged()
    return true
end

function BBB:UndercutSkipped(auctionId)
    return auctionId ~= nil and U.skipped[auctionId] == true
end

--- Whether Cancel next takes this auction without the player picking it: undercut (`verdict`
--- "propose"), with no `bid` on it, since cancelling would then cost a fee, and not left alone.
function BBB:UndercutCounts(auction)
    return type(auction) == "table" and auction.verdict == "propose" and auction.bid ~= true
        and not self:UndercutSkipped(auction.auctionId)
end

-- The held prices' answer over `rows`, keyed by row, and the words for one's age.
local function heldWords(rows)
    local held, ageOf = ask("HeldAuctionVerdicts", rows)
    return type(held) == "table" and held or {}, ageOf
end

-- What one auction's Status reads, `{ word, lowestCopper, held, age }`: "undercut", "lowest" or
-- "left" (left alone), the figure it was judged by where one may be shown (`held` for a delivered
-- or scanned min buyout, `peer` where a guildmate's is newer), and `age()`, that figure's source and
-- age in words. By the check's
-- verdict `seen`, else the held prices' `price`; nil where neither judged it.
U.WORDS = { propose = "undercut", top_listed = "lowest", left_alone = "left" }

function U.wordOf(seen, price, ageOf)
    local word = seen ~= nil and U.WORDS[seen.verdict] or nil
    if word ~= nil then
        return { word = word, lowestCopper = seen.lowestCopper, age = function()
            local ago = seen.checkedAt ~= nil and ask("AgeSinceText", seen.checkedAt) or nil
            return ago and BBB.FormatLabel("AUC_CANCEL_LOWEST_AGE", "read %s", ago) or nil
        end }
    end
    if price == nil or (price.verdict ~= "undercut" and price.verdict ~= "lowest") then return nil end
    -- `peer`: the item's tooltip leads with a guildmate's price, not with this one.
    local peer = type(price.quote) == "table" and price.quote.fromPeer == true
    return { word = price.verdict, lowestCopper = price.lowestCopper, held = not price.live, peer = peer, age = function()
        if price.live or not callable(ageOf) then
            local ago = ask("AgeSinceText", price.at)
            return ago and BBB.FormatLabel("AUC_CANCEL_LOWEST_AGE", "read %s", ago) or nil
        end
        return ageOf(price.quote)
    end }
end

-- One auction as UndercutCounts reads it, by the check's verdict where it has one, else by the
-- held prices'.
local function judged(row, checked, held)
    local seen = row.auctionId ~= nil and checked[row.auctionId] or nil
    if seen ~= nil then return seen end
    local word = held[row]
    return { auctionId = row.auctionId, bid = (tonumber(row.bidCopper) or 0) > 0,
        verdict = word ~= nil and word.verdict == "undercut" and "propose" or nil }
end

--- How much gold each auction of `rows`, the player's list as read, has at stake where the held
--- prices call it undercut: what it asks over the cheaper price, for the whole stack.
--- `{ [auction number] = copper }`, nothing for one with a bid or left alone, and no end to it for
--- the one the player opened Undercuts for. The check reads these first.
function BBB:UndercutStakes(rows)
    local out, held, picked = {}, (heldWords(rows)), ask("CancelScanPicked")
    for _, row in ipairs(rows) do
        local id = row.auctionId
        if id ~= nil and id == picked then
            out[id] = math.huge
        elseif id ~= nil and self:UndercutCounts(judged(row, {}, held)) then
            local lowest = tonumber(held[row].lowestCopper) or 0
            out[id] = math.max(1, ((tonumber(row.unitCopper) or 0) - lowest)
                * (tonumber(row.count) or 1))
        end
    end
    return out
end

-- ── The count ───────────────────────────────────────────────────────────────

-- The list the house sent this visit, or nil.
local function houseList()
    if not U.houseOpen then return nil end
    local snapshot = ask("AHOwnedSnapshot")
    if type(snapshot) ~= "table" or type(snapshot.rows) ~= "table" or snapshot.current == false then
        return nil
    end
    return snapshot.rows
end

local function countAtHouse(self, rows)
    local checked, count, words = ask("AHCancelVerdicts") or {}, 0, {}
    local held, ageOf = nil, nil
    for _, row in ipairs(rows) do
        local id = row.auctionId
        if row.saleStatus ~= 1 and ask("AHCancelLeaving", id) ~= true then
            -- A website task that cancels by another rule read no price: its verdict counts for
            -- Cancel next and gives no word.
            local seen = id ~= nil and checked[id] or nil
            if seen ~= nil and seen.rule ~= "undercut" then seen = nil end
            if held == nil and seen == nil then held, ageOf = heldWords(rows) end
            if self:UndercutCounts(judged(row, checked, held or {})) then count = count + 1 end
            if id ~= nil then words[id] = U.wordOf(seen, seen == nil and held[row] or nil, ageOf) end
        end
    end
    U.words = words
    return count
end

--- The player's auctions as last read at the house, with what became of each since:
--- `{ rows, at, partial }`, or nil where none was ever read. A row carries itemId, itemSuffix,
--- link, count, total, unitCopper, endsAt, band, auctionId, bid; `status`: "undercut" where
--- Cancel next would take it (`undercut` says so too), "bid" for one undercut that has a bid,
--- "lowest" or "left" (left alone) where a price judges it, "some" for a stack part of which sold
--- (`sold` beside any word) that is not undercut, "sold" with `due`, `exact` and the `net` it
--- brings while its gold is on the way, "ended" until `leaves`, or nil; and `say`, what its word
--- rests on (U.wordOf).
--- Undercut first, then the soonest to end, then what sold, then what ended. At the house the
--- words are the count's own; away from it a price read after the list was judges an auction,
--- else the last look at the house this session.
function BBB:OwnAuctionRows()
    local reading = ask("DashboardOwnListings")
    if type(reading) ~= "table" then return nil end
    local now = ask("ServerNow")
    local rows, up, over = {}, {}, {}
    for _, cells in ipairs(reading.rows or {}) do
        local count, total = tonumber(cells[2]) or 1, tonumber(cells[3]) or 0
        local flags = type(cells[8]) == "string" and cells[8] or ""
        local suffix = tonumber(cells[6]) or 0
        rows[#rows + 1] = { itemId = cells[1], count = count, total = total,
            unitCopper = math.floor(total / math.max(count, 1)), band = cells[4],
            endsAt = cells[5], itemSuffix = suffix, auctionId = cells[7],
            -- The version's item string on WoW Forever, the plain item's on Retail, where the held
            -- prices judge an item of one version alone (UI/Auctioning.lua heldKey).
            link = ask("ItemVersionString", cells[1], suffix)
                or (suffix == 0 and "item:" .. cells[1]) or nil,
            bid = flags:find("b", 1, true) ~= nil, neutral = flags:find("n", 1, true) ~= nil }
    end
    local standing, byNumber, out = ask("SaleNoticesStanding", rows) or {}, {}, {}
    for _, row in ipairs(rows) do
        local became = standing[row]
        if row.auctionId ~= nil then byNumber[row.auctionId] = row end
        if became == "ended" or ((became == nil or became == "some") and row.endsAt ~= nil and now ~= nil
            and row.endsAt <= now) then
            over[#over + 1] = row
            row.leaves = row.endsAt ~= nil and row.endsAt + U.ENDED_SECONDS or nil
            if row.leaves == nil or now == nil or now < row.leaves then
                row.status = "ended"
                out[#out + 1] = row
            end
        elseif became == nil or became == "some" then
            row.status = became
            up[#up + 1], out[#out + 1] = row, row
        end
    end
    U.judgeListed(self, up, reading.at, over)
    local coming = ask("SaleNoticesComing")
    for _, entry in ipairs(type(coming) == "table" and coming.entries or {}) do
        local row = not entry.some and entry.auction ~= nil and byNumber[entry.auction] or nil
        if not entry.some then
            local unit = entry.unit or (row ~= nil and row.unitCopper) or nil
            out[#out + 1] = { itemId = entry.id, name = entry.name, count = entry.qty,
                unitCopper = unit or 0, total = unit ~= nil and unit * entry.qty or 0,
                itemSuffix = row ~= nil and row.itemSuffix or 0, link = row ~= nil and row.link or nil,
                auctionId = entry.auction, status = "sold", due = entry.due, exact = entry.exact,
                net = entry.net }
        end
    end
    local rank = { sold = 3, ended = 4 }
    for i, row in ipairs(out) do
        row.at, row.rank = i, rank[row.status] or (row.undercut and 1 or 2)
    end
    table.sort(out, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        local ae, be = a.due or a.endsAt or math.huge, b.due or b.endsAt or math.huge
        if ae ~= be then return ae < be end
        return a.at < b.at
    end)
    return { rows = out, at = reading.at, partial = reading.partial }
end

-- Whether `price`, which calls `row` undercut, may be what an auction of the player's own asked
-- whose time ran out after that price was read (`over`, those that ended). A sale, a cancel and an
-- end the game told of stand such a price down themselves (SaleNotices.lua takeOff); nothing tells
-- of one that ran out while the player was away.
function U.ownOver(price, row, over)
    if price.live or price.verdict ~= "undercut" then return false end
    for _, gone in ipairs(over) do
        if gone.itemId == row.itemId and gone.itemSuffix == row.itemSuffix and not gone.neutral
            and gone.unitCopper == price.lowestCopper and gone.endsAt ~= nil
            and price.at <= gone.endsAt then
            return true
        end
    end
    return false
end

-- The words and the count's own mark on the auctions still up.
function U.judgeListed(self, rows, readAt, over)
    local held, ageOf = {}, nil
    if houseList() == nil then
        local asked = {}
        for _, row in ipairs(rows) do
            -- A price of the faction's house says nothing of an auction at a neutral one.
            if not row.neutral then asked[#asked + 1] = row end
        end
        held, ageOf = heldWords(asked)
    else
        self:UndercutHeldCount()
    end
    for _, row in ipairs(rows) do
        local price = held[row]
        if price ~= nil and (not (tonumber(price.at) and tonumber(readAt) and price.at > readAt)
            or U.ownOver(price, row, over)) then
            price = nil
        end
        local say = U.wordOf(nil, price, ageOf) or (row.auctionId ~= nil and U.words[row.auctionId]) or nil
        if say ~= nil then
            row.say, row.sold = say, row.status == "some" or nil
            row.undercut = self:UndercutCounts({ auctionId = row.auctionId, bid = row.bid,
                verdict = say.word == "undercut" and "propose" or nil })
            local word = say.word
            -- An undercut one Cancel next leaves out reads as it does on Undercuts.
            if word == "undercut" and not row.undercut then
                word = self:UndercutSkipped(row.auctionId) and "left" or "bid"
            end
            if row.status == nil or row.undercut then row.status = word end
        end
    end
end

local function countAway(self)
    local listed, count = self:OwnAuctionRows(), 0
    for _, row in ipairs(listed ~= nil and listed.rows or {}) do
        if row.undercut then count = count + 1 end
    end
    return count
end

--- How many of the player's auctions Cancel next would take: at the house by the check where one
--- read them on this visit and by the held prices for the rest, away from it over the list as
--- last read (OwnAuctionRows). Then whether the house sent the list on this visit. 0 where none
--- is undercut or nothing prices them.
function BBB:UndercutHeldCount()
    local now = frameNow()
    if U.dirty or now == nil or U.countedAt == nil or now - U.countedAt >= U.STANDS_SECONDS then
        U.dirty, U.countedAt = false, now
        local rows = houseList()
        U.live = rows ~= nil
        U.count = rows ~= nil and countAtHouse(self, rows) or countAway(self)
    end
    return U.count, U.live
end

-- ── Who is told ─────────────────────────────────────────────────────────────

-- The Undercuts tab carries the number once the house has sent the list, and keeps the width of
-- its longest one, so no tab moves as it changes (UI/AHDock.lua SetDockTabWord).
function U.tabWords()
    if not U.live or U.count < 1 then return nil end
    return BBB.FormatLabel("UI_DOCK_TAB_UNDERCUTS_COUNT", "Undercuts (%d)", U.count)
end

function U.widestTab()
    return BBB.FormatLabel("UI_DOCK_TAB_UNDERCUTS_COUNT", "Undercuts (%d)", 99)
end

function U.paintTab()
    local UI = BBB.UI
    if type(UI) ~= "table" or not callable(UI.SetDockTabWord) then return false end
    local said = U.tabWords()
    if U.told and U.said == said then return true end
    U.told, U.said = true, said
    return (pcall(UI.SetDockTabWord, "cancel", U.tabWords, U.widestTab))
end

--- `fn()` after the count may have moved while `shown()` says that what `fn` paints is on screen
--- (none: always). A surface out of sight asks for the count as it opens.
function BBB:UndercutsWatch(fn, shown)
    if not callable(fn) then return false end
    U.watchers[#U.watchers + 1] = { fn = fn, shown = callable(shown) and shown or nil }
    return true
end

local function watches(watcher)
    if watcher.shown == nil then return true end
    local ok, shown = pcall(watcher.shown)
    return ok and shown == true
end

local function tell()
    U.queued = false
    U.dirty = true
    BBB:UndercutHeldCount()
    U.paintTab()
    for i = 1, #U.watchers do
        if watches(U.watchers[i]) then pcall(U.watchers[i].fn) end
    end
end

--- Something the count rests on moved. Where the house is open or a watcher is on screen it is
--- counted again on the next frame, once a burst; else by whoever asks next.
function BBB:UndercutsChanged()
    U.dirty = true
    if U.queued then return end
    local wanted = U.houseOpen
    for i = 1, #U.watchers do wanted = wanted or watches(U.watchers[i]) end
    if not wanted then return end
    U.queued = true
    if not BBB.ClientAfter(0, tell) then tell() end
end

-- ── What a cancel loses ─────────────────────────────────────────────────────

-- What this character's booked posts of the last two days paid, by item, count and price each:
-- the deposit, or false where two alike paid different ones (another length) or one was never
-- read. A post of several pieces in one press is that many auctions of one.
local function deposits()
    local revision, now = ask("LedgerRevision"), ask("ServerNow")
    local kept = U.booked
    if type(now) ~= "number" then return {} end
    if kept ~= nil and kept.revision == revision and now - kept.at < U.STANDS_SECONDS then
        return kept.paid
    end
    local paid = {}
    local function note(id, count, unit, deposit)
        local key = ("%d:%d:%.0f"):format(id, count, unit)
        if deposit < 1 or deposit % 1 ~= 0 or (paid[key] ~= nil and paid[key] ~= deposit) then
            deposit = false
        end
        paid[key] = deposit
    end
    local player = BBB.ClientCall(rawget(_G, "UnitName"), "player")
    local summary = type(player) == "string" and ask("LedgerSummary",
        { kind = "post_observed", character = player, since = now - U.POST_SECONDS }) or nil
    for _, row in ipairs(type(summary) == "table" and summary.rows or {}) do
        local id, count = tonumber(row.itemId), tonumber(row.qty)
        local total, deposit = tonumber(row.gross) or 0, tonumber(row.cost) or 0
        if id and count and count > 0 and total > 0 and total % count == 0 then
            note(id, count, total / count, deposit)
            if count > 1 then note(id, 1, total / count, deposit / count) end
        end
    end
    U.booked = { revision = revision, at = now, paid = paid }
    return paid
end

--- The deposit the player paid for an auction of `count` of `itemId` at `unitCopper` each, by
--- the addon's own record of the posts it made: a figure only where every booked post alike
--- agrees on it, else nil.
function BBB:AuctionDepositPaid(itemId, count, unitCopper)
    itemId, count, unitCopper = tonumber(itemId), tonumber(count), tonumber(unitCopper)
    if itemId == nil or count == nil or unitCopper == nil or unitCopper < 1 then return nil end
    return deposits()[("%d:%d:%.0f"):format(itemId, count, unitCopper)] or nil
end

-- ── Events ──────────────────────────────────────────────────────────────────

-- New prices order what the check still has to read, and count again.
local function repriced()
    ask("AHCancelScanReorder")
    BBB:UndercutsChanged()
end
if callable(BBB.RegisterPriceSourcesListener) then BBB:RegisterPriceSourcesListener(repriced) end
if callable(BBB.RegisterScanSnapshotListener) then BBB:RegisterScanSnapshotListener(repriced) end

do
    local function moved() BBB:UndercutsChanged() end
    local handlers = {
        -- The list is still to come, and until then the tab carries no number; it is told the
        -- widest it will ever say before its row is first laid out.
        AUCTION_HOUSE_SHOW = function()
            U.houseOpen, U.dirty = true, true
            U.paintTab()
        end,
        AUCTION_HOUSE_CLOSED = function()
            U.houseOpen, U.live = false, false
            U.paintTab()
            moved()
        end,
        OWNED_AUCTIONS_UPDATED = moved,
        AUCTION_CANCELED = moved,
    }
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", function(_, event) handlers[event]() end)
        for event in pairs(handlers) do pcall(frame.RegisterEvent, frame, event) end
    end
end
