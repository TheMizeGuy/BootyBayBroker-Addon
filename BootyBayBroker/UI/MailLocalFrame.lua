-- UI/MailLocalFrame.lua — the Mail page's To send list on Retail and WoW Forever: MailLocal.lua's
-- groups, one row a kind that opens to its items, a tick and a character on every row, the next
-- mail's rows lit, and the one press that sends it. Retail and WoW Forever only: `_Mainline.toc`
-- alone lists this file; Logistics.lua mounts the pane beside the Opened and Sent lists.
--
-- It draws the model's rows and names no price reader. The press is the confirm control every
-- action goes through: the click reads the bags again, stops with the difference where the mail is
-- no longer the one shown, and hands MailAdapter.lua exactly those stacks. After a mail is gone the
-- next one is lit; nothing sends it but the next press.

local _, BBB = ...

local UI = BBB.UI
local label = BBB.LocaleLabel

-- The file's private functions and words, in one table.
local F = { HEAD = 22, GAP = "md", TICK = 14, INSECURE = "insecure-call",
    -- How often a wait with no event of its own is looked at again while it stands on the bar.
    LOOK_SECONDS = 1 }

local function callable(value) return type(value) == "function" end

function F.call(object, method, ...)
    if type(object) ~= "table" or not callable(object[method]) then return nil end
    local ok, a, b = pcall(object[method], object, ...)
    if not ok then return nil end
    return a, b
end

function F.ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b
end

function F.clock()
    local now = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    return type(now) == "number" and now == now and now or nil
end

F.TEXT = {
    heading = function() return label("MAIL_LOCAL_HEADING", "Mail to send") end,
    empty = function() return label("UI_SECTION_EMPTY_TITLE_MAIL", "Nothing to send") end,
    loading = function() return label("BAG_SPACE_LOADING", "Reading bags") end,
    auction = function() return label("MAIL_LOCAL_AUCTION", "For auction") end,
    disenchant = function() return label("MAIL_LOCAL_DISENCHANT", "To disenchant") end,
    choose = function() return label("MAIL_LOCAL_CHOOSE", "Choose") end,
    several = function() return label("MAIL_LOCAL_SEVERAL", "Several") end,
    everyKind = function() return label("MAIL_LOCAL_EVERY_KIND", "Every kind without a character") end,
    sellsToo = function() return label("MAIL_LOCAL_SELLS_TOO", "Goods for auction too") end,
    nobody = function() return label("MAIL_LOCAL_NOBODY", "Nobody") end,
    pick = function() return label("MAIL_LOCAL_PICK", "choose a character under To.") end,
    ticks = function() return label("MAIL_LOCAL_TICKS", "tick what to send.") end,
    notSaved = function() return label("BAG_SPACE_KEEP_FAILED", "Could not save that.") end,
}

function F.stacksText(n)
    if n == 1 then return label("MAIL_LOCAL_STACKS_ONE", "1 stack") end
    return BBB.FormatLabel("MAIL_LOCAL_STACKS", "%d stacks", n)
end

--- "Bankalt · 12 stacks": the next mail on the bar.
function F.mailText(mail)
    return BBB.SafeEcho(mail.recipient, 128) .. BBB.JoinSeparator() .. F.stacksText(#mail.stacks)
end

--- "12 stacks sent to Bankalt.": the mail that went, while the bar already names the next.
function F.sentText(mail)
    local n, name = #mail.stacks, BBB.SafeEcho(mail.recipient, 128)
    if n == 1 then return BBB.FormatLabel("MAIL_LOCAL_SENT_ONE", "1 stack sent to %s.", name) end
    return BBB.FormatLabel("MAIL_LOCAL_SENT", "%d stacks sent to %s.", n, name)
end

-- A character's class colour as the client keeps it, or nil for one no record names a class of.
function F.classInk(class)
    local colors = rawget(_G, "RAID_CLASS_COLORS")
    local ink = type(colors) == "table" and type(class) == "string" and colors[class] or nil
    if type(ink) ~= "table" then return nil end
    local r, g, b = tonumber(ink.r), tonumber(ink.g), tonumber(ink.b)
    if r == nil or g == nil or b == nil then return nil end
    return r, g, b
end

-- "the mail to Bankalt was not sent.", with the game's own words for it where it gave some: the bar
-- already names the next mail, which is another character's.
function F.refusedText(name)
    local said = BBB.FormatLabel("MAIL_LOCAL_REFUSED", "the mail to %s was not sent.", BBB.SafeEcho(name, 128))
    local turned = BBB.MailLocal.turned[BBB.FoldCase(name)]
    local words = turned and turned.words
    return words and said .. " " .. BBB.SafeEcho(words, 160) or said
end

-- A character's name in its class's colour, as a menu's line writes it.
function F.nameText(target)
    local name = BBB.SafeEcho(target.name, 128)
    local r, g, b = F.classInk(target.class)
    if r == nil then return name end
    return ("|cff%02x%02x%02x%s|r"):format(math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5),
        math.floor(b * 255 + 0.5), name)
end

-- The goods of `mail` the game would not take, by their stacks' keys, as the sentence that says so, or
-- nil for none.
function F.notAttached(mail, keys)
    local missing, names = {}, {}
    for _, key in ipairs(keys or {}) do missing[key] = true end
    for _, stack in ipairs(mail.stacks) do
        if missing[stack.key] then
            missing[stack.key] = nil
            names[#names + 1] = BBB.SafeEcho(stack.name, 96)
        end
    end
    if #names == 0 then return nil end
    return BBB.FormatLabel("MAIL_LOCAL_NOT_ATTACHED", "the game would not attach %s.", table.concat(names, ", "))
end

-- What tells one mail from another: whom it goes to and the stacks in it, wherever in the bags they
-- lie.
function F.signature(mail)
    if mail == nil then return nil end
    local parts = {}
    for i, stack in ipairs(mail.stacks) do parts[i] = stack.key .. "." .. stack.count end
    table.sort(parts)
    return mail.recipient .. "|" .. table.concat(parts, "|")
end

-- The difference between the mail shown and the one the bags hold at the click, or nil: another
-- character, or more or less of an item.
function F.diff(was, now)
    if F.signature(was) == F.signature(now) then return nil end
    local fields, reason = {}, "qty_changed"
    -- By the item, not its name, which two qualities of a reagent share.
    local names = {}
    local function counts(mail)
        local held, order = {}, {}
        for _, stack in ipairs(mail and mail.stacks or {}) do
            local key = stack.key
            if held[key] == nil then order[#order + 1] = key end
            held[key], names[key] = (held[key] or 0) + stack.count, stack.name
        end
        return held, order
    end
    local function words(key, count)
        return BBB.FormatLabel("MAIL_HISTORY_ITEM_QTY", "%s ×%d", BBB.SafeEcho(names[key], 96), count or 0)
    end
    local before, order = counts(was)
    local after, later = counts(now)
    for _, key in ipairs(later) do
        if before[key] == nil then order[#order + 1] = key end
    end
    for _, key in ipairs(order) do
        if before[key] ~= after[key] then
            if before[key] == nil or after[key] == nil then reason = nil end
            fields[#fields + 1] = { key = "item", was = words(key, before[key]),
                now = words(key, after[key]), kind = "text" }
        end
    end
    if now ~= nil and was.recipient ~= now.recipient then
        reason = nil
        fields[#fields + 1] = { key = "recipient", was = BBB.SafeEcho(was.recipient, 128),
            now = BBB.SafeEcho(now.recipient, 128), kind = "text" }
    end
    return #fields > 0 and { reason = reason, fields = fields } or nil
end

-- ── The list ────────────────────────────────────────────────────────────────

-- To is as wide as the widest name it may show, with the arrow's room beside it.
function F.columns(pane)
    local function widest(measure)
        local reading, best, most = pane.reading or {}, nil, 0
        local function try(words)
            local width = words ~= nil and measure(words) or 0
            if width > most then best, most = words, width end
        end
        for _, target in ipairs(reading.targets or {}) do try(BBB.SafeEcho(target.name, 128)) end
        if reading.me ~= nil and reading.me.name ~= nil then try(BBB.SafeEcho(reading.me.name, 128)) end
        try(F.TEXT.choose())
        try(F.TEXT.several())
        return best
    end
    return {
        { key = "tick", cell = "text", width = 18, sortable = false, required = true },
        { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 120, sortable = false },
        { key = "stacks", titleKey = "SHOP_COL_STACKS", titleFallback = "Stacks", cell = "num", width = 52,
            sortable = false },
        { key = "to", titleId = "TO", cell = "glyph", glyphAfter = true, sample = widest, width = 132,
            maxWidth = 220, sortable = false, required = true },
    }
end

-- Whether the pointer is on `region`, `slack` units around it counted.
local function over(region, slack)
    if type(region) ~= "table" or not callable(region.IsMouseOver) or F.call(region, "IsShown") == false then
        return false
    end
    slack = slack or 0
    local ok, answer = pcall(region.IsMouseOver, region, slack, -slack, -slack, slack)
    return ok and BBB.PlainValue(answer) == true
end

-- A row's own parts, built once a pooled row: the box that ticks it and the mark that opens a kind.
-- `row.mailTo` is its To cell where a press there opens the menu (F.bindTo). The row keeps the mouse and
-- hands each its click by the pointer's place (UI.List's `_cellPress`), so its own light stands under all
-- of them, and a press anywhere else on it opens a kind or ticks an item.
function F.dress(pane, row)
    if row.mailTick ~= nil then return end
    row.mailTick = UI.CheckBox(row, { size = F.TICK })
    F.call(row.mailTick, "EnableMouse", false)
    F.call(row.mailTick and row.mailTick.text, "Hide")
    row.mailSome = UI.Glyph(row.mailTick or row, "minus", { size = F.TICK - 2, token = "accent",
        point = { "CENTER", row.mailTick or row, "CENTER", 0, 0 } })
    row.mailOpen = UI.Glyph(row, "chevronRight", { size = 14, token = "text.mid" })
    local function under()
        -- A cell stands two units inside its row above and below.
        if over(row.mailTo, 2) then return "to" end
        if over(row.mailTick, 3) then return "tick" end
        return nil
    end
    row._cellPress = {
        IsVisible = function() return true end,
        IsMouseOver = function() return under() ~= nil end,
        GetScript = function() return function() pane:OnCell(row, under()) end end,
    }
end

local function placeOn(region, cell)
    if region == nil or cell == nil or region.mailCell == cell then return end
    region.mailCell = cell
    F.call(region, "ClearAllPoints")
    F.call(region, "SetPoint", "LEFT", cell, "LEFT", 0, 0)
end

-- An item's cell. A version ("of the Bear") goes by its own name and link, so that the hover is the piece
-- carried and a narrow cell keeps the end that tells it from the next.
function F.bindItem(cell, item)
    if item.version == nil then
        cell:SetItem(item.link or item.itemId, item.quality)
        return
    end
    local ending, id, suffix = nil, F.ask("ItemVersionOfLink", item.link)
    if id == item.itemId and type(suffix) == "number" and suffix > 0 then
        local ok, _, _, tail = pcall(BBB.ItemVersionName, BBB, id, suffix)
        ending = ok and tail or nil
    end
    cell:BindItem(item.itemId, item.name, item.quality, item.link, ending)
end

function F.makeProvider(pane)
    local columns = F.columns(pane)
    local provider = { columns = columns, cache = UI.RowCache(columns), rows = {} }
    function provider:count() return #self.rows end
    function provider:idFor(i)
        local entry = self.rows[i]
        return entry and entry.id or nil
    end
    function provider:idIsStable() return true end
    function provider:sort() return false end
    function provider:Fill(rows)
        self.rows, self.byId = rows, {}
        self.cache:InvalidateAll()
        for _, entry in ipairs(rows) do self.byId[entry.id] = entry end
    end
    function provider:hoverHead(id)
        local entry = self.byId[id]
        return entry and entry.item == nil and F.groupName(entry.group) or nil
    end
    -- Why goods still stand here after a press, in the bar's words.
    function provider:hoverLines(id, _, write)
        local entry = self.byId[id]
        local target = entry and F.refusedOf(entry.item or entry.group)
        if target ~= nil then write:Text(UI.ActionTitle("disarmed") .. ": " .. F.refusedText(target.name)) end
    end
    function provider:bind(row, i)
        local entry, cells = self.rows[i], row.cells
        if entry == nil or type(cells) ~= "table" then return end
        F.dress(pane, row)
        local group, item = entry.group, entry.item
        local ticked = item == nil and (group.part and "some" or group.ticked) or (item.ticked and "all" or "none")
        if cells.tick then cells.tick:SetUntrusted(nil) end
        placeOn(row.mailTick, cells.tick)
        -- What stays with this character takes no yes or no.
        F.call(row.mailTick, (item or group).here and "Hide" or "Show")
        F.call(row.mailTick, "SetChecked", ticked == "all")
        F.call(row.mailSome, ticked == "some" and "Show" or "Hide")
        if cells.item then
            if item ~= nil then
                F.bindItem(cells.item, item)
            else
                cells.item:SetItem(nil, nil, F.groupName(group), true)
            end
        end
        if row.mailOpen ~= nil then
            placeOn(row.mailOpen, cells.item)
            if item == nil then UI.SetGlyph(row.mailOpen, pane.open[group.id] and "chevronDown" or "chevronRight") end
            F.call(row.mailOpen, item == nil and "Show" or "Hide")
        end
        -- The stacks that go, as the bar counts them; of a kind wholly unticked all it holds.
        if cells.stacks then cells.stacks:SetNumber(item == nil and group.count or #item.stacks) end
        F.bindTo(row, cells.to, item or group, pane.reading.me, F.picks(entry))
    end
    return provider
end

-- Whether a row opens the menu of characters: every kind and its items; the two rows under the kinds go
-- as one, so none of their items does.
function F.picks(entry) return entry.item == nil or entry.group.name ~= nil end

-- The character of a row whom the game refused a mail at this visit, or nil: of a kind that goes to
-- several, the first such one.
function F.refusedOf(holder)
    if holder.here then return nil end
    if holder.to ~= nil and holder.to.turned ~= nil then return holder.to end
    for _, item in ipairs(holder.items or {}) do
        if not item.here and item.to ~= nil and item.to.turned ~= nil then return item.to end
    end
    return nil
end

-- The To cell: a character's name in its class's colour (this one's own for what stays), or the word
-- that asks for one, and the arrow where a press opens the menu. The game's refusal takes the arrow's
-- place, its reason on the row's hover; the press is the same.
function F.bindTo(row, cell, holder, me, opens)
    row.mailTo = opens and cell or nil
    if cell == nil then return end
    if F.refusedOf(holder) ~= nil then
        F.call(cell, "SetGlyph", "warn", "warn")
    else
        F.call(cell, "SetGlyph", opens and "chevronDown" or nil, "text.mid")
    end
    local target = not holder.several and (holder.here and me or holder.to) or nil
    local r, g, b
    if target ~= nil then
        cell:SetUntrusted(target.name)
        r, g, b = F.classInk(target.class)
    else
        cell:SetUntrusted(holder.several and F.TEXT.several() or F.TEXT.choose())
    end
    if r == nil then
        local theme = UI.Theme
        local token = (target ~= nil or holder.several) and "text.hi" or "text.mid"
        r, g, b = theme.color(token, cell)
    end
    F.call(cell, "SetTextColor", r, g, b, 1)
end

function F.groupName(group)
    return group.name or (group.key == BBB.MailLocal.DISENCHANT and F.TEXT.disenchant() or F.TEXT.auction())
end

-- ── What the list leaves out ────────────────────────────────────────────────

-- The words of the reasons the Destroy page's and Bag space's lists do not share.
F.OUT_WORDS = {
    skipped = function(n) return BBB.FormatLabel("DESTROY_OUT_SKIPPED", "%d skipped in every task", n) end,
    use = function(n)
        return BBB.FormatLabel("UI_NAV_BADGE_COUNT", "%s: %d", label("DESTROY_WHY_USE", "Has a use"), n)
    end,
}

-- The reasons of `reading.out` as lines, the most stacks first, and how many stacks in all. Goods the
-- game would not attach are not among them: the bar named them.
function F.outLines(out)
    local lines, total = {}, 0
    for why, n in pairs(out or {}) do
        local words = nil
        if F.OUT_WORDS[why] ~= nil then
            words = F.OUT_WORDS[why](n)
        elseif callable(UI.LeftOutWords) then
            words = UI.LeftOutWords(why, n)
        end
        if words ~= nil then
            lines[#lines + 1] = { words = words, n = n, why = why }
            total = total + n
        end
    end
    table.sort(lines, function(a, b)
        if a.n ~= b.n then return a.n > b.n end
        return a.why < b.why
    end)
    return lines, total
end

function F.outEnter(pane, owner)
    local tip = rawget(_G, "GameTooltip")
    local lines = F.outLines(pane.reading and pane.reading.out)
    if #lines == 0 or type(tip) ~= "table" or not (callable(tip.SetOwner) and callable(UI.TooltipLine)) then return end
    if not pcall(tip.SetOwner, tip, owner, "ANCHOR_TOPLEFT") then return end
    for _, line in ipairs(lines) do UI.TooltipLine(tip, "pair", line.words) end
    F.call(tip, "Show")
end

function F.outLeave(owner)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) == "table" and BBB.PlainValue((F.call(tip, "GetOwner"))) == owner then F.call(tip, "Hide") end
end

-- ── The pane ────────────────────────────────────────────────────────────────

local function spaceOf(token, fallback)
    local value = UI.Theme and callable(UI.Theme.space) and UI.Theme.space(token)
    return type(value) == "number" and value or fallback
end

--- Build the To send list into `parent` (the Mail section, Logistics.lua): its heading with the
--- section's list chips, the rows and the bar. `opts.onSelect(id)` hears a chip.
function BBB.MailLocalBuildPane(_, parent, opts)
    opts = type(opts) == "table" and opts or {}
    if type(parent) ~= "table" or not (callable(UI.Stack) and callable(UI.List) and callable(UI.ActionBar)
        and callable(UI.ConfirmButton) and callable(UI.CheckBox) and callable(UI.Menu)
        and callable(UI.RowCache)) then
        return nil
    end
    local pane = UI.Frame(parent, {})
    if pane == nil then return nil end
    pane.stack = UI.Stack(pane, { gap = "xs", point = { { "TOPLEFT", pane, "TOPLEFT", 0, 0 },
        { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 } } })
    if pane.stack == nil then return nil end
    local host = pane.stack
    pane.open, pane.stamps, pane.reading = {}, {}, nil

    pane.heading = UI.Label(host, { font = "head", color = "text.head" })
    pane.heading:SetResolver(F.TEXT.heading)
    host:Add(pane.heading, { height = F.HEAD })
    pane.chips = BBB.MailHistoryChips(host, { selected = "send", height = F.HEAD,
        point = { "RIGHT", pane.heading, "RIGHT", 0, 0 }, onSelect = opts.onSelect })

    pane.list = UI.List(host, { height = 22 + 20, stateFill = true, selectionMode = "multi",
        emptyState = { titleResolver = function()
            return pane.reading and pane.reading.loading and F.TEXT.loading() or F.TEXT.empty()
        end } })
    if pane.list == nil then return nil end
    -- The lit rows are the next mail's; a press on a row is the row's own.
    function pane.list.ToggleSelection(_, id) return pane:OnRow(id) end
    pane.provider = F.makeProvider(pane)
    pane.listSpec = { fill = true, min = 22 + 20, gap = F.GAP }
    host:Add(pane.list, pane.listSpec)

    -- How many stacks of materials stay, the reasons on the hover.
    pane.out = UI.TextBlock(host, { maxLines = 1, font = "small", color = "text.low" })
    if pane.out ~= nil then
        host:Add(pane.out, { measure = true, gap = F.GAP })
        local okTip, tip = pcall(rawget(_G, "CreateFrame") or error, "Frame", nil, pane.out)
        if okTip and type(tip) == "table" then
            F.call(tip, "SetPoint", "TOPLEFT", pane.out, "TOPLEFT", 0, 0)
            F.call(tip, "SetPoint", "BOTTOMLEFT", pane.out, "BOTTOMLEFT", 0, 0)
            if not callable(tip.SetMouseMotionEnabled) then F.call(tip, "EnableMouse", true) end
            F.call(tip, "SetMouseMotionEnabled", true)
            F.call(tip, "SetMouseClickEnabled", false)
            F.call(tip, "SetScript", "OnEnter", function(self) F.outEnter(pane, self) end)
            F.call(tip, "SetScript", "OnLeave", function(self) F.outLeave(self) end)
            pane.outTip = tip
        end
        F.call(pane.out, "Hide")
    end

    local bar = UI.ActionBar(host, { family = "mail" })
    if bar == nil then return nil end
    pane.bar = bar
    host:Add(bar, { measure = true, pin = "bottom", gap = F.GAP })
    F.call(bar, "SetPrimaryFamily", { "SEND_NEXT" })
    F.call(bar, "OnHeight", function()
        if pane.flowing then return end
        pane.flowing = true
        F.call(host, "Reflow")
        if callable(opts.onHeight) then pcall(opts.onHeight) end
        pane.flowing = nil
    end)
    -- The way back from sending by hand, once the game refused the addon's own send.
    pane.retry = UI.Button(bar.slots.secondary, { kind = "secondary", width = 160, fit = true, minWidth = 120,
        key = "MAIL_SEND_TRY_AGAIN", fallback = "Try sending again", onClick = function()
            if F.ask("MailSendTryAgainOffered") ~= true then return end
            F.ask("MailSendClearGuided")
            pane:RequestPaint()
        end })
    F.call(pane.retry, "Hide")
    pane.menu = UI.Menu(pane)

    -- ── The player's presses on a row ───────────────────────────────────────

    function pane:OnRow(id)
        local entry = pane.provider.byId and pane.provider.byId[id] or nil
        if entry == nil then return false end
        if entry.item ~= nil then return not entry.item.here and pane:Tick(entry) end
        pane.open[id] = not pane.open[id] or nil
        pane:Refresh()
        return true
    end

    function pane:Kept(answer)
        pane.said = answer ~= true and { kind = "disarmed", because = F.TEXT.notSaved } or nil
        pane:Refresh()
        return answer
    end

    function pane:Tick(entry)
        return pane:Kept(F.ask("MailLocalTick", entry.group.id, entry.item and entry.item.key or nil))
    end

    function pane:OnCell(row, which)
        local entry = pane.provider.byId and pane.provider.byId[row._id] or nil
        if entry == nil then return end
        if which == "tick" then return pane:Tick(entry) end
        if which == "to" then return pane:OpenMenu(entry, row.mailTo) end
    end

    -- Who a row may go to. On a kind two ticks widen the pick, above the names, whose press closes the
    -- menu: to every kind without a character, and to the goods for auction while nobody sells for the
    -- player. A kind or an item of one may stay with the character playing. The items of the two rows
    -- under the kinds go as one; the greens to disenchant, to one who can.
    function pane:OpenMenu(entry, at)
        local entries, wide = {}, {}
        local group, item, reading = entry.group, entry.item, pane.reading
        if group.name == nil and item ~= nil then return false end
        if item == nil and group.name ~= nil then
            local others = false
            for _, other in ipairs(reading.groups) do
                if other.name ~= nil and other.id ~= group.id and other.to == nil and not other.here and not other.several then
                    others = true
                end
            end
            local function tick(key, text)
                entries[#entries + 1] = { kind = "check", text = text,
                    checked = function() return wide[key] == true end,
                    onToggle = function(on) wide[key] = on == true end }
            end
            if others then tick("empty", F.TEXT.everyKind) end
            if not reading.seller and callable(BBB.StackSellAdvice) then tick("sells", F.TEXT.sellsToo) end
            if #entries > 0 then entries[#entries + 1] = { kind = "gap" } end
        end
        local function offer(target)
            -- The menu draws a function's words as they are, and a plain string without its colour.
            entries[#entries + 1] = { text = function() return F.nameText(target) end, onPress = function()
                pane:Kept(F.ask("MailLocalPick", group.id, item and item.itemId or nil, target.name, wide))
            end }
        end
        for _, target in ipairs(reading.targets) do
            if group.key ~= BBB.MailLocal.DISENCHANT or target.disenchants then offer(target) end
        end
        if group.name ~= nil and reading.me.name ~= nil then offer(reading.me) end
        if group.key == BBB.MailLocal.AUCTION then
            entries[#entries + 1] = { kind = "gap" }
            entries[#entries + 1] = { text = F.TEXT.nobody, onPress = function()
                pane:Kept(F.ask("MailLocalPick", group.id, nil, nil))
            end }
        end
        return pane.menu:Open(entries, { below = at })
    end

    -- ── The press ───────────────────────────────────────────────────────────

    function pane:Press()
        if pane.press ~= nil then return pane.press end
        pane.press = UI.ConfirmButton(bar.slots.primary, {
            family = "mail", mechanism = F.INSECURE, caption = "SEND_NEXT",
            width = UI.ACTION_BAR_PRIMARY_WIDTH or 150, actionBar = bar, drawSettle = true,
            -- The click reads the bags again, whole, and stops on any difference.
            freshnessFromRevalidate = true,
            revalidate = function(ctx)
                local fresh = F.ask("MailLocalNext")
                local diff = F.diff(ctx.mail, fresh)
                if diff == nil then
                    ctx.mail = fresh
                    return true
                end
                -- The stop stands on the bar until the mail it names is another one; with none left,
                -- the bar says that nothing went.
                pane.armed = F.signature(fresh)
                diff.context = fresh and pane:Context(fresh) or nil
                pane.said = fresh == nil and { kind = "disarmed", because = function()
                    return BBB:MailSendRefusalText("revalidation_diff")
                end } or nil
                pane:RequestPaint()
                return false, diff
            end,
            perform = function(ctx) return pane:Send(ctx.mail) end,
            -- A refusal of the send is the send lane's, which falls back to the player's own Send.
            refusalStands = function() return false end,
            -- The wait lasts as long as the send lane still follows the mail.
            stillWatching = function()
                local state = F.ask("MailSendState")
                return pane.flight ~= nil and type(state) == "table" and state.inFlight == true
            end,
            failureSentence = function() return pane.said and pane.said.because() or nil end,
            outcome = function(_, result)
                if result ~= "attempted" then pane:RequestPaint() end
            end,
            onRefresh = function() pane:RequestPaint() end,
        })
        return pane.press
    end

    function pane:Context(mail)
        return { mail = mail, localKey = F.signature(mail) }
    end

    -- The one send, inside the click. Answers true once it is with the game, or false and the word
    -- that stopped it, whose sentence stays on the bar until the next press.
    function pane:Send(mail)
        pane.said = nil
        local flight = { mail = mail, calling = true }
        pane.flight = flight
        local answer, word, stop = BBB:MailLocalSend(mail)
        flight.calling = nil
        if answer == nil then
            pane.flight = nil
            pane.said = { kind = "disarmed", because = function()
                return F.notAttached(mail, stop and stop.missing)
                    or flight.answered == "failed" and F.refusedText(mail.recipient)
                    or BBB:MailSendRefusalText(word, stop) or BBB:ActionArmRefusalText(word)
            end }
            if stop and stop.missing then F.ask("MailLocalNoteRefused", stop.missing) end
            return false, word
        end
        pane.armed = nil
        if flight.answered ~= nil then
            -- The game answered inside the call: this press starts its wait first and ends it a frame on.
            local function settle() pane:Settle(flight.answered) end
            if not BBB.ClientAfter(0, settle) then settle() end
        elseif answer.mode == "guided_manual" then
            -- The stacks are on the game's Send tab, and the player types the name.
            local function byHand()
                pane:HandOver("guided", function() return answer.sentence end)
                pane:RequestPaint()
            end
            if not BBB.ClientAfter(0, byHand) then byHand() end
        end
        return true
    end

    -- What the mail waits on is the player's, in the game's own window: the press's part is over.
    function pane:HandOver(kind, because)
        local flight = pane.flight
        if flight == nil or flight.wait ~= nil then return end
        flight.wait = { kind = kind, because = because }
        F.call(pane.press, "Settle", "confirmed")
    end

    BBB.MailLocal.onSettled(function(outcome)
        local flight, said = pane.flight, pane.said
        if flight == nil then
            -- The game answered after the wait was given up: said in place of the doubt, wherever that stood.
            if outcome ~= "unknown" and said ~= nil and said.kind == "unknown" then
                pane:Say(outcome, said.mail)
                pane.said.late = true
                pane:RequestPaint()
            end
        elseif flight.calling then
            flight.answered = outcome
        else
            pane:Settle(outcome)
        end
    end)

    function pane:Say(outcome, mail)
        pane.said = { mail = mail,
            kind = outcome == "confirmed" and "done" or outcome == "unknown" and "unknown" or "disarmed",
            because = function()
                if outcome == "confirmed" then return F.sentText(mail) end
                if outcome == "failed" then return F.refusedText(mail.recipient) end
                return BBB:MailSendOutcomeText(outcome)
            end }
    end

    -- What became of the mail with the game.
    function pane:Settle(outcome)
        local flight = pane.flight
        if flight == nil then return end
        pane.flight = nil
        pane:Say(outcome, flight.mail)
        if flight.wait == nil then
            F.call(pane.press, "Settle", outcome, outcome == "failed" and "interrupted" or nil)
        end
        pane:RequestPaint()
    end

    -- What a wait reads as on the bar: the player's move, but for the game's own turn and a send that is
    -- switched off.
    local TURN = { inbox_busy = "pending", send_in_flight = "pending", adapter_disabled = "disarmed",
        adapter_unsupported = "disarmed" }
    -- The waits an event ends; any other is looked at again while it stands on the bar.
    local HEARD = { mailbox_closed = true }

    function pane:WaitOn(held)
        pane.waiting = held
        if held == nil or HEARD[held] or pane.later then return end
        pane.later = BBB.ClientAfter(F.LOOK_SECONDS, function()
            pane.later = nil
            if pane.waiting == nil then return end
            if F.call(pane, "IsVisible") == true and F.ask("MailLocalHeld") == pane.waiting then
                pane:WaitOn(pane.waiting)
            else
                pane:RequestPaint()
            end
        end) == true
    end

    -- A state on the bar. What the player has to do is a note, as on the section's own bar, no warning.
    function pane:Tell(kind, because)
        bar:SetState(kind, { becauseResolver = because, tone = kind == "guided" and "info" or nil })
    end

    function pane:PaintBar()
        local mail, flight = pane.reading.next, pane.flight
        pane.waiting = nil
        local press = mail ~= nil and pane:Press() or nil
        if flight ~= nil and flight.wait == nil then
            local state = F.ask("MailSendState")
            if type(state) == "table" and state.secureConfirm then
                pane:HandOver("blizzard_confirm", function() return BBB:MailSendSecureConfirmText() end)
            end
        end
        local phase = pane.press ~= nil and F.call(pane.press, "Phase") or nil
        if phase == "pending" then return end
        -- Not while a mail attached for the player's own Send still stands: it would change nothing there.
        bar:SetSecondary(flight == nil and F.ask("MailSendTryAgainOffered") == true and pane.retry or nil)
        if flight ~= nil and flight.wait ~= nil then
            bar:SetPrimary(nil)
            bar:SetContext({ noteResolver = function() return F.mailText(flight.mail) end })
            pane:Tell(flight.wait.kind, flight.wait.because)
            return
        end
        if mail == nil then
            F.call(pane.press, "Disarm")
            bar:SetPrimary(nil)
            bar:ClearContext()
            -- What the player unticked himself needs no word.
            local said, ticked, waits = pane.said, false, false
            for _, group in ipairs(pane.reading.groups) do
                ticked, waits = ticked or group.ticked ~= "none", waits or group.waits
            end
            if said ~= nil then
                pane:Tell(said.kind, said.because)
            elseif ticked or waits then
                pane:Tell("guided", ticked and F.TEXT.pick or F.TEXT.ticks)
            else
                bar:SetState("idle")
            end
            return
        end
        if bar:Primary() ~= press then bar:SetPrimary(press) end
        bar:SetContext({ noteResolver = function() return F.mailText(mail) end })
        local held = F.ask("MailLocalHeld")
        pane:WaitOn(held)
        if held ~= nil then
            pane.armed = nil
            F.call(press, "Disarm")
            F.call(press, "SetUIEnabled", false)
            local said = pane.said
            if said ~= nil and (said.kind == "unknown" or said.late) then
                -- A mail nobody could vouch for comes before what the next one waits for.
                pane:Tell(said.kind, said.because)
            else
                pane:Tell(TURN[held] or "guided", function() return BBB:MailSendRefusalText(held) end)
            end
            return
        end
        local key = F.signature(mail)
        if phase == "review" and pane.armed == key then return end
        -- A mail the player has not been shown stands its moment before a press sends it. The next mail
        -- may read like the last, so what was shown is forgotten once a mail is with the game, while the
        -- press waits and as the page leaves the screen.
        if pane.armed ~= key then pane.shownAt = F.clock() end
        pane.armed = key
        local ctx = pane:Context(mail)
        ctx.shownAt = pane.shownAt
        F.call(press, "SetUIEnabled", true)
        press:SetContext(ctx)
        local said = pane.said
        if said ~= nil then pane:Tell(said.kind, said.because) end
    end

    -- ── The repaint ─────────────────────────────────────────────────────────

    function pane:Refresh()
        pane.dirty, pane.due = nil, nil
        local reading = BBB:MailLocalReading()
        pane.reading = reading
        F.call(pane.chips, "Offer")
        F.call(pane.chips, "Select", "send", true)
        local rows, lit = {}, {}
        for _, group in ipairs(reading.groups) do
            rows[#rows + 1] = { id = group.id, group = group }
            for _, item in ipairs(pane.open[group.id] and group.items or {}) do
                rows[#rows + 1] = { id = item.rowId, group = group, item = item }
            end
        end
        for _, entry in ipairs(rows) do
            if reading.next ~= nil and reading.next.lit[entry.id] then lit[#lit + 1] = entry.id end
        end
        pane.provider:Fill(rows)
        pane.list:SetProvider(pane.provider)
        pane.list:SetSelection(lit)
        pane:PaintOut()
        bar:HoldLayout()
        local ok, err = pcall(pane.PaintBar, pane)
        bar:ReleaseLayout()
        F.call(host, "Reflow")
        if not ok then error(err, 0) end
        return true
    end

    -- "9 left out", under the list while it has the room (Fold).
    function pane:PaintOut()
        if pane.out == nil then return end
        local _, total = F.outLines(pane.reading and pane.reading.out)
        pane.left = total
        pane.out:SetUntrusted(total > 0 and BBB.FormatLabel("BAG_SPACE_LEFT_OUT", "%d left out", total) or nil)
        F.call(pane.outTip, "SetWidth", callable(UI.TextWidth) and math.max(1, UI.TextWidth(pane.out.text, 0)) or 1)
        F.call(pane.out, total > 0 and not pane.folded and "Show" or "Hide")
    end

    -- One repaint on the next frame while the pane is on the screen, else when it next comes on.
    function pane:RequestPaint()
        if F.call(pane, "IsVisible") ~= true then
            pane.dirty = true
            return
        end
        if pane.due then return end
        pane.due = true
        local function paint()
            if pane.due then pane:Refresh() end
        end
        if not BBB.ClientAfter(0, paint) then paint() end
    end

    function pane:IsEmpty() return pane.provider:count() == 0 end

    -- The Mail section's split (Logistics.lua `mailSplit`), as the Opened and Sent lists answer it.
    function pane:Fold(level)
        level = (level == "list" or level == "note") and level or nil
        if pane.folded == level then return false end
        pane.folded = level
        for _, part in ipairs({ pane.list, pane.chips }) do F.call(part, level == "list" and "Hide" or "Show") end
        pane:PaintOut()
        F.call(host, "Reflow")
        return true
    end
    function pane.FixedHeight(frame, level)
        if level == nil then level = frame.folded end
        local gap = spaceOf(F.GAP, 8)
        local foot = F.call(bar, "IsShown") ~= false and (F.call(bar, "ContentHeight") or 0) or 0
        if level == "list" then return F.HEAD + (foot > 0 and foot + gap or 0) end
        local left = level ~= "note" and (frame.left or 0) > 0 and F.call(frame.out, "ContentHeight") or 0
        return F.HEAD + gap + (left > 0 and left + gap or 0) + (foot > 0 and foot + gap or 0)
    end

    -- A mail of the task list stands on the section's own bar while the player works it.
    function pane:SetBarShown(shown)
        F.call(bar, shown and "Show" or "Hide")
        F.call(host, "Reflow")
    end

    F.call(pane, "HookScript", "OnShow", function()
        if pane.dirty then
            pane:Refresh()
        elseif pane.reading ~= nil and pane.armed == nil then
            pane:RequestPaint()
        end
    end)
    F.call(pane, "HookScript", "OnHide", function() pane.armed = nil end)
    BBB.MailLocal.watch(function() pane:RequestPaint() end)
    local create = rawget(_G, "CreateFrame")
    local ok, ear = false, nil
    if callable(create) then ok, ear = pcall(create, "Frame") end
    if ok and type(ear) == "table" and callable(ear.RegisterEvent) and callable(ear.SetScript) then
        ear:SetScript("OnEvent", function(_, event)
            -- What became of the last visit's mail is that visit's to say.
            if event == "MAIL_SHOW" then pane.said = nil end
            pane:RequestPaint()
        end)
        for _, event in ipairs({ "MAIL_SHOW", "MAIL_CLOSED", "MAIL_INBOX_UPDATE", "MAIL_SUCCESS", "MAIL_FAILED",
            "MAIL_SEND_INFO_UPDATE", "SECURE_TRANSFER_CONFIRM_SEND_MAIL", "PLAYER_REGEN_ENABLED" }) do
            pcall(ear.RegisterEvent, ear, event)
        end
    end
    F.call(pane, "Hide")
    return pane
end
