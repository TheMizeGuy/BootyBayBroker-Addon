-- Holdings.lua — Retail and WoW Forever (`_Mainline.toc` alone lists it): everything the player's
-- characters of this side hold in bags, bank, mailbox and auctions, one row an item, and on WoW
-- Forever one a version where a record names it. UI/ViewHoldings.lua draws it in the Ledger, and
-- "/bbb find" answers from it in chat. It is read off what the Dashboard keeps and valued as the
-- Dashboard's Item value is, a few milliseconds a frame, and stands only while something shows it.

local _, BBB = ...

local H = {
    -- The most one frame does, in rows gone over, a price asked counting as PRICE of them. The
    -- client's own clock ends the frame sooner where it has one.
    WORK = 3000, PRICE = 12, MS = 4,
    -- Items one read asks the client to load, for a name or a merchant's price: its waiting set holds 256.
    ASKS = 100,
    -- A listing may have ended since its character was read this many seconds ago.
    STALE = 60,
    -- How many items "/bbb find" answers for, how many holders one line names, and the seconds it
    -- waits for the next name the client is still loading.
    FOUND = 3, NAMED = 6, WAIT = 2,
}

local function callable(value) return type(value) == "function" end

local function label(key, fallback) return BBB.LocaleLabel(key, fallback) end

local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b, c, d, e = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c, d, e
end

local function text(value)
    value = BBB.PlainValue(value)
    return type(value) == "string" and value ~= "" and value or nil
end

local function grouped(count)
    local digits = ("%.0f"):format(count)
    return callable(BBB.GroupDigits) and BBB.GroupDigits(digits) or digits
end

-- ── A read, a part a frame ──────────────────────────────────────────────────

local function clock()
    local read = rawget(_G, "debugprofilestop")
    if not callable(read) then return nil end
    local ok, ms = pcall(read)
    ms = ok and BBB.PlainValue(ms) or nil
    return type(ms) == "number" and ms or nil
end

-- `work` more done in this frame, which ends where it has done its share.
local function spend(job, work)
    job.work, job.since = job.work + work, job.since + work
    if job.whole or job.since < 32 then return end
    job.since = 0
    local now = clock()
    if job.work >= H.WORK
        or (now ~= nil and job.began ~= nil and (now < job.began or now - job.began >= H.MS)) then
        coroutine.yield()
    end
end

local function turn(job)
    if job.stopped then return end
    job.began, job.work, job.since = clock(), 0, 0
    local ok, fault = coroutine.resume(job.co)
    if not ok then
        BBB.ClientFault(fault)
        job.list = nil
    elseif coroutine.status(job.co) ~= "dead" then
        if BBB.ClientAfter(0, function() turn(job) end) then return end
        job.whole = true
        return turn(job)
    end
    job.finished = true
    job.options.done(job.list, job.fresh == true)
end

-- ── What a character holds ──────────────────────────────────────────────────

-- The version a stored row names: a listing's own, or the one a bound copy's link carries. Nil
-- where it names none, and on a client whose items come in none.
local function versionOf(model, row)
    if not callable(BBB.ItemVersionName) then return nil end
    local suffix = tonumber(row.suffix) or 0
    if suffix == 0 and row.link ~= nil then
        suffix = model.versions[row.link]
        if suffix == nil then
            local _, named = ask("ItemVersionOfLink", row.link)
            suffix = tonumber(named) or 0
            model.versions[row.link] = suffix
        end
    end
    return suffix > 0 and suffix or nil
end

local function itemOf(model, row)
    local suffix = versionOf(model, row)
    local key = row.retailKey or row.itemId * 1000000 + (suffix or 0)
    local item = model.byKey[key]
    if item == nil then
        item = { at = #model.items + 1, itemId = row.itemId, suffix = suffix, holds = {},
            retailKey = row.retailKey,
            link = suffix and (row.link or text(ask("ItemVersionString", row.itemId, suffix))) or nil }
        model.byKey[key], model.items[item.at] = item, item
    end
    return item
end

-- The copies of an item one value holds for, as the Dashboard tells them apart: bound or not,
-- whose holder disenchants, and a bound copy's own link.
local function copiesOf(model, row)
    local copies = model.byValue[row.key]
    if copies == nil then
        copies = { at = #model.copies + 1, itemId = row.itemId, bound = row.isBound == true,
            knows = row.disenchants, link = row.link, noValue = row.noValue, retailKey = row.retailKey }
        model.byValue[row.key], model.copies[copies.at] = copies, copies
    end
    return copies
end

-- One character's goods read again, put in the place of what it held in one step, so a read cut
-- short leaves the last one whole.
local function readGoods(job, who)
    local model = job.model
    local places, items, holds, said = {}, {}, {}, {}
    local pending = who.regional and {} or nil
    for _, reading in ipairs(ask("DashboardHeldRows", who.key, who.regional, pending) or {}) do
        places[reading.place] = reading.at or false
        said[#said + 1] = reading.place
        spend(job, #reading.rows)
        local seen = {}
        for _, row in ipairs(reading.rows) do
            local item, copies = itemOf(model, row), copiesOf(model, row)
            local key = item.at * 2 ^ 24 + copies.at
            local hold = seen[key]
            if hold == nil then
                hold = { place = reading.place, count = 0, sent = row.at, copies = copies }
                seen[key], holds[#holds + 1], items[#items + 1] = hold, hold, item
            elseif hold.sent and row.at and row.at < hold.sent then
                hold.sent = row.at
            end
            hold.count = hold.count + row.count
            spend(job, 1)
        end
    end
    for i, hold in ipairs(holds) do
        said[#said + 1] = ("%d.%d.%.0f"):format(items[i].at, hold.copies.at, hold.count)
        spend(job, 1)
    end
    local mark = table.concat(said, ";")
    who.pending = pending and next(pending) and pending or nil
    who.places, who.readAt = places, ask("ServerNow") or 0
    if who.mark == mark then return end
    who.mark = mark
    for _, item in ipairs(who.items) do item.holds[who.key] = nil end
    for i, hold in ipairs(holds) do
        local list = items[i].holds[who.key]
        if list == nil then
            list = {}
            items[i].holds[who.key] = list
        end
        list[#list + 1] = hold
    end
    who.items, model.moved = items, true
end

-- Whether a character's goods may have moved since they were read: the one playing's at the
-- caller's word (`mine`), another's where a record of it is a new one or a listing's time went on.
local function mayHaveMoved(job, who, records)
    if who.mark == nil or who.pending then return true end
    if who.current then return job.options.mine == true end
    for i = 1, 4 do
        if who.records[i] ~= records[i] then return true end
    end
    return who.places.auctions ~= nil and (ask("ServerNow") or 0) - who.readAt >= H.STALE
end

-- False where the game names no character: whose goods are on record is not known then.
local function readPeople(job)
    local model, people, here = job.model, {}, {}
    local heads = ask("DashboardHeldCharacters")
    if heads == nil then return false end
    for i, head in ipairs(heads) do
        local who = model.who[head.key]
        if who == nil then
            who = { key = head.key, items = {}, places = {} }
            model.who[head.key] = who
        end
        here[head.key], people[i] = true, who
        who.name, who.current = head.name, head.current
        if who.regional ~= head.regional or mayHaveMoved(job, who, head.records) then
            who.regional = head.regional
            readGoods(job, who)
            who.records = head.records
        end
        spend(job, 1)
    end
    for key, who in pairs(model.who) do
        if not here[key] then
            for _, item in ipairs(who.items) do item.holds[key] = nil end
            model.who[key], model.moved = nil, true
        end
    end
    model.people = people
    ask("CallOwnCharacters", people)
    return true
end

-- ── What it is worth ────────────────────────────────────────────────────────

-- `asks`: what this read has asked the client to load (BBB:ValueItemCounts).
local function valueOf(copies, asks)
    return ask("HeldCopyValue", copies.itemId, copies.bound or nil, copies.knows, copies.link,
        copies.noValue, asks, copies.retailKey)
end

-- What one of each kind of copy counts for, as the Dashboard counts it: nothing while prices are
-- switched off or no source is open, a bound copy included.
local function readValues(job)
    local model, options = job.model, job.options
    if not options.prices then return end
    local open = BBB.IN_GAME_PRICE_DELIVERY_ENABLED and #model.copies > 0
        and type(ask("ValueItemCounts", { { itemId = model.copies[1].itemId, count = 1 } }, job.asks)) == "number"
    local again = options.reprice or open ~= model.open
    model.open, model.pending = open, nil
    for _, who in ipairs(model.people) do
        if who.pending then
            model.pending = model.pending or {}
            for id in pairs(who.pending) do model.pending[id] = true end
        end
    end
    if model.pending then BBB.Warband.requestStacks(model.pending, job.asks) end
    for _, copies in ipairs(model.copies) do
        if again or copies.pending or not copies.asked then
            local copper, basis, quote, pending, figure
            if open then copper, basis, quote, pending, figure = valueOf(copies, job.asks) end
            local unit = type(copper) == "number" and copper > 0 and copper or nil
            local stamp = unit and type(quote) == "table" and ask("QuoteFigureStamp", quote, figure or basis)
                or nil
            if copies.unit ~= unit or copies.stamp ~= stamp or copies.basis ~= (unit and basis) then
                model.moved = true
            end
            copies.unit, copies.stamp, copies.basis = unit, stamp, unit and basis
            copies.asked, copies.pending = true, pending == true
            -- An auction price that is of any version of the item, not of the copy's own.
            copies.anyVersion = unit ~= nil and not copies.bound and type(quote) == "table"
                and quote.variantExact ~= true
            spend(job, H.PRICE)
        end
        if copies.pending then
            model.pending = model.pending or {}
            model.pending[copies.itemId] = true
        end
    end
end

--- Which of two kinds of copies counts at the older price; one without a price is neither.
function H.older(a, b)
    if b == nil or b.stamp == nil then return a end
    return (a == nil or b.stamp < a.stamp) and b or a
end

--- The source and age of the price `copies` count at, in that price's own words; nil for a
--- merchant's.
function H.ageOf(copies)
    local _, basis, quote, _, figure = valueOf(copies)
    if type(quote) ~= "table" then return nil end
    return text(ask("PriceAgeText", quote, figure or basis, true, true))
end

-- ── What it is called ───────────────────────────────────────────────────────

-- The client's name for an item it holds. One it does not hold is not asked by name, which would
-- load it past any count.
local function cachedName(itemId)
    local items = rawget(_G, "C_Item")
    if type(items) ~= "table" then return nil end
    local cached, byId = items.IsItemDataCachedByID, items.GetItemNameByID
    if not callable(cached) or not callable(byId) then return nil end
    local ok, held = pcall(cached, itemId)
    if not ok or BBB.PlainValue(held) ~= true then return nil end
    local read, name = pcall(byId, itemId)
    return read and text(name) or nil
end

-- An item's whole name, the client's (`base`, where the caller has it) or else the one the addon
-- saved, and the end of a version's that is never cut. Answers whether it has one.
local function nameItem(item, base)
    base = base or cachedName(item.itemId)
    if item.retailKey and callable(BBB.RetailVariantName) then
        local whole, _, compact = BBB.RetailVariantName(item.retailKey, base)
        if whole and compact then
            item.name, item.tail = whole, BBB.JoinSeparator() .. compact
            return true
        end
    end
    if base ~= nil and item.suffix ~= nil then
        local whole, _, tail = ask("ItemVersionName", item.itemId, item.suffix)
        item.name, item.tail = text(whole) or base, text(tail)
        return true
    end
    local saved = base == nil and text(ask("SavedItemName", item.itemId)) or nil
    saved = saved and text(BBB.SafeEcho(saved, 96)) or nil
    item.name = base or saved
    if saved ~= nil and item.suffix ~= nil then
        item.name = text(ask("ItemVersionCompose", saved, item.suffix)) or saved
        if item.name:find(saved .. " ", 1, true) == 1 then item.tail = item.name:sub(#saved + 1) end
    end
    return item.name ~= nil
end

local function readNames(job)
    local model, asks, arrived, wait = job.model, job.asks, job.options.arrived, job.options.wait
    model.unnamed = 0
    for _, item in ipairs(model.items) do
        if item.name == nil then
            local named, id = nameItem(item), item.itemId
            if not named and arrived ~= nil and (asks[id] or asks.count < H.ASKS) and not item.asked
                and (type(wait) ~= "number" or wait == id) then
                item.asked = true
                if not asks[id] then asks[id], asks.count = true, asks.count + 1 end
                job.asked[#job.asked + 1] = item
                local said = text(BBB.UI.ItemName(item.itemId, arrived))
                named = said ~= nil and nameItem(item, said)
            end
            if named then model.moved = true else model.unnamed = model.unnamed + 1 end
        end
        spend(job, 1)
    end
end

-- Whether an item is still without a name that may come.
local function unanswered(item) return item.name == nil and not BBB.UI.ItemRefused(item.itemId) end

local function seconds()
    local now = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    return type(now) == "number" and now or 0
end

-- The names asked for are waited for a frame at a time, until the client has answered for each or
-- H.WAIT seconds brought none.
local function waitForNames(job)
    local since = seconds()
    while job.options.wait and not job.whole and seconds() - since < H.WAIT do
        local coming = false
        for _, item in ipairs(job.asked) do coming = coming or unanswered(item) end
        if not coming then return end
        coroutine.yield()
        if job.arrivals then
            job.arrivals, job.asks, since = nil, { count = 0 }, seconds()
            readNames(job)
        end
    end
end

-- ── The list one pick shows ─────────────────────────────────────────────────

local function byWorth(a, b)
    local x, y = a.worth or 0, b.worth or 0
    if x ~= y then return x > y end
    if a.held ~= b.held then return a.held > b.held end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    if a.item.retailKey ~= b.item.retailKey then return (a.item.retailKey or "") < (b.item.retailKey or "") end
    return (a.item.suffix or 0) < (b.item.suffix or 0)
end

-- Runs merged pair by pair, so a long list is not put in order in one frame.
local function ordered(job, rows)
    local n, width, from, to = #rows, 1, rows, {}
    while width < n do
        for low = 1, n, 2 * width do
            local i, j = low, low + width
            local middle, stop = math.min(j, n + 1), math.min(j + width, n + 1)
            for k = low, stop - 1 do
                if j < stop and (i >= middle or byWorth(from[j], from[i])) then
                    to[k], j = from[j], j + 1
                else
                    to[k], i = from[i], i + 1
                end
                if k % 4 == 0 then spend(job, 1) end
            end
        end
        from, to, width = to, from, 2 * width
    end
    return from
end

-- The copies a row's Each stands for: one that can be sold before a bound one, and of two the
-- dearer.
local function leads(copies, lead)
    if lead == nil then return true end
    if lead.bound ~= copies.bound then return lead.bound end
    local a, b = copies.unit or 0, lead.unit or 0
    return a > b or a == b and copies.at < lead.at
end

-- Of two holders of an item the one that stands first: who has the most, then the one playing.
local function mostFirst(a, b)
    if a.count ~= b.count then return a.count > b.count end
    if a.who ~= b.who then
        if a.who.current ~= b.who.current then return a.who.current == true end
        return a.who.key < b.who.key
    end
    return (a.place or "") < (b.place or "")
end

local tried = {}

-- `row.top`, the first of its holders, as one of them is counted up. A character's holds of an item
-- lie place by place (readGoods).
local function standFirst(row, who, place, n)
    tried.who, tried.place, tried.count = who, place, n
    if row.top == nil or mostFirst(tried, row.top) then row.top = { who = who, place = place, count = n } end
end

local function count(row, item, who, byPlace)
    local place, here = nil, 0
    for _, hold in ipairs(item.holds[who.key]) do
        local copies, n = hold.copies, hold.count
        row = row or { item = item, itemId = item.itemId, name = item.name, link = item.link,
            held = 0, bound = 0 }
        row.held = row.held + n
        if copies.bound then row.bound = row.bound + n end
        if copies.unit ~= nil then
            row.worth = (row.worth or 0) + copies.unit * n
            if copies.bound then row.boundWorth = (row.boundWorth or 0) + copies.unit * n end
            row.oldest = H.older(row.oldest, copies)
        end
        if leads(copies, row.lead) then row.lead = copies end
        if byPlace and hold.place ~= place then place, here = hold.place, 0 end
        here = here + n
        standFirst(row, who, place, here)
    end
    return row
end

-- The list a read hands to `done`, its rows the most worth first. A row's `each` is what one of the
-- copies `lead` is worth, nil where nothing prices them; `worth` sums only what has a price;
-- `oldest` is the copies at the oldest price; `top` is the first of its holders.
local function fold(job)
    local model, scope = job.model, job.options.scope
    local list = { model = model, scope = scope, people = model.people, rows = {}, unread = {} }
    for _, who in ipairs(model.people) do
        if (scope == nil or who.key == scope) and who.places.bank == nil then
            list.unread[#list.unread + 1] = who
        end
    end
    for _, item in ipairs(model.items) do
        local row, held = nil, 0
        if scope ~= nil then
            row = item.holds[scope] and count(nil, item, model.who[scope], true)
        else
            for key in pairs(item.holds) do
                local who = model.who[key]
                row, held = count(row, item, who, who.current), held + 1
            end
        end
        if row then
            row.each = row.lead.unit
            list.rows[#list.rows + 1] = row
            if row.worth ~= nil then list.worth = (list.worth or 0) + row.worth end
            list.oldest = H.older(list.oldest, row.oldest)
        end
        spend(job, 1 + held)
    end
    list.rows = ordered(job, list.rows)
    model.moved = nil
    return list
end

--- Read it all, a part a frame, and call `done(list, fresh)` once it stands, `list` nil where
--- nothing could be read: in this call where one frame holds it, and never once the caller sets
--- `stopped` on the job this answers. `model` is an earlier job's, whose reading stands but for
--- what its records moved, the goods of the one playing (`mine`) and every price (`reprice`);
--- `options.list`, the last answer, is given again where nothing moved (`fresh` false). `wait`
--- (true, or one item's id) waits for the names still loading; without it `arrived(itemId)` is
--- called as each comes.
function H.read(options)
    local model = options.model or { who = {}, people = {}, items = {}, byKey = {}, copies = {},
        byValue = {}, versions = {}, unnamed = 0 }
    local job = { options = options, model = model, asked = {}, asks = { count = 0 } }
    if options.wait then options.arrived = function() job.arrivals = true end end
    job.co = coroutine.create(function()
        if not readPeople(job) then return end
        readValues(job)
        if model.moved or model.unnamed > 0 then readNames(job) end
        waitForNames(job)
        local last = options.list
        if last ~= nil and not model.moved and last.scope == options.scope then
            job.list = last
            return
        end
        job.list, job.fresh = fold(job), true
    end)
    turn(job)
    return job
end

--- Why nothing could be read, where the game does not name the character's realm or details, in the
--- words that say what it pauses (Notices.lua); nil for any other cause.
function H.whyUnread()
    local health = ask("IdentityHealth")
    return type(health) == "table" and text(ask("IdentitySentence", health.fault, health.prices)) or nil
end

-- ── What a search finds ─────────────────────────────────────────────────────

--- The words a row is listed under: its name, or its number while it has none.
function H.nameOf(row)
    return row.name or BBB.FormatLabel("UI_LEDGER_ITEM_FALLBACK", "Item %d", row.itemId)
end

local function wordsOf(row)
    local item = row.item
    if item.words == nil and item.name ~= nil then item.words = BBB.UI.SearchFold(item.name) end
    return item.words or BBB.UI.SearchFold(H.nameOf(row))
end

local NONE = {}

-- The whole name of every version a named item may be where its record names none, as a search
-- spells them, put together once: a word that nothing answers is held against all of them.
local function versionNames(item)
    if item.versions == nil then
        local names = {}
        if item.suffix == nil then ask("ItemSuffixList", item.itemId, names) end
        for i, suffix in ipairs(names) do
            names[i] = BBB.UI.SearchFold(ask("ItemVersionCompose", item.name, suffix) or "")
        end
        item.versions = table.concat(names, "\n")
    end
    return item.versions
end

--- Whether a search for `wanted`, spelled as UI.SearchFold spells, finds a row: by its name, and gear
--- whose record names no version by the whole name of one it may be. `maybe`, for a search no row
--- answers that way, finds such gear by any part of that name: it may be that one.
function H.finds(row, wanted, maybe)
    local words = wordsOf(row)
    if words:find(wanted, 1, true) then return true end
    if row.name == nil or not (maybe or wanted:find(words, 1, true)) then return false end
    return versionNames(row.item):find(wanted, 1, true) ~= nil
end

--- What a search that finds nothing says while names of `list`'s goods are still loading, nil once
--- each has one or never will.
function H.lateText(list)
    local late = 0
    for _, row in ipairs(list ~= nil and list.rows or NONE) do
        if row.name == nil and unanswered(row.item) then late = late + 1 end
    end
    if late == 0 then return nil end
    if late == 1 then
        return BBB.FormatLabel("MARKET_NO_MATCH_LOADING_ONE",
            "No item name matches yet: %s name is still loading.", grouped(late))
    end
    return BBB.FormatLabel("MARKET_NO_MATCH_LOADING",
        "No item name matches yet: %s names are still loading.", grouped(late))
end

-- ── Who holds a row ─────────────────────────────────────────────────────────

--- Who holds the item of `row`, one of `list`'s, the most first: `{ who, place, count, at }` each,
--- `at` when that was read, or sent where it is still in the mail, nil where no record says. The one
--- playing stands by place and every other character as one with no `place`; `byPlace` true, or a
--- list of one character, stands them all by place.
function H.holders(list, row, byPlace)
    local out = {}
    for _, who in ipairs(list.people) do
        local holds = (list.scope == nil or who.key == list.scope) and row.item.holds[who.key] or nil
        if holds ~= nil then
            local seen = {}
            for _, hold in ipairs(holds) do
                local place = (byPlace or list.scope ~= nil or who.current) and hold.place or nil
                local at = hold.sent or who.places[hold.place] or nil
                local held = seen[place or ""]
                if held == nil then
                    held = { who = who, place = place, count = 0, at = at }
                    seen[place or ""], out[#out + 1] = held, held
                elseif at ~= nil and (held.at == nil or at < held.at) then
                    held.at = at
                end
                held.count = held.count + hold.count
            end
        end
    end
    table.sort(out, mostFirst)
    return out
end

--- Whose bank was never read, as one sentence, or nil: what they hold there is not counted.
function H.unreadText(list)
    local unread = list ~= nil and list.unread or {}
    if #unread == 0 then return nil end
    if #unread == 1 and unread[1].current then
        return label("UI_LEDGER_HOLD_BANK", "Bank not counted yet: open it once.")
    end
    local names = {}
    for i, who in ipairs(unread) do
        if i <= 3 then names[i] = BBB.SafeEcho(who.called or who.name, 64) end
    end
    if #unread > 3 then names[#names + 1] = "+" .. (#unread - 3) end
    return BBB.FormatLabel("HOLDINGS_BANK_UNREAD", "Bank not counted yet on %s: open it once.",
        table.concat(names, ", "))
end

-- ── "/bbb find" ─────────────────────────────────────────────────────────────

-- Where the one playing holds it.
local YOURS = {
    bags = function(n) return BBB.FormatLabel("CMD_FIND_BAGS", "%s in your bags", n) end,
    bank = function(n) return BBB.FormatLabel("TOOLTIP_WHO_BANK", "%s in your bank", n) end,
    mail = function(n) return BBB.FormatLabel("CMD_FIND_MAIL", "%s in your mailbox", n) end,
    auctions = function(n) return BBB.FormatLabel("CMD_FIND_AUCTIONS", "%s in your auctions", n) end,
}

local function holderText(held)
    if held.who.current then return YOURS[held.place](grouped(held.count)) end
    return BBB.FormatLabel("TOOLTIP_WHO_HOLDS", "%s on %s", grouped(held.count),
        BBB.SafeEcho(held.who.called or held.who.name, 64))
end

local function foundLine(list, row)
    local parts, rest = {}, 0
    for i, held in ipairs(H.holders(list, row)) do
        if i <= H.NAMED then parts[i] = holderText(held) else rest = rest + held.count end
    end
    if rest > 0 then parts[#parts + 1] = "+" .. grouped(rest) end
    return BBB.FormatLabel("CMD_FIND_ROW", "%s: %s", H.nameOf(row),
        table.concat(parts, BBB.JoinSeparator()))
end

-- The rows an item's name or its link finds: the name itself first, then one that starts with it,
-- then the most held.
local function found(list, words, itemId)
    local wanted, out = BBB.UI.SearchFold(words), {}
    for _, maybe in ipairs({ false, true }) do
        for _, row in ipairs(#out == 0 and list.rows or NONE) do
            if row.itemId == itemId or itemId == nil and H.finds(row, wanted, maybe) then
                local name = wordsOf(row)
                out[#out + 1] = { row = row,
                    rank = name == wanted and 1 or name:find(wanted, 1, true) == 1 and 2 or 3 }
            end
        end
    end
    table.sort(out, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        return byWorth(a.row, b.row)
    end)
    return out
end

local function answer(list, words, itemId)
    if list == nil then
        return { label("CMD_DASHBOARD_ITEMS_UNREADABLE", "Items: could not be read."), H.whyUnread() }
    end
    local rows, lines = found(list, words, itemId), {}
    for i = 1, math.min(#rows, H.FOUND) do lines[i] = foundLine(list, rows[i].row) end
    if #rows > H.FOUND then
        lines[#lines + 1] = BBB.FormatLabel("UI_DASH_TODO_MORE", "… and %d more", #rows - H.FOUND)
    end
    if #rows > 0 then return lines end
    local late = itemId == nil and H.lateText(list) or nil
    if late ~= nil then return { late } end
    return { BBB.FormatLabel("CMD_FIND_NONE", "Nobody has %s.", BBB.SafeEcho(words, 64)),
        H.unreadText(list) }
end

--- "/bbb find <item>": who of the player's characters holds it, in chat, a line for each of the
--- first three items the words find. `typed` is what followed the command, as typed; a link is
--- searched by its item.
function BBB:HoldingsFind(typed)
    typed = tostring(typed or "")
    local itemId = tonumber(typed:match("item:(%d+)"))
    local words = BBB.UI.LinkName(typed) or typed
    words = words:gsub("%s+", " "):match("^ ?(.-) ?$")
    if words == "" then
        self:Print(label("CMD_FIND_HOW", "Type /bbb find and the name of an item."))
        return
    end
    H.read({ wait = itemId or true,
        done = function(list) self:PrintReport(answer(list, words, itemId)) end })
end

BBB.Holdings = H
