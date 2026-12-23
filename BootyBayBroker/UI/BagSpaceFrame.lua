-- UI/BagSpaceFrame.lua — the bag space list: the carried stacks that cost least to give
-- up, the combine that loses nothing, the drop still waiting, and the one press that
-- deletes or combines the picked stack. Brought up by a full-bags error it stands beside
-- the loot window, short, and only one line for a drop not worth a slot. Retail and WoW
-- Forever only: `_Mainline.toc` alone lists this file.
--
-- It draws only what BagSpace.lua's reading hands it and names no price reader; the
-- press is BagSpaceAdapter.lua's, bound through its binder inside the player's click.

local _, BBB = ...

-- The reading's figure-carrying reads, taken off BBB as this file loads.
local shared = BBB._bagSpaceShared
BBB._bagSpaceShared = nil
if type(shared) ~= "table" then return end

local UI = BBB.UI
-- Captured as a function and resolved at call time: Locales\enUS.lua loads after this.
local label = BBB.LocaleLabel

-- The file's private functions and its state, in one table.
local F = { WIDTH = 380, HEIGHT = 470, HEADER = 28, PAD = 12, FOOT = 28 }

-- The list a full-bags error brought up: three rows in view, and one where a stopped press
-- draws its difference over the bar.
F.LOOT_HEIGHT = 290
F.ROWS_MIN, F.LOOT_ROWS_MIN = 120, 56
-- How long the drop a press was for may take to leave the loot window before the line says a
-- slot is free, and how many characters of reasons an empty list holds.
F.TAKE_SECONDS = 1.5
F.EMPTY_CHARS = 78
-- How long the game may take over a press before the bar names the wait, folding the list.
F.QUIET_WAIT = 2
-- The stand-down of a click that landed as what waits, its figures, whether the press takes it, or
-- the list's own pick changed.
F.MOVED_ON = "moved_on"

-- Frame strata, lowest first: the list never stands above the loot window.
F.STRATA = { BACKGROUND = 1, LOW = 2, MEDIUM = 3, HIGH = 4, DIALOG = 5, FULLSCREEN = 6,
    FULLSCREEN_DIALOG = 7, TOOLTIP = 8 }

-- Adapter refusals that carry the confirm kit's own difference.
F.DIFF_WORDS = { slot_changed = true, count_changed = true, combine_changed = true,
    left_out = true, identity_unreadable = true }

-- The left-out reasons in the order a tie is listed.
F.OUT_ORDER = { "player_locked", "quest", "bound", "kept", "route", "tool", "unpriced", "no_value",
    "opens", "quality", "refundable", "equipment_set", "locked", "loading", "unreadable" }

function F.callable(value) return type(value) == "function" end

function F.call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    return pcall(fn, object, ...)
end

function F.now()
    local now = BBB.ClientCall(rawget(_G, "GetTime"))
    if type(now) == "number" and now == now then return now end
    return nil
end

function F.name(text)
    if type(text) ~= "string" or text == "" then return nil end
    local ok, safe = pcall(BBB.SafeEcho, text, 64)
    if ok and type(safe) == "string" and safe ~= "" then return safe end
    return nil
end

-- Figures are drawn only while the in-game price kill switch is on.
function F.figures() return BBB.IN_GAME_PRICE_DELIVERY_ENABLED ~= false end

-- Money in a sentence, its coins named at the number face's size.
function F.money(copper)
    if not F.figures() or not F.callable(BBB.FormatMoneyIcons) then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if not ok or type(text) ~= "string" then return nil end
    if F.callable(UI.CompactMoney) and F.callable(UI.CoinSize) then
        local fine, sized = pcall(UI.CompactMoney, text, UI.CoinSize(nil), true)
        if fine and type(sized) == "string" then return sized end
    end
    return text
end

-- ── Words ───────────────────────────────────────────────────────────────────

F.TEXT = {
    title = function() return label("BAG_SPACE_TITLE", "Bag space") end,
    delete = function() return label("BAG_SPACE_DELETE", "Delete") end,
    combine = function() return label("BAG_SPACE_COMBINE", "Combine") end,
    keep = function() return label("BAG_SPACE_KEEP", "Keep") end,
    offer = function() return label("BAG_SPACE_OFFER_AGAIN", "Offer again") end,
    vendor = function() return label("BAG_SPACE_VENDOR_PRICE", "vendor price") end,
    permanent = function() return label("BAG_SPACE_PERMANENT", "Deleting is permanent.") end,
    noAuction = function()
        return label("BAG_SPACE_NO_AUCTION", "No auction prices here, so only junk is listed")
    end,
    firstScan = function()
        return label("BAG_SPACE_FIRST_SCAN", "Only junk is listed until your first scan")
    end,
    combineVerdict = function()
        return label("BAG_SPACE_VERDICT_COMBINE", "Frees a slot, nothing lost")
    end,
    anItem = function() return label("BAG_SPACE_AN_ITEM", "an item") end,
    noCandidates = function() return label("BAG_SPACE_NO_CANDIDATES", "Nothing to rank") end,
    loading = function() return label("BAG_SPACE_LOADING", "Reading bags") end,
    keptEmpty = function() return label("BAG_SPACE_KEPT_EMPTY", "Nothing kept") end,
    unknown = function()
        return label("BAG_SPACE_UNKNOWN",
            "The game has not confirmed the delete. Check your bags.")
    end,
    combineUnknown = function()
        return label("BAG_SPACE_COMBINE_UNKNOWN",
            "The game has not confirmed the combine. Check your bags.")
    end,
    latched = function()
        return label("BAG_SPACE_LATCHED",
            "The game refused. Drag the stack out of your bags to delete it.")
    end,
    latchedCombine = function()
        return label("BAG_SPACE_LATCHED_COMBINE", "The game refused. Combine them in your bags.")
    end,
    off = function() return label("BAG_SPACE_OFF", "Deleting is switched off.") end,
    combineOff = function() return label("BAG_SPACE_COMBINE_OFF", "Combining is switched off.") end,
    paused = function() return label("BAG_SPACE_PAUSED", "Deleting is paused for now.") end,
    combat = function() return label("BAG_SPACE_COMBAT", "In combat. Press again after.") end,
    inFlight = function() return label("BAG_SPACE_IN_FLIGHT", "Waiting for the game.") end,
    merchant = function() return label("BAG_SPACE_MERCHANT", "Merchant open: sell it instead.") end,
    merchantNoBuyer = function()
        return label("BAG_SPACE_MERCHANT_NO_BUYER",
            "No merchant buys this. Close the merchant to delete it.")
    end,
    merchantCombine = function()
        return label("BAG_SPACE_MERCHANT_COMBINE", "Close the merchant to combine.")
    end,
    keepFailed = function() return label("BAG_SPACE_KEEP_FAILED", "Could not save that.") end,
    overLoot = function() return label("BAG_SPACE_OVER_LOOT", "not worth dropping") end,
    reagentRow = function() return label("BAG_SPACE_REAGENT_ROW", "reagent bag") end,
    reagentHover = function()
        return label("BAG_SPACE_REAGENT_HOVER", "Frees room for reagents only.")
    end,
    consumable = function() return label("BAG_SPACE_SUPPLY_CONSUMABLE", "consumable") end,
    ammunition = function() return label("BAG_SPACE_SUPPLY_AMMUNITION", "ammunition") end,
    reagent = function() return label("BAG_SPACE_SUPPLY_REAGENT", "class reagent") end,
    doneLoot = function() return label("BAG_SPACE_DONE_LOOT", "A slot is free.") end,
    combined = function() return label("BAG_SPACE_COMBINED", "Combined.") end,
    failed = function()
        return label("BAG_SPACE_FAILED", "Not deleted: it is still in your bags.")
    end,
    combineFailed = function() return label("BAG_SPACE_COMBINE_FAILED", "Not combined.") end,
    cursorBusy = function()
        return label("BAG_SPACE_FAIL_CURSOR_BUSY", "Your cursor is holding something.")
    end,
    cursor = function()
        return label("BAG_SPACE_FAIL_CURSOR",
            "Nothing changed: the cursor did not hold that stack.")
    end,
    moved = function()
        return label("BAG_SPACE_FAIL_MOVED", "That stack changed. Pick it again.")
    end,
    late = function()
        return label("BAG_SPACE_FAIL_LATE", "The game did not take the press. Press again.")
    end,
    cleared = function()
        return label("BAG_SPACE_CLEARED", "That stack changed, so nothing is picked.")
    end,
    held = function()
        local words = label("ITEM_LOCK_REASON", "Locked")
        return type(BBB.ItemLockMark) == "function" and BBB.ItemLockMark(words) or words
    end,
    clearedPrice = function()
        return label("BAG_SPACE_CLEARED_PRICE", "Its price changed. Pick it again.")
    end,
}

-- A sentence for each word the press can be refused with, and the kit's own codes.
F.FAIL = {
    cursor_busy = F.TEXT.cursorBusy, cursor_unreadable = F.TEXT.cursor,
    cursor_mismatch = F.TEXT.cursor, slot_changed = F.TEXT.moved,
    count_changed = F.TEXT.moved, combine_changed = F.TEXT.moved, left_out = F.TEXT.moved,
    locked = F.TEXT.moved, identity_unreadable = F.TEXT.moved, proof_stale = F.TEXT.late,
    call_refused_unattributed = F.TEXT.late, commit_failed = F.TEXT.late,
    no_perform = F.TEXT.late, in_flight = F.TEXT.inFlight, disabled = F.TEXT.off,
    paused = F.TEXT.paused, latched = F.TEXT.latched, refused_by_client = F.TEXT.latched,
    action_forbidden = F.TEXT.latched, action_blocked = F.TEXT.latched,
    in_combat = F.TEXT.combat, outcome_unknown = F.TEXT.unknown,
    merchant_open = F.TEXT.merchant, not_done = F.TEXT.failed, player_locked = F.TEXT.held,
}

F.CLEARED = { item_changed = F.TEXT.cleared, qty_changed = F.TEXT.cleared,
    identity_unprovable = F.TEXT.cleared, price_changed = F.TEXT.clearedPrice,
    player_locked = F.TEXT.held }

-- Why a pick was let go: a stack the character now needs says the keep's own clause.
function F.clearedText(diff)
    local reason = type(diff) == "table" and diff.reason or ""
    local frozen = type(diff) == "table" and diff.frozen or nil
    if type(frozen) == "table" and diff.leftOut == "route" and F.callable(BBB.LevelingKeepText) then
        local ok, text = pcall(BBB.LevelingKeepText, BBB, frozen.itemId)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    return (F.CLEARED[reason] or F.TEXT.cleared)()
end

-- Whether a pick names a stack the player locked since it was made: a repaint lets it go (the
-- press's own commit refuses it either way).
function F.heldPick(frozen)
    local function held(at)
        return type(at) == "table" and BBB.Containers.playerHeld(at.bag, at.slot)
    end
    if frozen.kind == "combine" then return held(frozen.from) or held(frozen.to) end
    return held(frozen)
end

function F.failText(word)
    local fn = F.FAIL[word]
    if fn == nil then return nil end
    return fn()
end

-- Each left-out reason's words for `n` stacks.
F.OUT_WORDS = {
    quest = function(n)
        if n == 1 then return BBB.FormatLabel("BAG_SPACE_OUT_QUEST_ONE", "%d quest item", n) end
        return BBB.FormatLabel("BAG_SPACE_OUT_QUEST", "%d quest items", n)
    end,
    tool = function(n)
        if n == 1 then return BBB.FormatLabel("BAG_SPACE_OUT_TOOL_ONE", "%d tool", n) end
        return BBB.FormatLabel("BAG_SPACE_OUT_TOOL", "%d tools", n)
    end,
    bound = function(n)
        if n == 1 then return BBB.FormatLabel("BAG_SPACE_OUT_BOUND_ONE", "%d bound", n) end
        return BBB.FormatLabel("BAG_SPACE_OUT_BOUND", "%d bound", n)
    end,
    kept = function(n) return BBB.FormatLabel("BAG_SPACE_OUT_KEPT", "%d kept", n) end,
    route = function(n)
        return BBB.FormatLabel("BAG_SPACE_OUT_ROUTE", "%d you still need", n)
    end,
    unpriced = function(n)
        return BBB.FormatLabel("BAG_SPACE_OUT_UNPRICED", "%d with no price to judge by", n)
    end,
    no_value = function(n)
        return BBB.FormatLabel("BAG_SPACE_OUT_NO_VALUE", "%d with no sale value", n)
    end,
    opens = function(n) return BBB.FormatLabel("BAG_SPACE_OUT_OPENS", "%d to open", n) end,
    quality = function(n)
        return BBB.FormatLabel("BAG_SPACE_OUT_QUALITY", "%d rare or better", n)
    end,
    refundable = function(n)
        if n == 1 then return BBB.FormatLabel("BAG_SPACE_OUT_REFUNDABLE_ONE", "%d refundable", n) end
        return BBB.FormatLabel("BAG_SPACE_OUT_REFUNDABLE", "%d refundable", n)
    end,
    equipment_set = function(n)
        return BBB.FormatLabel("BAG_SPACE_OUT_SET", "%d in an equipment set", n)
    end,
    player_locked = function(n)
        return BBB.FormatLabel("UI_NAV_BADGE_COUNT", "%s: %d", F.TEXT.held(), n)
    end,
    locked = function(n) return BBB.FormatLabel("BAG_SPACE_OUT_LOCKED", "%d in use", n) end,
    loading = function(n)
        return BBB.FormatLabel("BAG_SPACE_OUT_LOADING", "%d still loading", n)
    end,
    unreadable = function(n)
        return BBB.FormatLabel("BAG_SPACE_OUT_UNREADABLE", "%d the game cannot read", n)
    end,
}

--- What `n` stacks a list left out for `reason` read as ("2 bound"), shared with the merchant panel's
--- hover: nil for a reason with no words here.
function UI.LeftOutWords(reason, n)
    local words = F.OUT_WORDS[reason]
    return words ~= nil and words(n) or nil
end

-- The left-out reasons, largest counts first, and their total.
function F.leftOutReasons(leftOut)
    if type(leftOut) ~= "table" then return nil, 0 end
    local rank = {}
    for i, reason in ipairs(F.OUT_ORDER) do rank[reason] = i end
    local reasons, total = {}, 0
    for reason, n in pairs(leftOut) do
        if F.OUT_WORDS[reason] ~= nil and type(n) == "number" and n > 0 then
            reasons[#reasons + 1] = reason
            total = total + n
        end
    end
    if #reasons == 0 then return nil, 0 end
    table.sort(reasons, function(a, b)
        if leftOut[a] ~= leftOut[b] then return leftOut[a] > leftOut[b] end
        return rank[a] < rank[b]
    end)
    return reasons, total
end

-- "20 left out"; the reasons are the line's hover.
function F.leftOutText(leftOut)
    local reasons, total = F.leftOutReasons(leftOut)
    if reasons == nil then return nil end
    return BBB.FormatLabel("BAG_SPACE_LEFT_OUT", "%d left out", total)
end

-- A text's characters as drawn: no texture, no colour, a letter of any alphabet as one.
function F.chars(text)
    text = text:gsub("|A.-|a", ""):gsub("|T.-|t", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    return #(text:gsub("[\128-\191]", ""))
end

-- What an empty list says under "18 left out": the counts the hover holds, largest first, as
-- many as its lines take. Second answer: whether that is every one.
function F.leftOutCounts(leftOut)
    local text = nil
    for _, reason in ipairs(F.leftOutReasons(leftOut) or {}) do
        local words = F.OUT_WORDS[reason](leftOut[reason])
        local joined = text ~= nil and (text .. BBB.JoinSeparator() .. words) or words
        if text ~= nil and F.chars(joined) > F.EMPTY_CHARS then return text, false end
        text = joined
    end
    return text, true
end

-- The list's empty box: how many stacks it left out and why, or that there are none at all.
function F.emptyText()
    if F.view == "kept" then return F.TEXT.keptEmpty() end
    local r = F.reading or {}
    if r.loading then return F.TEXT.loading() end
    return F.leftOutText(r.leftOut) or F.TEXT.noCandidates()
end

function F.emptyCounts()
    local r = F.reading or {}
    if F.view == "kept" or r.loading then return nil end
    return (F.leftOutCounts(r.leftOut))
end

-- The foot's hover: one reason per line.
function F.footEnter(owner)
    local reasons = F.view == "list" and F.reading ~= nil
        and F.leftOutReasons(F.reading.leftOut) or nil
    local tip = _G.GameTooltip
    if reasons == nil or type(tip) ~= "table" or not F.callable(tip.SetOwner)
        or not F.callable(UI.TooltipLine) then
        return
    end
    if not pcall(tip.SetOwner, tip, owner, "ANCHOR_TOPLEFT") then return end
    for _, reason in ipairs(reasons) do
        UI.TooltipLine(tip, "pair", F.OUT_WORDS[reason](F.reading.leftOut[reason]))
    end
    F.call(tip, "Show")
end

function F.footLeave(owner)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" then return end
    local ok, current = F.call(tip, "GetOwner")
    if ok and current ~= nil and owner ~= nil and BBB.PlainValue(current) == owner then
        F.call(tip, "Hide")
    end
end

-- A row's source words: "vendor price", or the age words of the figure it was judged on.
function F.sourceText(row)
    if type(row) ~= "table" then return nil end
    if row.basis == "vendor" then return F.TEXT.vendor() end
    return shared.ageText(row)
end

-- A waiting item's own name, or "an item": never another loot entry's.
function F.lootName(entry)
    return F.name(type(entry) == "table" and entry.name or nil) or F.TEXT.anItem()
end

-- The drop the list is for: its name, what it is worth on which figure, and whether that is
-- not worth a slot.
function F.dropText(r)
    local drop, name = r.drop, F.lootName(r.drop)
    if drop.value == nil then
        return BBB.FormatLabel("BAG_SPACE_VERDICT_UNKNOWN", "Still to loot: %s, no price", name)
    end
    local vendor = drop.basis == "vendor"
    local money = F.money(drop.value)
    local words = vendor and F.TEXT.vendor()
        or shared.ageText({ basis = drop.basis, quote = drop.item.quote })
    if money == nil or words == nil then
        return BBB.FormatLabel("BAG_SPACE_WAITING_PLAIN", "Still to loot: %s", name)
    end
    if r.verdict == "leave_it" then
        if vendor then
            return BBB.FormatLabel("BAG_SPACE_VERDICT_LEAVE_IT_VENDOR",
                "Still to loot: %s, %s (vendor price). Not worth a slot.", name, money)
        end
        return BBB.FormatLabel("BAG_SPACE_VERDICT_LEAVE_IT",
            "Still to loot: %s, about %s (%s). Not worth a slot.", name, money, words)
    elseif vendor then
        return BBB.FormatLabel("BAG_SPACE_VERDICT_WORTH_MORE_VENDOR",
            "Still to loot: %s, %s (vendor price)", name, money)
    end
    return BBB.FormatLabel("BAG_SPACE_VERDICT_WORTH_MORE",
        "Still to loot: %s, about %s (%s)", name, money, words)
end

function F.verdictText(r)
    if r.verdict == "quest" then
        return BBB.FormatLabel("BAG_SPACE_VERDICT_QUEST", "Quest item waiting: %s",
            F.lootName(r.drop))
    elseif r.drop ~= nil then
        return F.dropText(r)
    end
    if tonumber(r.reagentSlots) ~= nil then
        return BBB.FormatLabel("BAG_SPACE_VERDICT_NONE_REAGENT",
            "Free: %d of %d · reagent bag %d of %d", tonumber(r.free) or 0,
            tonumber(r.slots) or 0, tonumber(r.reagentFree) or 0, r.reagentSlots)
    end
    return BBB.FormatLabel("BAG_SPACE_VERDICT_NONE", "Free: %d of %d",
        tonumber(r.free) or 0, tonumber(r.slots) or 0)
end

function F.combineText(combine)
    local from, to = combine.from or {}, combine.to or {}
    return BBB.FormatLabel("BAG_SPACE_COMBINE_ROW", "Combine %d + %d %s",
        tonumber(from.count) or 0, tonumber(to.count) or 0,
        F.name(from.name) or F.TEXT.anItem())
end

-- The picked row's line: the row itself shows the item, its count, its figure and its
-- source, so a delete's line says only that it is permanent.
function F.selectedText()
    local frozen = F.selected
    if frozen == nil then return nil end
    if frozen.kind == "combine" then
        return F.combineText({ from = { count = frozen.from and frozen.from.count,
            name = frozen.name }, to = { count = frozen.to and frozen.to.count } })
    end
    return F.TEXT.permanent()
end

-- The sentence that replaces the press while `word` stops it.
function F.gateText(word, kind)
    if word == "disabled" and kind == "combine" then return F.TEXT.combineOff() end
    if word == "paused" and F.callable(BBB.ActionFamilyReleaseOffText) then
        local ok, text = pcall(BBB.ActionFamilyReleaseOffText, BBB, "destroy", true)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    if word == "latched" and kind == "combine" then return F.TEXT.latchedCombine() end
    if word == "merchant_open" and kind == "combine" then return F.TEXT.merchantCombine() end
    if word == "merchant_open" then
        local stack = F.selectedRow and F.selectedRow.stack
        if type(stack) == "table" and kind == "delete"
            and (stack.noValue or (tonumber(stack.vendor) or 0) <= 0) then
            return F.TEXT.merchantNoBuyer()
        end
    end
    return F.failText(word) or F.TEXT.off()
end

-- ── The list's providers ────────────────────────────────────────────────────

F.COLUMNS = {
    { key = "item", titleId = "ITEM", cell = "item", flex = true, minWidth = 120 },
    { key = "qty", titleId = "QTY", cell = "num", width = 36, sample = "1000" },
    { key = "loss", titleKey = "BAG_SPACE_COL_LOSS", titleFallback = "You give up",
        cell = "money" },
}
F.KEPT_COLUMNS = { { key = "item", titleId = "ITEM", cell = "item", flex = true } }

function F.BLANK() return "" end

-- The item cell of a row: a version by its full name, the end that says which never cut, and
-- by its own link, so the hover is the stack the row stands for.
function F.bindItem(cell, model)
    if model.name ~= nil then
        cell:BindItem(model.itemId, model.name, model.quality, model.link, model.tail)
    else
        cell:SetItem(model.link or model.itemId, model.quality)
    end
end

function F.makeProvider(columns)
    local provider = { columns = columns, cache = UI.RowCache(columns), rows = {} }
    function provider:count() return #self.rows end
    function provider:idFor(i)
        local row = self.rows[i]
        return row and row.id or nil
    end
    function provider:idIsStable() return true end
    function provider:sort() return false end
    function provider:setFilter() return true end
    function provider:Fill(rows)
        self.rows = rows or {}
        self.cache:InvalidateAll()
        return #self.rows
    end
    function provider:bind(row, i)
        local model, cells = self.rows[i], row.cells
        if model == nil or type(cells) ~= "table" then return end
        if cells.item then F.bindItem(cells.item, model) end
        if cells.qty then
            if model.blank then cells.qty:SetResolver(F.BLANK) else cells.qty:SetNumber(model.count) end
        end
        if cells.loss then
            if model.blank then
                cells.loss:SetResolver(F.BLANK)
            else
                cells.loss:SetCopper(model.loss)
            end
            F.call(cells.loss, "SetInk", "text.hi")
        end
        if row.subline ~= nil then
            F.call(row.subline, "SetUntrusted", model.source or "")
            F.call(row, "SetSublineInk", "text.mid")
        end
    end
    function provider:hoverLines(id, _, write)
        local model = F.byId and F.byId[id] or nil
        local stack = model and model.row and model.row.stack
        if type(stack) == "table" and stack.reagentBag then write:Text(F.TEXT.reagentHover()) end
    end
    return provider
end

-- What a row says after its figure's source, or nil: that giving it up loses at least what the
-- drop is worth, that it frees a slot of the reagent bag, or what the character uses it as.
function F.mark(row, r, figure)
    -- Beside a drawn figure alone, and never where the header already says the drop is not
    -- worth a slot.
    if figure and row.overLoot == true and r.verdict ~= "leave_it" then
        return F.TEXT.overLoot()
    elseif row.stack.reagentBag then
        return F.TEXT.reagentRow()
    end
    local words = row.supply and F.TEXT[row.supply]
    return words and words() or nil
end

function F.rowId(stack) return ("d:%d:%d"):format(stack.bag, stack.slot) end

-- The rows as the reading hands them: the combine first, then each candidate. A figure
-- is drawn only beside its source words.
function F.rowsOf(r)
    local rows, byId = {}, {}
    -- The combine row names its item like every other row; its words go on the
    -- subline, which runs the row's width, and its figure cells stay empty.
    if r.combine ~= nil then
        local from = r.combine.from or {}
        local entry = { id = "c", combine = r.combine, link = from.link, itemId = from.itemId,
            quality = from.quality, blank = true, source = F.TEXT.combineVerdict() }
        rows[#rows + 1], byId.c = entry, entry
    end
    for _, row in ipairs(r.rows or {}) do
        local stack = row.stack
        local id = F.rowId(stack)
        local source = F.figures() and F.sourceText(row) or nil
        local loss = source ~= nil and row.loss or nil
        local mark = F.mark(row, r, source ~= nil)
        if mark ~= nil then
            source = source ~= nil and (source .. BBB.JoinSeparator() .. mark) or mark
        end
        local name, tail = shared.versionName(stack)
        local entry = { id = id, row = row, itemId = stack.itemId, link = stack.link,
            name = name, tail = tail, quality = stack.quality, count = stack.count,
            loss = loss, source = source }
        rows[#rows + 1], byId[id] = entry, entry
    end
    return rows, byId
end

function F.keptRows()
    local rows, byId = {}, {}
    local ok, ids = false, nil
    if F.callable(BBB.BagSpaceKept) then ok, ids = pcall(BBB.BagSpaceKept, BBB) end
    for _, itemId in ipairs(ok and type(ids) == "table" and ids or {}) do
        local id = "k:" .. tostring(itemId)
        local entry = { id = id, itemId = itemId }
        rows[#rows + 1], byId[id] = entry, entry
    end
    return rows, byId
end

-- ── Selection ───────────────────────────────────────────────────────────────

function F.pending()
    local ok, phase = F.call(F.press, "Phase")
    return ok and (phase == "pending" or phase == "blizzard_confirm")
end

function F.setSelection(id)
    F.programmatic = true
    F.call(F.list, "SetSelection", id ~= nil and { id } or {})
    F.programmatic = nil
end

-- Arm the press on the picked row, held for the settle time from now.
function F.arm(frozen)
    local press = F.press
    if press == nil or F.pending() then return false end
    local kind = frozen.kind
    local at = kind == "combine" and frozen.from or frozen
    local now = F.now()
    F.call(press, "Disarm")
    F.call(press, "SetCaptionWords", kind == "combine" and F.TEXT.combine or F.TEXT.delete)
    F.call(press, "SetUIEnabled", true)
    local _, armed = F.call(press, "SetContext", {
        taskUid = ("local:bagspace:%s:%d:%d"):format(kind, at.bag or 0, at.slot or 0),
        asOf = now, shownAt = now, frozen = frozen })
    return armed == true
end

function F.clearSelection(why)
    F.selected, F.selectedRow, F.selectedId, F.own, F.takes = nil, nil, nil, nil, nil
    F.why = why
    if F.press ~= nil and not F.pending() then
        F.call(F.press, "Disarm")
        F.call(F.press, "SetCaptionWords", F.TEXT.delete)
        F.call(F.press, "SetUIEnabled", false)
    end
    F.setSelection(nil)
end

-- Which drop the list is for, as one word: another drop is another list.
function F.dropKey(r)
    local item = r ~= nil and r.drop and r.drop.item or nil
    return item and ("%s|%s"):format(tostring(item.slot), tostring(item.link or item.name)) or ""
end

-- What is drawn of that drop: the verdict, and its worth and on which figure, which mark the rows
-- too. A stack is given up by what stood on the screen, so a press goes by these.
function F.dropDrawn(r)
    local drop = r ~= nil and r.drop or nil
    return drop and ("%s|%s|%s|%s|%s"):format(F.dropKey(r), tostring(r.verdict), tostring(drop.value),
        tostring(drop.basis), tostring(drop.atLeast)) or ""
end

-- Whether the press on the picked stack takes the drop the header names, by the reading `r`. Noted
-- as `F.takes` at each pick and repaint: a stack given up for a drop is not given up once that
-- drop would not be taken.
function F.takesDrop(r)
    local frozen = F.selected
    return frozen ~= nil and frozen.kind == "delete" and shared.takeFor(frozen, r) ~= nil
end

-- What the list picks by itself, as it is shown and once for each later drop the bags have no
-- room for: the combine, which loses nothing, or the grey the reading stands picked. `F.own`
-- marks the pick as the list's; anything better is the player's to pick. `F.pickedFor` is the drop
-- the last one was made for: nil as the list is shown, "" where none waits or nothing could be
-- picked yet.
function F.pickOwn()
    if F.view ~= "list" then return end
    local r, first = F.reading, F.pickedFor == nil
    if r.drop == nil and not first then F.pickedFor = "" end
    if F.selected ~= nil or F.pending() or F.flight then return end
    if first then
        F.pickedFor = ""
    elseif r.drop == nil or r.room or F.pickedFor == F.dropShown then
        return
    end
    local frozen, row, id
    if r.combine ~= nil then
        frozen, id = shared.freezeCombine(r.combine), "c"
    elseif r.pick ~= nil then
        frozen, row, id = shared.freeze(r.pick), r.pick, F.rowId(r.pick.stack)
    end
    if frozen == nil then return end
    F.pickedFor, F.ownAt = F.dropShown, F.now()
    F.selected, F.selectedRow, F.selectedId, F.own = frozen, row, id, true
    F.takes = F.takesDrop(r)
    F.arm(frozen)
end

-- A click on the row the list picked keeps it, as the player's own pick from then on: the next
-- one lets it go.
function F.keepsPick(id)
    if F.own ~= true or id ~= F.selectedId then return false end
    F.own = nil
    return true
end

-- The list's selection moved. Only the player's own click reaches here: every selection
-- this file makes itself is made under `programmatic`.
function F.onSelection(list)
    if F.programmatic then return end
    local ok, ids = F.call(list, "Selection")
    local id = ok and type(ids) == "table" and ids[1] or nil
    if F.view == "kept" then
        F.keptId = id
        F.paintBar()
        return
    end
    if F.pending() or F.flight then
        F.setSelection(F.selectedId)
        return
    end
    F.said, F.why = nil, nil
    local entry = id and F.byId and F.byId[id] or nil
    local frozen = nil
    if entry ~= nil and entry.combine ~= nil then
        frozen = shared.freezeCombine(entry.combine)
    elseif entry ~= nil then
        frozen = shared.freeze(entry.row)
    end
    if frozen == nil then
        F.clearSelection(nil)
        F.paintBar()
        return
    end
    F.selected, F.selectedRow, F.selectedId, F.own = frozen, entry.row, id, nil
    F.takes = F.takesDrop(F.reading)
    -- The row stays under the pointer that clicked it.
    F.revealed = id
    F.arm(frozen)
    F.paintBar()
end

-- ── The press ───────────────────────────────────────────────────────────────

-- Inside the player's click: what waits and what it is worth, that the press still takes it and the
-- list's own pick held to what the player was shown, the stack re-read against what was frozen, the
-- press prepared with the drop it makes room for, and the hidden seam bound to the commit for this
-- click alone.
function F.revalidate(ctx)
    F.standDown = nil
    local frozen = type(ctx) == "table" and ctx.frozen or nil
    local r = shared.reading()
    if F.dropDrawn(r) ~= F.drawn or (F.own and not shared.stands(frozen, r))
        or (F.takes and not F.takesDrop(r)) then
        F.standDown = F.MOVED_ON
        return false, { reason = "revalidation_raised", fields = {}, context = ctx }
    end
    local ok, diff = shared.revalidate(frozen, ctx)
    if not ok then
        -- A stack a held leveling route now needs: the next paint lets the pick go, saying so.
        if type(diff) == "table" and diff.leftOut == "route" then F.requestPaint() end
        return false, diff
    end
    local prepared, word, refusal = BBB:BagSpacePrepare(frozen, shared.takeFor(frozen, r))
    if prepared == nil then
        if F.DIFF_WORDS[word] and type(refusal) == "table" then
            return false, { reason = refusal.reason, fields = refusal.fields or {}, context = ctx }
        end
        F.standDown = word
        return false, { reason = "revalidation_raised", fields = {}, context = ctx }
    end
    F.why = nil
    local bound = BBB:BagSpaceBindCommit(F.seam, { prepared = prepared, at = F.now(),
        onResult = function(answer) F.answer = answer end })
    if not bound then return false, { reason = "revalidation_raised", fields = {}, context = ctx } end
    return true
end

-- Presses the seam the revalidation bound, inside the same click.
function F.perform(ctx)
    F.answer = nil
    local ok, handler = F.call(F.seam, "GetScript", "OnClick")
    if not ok or not F.callable(handler) then return false, "no_perform" end
    local ran = pcall(handler, F.seam, "LeftButton")
    local answer = F.answer
    if not ran or type(answer) ~= "table" then return false, "commit_failed" end
    if answer.ok ~= true then
        local word = type(answer.refusal) == "table" and answer.refusal.reason or nil
        if word == "action_forbidden" or word == "action_blocked" then
            return false, "refused_by_client"
        end
        return false, word or "commit_failed"
    end
    F.flight = { kind = answer.kind, frozen = ctx.frozen, uid = ctx.taskUid,
        drop = F.dropShown }
    -- The bar drops Keep while the press waits on the bags.
    F.requestPaint()
    return true
end

-- What a settled flight leaves: the selection gone and one sentence, or none while the game is
-- asked for the drop the press made room for (F.ageTake).
function F.afterFlight(outcome, flight, detail)
    F.clearSelection(nil)
    local frozen = flight.frozen or {}
    if outcome == "confirmed" or outcome == "failed" then
        UI.ClearUnknownLatch(flight.uid)
    else
        F.unknownUid = flight.uid
    end
    F.said = nil
    if outcome == "confirmed" then
        local r = shared.reading()
        if type(detail) == "table" and detail.took then
            F.took = { key = flight.drop, at = F.now() }
            if F.callable(BBB.ClientAfter) then BBB.ClientAfter(F.TAKE_SECONDS, F.requestPaint) end
        elseif flight.kind == "combine" then
            F.said = F.TEXT.combined()
        elseif type(r) == "table" and shared.frees(frozen, r) and shared.slotFree(r) then
            F.said = F.TEXT.doneLoot()
        else
            F.said = BBB.FormatLabel("BAG_SPACE_DONE", "Deleted %d %s.",
                tonumber(frozen.count) or 0, F.name(frozen.name) or F.TEXT.anItem())
        end
    elseif outcome == "failed" then
        F.said = flight.kind == "combine" and F.TEXT.combineFailed() or F.TEXT.failed()
    elseif flight.kind == "combine" then
        F.said = F.TEXT.combineUnknown()
    end
end

-- A drop the game was asked for that still waits after a moment was not taken: the slot is the
-- player's to fill, or, where something else took it, the list picks for the drop again.
function F.ageTake(r)
    local took, now = F.took, F.now()
    if took == nil then return end
    if F.dropKey(r) ~= took.key then
        F.took = nil
    elseif now == nil or took.at == nil or now - took.at >= F.TAKE_SECONDS then
        F.took = nil
        if shared.slotFree(r) then
            F.said = F.TEXT.doneLoot()
        elseif not r.room then
            F.pickedFor = nil
        end
    end
end

-- The bags say how the press ended: the button is settled from that observation.
function F.settleFlight()
    local flight = F.flight
    if flight == nil then return end
    local outcome, detail = BBB:BagSpaceSettleOutcome()
    if outcome == nil then return end
    F.flight = nil
    local result = (outcome == "confirmed" or outcome == "failed") and outcome or "unknown"
    F.settling = true
    F.call(F.press, "Settle", result, outcome == "failed" and "not_done" or nil)
    F.settling = nil
    F.afterFlight(outcome, flight, detail)
end

-- The kit's own unknown is let go once the bags say what became of the stack.
function F.releaseLatch()
    local uid = F.unknownUid
    if uid == nil or F.flight ~= nil then return end
    local pending = BBB:BagSpacePending()
    if pending == nil or pending.held ~= true then
        UI.ClearUnknownLatch(uid)
        F.unknownUid = nil
    end
end

function F.outcome(_, result, code)
    if result == "attempted" then return end
    if result == "blocked" then
        local word = F.standDown
        if word ~= nil then
            F.standDown = nil
            F.why = F.failText(word)
            F.call(F.bar, "ClearDiff")
            F.call(F.bar, "SetState", "idle")
            if word == F.MOVED_ON then
                -- The list drawn now says what changed, and the next click waits on it.
                if F.selected ~= nil then F.arm(F.selected) end
                F.paint()
            else
                F.paintBar()
            end
        elseif code == "price_changed" then
            -- The kit's review now holds the stack at its new figure: the pick follows it,
            -- and the list is drawn again now, so the picked row shows that figure beside
            -- its source before the next press acts.
            local ok, ctx = F.call(F.press, "Context")
            local fresh = ok and type(ctx) == "table" and ctx.frozen or nil
            if type(fresh) == "table" and fresh.kind == "delete" then
                F.selected = fresh
                F.paint()
            end
        end
        return
    end
    if F.settling then return end
    local flight = F.flight
    if flight ~= nil then
        local outcome, detail = BBB:BagSpaceSettleOutcome()
        if outcome ~= nil then
            F.flight = nil
            F.afterFlight(outcome, flight, detail)
            F.requestPaint()
            return
        end
        F.unknownUid = flight.uid
    end
    local failed = result == "failed" and code ~= "refused_by_client"
    -- Nothing was moved, so the list makes its own pick again.
    if failed and F.own then F.pickedFor = nil end
    F.clearSelection(nil)
    if failed then F.said = F.failText(code) end
    F.requestPaint()
end

-- ── Painting ────────────────────────────────────────────────────────────────

function F.shown()
    local ok, shown = F.call(F.frame, "IsShown")
    return ok and shown == true
end

-- An empty block is hidden: the stack places no child that measures nothing.
function F.setBlock(block, text)
    if block == nil then return end
    if type(text) == "string" and text ~= "" then
        block:SetResolver(function() return text end)
        F.call(block, "Show")
    else
        block:Clear()
        F.call(block, "Hide")
    end
end

function F.setLine(text) F.setBlock(F.line, text) end

function F.paintBar()
    local bar, press = F.bar, F.press
    if bar == nil or press == nil then return end
    if F.view == "kept" then
        if bar:Primary() ~= F.offer then bar:SetPrimary(F.offer) end
        bar:SetSecondary(nil)
        F.call(F.offer, "SetUIEnabled", F.keptId ~= nil)
        F.setLine(F.said)
    elseif F.pending() or F.flight ~= nil then
        if bar:Primary() ~= press then bar:SetPrimary(press) end
        bar:SetSecondary(nil)
        F.setLine(F.selectedText())
    else
        local kind = F.selected and F.selected.kind or "delete"
        local ready, word = BBB:BagSpaceReady(kind)
        local r = F.reading or {}
        if F.oneLine then
            bar:SetPrimary(nil)
            bar:SetSecondary(nil)
            bar:SetState("idle")
            F.setLine(nil)
        elseif not ready then
            bar:SetPrimary(nil)
            bar:SetSecondary(nil)
            bar:SetState("idle")
            F.setLine(F.gateText(word, kind))
        elseif F.bare(r) then
            -- The list's own empty state says why.
            bar:SetPrimary(nil)
            bar:SetSecondary(nil)
            bar:SetState("idle")
            F.setLine(F.said)
        else
            if bar:Primary() ~= press then
                bar:SetPrimary(press)
                -- Mounted again as a gate lifts: armed from now, so the kit holds a click
                -- that lands as the press appears.
                if F.selected ~= nil then F.arm(F.selected) end
            end
            if F.selected == nil then F.call(press, "SetUIEnabled", false) end
            local delete = F.selected ~= nil and F.selected.kind == "delete"
            bar:SetSecondary(delete and F.keep or nil)
            local said, picked = F.said or F.why, F.selectedText()
            -- A pressable Delete always stands beside its line, which says it is permanent.
            if delete and said ~= nil and picked ~= nil then
                F.setLine(said .. "\n" .. picked)
            else
                F.setLine(said or picked)
            end
        end
    end
    F.fit()
end

function F.height() return F.how == "loot" and F.LOOT_HEIGHT or F.HEIGHT end

-- Whether a list loot brought up is its one line alone: the drop is not worth a slot, and
-- nothing else is to be said or pressed.
function F.wantsOneLine(r)
    return F.how == "loot" and F.view == "list" and r.verdict == "leave_it"
        and F.selected == nil and F.flight == nil and not F.pending()
        and F.said == nil and F.why == nil and F.took == nil
end

-- The frame as tall as what it shows: its whole height, or the one line's. Its top stays, and
-- the stack is laid at the new size in the same call.
function F.fit()
    local width, height = F.WIDTH - 2 * F.PAD, F.height()
    if F.oneLine then
        local _, content = F.call(F.stack, "LayAt", width, height)
        height = F.HEADER + (tonumber(content) or 0) + F.PAD
    end
    if F.tall ~= height then
        F.tall = height
        F.call(F.frame, "SetHeight", height)
    end
    F.call(F.stack, "LayAt", width, height - F.HEADER - F.PAD)
    F.reveal()
end

-- The picked row stays in view as the list folds (a stopped press draws its difference over the
-- bar) and as the list picks another; where the player scrolled to since is theirs.
function F.reveal()
    local _, rows = F.call(F.list, "VisibleRows")
    if F.selectedId ~= nil and (rows ~= F.inView or F.selectedId ~= F.revealed) then
        F.call(F.list, "RevealId", F.selectedId)
    end
    F.inView, F.revealed = rows, F.selectedId
end

function F.setOneLine(on)
    if F.oneLine == on then return end
    F.oneLine = on
    F.call(F.list, on and "Hide" or "Show")
    F.call(F.frame.footRow, on and "Hide" or "Show")
end

function F.paintHead(r)
    if F.view == "kept" then
        F.setBlock(F.verdict, nil)
        return
    end
    local text = F.verdictText(r)
    if r.noPrices ~= nil and not F.oneLine then
        text = text .. "\n" .. (r.noPrices == "scan" and F.TEXT.firstScan() or F.TEXT.noAuction())
    end
    F.setBlock(F.verdict, text)
end

function F.bare(r) return #(r.rows or {}) == 0 and r.combine == nil end

function F.paintFoot(r)
    local text = F.view == "list" and F.leftOutText(r.leftOut) or nil
    -- An empty list says the count itself, and here once more only where its hover holds more.
    if text ~= nil and F.bare(r) and not r.loading and select(2, F.leftOutCounts(r.leftOut)) then
        text = nil
    end
    F.setBlock(F.foot, text)
    local width = text ~= nil and F.callable(UI.TextWidth) and UI.TextWidth(F.foot.text) or nil
    if type(width) == "number" and width > 0 then F.call(F.footTip, "SetWidth", width) end
    F.call(F.footTip, text ~= nil and "Show" or "Hide")
    local kept = 0
    if F.callable(BBB.BagSpaceKept) then
        local ok, ids = pcall(BBB.BagSpaceKept, BBB)
        if ok and type(ids) == "table" then kept = #ids end
    end
    F.keptCount = kept
    F.call(F.keptButton, "Refresh")
end

-- An outcome sentence holds only while what it describes stands: the free-slot count it
-- was said over, and the loot window it named.
function F.ageSaid(r)
    if F.said == nil then
        F.saidMark = nil
        return
    end
    local mark = F.saidMark
    if mark == nil or mark.text ~= F.said then
        F.saidMark = { text = F.said, free = r.free, loot = r.loot ~= nil }
    elseif r.free ~= mark.free or (mark.loot and r.loot == nil) then
        F.said, F.saidMark = nil, nil
    end
end

function F.paint()
    F.paintDue = nil
    if not F.shown() then return end
    F.settleFlight()
    F.releaseLatch()
    local r = shared.reading()
    if type(r) ~= "table" then return end
    F.reading = r
    F.ageTake(r)
    -- A loot or merchant window that opened under a list already shown moves it aside.
    local loot, merchant = F.lootFrame() ~= nil, F.merchantFrames() ~= nil
    local moved = (loot and not F.lootShown) or (merchant and not F.merchantShown)
    F.lootShown, F.merchantShown = loot, merchant
    if moved then F.place() end
    local drop, drawn = F.dropKey(r), F.dropDrawn(r)
    local changed = moved or drawn ~= F.drawn
    F.dropShown, F.drawn = drop, drawn
    if F.selected ~= nil and not F.pending() and F.flight == nil then
        -- The list's own pick follows the list. The player's is let go where its stack
        -- changed, one locked since in the lock's word whatever else moved, or where the drop
        -- it was picked for would not be taken.
        local ok, diff
        if F.own then
            ok = shared.stands(F.selected, r)
            if not ok then F.pickedFor = nil end
        elseif F.heldPick(F.selected) then
            ok, diff = false, { reason = "player_locked" }
        else
            ok, diff = shared.revalidate(F.selected)
            if ok and F.takes and not F.takesDrop(r) then ok = false end
        end
        if not ok then
            F.clearSelection(diff and F.clearedText(diff) or nil)
            if diff == nil and shared.slotFree(r) then F.said = F.TEXT.doneLoot() end
        elseif changed then
            -- The press moved under the pointer, or stands for another drop or other figures of
            -- it: armed from now.
            F.arm(F.selected)
        end
        F.takes = F.takesDrop(r)
    end
    F.ageSaid(r)
    F.pickOwn()
    F.setOneLine(F.wantsOneLine(r))
    local rows, byId
    if F.view == "kept" then
        rows, byId = F.keptRows()
        if F.keptId ~= nil and byId[F.keptId] == nil then F.keptId = nil end
    elseif F.oneLine then
        -- No figure stands in a list that is not drawn.
        rows, byId = {}, {}
    else
        rows, byId = F.rowsOf(r)
    end
    F.byId = byId
    local provider = F.view == "kept" and F.keptProvider or F.provider
    -- A kept row has no source words, so its name sits on the row's centre.
    F.call(F.list, "SetSubline", F.view ~= "kept")
    provider:Fill(rows)
    if F.list:Provider() ~= provider then
        F.list:SetProvider(provider)
    else
        F.list:Refresh()
    end
    F.setSelection(F.view == "kept" and F.keptId or F.selectedId)
    F.paintHead(r)
    F.paintFoot(r)
    F.paintBar()
    if F.callable(UI.ArmPriceRetraction) then UI.ArmPriceRetraction(F.frame, F.paint) end
end

-- One repaint per frame for whatever asked: the next frame, so every listener of the
-- event that asked (the press's own among them) has heard it first.
function F.requestPaint()
    if F.paintDue or not F.shown() then return end
    F.paintDue = true
    if F.callable(BBB.ClientAfter) and BBB.ClientAfter(0, F.paint) then return end
    F.paint()
end

-- ── Placement ───────────────────────────────────────────────────────────────

-- A frame's edges in the screen's own units: a frame drawn at another scale (a resized
-- minimap, a bag addon's window) reports them in its own.
function F.edges(frame)
    local scale = 1
    local okOwn, own = F.call(frame, "GetEffectiveScale")
    local okScreen, screen = F.call(_G.UIParent, "GetEffectiveScale")
    if okOwn and okScreen then
        -- A scale the client keeps secret leaves the edges' units unknown: no rectangle.
        own, screen = BBB.PlainValue(own), BBB.PlainValue(screen)
        if type(own) ~= "number" or type(screen) ~= "number" or own <= 0 or screen <= 0 then
            return nil
        end
        scale = own / screen
    end
    local out = {}
    for i, method in ipairs({ "GetLeft", "GetRight", "GetTop", "GetBottom" }) do
        local ok, value = F.call(frame, method)
        value = ok and BBB.PlainValue(value) or nil
        if type(value) ~= "number" or value ~= value then return nil end
        out[i] = value * scale
    end
    return out
end

function F.shownFrame(frame)
    if type(frame) ~= "table" then return nil end
    local ok, shown = F.call(frame, "IsShown")
    if not ok or BBB.PlainValue(shown) ~= true then return nil end
    return frame
end

-- The minimap and the addon's launcher on its ring, where drawn.
function F.furniture()
    local out = {}
    local okLauncher, launcher = false, nil
    if F.callable(UI.LauncherFrame) then okLauncher, launcher = pcall(UI.LauncherFrame) end
    for _, frame in ipairs({ rawget(_G, "Minimap") or false, okLauncher and launcher or false }) do
        local ok, visible = F.call(frame, "IsVisible")
        if ok and BBB.PlainValue(visible) == true then out[#out + 1] = F.edges(frame) end
    end
    return out
end

-- The column at `cx` dropped just under the furniture it meets, or nil where it meets none
-- or the screen has no room under it: both stand at the top, so the list keeps its side.
function F.below(cx, furniture, gap, screenTop)
    local half, tall, top = F.WIDTH / 2, F.height(), nil
    for _, rect in ipairs(furniture) do
        if rect[1] < cx + half and cx - half < rect[2] and (top == nil or rect[4] < top) then
            top = rect[4]
        end
    end
    if top == nil or top - gap - tall < 0 or top - gap > screenTop then return nil end
    return { cx, top - gap - tall / 2 }
end

-- The places at the loot window's side, the nearest answer to a drop first: right of it, left
-- of it, their tops level, then under it, then over it; only those wholly on the screen.
function F.besideLoot(loot, gap, w, h)
    local half, tall, out = F.WIDTH / 2, F.height(), {}
    local function add(left, top)
        if left >= 0 and left + F.WIDTH <= w and top <= h and top - tall >= 0 then
            out[#out + 1] = { left + half, top - tall / 2 }
        end
    end
    local level = math.max(math.min(loot[3], h), tall)
    add(loot[2] + gap, level)
    add(loot[1] - gap - F.WIDTH, level)
    local left = math.max(0, math.min(loot[1], w - F.WIDTH))
    add(left, loot[4] - gap)
    add(left, loot[3] + gap + tall)
    return out
end

-- The pointer in the screen's units, or nil.
function F.pointer()
    local read = rawget(_G, "GetCursorPosition")
    if not F.callable(read) then return nil end
    local ok, x, y = pcall(read)
    local okScale, scale = F.call(_G.UIParent, "GetEffectiveScale")
    x, y = ok and BBB.PlainValue(x) or nil, ok and BBB.PlainValue(y) or nil
    scale = okScale and BBB.PlainValue(scale) or 1
    if type(x) ~= "number" or type(y) ~= "number" or type(scale) ~= "number" or scale <= 0 then
        return nil
    end
    return x / scale, y / scale
end

function F.lootFrame() return F.shownFrame(rawget(_G, "LootFrame")) end

-- The merchant's window and this addon's own merchant dock beside it, where shown.
function F.merchantFrames()
    local out = {}
    out[#out + 1] = F.shownFrame(rawget(_G, "MerchantFrame"))
    if F.callable(UI.DockById) then
        local ok, dock = pcall(UI.DockById, "merchant")
        out[#out + 1] = ok and type(dock) == "table" and F.shownFrame(rawget(dock, "panel")) or nil
    end
    if #out == 0 then return nil end
    return out
end

-- The bag windows that are shown, the game's own and another addon's (BagAddons.lua): the list must
-- not sit on the items it ranks.
function F.bagFrames()
    local out = {}
    out[#out + 1] = F.shownFrame(rawget(_G, "ContainerFrameCombinedBags"))
    local count = tonumber(rawget(_G, "NUM_CONTAINER_FRAMES")) or 13
    for index = 1, math.min(math.max(count, 0), 32) do
        out[#out + 1] = F.shownFrame(rawget(_G, "ContainerFrame" .. index))
    end
    local reach = BBB.BagAddons
    if type(reach) == "table" and F.callable(reach.windows) then
        for _, window in ipairs(reach.windows()) do out[#out + 1] = window end
    end
    return out
end

function F.coveredArea(a, b)
    local width = math.min(a[2], b[2]) - math.max(a[1], b[1])
    local height = math.min(a[3], b[3]) - math.max(a[4], b[4])
    if width <= 0 or height <= 0 then return 0 end
    return width * height
end

-- Hung by its top left corner, so the frame grows and shrinks at its foot alone.
function F.hang(left, top)
    F.call(F.frame, "ClearAllPoints")
    F.call(F.frame, "SetPoint", "TOPLEFT", _G.UIParent, "BOTTOMLEFT", left, top)
end

function F.coversLess(a, b)
    for i = 1, #a do
        if a[i] ~= b[i] then return a[i] < b[i] end
    end
    return false
end

-- Where the list stands: where the player dragged it this session, else, brought up by loot,
-- at the loot window's side, else the right half of the screen, else the left, else beside a
-- window it avoids; clear of a shown loot window, bag window, merchant window, merchant dock,
-- minimap or launcher that reports its edges wherever the screen has the room; never in a
-- stratum above the loot window. A list loot brings up never opens under the pointer, which
-- just clicked the corpse.
function F.place()
    local frame = F.frame
    local parent = _G.UIParent
    local _, w = F.call(parent, "GetWidth")
    local _, h = F.call(parent, "GetHeight")
    w, h = tonumber(w) or 1024, tonumber(h) or 768
    local loot = F.lootFrame()
    local lootRect = loot and F.edges(loot) or nil
    local avoid = { lootRect }
    for _, shown in ipairs(F.merchantFrames() or {}) do
        avoid[#avoid + 1] = F.edges(shown)
    end
    for _, shown in ipairs(F.bagFrames()) do
        avoid[#avoid + 1] = F.edges(shown)
    end
    local windows = #avoid
    local furniture = F.furniture()
    for _, rect in ipairs(furniture) do avoid[#avoid + 1] = rect end
    local half, gap, tall = F.WIDTH / 2, 8, F.height()
    local function rectAt(cx, cy)
        return { cx - half, cx + half, cy + tall / 2, cy - tall / 2 }
    end
    local candidates = {}
    if F.moved ~= nil then
        candidates[1] = { F.moved.left + half, F.moved.top - tall / 2 }
    end
    local px, py = nil, nil
    if F.how == "loot" then
        px, py = F.pointer()
        for _, at in ipairs(lootRect and F.besideLoot(lootRect, gap, w, h) or {}) do
            candidates[#candidates + 1] = at
        end
    end
    -- Each place at mid-height, then its column dropped under the furniture it meets.
    local function add(cx)
        candidates[#candidates + 1] = { cx, h / 2 }
        candidates[#candidates + 1] = F.below(cx, furniture, gap, h)
    end
    add(w * 0.75)
    add(w * 0.25)
    for _, rect in ipairs(avoid) do
        add(rect[2] + gap + half)
        add(rect[1] - gap - half)
    end
    add(w - gap - half)
    add(gap + half)
    -- The first place on screen that covers nothing; where none does, the one covering least of
    -- the loot window, then of the other windows it avoids, then of the minimap and launcher.
    local pick, least = { gap + half, h / 2 }, nil
    for index, at in ipairs(candidates) do
        local rect = rectAt(at[1], at[2])
        -- Where the player dragged it answers for the windows alone: by the minimap, or under
        -- the pointer, is theirs to choose.
        local theirs = index == 1 and F.moved ~= nil
        local pointed = px ~= nil and not theirs and rect[1] <= px and px <= rect[2]
            and rect[4] <= py and py <= rect[3]
        if rect[1] >= 0 and rect[2] <= w and not pointed then
            local over = { lootRect and F.coveredArea(rect, lootRect) or 0, 0, 0 }
            for i = 1, windows do over[2] = over[2] + F.coveredArea(rect, avoid[i]) end
            if not theirs then
                for i = windows + 1, #avoid do over[3] = over[3] + F.coveredArea(rect, avoid[i]) end
            end
            if least == nil or F.coversLess(over, least) then pick, least = at, over end
            if over[1] + over[2] + over[3] == 0 then break end
        end
    end
    F.hang(pick[1] - half, pick[2] + tall / 2)
    local strata = "MEDIUM"
    if loot ~= nil then
        local ok, lootStrata = F.call(loot, "GetFrameStrata")
        if ok and F.STRATA[lootStrata] ~= nil and F.STRATA[lootStrata] < F.STRATA[strata] then
            strata = lootStrata
        end
    end
    F.call(frame, "SetFrameStrata", strata)
end

-- ── Building ────────────────────────────────────────────────────────────────

function F.buildHeader(frame)
    local header = UI.Frame(frame, { height = F.HEADER,
        point = { { "TOPLEFT", frame, "TOPLEFT", 0, 0 }, { "TOPRIGHT", frame, "TOPRIGHT", 0, 0 } } })
    if header == nil then return nil end
    F.call(header, "EnableMouse", true)
    if F.call(frame, "SetMovable", true) and F.callable(header.RegisterForDrag) then
        pcall(header.RegisterForDrag, header, "LeftButton")
        F.call(header, "SetScript", "OnDragStart", function()
            F.call(frame, "StartMoving")
        end)
        F.call(header, "SetScript", "OnDragStop", function()
            F.call(frame, "StopMovingOrSizing")
            F.call(frame, "SetUserPlaced", false)
            local okLeft, left = F.call(frame, "GetLeft")
            local okTop, top = F.call(frame, "GetTop")
            if okLeft and okTop and type(left) == "number" and type(top) == "number" then
                F.moved = { left = left, top = top }
                -- The client hangs a moved frame by a corner of its own choosing.
                F.hang(left, top)
            end
        end)
    end
    header.title = UI.Label(header, { font = "head", color = "text.head",
        point = { "LEFT", header, "LEFT", F.PAD, 0 } })
    if header.title then header.title:SetResolver(F.TEXT.title) end
    header.close = UI.Button(header, { kind = "ghost", native = true,
        templates = { "UIPanelCloseButton" }, caption = "CLOSE", sound = "windowClose",
        point = { "RIGHT", header, "RIGHT", -4, 0 },
        onClick = function() F.hide(true) end })
    if header.close ~= nil and F.callable(UI.NativeTemplate)
        and UI.NativeTemplate(header.close) ~= nil then
        F.call(header.close, "SetCaption", nil)
    elseif header.close ~= nil then
        F.call(header.close, "SetWidth", 64)
    end
    -- The list opens by itself, so its own switch is one press away.
    if header.close ~= nil and F.callable(UI.SettingsCog) then
        header.settings = UI.SettingsCog(header, { tab = "game", group = "bags", size = 20,
            point = { "RIGHT", header.close, "LEFT", -4, 0 } })
    end
    return header
end

function F.buildBar(host)
    local bar = UI.ActionBar(host, {})
    if bar == nil then return nil end
    F.bar = bar
    -- The commit seam: never shown, takes no mouse. The adapter's binder sets its click,
    -- and the press's perform presses it inside the player's own click.
    F.seam = UI.Button(bar, { width = 1, height = 1 })
    F.call(F.seam, "EnableMouse", false)
    F.call(F.seam, "Hide")
    F.press = UI.ConfirmButton(bar.slots.primary, {
        mechanism = "insecure-call",
        key = "BAG_SPACE_DELETE", fallback = F.TEXT.delete(),
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        actionBar = bar,
        revalidate = F.revalidate,
        -- The click re-reads the stack it acts on, so the age of the arm proves nothing more.
        freshnessFromRevalidate = true,
        -- Drawn ready only once it takes the click.
        drawSettle = true,
        quietWait = F.QUIET_WAIT,
        stages = { { perform = F.perform, deadlineFn = function()
            return (tonumber(BBB.BAG_SPACE_SETTLE_SECONDS) or 10) + 2
        end } },
        outcome = F.outcome,
        failureSentence = F.failText,
    })
    if F.press == nil then return nil end
    F.call(F.press, "SetUIEnabled", false)
    F.call(F.press, "Hide")
    F.keep = UI.Button(bar.slots.secondary, { kind = "ghost", width = 80, fit = true,
        minWidth = 64, key = "BAG_SPACE_KEEP", fallback = F.TEXT.keep(),
        onClick = F.onKeep })
    F.call(F.keep, "Hide")
    F.offer = UI.Button(bar.slots.primary, { kind = "primary", width = 120, fit = true,
        key = "BAG_SPACE_OFFER_AGAIN", fallback = F.TEXT.offer(), onClick = F.onOffer })
    F.call(F.offer, "Hide")
    F.call(bar, "SetPrimaryFamily", { F.press, F.offer, F.TEXT.delete, F.TEXT.combine })
    return bar
end

function F.buildFoot(host)
    local row = UI.Frame(host, { height = F.FOOT })
    if row == nil then return nil end
    F.keptButton = UI.Button(row, { kind = "ghost", width = 96, fit = true, minWidth = 64,
        point = { "RIGHT", row, "RIGHT", 0, 0 }, onClick = F.onKeptView })
    F.call(F.keptButton, "SetWords", function()
        if F.view == "kept" then return UI.ButtonCaption("BACK") end
        return BBB.FormatLabel("BAG_SPACE_KEPT_VIEW", "Kept (%d)", F.keptCount or 0)
    end)
    F.foot = UI.TextBlock(row, { maxLines = 1, font = "small", color = "text.low" })
    if F.foot ~= nil then
        -- Centred on the row, as the Kept button is; the block is as tall as its words.
        F.call(F.foot, "SetPoint", "LEFT", row, "LEFT", 0, 0)
        F.call(F.foot, "SetPoint", "RIGHT", F.keptButton or row,
            F.keptButton and "LEFT" or "RIGHT", -8, 0)
        -- The reasons on hover, over the words alone and above the block: the block's own
        -- hover is for words it cut. Motion only, so a click reaches what is beneath.
        local okTip, tip = pcall(_G.CreateFrame, "Frame", nil, row)
        if okTip and type(tip) == "table" then
            F.call(tip, "SetPoint", "TOPLEFT", F.foot, "TOPLEFT", 0, 0)
            F.call(tip, "SetPoint", "BOTTOMLEFT", F.foot, "BOTTOMLEFT", 0, 0)
            F.call(tip, "SetFrameLevel", (select(2, F.call(F.foot, "GetFrameLevel")) or 0) + 1)
            if not F.call(tip, "SetMouseMotionEnabled", true) then F.call(tip, "EnableMouse", true) end
            F.call(tip, "SetMouseClickEnabled", false)
            F.call(tip, "SetScript", "OnEnter", function(self) F.footEnter(self) end)
            F.call(tip, "SetScript", "OnLeave", function(self) F.footLeave(self) end)
            F.footTip = tip
        end
    end
    return row
end

function F.build()
    if F.frame ~= nil then return true end
    if not (F.callable(UI.Panel) and F.callable(UI.List) and F.callable(UI.ActionBar)
        and F.callable(UI.ConfirmButton) and F.callable(UI.Stack)
        and F.callable(UI.TextBlock) and F.callable(UI.RowCache)) then
        return false
    end
    local frame = UI.Panel(_G.UIParent, { width = F.WIDTH, height = F.HEIGHT })
    if frame == nil then return false end
    F.call(frame, "Hide")
    F.call(frame, "EnableMouse", true)
    F.call(frame, "SetClampedToScreen", true)
    F.frame = frame
    frame.header = F.buildHeader(frame)
    local stack = UI.Stack(frame, { gap = "sm",
        point = { { "TOPLEFT", frame, "TOPLEFT", F.PAD, -F.HEADER },
            { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -F.PAD, F.PAD } } })
    if stack == nil then return false end
    F.stack, frame.stack = stack, stack
    local host = stack:Host()
    F.verdict = UI.TextBlock(host, { maxLines = 3, font = "body", color = "text.mid" })
    stack:Add(F.verdict, { measure = true })
    F.provider = F.makeProvider(F.COLUMNS)
    F.keptProvider = F.makeProvider(F.KEPT_COLUMNS)
    F.list = UI.List(host, { subline = true, stateFill = true, keepsPick = F.keepsPick,
        emptyState = { becauseResolver = F.emptyText, nextResolver = F.emptyCounts },
        onSelectionChanged = F.onSelection })
    if F.list == nil then return false end
    frame.list = F.list
    F.listRoom = { fill = true, min = F.ROWS_MIN }
    stack:Add(F.list, F.listRoom)
    -- Room for a refusal's sentence above the picked row's line.
    F.line = UI.TextBlock(host, { maxLines = 5, font = "body", color = "text.hi" })
    stack:Add(F.line, { measure = true, pin = "bottom" })
    local bar = F.buildBar(host)
    if bar == nil then return false end
    stack:Add(bar, { measure = true, pin = "bottom" })
    F.call(bar, "OnHeight", function()
        if F.flowing then return end
        F.flowing = true
        F.call(stack, "Reflow")
        F.reveal()
        F.flowing = nil
    end)
    -- Handles on the frame for every region that draws words, the price fence's walk
    -- among their readers.
    frame.bar, frame.verdict, frame.line = bar, F.verdict, F.line
    frame.press, frame.keep, frame.offer = F.press, F.keep, F.offer
    frame.footRow = F.buildFoot(host)
    if frame.footRow ~= nil then
        frame.footRow.text, frame.footRow.kept, frame.footRow.tip = F.foot, F.keptButton,
            F.footTip
    end
    if frame.footRow ~= nil then stack:Add(frame.footRow, { height = F.FOOT, pin = "bottom" }) end
    local okFrame, events = pcall(_G.CreateFrame, "Frame")
    F.events = okFrame and events or nil
    F.call(F.events, "SetScript", "OnEvent", function() F.requestPaint() end)
    if not F.call(frame, "HookScript", "OnHide", F.onHide) then
        F.call(frame, "SetScript", "OnHide", F.onHide)
    end
    if not F.call(frame, "HookScript", "OnShow", F.onShow) then
        F.call(frame, "SetScript", "OnShow", F.onShow)
    end
    return true
end

-- ── Showing and hiding ──────────────────────────────────────────────────────

function F.listen(on)
    for _, event in ipairs({ "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }) do
        F.call(F.events, on and "RegisterEvent" or "UnregisterEvent", event)
    end
end

function F.show(how)
    if not F.build() then return false end
    F.view, F.keptId, F.said, F.why, F.took = "list", nil, nil, nil, nil
    F.how, F.pickedFor, F.dropShown, F.drawn = how, nil, nil, nil
    F.listRoom.min = how == "loot" and F.LOOT_ROWS_MIN or F.ROWS_MIN
    if not F.pending() and F.flight == nil then F.clearSelection(nil) end
    F.setOneLine(false)
    F.fit()
    F.place()
    F.lootShown, F.merchantShown = F.lootFrame() ~= nil, F.merchantFrames() ~= nil
    F.showing = true
    F.call(F.frame, "Show")
    F.showing = nil
    shared.noteShown(how)
    F.listen(true)
    F.paint()
    return true
end

-- Shown again with its parent (the interface hidden and shown): drawn afresh, as a show
-- draws it.
function F.onShow()
    if F.showing or not F.shown() then return end
    F.listen(true)
    F.pickedFor = nil
    F.paint()
end

-- Every figure goes with the frame: a hidden region still carries its words.
function F.onHide()
    F.listen(false)
    if not F.pending() and F.flight == nil then F.clearSelection(nil) end
    F.reading, F.byId, F.said, F.why, F.took = nil, nil, nil, nil, nil
    F.dropShown, F.drawn = nil, nil
    F.provider:Fill({})
    F.keptProvider:Fill({})
    F.call(F.list, "Refresh")
    F.setBlock(F.verdict, nil)
    F.setBlock(F.foot, nil)
    F.call(F.footTip, "Hide")
    F.setLine(nil)
    F.call(F.bar, "ClearContext")
    if F.callable(UI.StandDownPriceRetraction) then UI.StandDownPriceRetraction(F.frame) end
end

function F.hide(byPlayer)
    if F.frame == nil then return false end
    local was = F.shown()
    F.call(F.frame, "Hide")
    if was then shared.noteHidden(byPlayer == true) end
    return true
end

function F.onKeep()
    local frozen = F.selected
    if frozen == nil or frozen.kind ~= "delete" then return end
    -- The second click of a double click is about the row before the one the list just picked.
    local now = F.now()
    if F.own and F.ownAt ~= nil and now ~= nil
        and now - F.ownAt < (tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0.4) then
        return
    end
    local ok, kept, why = pcall(BBB.BagSpaceKeep, BBB, frozen.itemId)
    if not ok or (kept ~= true and why ~= "full") then
        -- Nothing was saved: the row stays, and so does the pick.
        F.said = F.TEXT.keepFailed()
        F.paint()
        return
    end
    -- Another row stands picked in place of one the list picked itself.
    if F.own then F.pickedFor = nil end
    F.clearSelection(nil)
    if kept ~= true then
        local okList, ids = pcall(BBB.BagSpaceKept, BBB)
        F.said = BBB.FormatLabel("BAG_SPACE_KEPT_FULL", "Kept list is full (%d).",
            okList and type(ids) == "table" and #ids or 0)
    end
    F.paint()
end

function F.onOffer()
    local entry = F.keptId and F.byId and F.byId[F.keptId] or nil
    if entry == nil or entry.itemId == nil then return end
    pcall(BBB.BagSpaceOfferAgain, BBB, entry.itemId)
    F.keptId = nil
    F.paint()
end

function F.onKeptView()
    if F.pending() or F.flight ~= nil then return end
    F.clearSelection(nil)
    F.view = F.view == "kept" and "list" or "kept"
    F.keptId, F.said, F.pickedFor = nil, nil, nil
    F.paint()
end

shared.onAsk = function(kind, reason)
    if kind == "show" then
        F.show(reason == "loot" and "loot" or "command")
    elseif kind == "hide" then
        F.hide(false)
    elseif kind == "repaint" then
        F.requestPaint()
    end
end

--- The list's frame once it was first shown, else nil: for a picture or a test to read.
function UI.BagSpaceFrame()
    return F.frame
end

--- `/bbb space` and a click on the bag value line: show the list, or hide it where it stands;
--- the whole of it where it stands as its one line.
function BBB.BagSpaceToggle()
    if F.shown() and not F.oneLine then return F.hide(true) end
    return F.show("command")
end
