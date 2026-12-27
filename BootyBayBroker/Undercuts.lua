-- Undercuts.lua — Retail and WoW Forever (_Mainline.toc alone lists this file): which of the
-- player's own auctions are undercut, counted one way for every surface that says a number: the
-- Undercuts tab, the head of its list, the My auctions row of the sidebar and the minimap hover.
-- At the house a verdict of this visit's check (AHCancel.lua) stands in for the held prices'
-- (UI/Auctioning.lua HeldAuctionVerdicts); away from it the list as last read is judged by prices
-- read since. It also holds what the check asks first, which auctions the player left alone and
-- what cancelling one loses. The lists the player's other characters left at the house are judged by
-- the same rule, and never enter a number. It asks the game nothing and arms no press.

local _, BBB = ...

local U = {
    -- By auction number, until logout or a `/reload`, so neither a rescan nor the next visit
    -- proposes them again.
    skipped = {},
    count = 0, live = false, countedAt = nil, dirty = true,
    houseOpen = false, queued = false, watchers = {},
    -- What the last look at the faction's house (false) and at another (true) said of each auction there, by
    -- number, for the session: `{ word, lowestCopper, age }` (U.wordOf), false for nothing; and which of the
    -- two was the last.
    words = { [false] = {}, [true] = {} }, house = false,
}

-- A count this old is made again even if nothing moved: an auction can end, and a held price can
-- grow too old to judge by.
U.STANDS_SECONDS = 60
-- The longest an auction runs, so an older post cannot be one still up.
U.POST_SECONDS = 2 * 86400
-- How long an ended auction is still listed as ended.
U.ENDED_SECONDS = 86400
-- How long the letter with its goods or its gold keeps.
U.LETTER_SECONDS = 30 * 86400

local function callable(value) return type(value) == "function" end

local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c
end

local function frameNow()
    local read = rawget(_G, "GetTime")
    local ok, at = false, nil
    if callable(read) then ok, at = pcall(read) end
    return ok and type(at) == "number" and at or nil
end

-- ── One rule for what counts ────────────────────────────────────────────────

function BBB:UndercutSkip(auctionId)
    if auctionId == nil then return false end
    U.skipped[auctionId] = true
    self:UndercutsChanged()
    return true
end

function BBB:UndercutSkipped(auctionId)
    return auctionId ~= nil and U.skipped[auctionId] == true
end

--- What Cancel next takes without the player picking it: undercut, not left alone, and with no bid,
--- since cancelling would then cost a fee.
function BBB:UndercutCounts(auction)
    return type(auction) == "table" and auction.verdict == "propose" and auction.bid ~= true
        and not self:UndercutSkipped(auction.auctionId)
end

-- The held prices' answers keyed by row, and the function that words one's age.
local function heldWords(rows)
    local held, ageOf = ask("HeldAuctionVerdicts", rows)
    return type(held) == "table" and held or {}, ageOf
end

-- What an auction's Status reads, by this visit's check (`seen`), else by the held prices
-- (`price`); nil where neither judged it. `held` marks a delivered or scanned min buyout, `peer`
-- that a guildmate's is newer, and `age()` words the figure's source and age.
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

local function judged(row, checked, held)
    local seen = row.auctionId ~= nil and checked[row.auctionId] or nil
    if seen ~= nil then return seen end
    local word = held[row]
    return { auctionId = row.auctionId, bid = (tonumber(row.bidCopper) or 0) > 0,
        verdict = word ~= nil and word.verdict == "undercut" and "propose" or nil }
end

--- The gold at stake in each auction the held prices call undercut, by auction number: the check
--- reads the largest first, and the one the player opened Undercuts for before all.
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
            if id ~= nil then words[id] = U.wordOf(seen, seen == nil and held[row] or nil, ageOf) or false end
        end
    end
    U.house = ask("OwnListAtHome") == false
    U.words[U.house] = words
    return count
end

-- The auctions of a list as the Dashboard kept it.
local function rowsOf(reading)
    local rows = {}
    for _, cells in ipairs(reading.rows or {}) do
        local count, total = tonumber(cells[2]) or 1, tonumber(cells[3]) or 0
        local flags = type(cells[8]) == "string" and cells[8] or ""
        local suffix = tonumber(cells[6]) or 0
        rows[#rows + 1] = { itemId = cells[1], count = count, total = total, readAt = cells.at or reading.at,
            unitCopper = math.floor(total / math.max(count, 1)), band = cells[4],
            endsAt = cells[5], itemSuffix = suffix, auctionId = cells[7],
            -- The version's item string on WoW Forever, the plain item's on Retail, where the held
            -- prices judge only an item of one version.
            link = ask("ItemVersionString", cells[1], suffix)
                or (suffix == 0 and "item:" .. cells[1]) or nil,
            bid = flags:find("b", 1, true) ~= nil, neutral = flags:find("n", 1, true) ~= nil }
    end
    return rows
end

-- Undercut first, then the soonest to end, then what sold, then what ended.
local RANK = { sold = 3, ended = 4 }

local function inOrder(rows)
    for i, row in ipairs(rows) do
        row.at, row.rank = i, RANK[row.status] or (row.undercut and 1 or 2)
    end
    table.sort(rows, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        local ae, be = a.due or a.endsAt or math.huge, b.due or b.endsAt or math.huge
        if ae ~= be then return ae < be end
        return a.at < b.at
    end)
    return rows
end

--- The player's auctions as last read at the house: undercut first, then the soonest to end, then
--- sold, then ended; nil where none was ever read. `status` is "undercut" (Cancel next would take
--- it), "bid" (undercut, with a bid), "lowest", "left" (left alone), "some" (part of the stack
--- sold), "sold" (with `due`, `exact` and `net` while its gold is on the way), "ended" or nil.
--- `say` is what the word rests on (`U.wordOf`).
function BBB:OwnAuctionRows()
    local reading = ask("DashboardOwnListings")
    if type(reading) ~= "table" then return nil end
    local now = ask("ServerNow")
    local rows, up, over = rowsOf(reading), {}, {}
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
    U.judgeListed(self, up, over)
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
    return { rows = inOrder(out), at = reading.at, partial = reading.partial }
end

-- Whether the cheaper price may be the player's own auction, which ran out after that price was
-- read. Sales, cancels and ends the game told of take such a price down themselves; nothing tells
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

-- Away from the house a held price judges an auction only if it was read after the list was, else
-- the last look at the house stands.
function U.judgeListed(self, rows, over)
    local held, ageOf, looks = {}, nil, {}
    if houseList() == nil then
        held, ageOf = heldWords(rows)
        looks[2] = U.words[not U.house]
    else
        -- Cancel next takes none of another house's.
        self:UndercutHeldCount()
    end
    looks[1] = U.words[U.house]
    U.say(self, rows, over, held, ageOf, looks)
end

-- Each auction's word: by its price in `held` where that was read after the list, else by what the
-- last look at its house said of its number (`looks`, the newest first).
function U.say(self, rows, over, held, ageOf, looks)
    for _, row in ipairs(rows) do
        local price = held[row]
        if price ~= nil and (not (tonumber(price.at) and tonumber(row.readAt) and price.at > row.readAt)
            or U.ownOver(price, row, over)) then
            price = nil
        end
        local say = U.wordOf(nil, price, ageOf)
        for _, words in ipairs(row.auctionId ~= nil and looks or {}) do
            if say == nil then say = words[row.auctionId] end
        end
        if say then
            row.say, row.sold = say, row.status == "some" or nil
            row.undercut = self:UndercutCounts({ auctionId = row.auctionId, bid = row.bid,
                verdict = say.word == "undercut" and "propose" or nil })
            local word = say.word
            -- An undercut one that Cancel next leaves out reads as it does on the Undercuts tab.
            if word == "undercut" and not row.undercut then
                word = self:UndercutSkipped(row.auctionId) and "left" or "bid"
            end
            if row.status == nil or row.undercut then row.status = word end
        end
    end
end

-- Whether `row` was over by `at`: by its own end, or by its time band where the read kept none.
local function overBy(row, at)
    if at == nil then return false end
    if row.endsAt ~= nil then return row.endsAt <= at end
    local ok, over = pcall(BBB.OwnedAuctionEnded, row.band, row.readAt, at)
    return ok and over == true
end

-- The list character `c` last read at the house, or nil where nothing of it is left to show. What it
-- heard sell and what it cancelled is off the rows, and so is one that ended once its mailbox was
-- read after that, where the goods or the gold came, or no letter is left. Those that left are also
-- added to `over`, those still up are `up`.
local function listOf(c, now, over)
    local reading, sales, mailAt = ask("DashboardListingsOf", c.key)
    if type(reading) ~= "table" or type(reading.at) ~= "number" then return nil end
    local list = { key = c.key, name = c.name, at = reading.at, partial = reading.partial, rows = {},
        up = {}, undercut = 0, ended = 0 }
    local rows = rowsOf(reading)
    local standing = ask("SaleNoticesStanding", rows, sales or "") or {}
    for _, row in ipairs(rows) do
        local became = standing[row]
        local heard = became ~= nil and became ~= "some"
        -- What it heard leave had left by the time it was last seen.
        if heard and c.seenAt ~= nil then row.endsAt = math.min(row.endsAt or c.seenAt, c.seenAt) end
        if not heard and not overBy(row, now) then
            row.status = became
            list.up[#list.up + 1], list.rows[#list.rows + 1] = row, row
        else
            over[#over + 1] = row
            if (not heard or became == "ended") and not overBy(row, mailAt)
                and not overBy(row, now - U.LETTER_SECONDS) then
                row.status, row.leaves = "ended", row.endsAt and row.endsAt + U.LETTER_SECONDS
                list.rows[#list.rows + 1], list.ended = row, list.ended + 1
            end
        end
    end
    return #list.rows > 0 and list or nil
end

-- What the player's other characters had up as each last read its list, those over since among them. Only
-- the clock moves it while this one plays, so it stands as long as a count.
local function theirs()
    local at, kept = frameNow(), U.theirs
    if kept ~= nil and at ~= nil and at - kept.at < U.STANDS_SECONDS then return kept.rows end
    local rows, characters, now = {}, ask("OwnCharacters") or {}, ask("ServerNow")
    if type(now) ~= "number" then return rows end
    for _, c in ipairs(characters) do
        local list = not c.self and listOf(c, now, rows) or nil
        for _, row in ipairs(list ~= nil and list.up or {}) do rows[#rows + 1] = row end
    end
    U.theirs = at ~= nil and #characters > 0 and { at = at, rows = rows } or nil
    return rows
end

--- The least any of them asked at `at` for the version that `row` is of, or nil for none. A price read
--- then may be that one, and the player's own characters do not undercut each other.
function BBB:OtherAuctionsAsked(row, at)
    local least = nil
    for _, other in ipairs(theirs()) do
        if other.itemId == row.itemId and other.itemSuffix == (tonumber(row.itemSuffix) or 0)
            and not other.neutral and other.unitCopper > 0 and not overBy(other, at) then
            least = math.min(least or other.unitCopper, other.unitCopper)
        end
    end
    return least
end

--- The lists the player's other characters of this side last read at the house, the character last
--- seen first: `{ { key, name, at, partial, rows, undercut, ended } }`, `at` when it was read, `rows`
--- as OwnAuctionRows answers them but never "sold", `undercut` and `ended` how many read so. `own`:
--- that answer for the one playing, where the caller has it. A price judges an auction where it was
--- read after that list and is under what every character of the player's asks for the same version.
--- No number of the player's own auctions counts these.
function BBB:OtherAuctionRows(own)
    local out, over, now = {}, {}, ask("ServerNow")
    if type(now) ~= "number" then return out end
    for _, c in ipairs(ask("OwnCharacters") or {}) do
        if not c.self then out[#out + 1] = listOf(c, now, over) end
    end
    if #out == 0 then return out end
    local asked, least = {}, {}
    local function versionOf(row) return row.itemId .. ":" .. row.itemSuffix end
    local function take(rows)
        for _, row in ipairs(rows) do
            if row.status == "ended" then
                over[#over + 1] = row
            -- A price of the faction's house says nothing of an auction at a neutral one.
            elseif row.status ~= "sold" and not row.neutral and row.unitCopper > 0 then
                asked[#asked + 1] = row
                least[versionOf(row)] = math.min(least[versionOf(row)] or math.huge, row.unitCopper)
            end
        end
    end
    own = own or self:OwnAuctionRows()
    take(own ~= nil and own.rows or {})
    for _, list in ipairs(out) do take(list.up) end
    local held, ageOf = heldWords(asked)
    for row, price in pairs(held) do
        if price.verdict == "undercut" and (tonumber(price.lowestCopper) or 0) >= least[versionOf(row)] then
            held[row] = nil
        end
    end
    for _, list in ipairs(out) do
        U.say(self, list.up, over, held, ageOf, {})
        for _, row in ipairs(list.up) do
            if row.undercut then list.undercut = list.undercut + 1 end
        end
        list.up = nil
        inOrder(list.rows)
    end
    return out
end

local function countAway(self)
    local listed, count = self:OwnAuctionRows(), 0
    for _, row in ipairs(listed ~= nil and listed.rows or {}) do
        if row.undercut then count = count + 1 end
    end
    return count
end

--- At the house by this visit's check, then by the held prices; away from it over the list as last
--- read. The second answer says whether the house sent the list on this visit.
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

-- The tab keeps the width of its longest word, so no tab moves as the number changes.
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

--- `fn()` runs after the count may have moved, while `shown()` is true. A surface out of sight asks
--- for the count as it opens.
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

--- Counted again on the next frame, once a burst, while the house is open or a watcher is on
--- screen; else when somebody next asks.
function BBB:UndercutsChanged()
    U.dirty = true
    if U.queued then return end
    local wanted = U.houseOpen
    for i = 1, #U.watchers do wanted = wanted or watches(U.watchers[i]) end
    if not wanted then return end
    U.queued = true
    if not BBB.ClientAfter(0, tell) then tell() end
end

--- The house was read for `itemId`, whichever page asked (AHPost.lua steps.keepReading): the held prices'
--- word of the player's auctions of it goes by that reading, and the count with it.
function BBB:UndercutsRead(itemId)
    for _, row in ipairs(houseList() or {}) do
        if row.itemId == itemId then return self:UndercutsChanged() end
    end
end

-- ── What a cancel loses ─────────────────────────────────────────────────────

-- The deposits this character's posts of the last two days paid, by item, count and price each;
-- false where two alike paid different ones or one was never read. A post of several pieces in one
-- press is that many auctions of one.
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
    local player = ask("GetPlayerName")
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

--- From the addon's own record of its posts; nil unless every booked post alike agrees.
function BBB:AuctionDepositPaid(itemId, count, unitCopper)
    itemId, count, unitCopper = tonumber(itemId), tonumber(count), tonumber(unitCopper)
    if itemId == nil or count == nil or unitCopper == nil or unitCopper < 1 then return nil end
    return deposits()[("%d:%d:%.0f"):format(itemId, count, unitCopper)] or nil
end

-- ── Events ──────────────────────────────────────────────────────────────────

-- New prices also reorder what the check still has to read.
local function repriced()
    ask("AHCancelScanReorder")
    BBB:UndercutsChanged()
end
if callable(BBB.RegisterPriceSourcesListener) then BBB:RegisterPriceSourcesListener(repriced) end
if callable(BBB.RegisterScanSnapshotListener) then BBB:RegisterScanSnapshotListener(repriced) end

do
    local function moved() BBB:UndercutsChanged() end
    local handlers = {
        -- The tab is told its widest word before its row is first laid out; the number waits for
        -- the list.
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
