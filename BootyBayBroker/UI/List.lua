-- UI/List.lua — the virtualized list: a fixed row pool, a provider that owns the
-- data, and a per-frame bind budget. It is the performance core of the in-game
-- shell, and every rule below exists because a list is the one widget a player can
-- make do work sixty times a second.
--
-- FIVE RULES DECIDE EVERY SHAPE IN THIS FILE.
--
-- 1. THE LIST NEVER OWNS THE DATA. A provider answers `count`, `idFor`, `bind`,
--    `sort` and `setFilter`, and carries a `UI.RowCache` holding every display
--    STRING a row will need. The list holds `visible + 1` row frames and rebinds
--    them; it copies nothing, sorts nothing and formats nothing. A provider without
--    a cache is REFUSED (section 9.3, T-L9) rather than drawn from, because the
--    first sibling surface that formats inside `bind` would void the allocation
--    property while this file's own gate still passed on its own fixture.
--
-- 2. NO FRAME IS CREATED DURING A SCROLL. WoW frames cannot be destroyed, so a pool
--    that grows with the data is a leak whose only in-game symptom is memory that
--    never comes back. The pool is sized once per GEOMETRY change (`SetSize`,
--    `SetDensity`); scrolling moves an integer, and a 12-row list that later shows
--    12,000 rows still holds `visible + 1` frames. There is no `ScrollFrame`, no
--    `scrollChild`, and no `OnUpdate` anywhere in the scroll path: an OnUpdate is
--    the client rendering rather than the player acting.
--
-- 3. A TURN IS BOUNDED, AND WHAT IT DID NOT REACH IS BLANKED. `LIST_BIND_BUDGET_MS`
--    (2 ms, the shipped `SCAN_WORK_BUDGET_MS` figure) and `LIST_MAX_ROWS_PER_TURN`
--    (48) end a turn; the remainder continues on a zero-delay timer inside the
--    containment shape Scanner.lua's `runGuarded` already ships, because a raise inside the
--    client's own frame loop propagates out of the addon entirely. Rows the turn did
--    not reach are CLEARED and marked, never left carrying the previous position's
--    text: a stale row is a row lying about the data under it, and the player cannot
--    see that it is lying.
--
-- 4. NOTHING IS ALLOCATED PER TICK, AND BOTH HALVES OF THAT ARE MEASURED. The
--    STRUCTURAL half is `list._structAlloc`: this file's own bind path has exactly
--    three sites that construct anything, all three are degraded arms, and each
--    increments the counter — so 0 is a statement about this file and a non-zero
--    reading names which kind of allocation happened. It says NOTHING about a
--    provider, which is where a `format` call actually goes; the MEASURED half is
--    `addon/tests/support/ui.lua`'s bracketed heap delta over a 10,000-row provider,
--    with a 1 KB ceiling, and `test_ui_list.lua`'s T-L7 fails that gate on purpose
--    with a provider that formats inside `bind`.
--
-- 5. THE LIST WRITES NO TEXT. `addon/UI/Widgets.lua` holds the directory's ONE
--    `SetText` call site and the one sanitized route into it, and this file keeps it
--    that way: every cell here is a widget, and a cell is cleared through the
--    widget's own setter rather than through the sink. A provider writes its cached
--    strings into the cells the row already carries.
--
-- 6. A REFRESH KEEPS WHERE THE PLAYER IS (A8-1, spec 2026-09-22 section 2.2).
--    Every surface repaints by handing the list the SAME provider again; that used
--    to reset the scroll, the sort, the filter and — through the provider's own
--    setFilter("") — the search the player had typed, so a row click jumped the list
--    to its top. The same provider now keeps all four and re-issues the sort and
--    the filter to the provider; only a DIFFERENT provider resets. And a refresh
--    rebinds each visible row in place: blanking is for rows a budgeted turn did not
--    reach, never a step every refresh takes.
--
-- 7. THE LIST IS A TABLE, AND THE ROW OWNS THE MOUSE. Columns lay themselves out
--    from the list's own width (flex columns share the remainder between their
--    `minWidth` and `maxWidth`; a column shrinks to its `minWidth` before another
--    drops; a column with a `dropOrder` or a higher `priority` number drops first
--    when the width runs out and comes back when it returns; and nothing is ever
--    laid past the list's edge), the pool follows the frame's height, rows carry
--    hover and zebra grounds, the scrollbar has a thumb, and no child of a row takes
--    a click: the row selects, shows the item's tooltip, and hands a modified click
--    to the client's own link router (A8-4, A8-9, A8-13, A8-14).
--
-- 8. THE TABLE IS ONE CARD (spec 2026-09-22 section 1.3; kit-1, kit-5, design-2).
--    A list draws its own panel ground and a one-unit edge unless its caller says
--    it already sits in a frame (`bg = false`, `border = false`); its header is ONE
--    bar on the rows' own column grid, captions in the small face with a rule under
--    them and NO mark between columns (the column gap and the figure lead set them
--    apart), never a row of outlined buttons; the column a list is sorted by
--    carries the arrow, whether a header click or the surface's
--    declared order (`opts.sort`, `provider.defaultSort`) put it there; and the row
--    grounds run to the header's width, giving the scrollbar's band back to the
--    rows whenever the bar is not needed. The edge is drawn ABOVE the rows, so a
--    full window of rows does not paint over it.
--
-- WHAT THIS FILE DELIBERATELY DOES NOT DO: it issues no client query. `SetFilter`
-- narrows rows already in the list (section 9.3a). The arbitration rules that govern
-- a real auction-house search live with the surfaces that own one, and a source
-- guard in the suite holds the boundary.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION at load and resolved to a string at call time: UI files
-- load BEFORE Locales\enUS.lua in every TOC, so a label captured here would be
-- nil for the session.
local label = BBB.LocaleLabel

local floor = math.floor

-- ── The budget ──────────────────────────────────────────────────────────────
--
-- Published on the namespace rather than kept local, and READ at turn granularity
-- rather than captured, so a surface that needs a tighter turn on its own client can
-- set one and see it on the next refresh instead of at the next /reload. The two
-- figures are the program's limits table: 2 ms is the shipped `SCAN_WORK_BUDGET_MS`,
-- and 48 rows is comfortably above the ~29 a 560 px window shows at the regular
-- 20 px row, so the continuation path is reachable only by a taller window or a slow
-- client — which is exactly what the suite injects.
UI.LIST_BIND_BUDGET_MS = 2
UI.LIST_MAX_ROWS_PER_TURN = 48

-- One wheel notch, in rows. Shift is a whole page, which is the client's own
-- convention everywhere else in its UI.
UI.LIST_WHEEL_ROWS = 3

-- The table metrics (spec 2026-09-22 section 1.3): a left gutter of md, a column
-- gap of sm, and a right gutter of 8 before the 12-px scrollbar. The scrollbar's
-- band is RESERVED whether or not it is shown, so the columns do not jump sideways
-- the moment a list grows past its window.
UI.LIST_LEFT_GUTTER = 8
UI.LIST_COLUMN_GAP = 4
UI.LIST_RIGHT_GUTTER = 8
-- The room a column keeps in FRONT of it, on top of the gap, wherever the shown column
-- before it is a right-aligned figure (a num or money cell, or `justify = "RIGHT"`)
-- and it is not one itself. Four units between a figure's last digit and the first
-- letter of the words after it read as one run: "- 2 – 12 h" as a negative range,
-- "Unit Price from" as one heading.
--
-- EVERY COLUMN TAKES IT, unless it declares `lead = false` or sets itself off with an
-- `inset` of its own (design-11). It was opt-in (`lead = true`), and the columns that
-- asked for it were the ones a figure stood before AT THE DECLARED WIDTH: where the
-- width ran out and a led column dropped, the unled one behind it moved up beside the
-- figure, and the dock's headers read "Your price Reason" and "Qty Status" at 4
-- units. Measured on the SHOWN neighbour, so a drop can no longer undo it. `lead =
-- true` is still read: the default it now is, and on an inset column both.
UI.LIST_FIGURE_LEAD = 8

-- Whether a column's content ends at its right edge.
function UI.ListColumnRightAligned(column)
    if type(column) ~= "table" then return false end
    return column.cell == "num" or column.cell == "money" or column.justify == "RIGHT"
end

-- The lead a column takes after `previous` (the shown column before it, or nil). A
-- column that sets itself off with an `inset` of its own takes none on top of it
-- unless it says `lead = true`: the inset already is the room its surface chose
-- (Shopping's status column), and adding the lead there cut its words at 1.4x.
function UI.ListColumnLead(column, previous)
    if type(column) ~= "table" or column.lead == false or previous == nil then return 0 end
    if column.lead ~= true and (tonumber(column.inset) or 0) > 0 then return 0 end
    if UI.ListColumnRightAligned(column) or not UI.ListColumnRightAligned(previous) then
        return 0
    end
    return UI.LIST_FIGURE_LEAD
end

-- THE SUBLINE (opt-in, `SetSubline`): a second line of small text under a row's
-- cells, for a list too narrow for the columns that carry what a row IS — the
-- auction dock's companion column, where a figure's source, age and shape would
-- otherwise have no room at all. Rows grow by this much; every cell keeps its
-- one-line layout in the band above it, and the provider writes the line in its
-- own `bind` (rule 5: the list writes no text).
UI.LIST_SUBLINE_HEIGHT = 14

-- The flex column's floor when a caller states none, and a fixed column's width
-- when a caller states none.
local DEFAULT_FLEX_MIN = 60

-- How far above the list's own frame level the card's edge is lifted: past the body
-- (+1), its rows (+2) and the frames a row carries (+3: an item cell, a badge), with
-- room for a row widget that nests one more.
local EDGE_LEVEL_LIFT = 6

-- How many turns a client with NO C_Timer may take to finish one window inside a
-- single call. The window is `visible + 1` rows and a turn binds at least one, so
-- this cannot be reached by correct code; it is here because an unbounded loop over
-- a state a provider can move is a spin, and a spin in the harness is a HUNG test
-- rather than a failing one.
local SYNC_TURN_CAP = 256

-- ── The vocabularies ────────────────────────────────────────────────────────
--
-- One-line functions rather than values, for the reason every vocabulary in
-- UI/Widgets.lua is one: the locale table does not exist when this file loads, and
-- `test_locales`' scanner reads a literal key beside its literal fallback at a
-- resolver call.

function UI.ListUnsortableText()
    return label("UI_LIST_UNSORTABLE", "this column cannot be sorted here.")
end

-- THE LIST'S OWN STATES SAY WHAT, WHY AND WHAT NEXT (house style): a title, one
-- sentence, and a press where the list itself can act. They used to be a lone
-- lower-case sentence under no title, and the loading view's timed-out conversion
-- then drew a bare danger mark over it.
function UI.ListNoCacheTitle()
    return label("UI_LIST_NO_CACHE_TITLE", "This list cannot be drawn")
end

function UI.ListNoCacheText()
    return label("UI_LIST_NO_CACHE", "The addon gave this list rows it cannot show.")
end

-- Nothing the player presses mends a list the addon fed the wrong shape, so the next
-- step says where they can carry on rather than offering a press that would fail too.
function UI.ListNoCacheNext()
    return label("UI_LIST_NO_CACHE_NEXT", "The rest of the window still works.")
end

function UI.ListLoadingTitle()
    return label("UI_LIST_LOADING_TITLE", "Reading the list")
end

function UI.ListLoadingText()
    return label("UI_LIST_LOADING_ROWS", "The rows are still coming in.")
end

-- A wait asks nothing of the player: the rows draw themselves the moment they come.
function UI.ListLoadingNext()
    return label("UI_LIST_LOADING_NEXT", "They show here as soon as they arrive.")
end

-- After the loading view's deadline: the list can ask its provider again, so the
-- timed-out view offers that press rather than "close this and open it again".
function UI.ListReadAgainCaption()
    return label("UI_LIST_READ_AGAIN", "Read again")
end

function UI.ListTimedOutNext()
    return label("UI_LIST_TIMED_OUT_NEXT", "Press Read again to ask for the rows once more.")
end

-- A search that matched nothing is not an empty list: the section's own "nothing on
-- your list yet" over a list of forty lines the filter hid was a sentence that lied.
-- A list built with `noMatchState = true` says this instead (UI.List).
function UI.ListNoMatchTitle()
    return label("UI_LIST_NO_MATCH_TITLE", "No matches")
end

function UI.ListNoMatchText()
    return label("UI_LIST_NO_MATCH", "Nothing on this list matches your search.")
end

function UI.ListNoMatchNext()
    return label("UI_LIST_NO_MATCH_NEXT", "Clear the search to see the whole list.")
end

function UI.ListClearSearchCaption()
    return label("UI_LIST_CLEAR_SEARCH", "Clear search")
end

-- The state-view models that hold no list, declared ONCE at file scope. A model
-- built per refresh would be a table allocated on a path the empty state reaches on
-- every rebind of an empty list. The loading model names its list (its timed-out
-- press re-reads it), so it is built once per LIST instead (loadingModelFor).
local NO_CACHE_MODEL = { titleResolver = UI.ListNoCacheTitle,
    becauseResolver = UI.ListNoCacheText, nextResolver = UI.ListNoCacheNext }

-- ── UI.RowCache ─────────────────────────────────────────────────────────────
--
-- The memoized display strings, filled by the data owner when the data CHANGES and
-- read by `bind`. Every string a row needs — the money string from
-- FormatMoneyIcons, the formatted quantity, the item name — belongs here rather
-- than in `bind`: concatenation, `format`, `SetText` with a NUMBER and
-- `GetItemInfo` all allocate, and all four belong to the fill path.
--
-- STRINGS ONLY, and that refusal is the whole mechanism. A number in the cache would
-- push its formatting back into `bind` through SetText's own coercion, and the
-- zero-allocation property would be lost with every gate still green.
local ROW_CACHE_MARKER = "BBB.UI.RowCache/1"

function UI.RowCache(columns)
    -- The declared column keys, when the caller supplied columns: a typo net, not a
    -- second schema. A cache built without them takes any key, because a surface may
    -- legitimately memoize a string no column renders directly (a sort key, a
    -- tooltip body).
    local keys = nil
    if type(columns) == "table" then
        keys = {}
        local declared = 0
        for i = 1, #columns do
            local column = columns[i]
            if type(column) == "table" and type(column.key) == "string" then
                keys[column.key] = true
                declared = declared + 1
            end
        end
        if declared == 0 then keys = nil end
    end

    local rows = {}
    local cache = { __rowCache = ROW_CACHE_MARKER }

    function cache:Set(index, key, text)
        local i = tonumber(index)
        if i == nil or type(key) ~= "string" or type(text) ~= "string" then
            return false
        end
        if keys ~= nil and not keys[key] then return false end
        local row = rows[i]
        if row == nil then
            row = {}
            rows[i] = row
        end
        row[key] = text
        return true
    end

    function cache:Get(index, key)
        local row = rows[tonumber(index) or 0]
        if row == nil then return nil end
        return row[key]
    end

    function cache:InvalidateRow(index)
        local i = tonumber(index)
        if i == nil then return false end
        rows[i] = nil
        return true
    end

    function cache:InvalidateAll()
        rows = {}
        return true
    end

    return cache
end

-- The MARKER is what the predicate rests on, not the shape. A table carrying four
-- functions with the right names is exactly what a well-meaning surface would hand
-- over, and it would have none of the invalidation the list depends on.
function UI.IsRowCache(value)
    return type(value) == "table"
        and value.__rowCache == ROW_CACHE_MARKER
        and type(value.Set) == "function"
        and type(value.Get) == "function"
        and type(value.InvalidateRow) == "function"
        and type(value.InvalidateAll) == "function"
end

-- ── The design system, read at call time ────────────────────────────────────
--
-- Read rather than captured for the reason UI/Widgets.lua reads it: a file that
-- captured the table at load would hold a stale one on any build where Theme.lua
-- failed to load, and would index a nil instead of drawing an unpainted list.
local function themeTable()
    local theme = UI.Theme
    if type(theme) ~= "table" then return nil end
    return theme
end

local function themeRow(density, fallback)
    local theme = themeTable()
    if not theme or type(theme.row) ~= "function" then return fallback end
    local ok, height = pcall(theme.row, density)
    if not ok or type(height) ~= "number" or height <= 0 then return fallback end
    return height
end

local function themeSpace(token, fallback)
    local theme = themeTable()
    if not theme or type(theme.space) ~= "function" then return fallback end
    local ok, step = pcall(theme.space, token)
    if not ok or type(step) ~= "number" then return fallback end
    return step
end

-- The selection mark's thickness (Theme.mark), or `fallback` on a build without it.
local function themeMark(fallback)
    local theme = themeTable()
    if not theme or type(theme.mark) ~= "function" then return fallback end
    local ok, units = pcall(theme.mark, "select")
    if not ok or type(units) ~= "number" then return fallback end
    return units
end

local function themeColor(token)
    local theme = themeTable()
    if not theme or type(theme.color) ~= "function" then return nil end
    return theme.color(token)
end

local function themeFont(region, token)
    local theme = themeTable()
    if not theme or type(theme.applyFont) ~= "function" then return nil end
    local ok, arm = pcall(theme.applyFont, region, token)
    if not ok then return nil end
    return arm
end

local function themeBorder(frame, token)
    local theme = themeTable()
    if not theme or type(theme.border) ~= "function" then return nil end
    local ok, arm = pcall(theme.border, frame, token)
    if not ok then return nil end
    return arm
end

-- ── Client construction, feature-detected and pcall'd ───────────────────────

local function createFrame(kind, parent, template)
    if type(_G.CreateFrame) ~= "function" then return nil end
    local ok, frame = pcall(_G.CreateFrame, kind or "Frame", nil, parent, template)
    if not ok or type(frame) ~= "table" then return nil end
    return frame
end

local function createTexture(parent, layer)
    if type(parent) ~= "table" or type(parent.CreateTexture) ~= "function" then
        return nil
    end
    local ok, texture = pcall(parent.CreateTexture, parent, nil, layer or "ARTWORK")
    if not ok or type(texture) ~= "table" then return nil end
    return texture
end

-- One optional method call with the callability check and the pcall this file's
-- rule 2 demands. Nothing here builds a table, so it is safe on an update path.
-- Preserve arity: RegisterForClicks rejects trailing nil arguments.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok = pcall(fn, object, ...)
    if not ok then return false end
    return true
end

local function paintTexture(texture, token, alpha)
    local r, g, b, a = themeColor(token)
    if r == nil then return false end
    return call(texture, "SetColorTexture", r, g, b, alpha or a)
end

-- ── The structural allocation counter ───────────────────────────────────────
--
-- THREE SITES, and every one of them is a DEGRADED ARM: correct code takes none, so
-- the counter is 0 by construction and any non-zero reading names a defect rather
-- than a cost. `test_ui_list.lua` forces each of the three, because a counter nobody
-- has watched move is a counter nobody has tested.
--
--   "table"   — `Selection()` BUILDS a table. A provider that reads the list's
--               selection from inside `bind` therefore makes this file allocate one
--               per row on its behalf, which is a real antipattern with a real cost
--               and no other symptom. Charged only while a bind is in flight: a
--               shell reading the selection between frames is not this file's fault
--               and must not dirty the gate.
--   "concat"  — an id that is neither a string nor a number has to be coerced before
--               it can key the selection set, and a coercion is a string
--               construction. Only a malformed provider reaches it.
--   "closure" — the continuation and coalescing callbacks are hoisted ONCE per list;
--               a list that lost one builds it again, which is a closure per turn
--               rather than one per list.
local function chargeAlloc(list, kind)
    list._structAlloc = list._structAlloc + 1
    list._structAllocKind = kind
end

-- ── The cell factory ────────────────────────────────────────────────────────
--
-- Five kinds, each a widget from the catalog, because a list that drew its own text
-- would be the directory's second SetText call site and the sanitization contract
-- would have two definitions.
--
-- THREE TABLE RULES LIVE HERE. A money cell is TABLE money (grouped, sized icons,
-- full precision — UI.MoneyText's "table" mode). A badge cell paints its WORD in
-- text.hi and leaves the hue to the glyph (rule L2: `danger` on a row ground is
-- 4.33:1, enough for a glyph and not for small text). And an item cell does NOT
-- take the mouse: a client Button does by default, and one sitting over the row ate
-- the row's selection click, its double-click and its tooltip (A8-4) — the row
-- does all three now.
local function buildCell(row, kind, column, iconSize)
    local width = column.width
    if kind == "num" then
        return UI.Value(row, { width = width, justify = column.justify or "RIGHT",
            color = column.color })
    elseif kind == "money" then
        return UI.MoneyText(row, { mode = "table", width = width,
            justify = column.justify or "RIGHT", color = column.color })
    elseif kind == "item" then
        return UI.ItemCell(row, { width = width, interactive = false, mouse = false,
            size = iconSize })
    elseif kind == "badge" then
        return UI.Badge(row, { width = width, state = "muted", wordColor = "text" })
    end
    return UI.Label(row, { width = width, justify = column.justify or "LEFT",
        color = column.color })
end

-- A POOLED CELL IS DRESSED FOR THE COLUMN IT SERVES NOW (journey-12). Cells are pooled
-- by kind, so the text cell a provider swap hands to a right-justified "Have mats"
-- column may be the one a left-justified "Age" column built: it kept its LEFT, and
-- "2 1/1" read as one figure across two columns. The justification and the text
-- colour are the column's, written every time the cell is handed to a column: that
-- is a column-set change, never a scroll, and an unconditional write cannot be
-- fooled by a colour a provider's own bind painted over the last one.
local DEFAULT_JUSTIFY = { text = "LEFT", num = "RIGHT", money = "RIGHT" }

local function dressCell(cell, kind, column)
    local justify = DEFAULT_JUSTIFY[kind]
    if justify == nil or cell == nil then return end
    call(cell, "SetJustifyH", column.justify or justify)
    local r, g, b, a = themeColor(column.color or "text.hi")
    if r ~= nil then call(cell, "SetTextColor", r, g, b, a) end
end

-- The empty display string, as a hoisted resolver rather than a value: a closure per
-- cleared cell would be an allocation on the blank path, and the blank path runs over
-- a whole window.
local BLANK_TEXT = function() return "" end

-- CLEARED THROUGH THE WIDGET'S OWN SETTER, never through the sink — and through the
-- setter that CANNOT latch stale.
--
-- This is the one place the row cache's own contract bites back. A provider binds a
-- memoized string with the region's raw `SetText` (section 9.3: "`bind` calls
-- `SetText(cache:Get(i, "price"))` on an existing string"), which writes the FONT
-- STRING without touching the widget's latch fields. A clear routed through
-- `SetUntrusted("")` or `SetNumber(nil)` therefore compares against the value it
-- itself last wrote, sees no change, returns early — and leaves the provider's text
-- standing under a row the turn never reached. That is exactly the stale row this
-- file exists to make impossible, so the text-bearing clear goes through
-- `SetResolver`, which re-resolves unconditionally. `blankRow`'s own `_blank` latch
-- is what keeps that from costing anything twice.
local function clearCell(kind, cell)
    if cell == nil then return end
    if kind == "item" then
        cell:SetItem(nil)
    elseif kind == "badge" then
        cell:SetState("muted")
    elseif type(cell.SetResolver) == "function" then
        cell:SetResolver(BLANK_TEXT)
    end
end

-- ── Cut-short text on the row's hover ───────────────────────────────────────
--
-- A text cell the client TRUNCATED keeps its whole string on the region (GetText
-- answers what was set, not what fits), so a row with no item to show can hand the
-- player the rest of it. Only text-bearing cells are read — a text column's label and
-- an item cell's name — and only while shown: a dropped column's words are not the
-- row's to show. Nothing here builds anything but the tooltip's own lines.
local function cutText(region)
    if type(region) ~= "table" or type(region.IsTruncated) ~= "function" then return nil end
    if type(region.IsShown) == "function" then
        local ok, visible = pcall(region.IsShown, region)
        if ok and not visible then return nil end
    end
    local ok, truncated = pcall(region.IsTruncated, region)
    if not (ok and truncated) then return nil end
    local read, text = pcall(region.GetText, region)
    if read and type(text) == "string" and text ~= "" then return text end
    return nil
end

local function showCutText(list, row, tip)
    local columns, cells = list._columns, row.cells
    if columns == nil or cells == nil or type(tip.AddLine) ~= "function" then return false end
    local shown = false
    for i = 1, #columns do
        local column = columns[i]
        local cell = column.shown ~= false and cells[column.key] or nil
        local region = nil
        if cell ~= nil and column.cell == "item" then
            region = cell.text
        elseif cell ~= nil and column.cell == "text" then
            region = cell
        elseif cell ~= nil and column.cell == "badge" then
            -- A status word its badge cut at the cell's edge (UI.Badge bounds it).
            region = cell.text
        end
        local text = cutText(region)
        if text ~= nil then
            if not shown then pcall(tip.SetOwner, tip, row, "ANCHOR_RIGHT") end
            -- The tooltip's body register (tip.body), the words the row cut short.
            local r, g, b = themeColor("tip.body")
            pcall(tip.AddLine, tip, text, r or 1, g or 1, b or 1, true)
            shown = true
        end
    end
    if shown and type(tip.Show) == "function" then pcall(tip.Show, tip) end
    return shown
end

-- ── The provider's own lines on the row's hover ─────────────────────────────
--
-- A row has more to say than its columns hold: a cancelled auction's refunded
-- deposit and its fee, a sale's cut, the figure a column dropped at this width.
-- The cut-text hover above shows only what a cell cut short, so those had no
-- place at all (the Ledger's Unit price column drops at the default 688-unit well and
-- its figure went with it). A provider that answers `hoverLines` is asked for
-- them when the pointer comes to one of its rows:
--
--   function provider:hoverLines(id, index, write)
--       write:Head(text)             the head of the lines, in the tooltip's gold
--       write:Pair(label, figure)    a label (text.mid) and its figure (white),
--                                    the figure at the tooltip's right edge
--       write:Text(text)             a sentence, white, wrapped
--       write:Age(text)              a note on the pair above it: text.low,
--                                    indented one step
--   end
--
-- ONE SET OF REGISTERS, the item tooltip's own (Tooltip.lua's block): labels
-- text.mid, figures white, ages text.low and indented, so a row's lines and the
-- price lines above them read as one tooltip. The lines follow the item's
-- tooltip where the row has an item, and the cut-short text where it has none.
--
-- The strings are the PROVIDER'S: locale-resolved words and figures it formatted
-- (its row cache holds them already), written as given. An off-disk string goes
-- through the provider's own sanitizer first, as it does before a cell. The list
-- reads no price and formats nothing here; `write` is one table per list, so a
-- hover builds nothing.
local HOVER_INDENT = "  "

local function hoverColor(token)
    local r, g, b = themeColor(token)
    return r or 1, g or 1, b or 1
end

-- The tooltip takes the row as its owner the first time a line is written to a
-- tooltip the row has not opened yet.
local function hoverOpen(write)
    if not write._opened then
        write._opened = true
        pcall(write._tip.SetOwner, write._tip, write._row, "ANCHOR_RIGHT")
    end
    write._wrote = true
end

local hoverWriter = {}
hoverWriter.__index = hoverWriter

function hoverWriter:Head(text)
    if type(text) ~= "string" or text == "" or self._tip == nil then return false end
    hoverOpen(self)
    local r, g, b = hoverColor("tip.head")
    return (pcall(self._tip.AddLine, self._tip, text, r, g, b))
end

function hoverWriter:Pair(labelText, figure)
    if type(labelText) ~= "string" or labelText == "" or self._tip == nil then return false end
    hoverOpen(self)
    local r, g, b = hoverColor("text.mid")
    if type(figure) ~= "string" or figure == ""
        or type(self._tip.AddDoubleLine) ~= "function" then
        return (pcall(self._tip.AddLine, self._tip, labelText, r, g, b, true))
    end
    local fr, fg, fb = hoverColor("tip.body")
    return (pcall(self._tip.AddDoubleLine, self._tip, labelText, figure, r, g, b, fr, fg, fb))
end

function hoverWriter:Text(text)
    if type(text) ~= "string" or text == "" or self._tip == nil then return false end
    hoverOpen(self)
    local r, g, b = hoverColor("tip.body")
    return (pcall(self._tip.AddLine, self._tip, text, r, g, b, true))
end

function hoverWriter:Age(text)
    if type(text) ~= "string" or text == "" or self._tip == nil then return false end
    hoverOpen(self)
    local r, g, b = hoverColor("text.low")
    return (pcall(self._tip.AddLine, self._tip, HOVER_INDENT .. text, r, g, b))
end

-- Ask the row's provider for its lines. `opened` says the tooltip is already the
-- row's (its item's tooltip, or its cut-short text). Answers whether any line was
-- written.
local function showHoverLines(list, row, tip, opened)
    local provider = list._provider
    if provider == nil or type(provider.hoverLines) ~= "function" then return false end
    if row._id == nil or type(tip.AddLine) ~= "function" then return false end
    local write = list._hoverWrite
    if write == nil then
        write = setmetatable({}, hoverWriter)
        list._hoverWrite = write
    end
    write._tip, write._row = tip, row
    write._opened, write._wrote = opened and true or false, false
    pcall(provider.hoverLines, provider, row._id, row._index, write)
    local wrote = write._wrote
    write._tip, write._row = nil, nil
    if wrote and type(tip.Show) == "function" then pcall(tip.Show, tip) end
    return wrote
end

-- ── Forward declarations ────────────────────────────────────────────────────
local refresh, refreshGuarded, armContinuation

-- ── Rows ────────────────────────────────────────────────────────────────────

local function showRow(row)
    if row._visible then return end
    row._visible = true
    call(row, "Show")
end

local function hideRow(row)
    if row == nil then return end
    if row._visible == false then return end
    row._visible = false
    call(row, "Hide")
end

-- RULE L1 (Theme.lua's palette): `text.low` is legible on the resting row grounds
-- and not on bg.hover or bg.active, so a hovered or selected row repaints its
-- low-toned cells to `text.mid` and puts them back when it rests. Latched per row;
-- a column opts in by declaring `color = "text.low"`.
local function paintLowCells(list, row)
    local raised = (row._hovered or row._selectedPaint) and true or false
    if row._lowRaised == raised then return end
    row._lowRaised = raised
    local columns = list._columns
    if columns == nil then return end
    for i = 1, #columns do
        local column = columns[i]
        if column.color == "text.low" then
            local cell = row.cells[column.key]
            if cell ~= nil then
                local r, g, b, a = themeColor(raised and "text.mid" or "text.low")
                if r ~= nil then call(cell, "SetTextColor", r, g, b, a) end
            end
        end
    end
end

local function paintSelection(list, row, id)
    local wanted = (id ~= nil and list._selected[id] ~= nil) and true or false
    if row._selectedPaint == wanted then return end
    row._selectedPaint = wanted
    local texture = row.selection
    if texture ~= nil then
        if wanted then
            call(texture, "Show")
        else
            call(texture, "Hide")
        end
    end
    if row.selectMark ~= nil then call(row.selectMark, wanted and "Show" or "Hide") end
    paintLowCells(list, row)
end

-- The zebra stripe, by DATA-INDEX parity so the bands move with the rows they
-- belong to. Shown or hidden rather than repainted: a scroll of one row flips every
-- slot's parity, and a Show costs nothing a paint would.
local function paintStripe(row, index)
    local stripe = row.stripe
    if stripe == nil then return end
    local odd = index ~= nil and index % 2 == 0
    if row._stripeShown == odd then return end
    row._stripeShown = odd
    if odd then call(stripe, "Show") else call(stripe, "Hide") end
end

-- An id the selection set can be keyed by. See the "concat" site above.
local function identityKey(list, id)
    local kind = type(id)
    if id == nil or kind == "string" or kind == "number" then return id end
    chargeAlloc(list, "concat")
    return tostring(id)
end

-- THE HOVER FOLLOWS THE ROW, NOT THE SLOT. A wheel or a refresh rebinds the slot
-- under a pointer that has not moved, and the client fires no OnEnter for that, so a
-- hovered row whose id changed says its hover again (the tooltip now describes the
-- item under the pointer), and a row that empties under it takes its tooltip away.
-- Nothing is built: both scripts are the list's hoisted ones.
local function rehover(list, row)
    if not row._hovered or row._hoverId == row._id then return end
    list._onRowLeave(row)
    if row._visible ~= false then list._onRowEnter(row) end
end

local function blankRow(list, row)
    if row == nil then return end
    showRow(row)
    -- LATCH. The blank state is a state, not an action: a window that stays blank
    -- across several turns pays for it once.
    if row._blank then return end
    row._blank = true
    row._index, row._id = nil, nil
    rehover(list, row)
    paintSelection(list, row, nil)
    local columns = list._columns
    local cells = row.cells
    if columns ~= nil and cells ~= nil then
        for i = 1, #columns do
            local column = columns[i]
            clearCell(column.cell, cells[column.key])
        end
    end
    if row.subline ~= nil then row.subline:SetResolver(BLANK_TEXT) end
    -- The row's own state cell, which is what tells a blank row apart from a row
    -- whose data genuinely is empty: `Theme.state("muted").glyphText`, through the
    -- badge that renders it.
    if row.blankMark ~= nil then
        row.blankMark:SetState("muted")
        call(row.blankMark, "Show")
    end
end

-- A row with NO data under it: cleared and hidden. Not the blank state — a blank
-- row is shown with its muted mark, for a row a budgeted turn has not reached — but
-- a row past the end of the data, or every row of an empty list (A8-14). Cleared as
-- well as hidden, because a hidden region still carries its text and a fence that
-- walks the tree must find no figure a closed auction house left behind. LATCHED:
-- a row that stays empty across refreshes is cleared once.
local function emptyRow(list, row)
    if row == nil then return end
    hideRow(row)
    if row._emptied then return end
    row._emptied = true
    row._blank = false
    row._index, row._id = nil, nil
    rehover(list, row)
    paintSelection(list, row, nil)
    paintStripe(row, nil)
    local columns = list._columns
    local cells = row.cells
    if columns ~= nil and cells ~= nil then
        for i = 1, #columns do
            local column = columns[i]
            clearCell(column.cell, cells[column.key])
        end
    end
    if row.blankMark ~= nil then call(row.blankMark, "Hide") end
    if row.subline ~= nil then row.subline:SetResolver(BLANK_TEXT) end
end

-- A DROPPED COLUMN'S CELL STAYS DOWN. positionCells hides the cells of a column the
-- layout has no width for, but a text cell's SetUntrusted SHOWS the region it writes
-- (UI.Label's admission path revives a cell a refused value hid) — so a bind that
-- wrote one stood it back up where the last layout left it, past the row's right
-- edge once the list narrowed. The provider still writes it, so a column that comes
-- back shows its own row's text; this takes it off the screen again. A Hide on a
-- hidden cell is a no-op, and nothing here builds anything: it runs inside every
-- bind, and only while the layout has dropped a column at all.
local function hideDroppedCells(list, row)
    local columns = list._columns
    local cells = row.cells
    if columns == nil or cells == nil then return end
    for i = 1, #columns do
        local column = columns[i]
        if column.shown == false then
            local cell = cells[column.key]
            if cell ~= nil then call(cell, "Hide") end
        end
    end
end

local function bindRow(list, row, index)
    if row == nil then return end
    local provider = list._provider
    row._index = index
    row._blank = false
    row._emptied = false
    showRow(row)
    paintStripe(row, index)
    if row.blankMark ~= nil then call(row.blankMark, "Hide") end

    local id = nil
    local idFor = provider.idFor
    if type(idFor) == "function" then
        local ok, value = pcall(idFor, provider, index)
        if ok then id = identityKey(list, value) end
    end
    row._id = id
    paintSelection(list, row, id)

    local bind = provider.bind
    if type(bind) ~= "function" then return end
    -- The bind window. Its only reader is `Selection()`, which charges the caller
    -- for the table it builds while a row is being bound.
    list._binding = true
    -- Contained per ROW rather than per turn: one provider row that raises must not
    -- cost the other ten their paint. `pcall(f, a, b, c)` allocates nothing.
    pcall(bind, provider, row, index)
    list._binding = false
    if (list._dropped or 0) > 0 then hideDroppedCells(list, row) end
    rehover(list, row)
end

-- ── The pool ────────────────────────────────────────────────────────────────

-- A row runs the body's whole width, which is the header's, while the scrollbar is
-- not needed; while it is, the row stops at the bar's band (`_rowInset`). The
-- COLUMNS never move either way: their layout always reserves the band (rule 7), so
-- only the grounds — zebra, hover, selection — reach across it.
local function positionRow(list, row, slot)
    local top = (slot - 1) * list._rowHeight + list._offsetPx
    call(row, "ClearAllPoints")
    call(row, "SetPoint", "TOPLEFT", list.body, "TOPLEFT", 0, -top)
    call(row, "SetPoint", "TOPRIGHT", list.body, "TOPRIGHT", -(list._rowInset or 0), -top)
    call(row, "SetHeight", list._rowHeight)
end

-- Cells are pooled BY KIND inside the row, so a provider swap that keeps the same
-- column kinds reuses the regions the first provider built. WoW frames cannot be
-- destroyed, so a re-cell that built fresh ones would leak a full row set per swap.
local function iconSizeFor(list)
    local size = (list._baseRowHeight or list._rowHeight or 20) - 4
    if size < 8 then size = 8 end
    return size
end

local function acquireCell(list, row, kind, column)
    local pool = row._cellPool[kind]
    if pool == nil then
        pool = { used = 0 }
        row._cellPool[kind] = pool
    end
    pool.used = pool.used + 1
    local cell = pool[pool.used]
    if cell == nil then
        cell = buildCell(row, kind, column, iconSizeFor(list))
        pool[pool.used] = cell
        if cell ~= nil then
            -- A numbered handle beside the by-key map, so a frame walk over a row
            -- reaches a FRAME-shaped cell too: the harness records the regions a
            -- frame created, and a Badge or an ItemCell is a frame the row keeps
            -- only inside `cells`, which a walk cannot see.
            row._cellCount = row._cellCount + 1
            row["cell" .. row._cellCount] = cell
        end
    end
    return cell
end

-- Place a row's cells at the columns' laid-out x and width, showing the columns
-- the layout kept and hiding the ones it dropped (hidden, never destroyed: WoW frames
-- cannot be). LATCHED per cell, so a relayout that moved nothing re-anchors nothing.
-- The subline's region, built the first time a row needs one (a pool build or the
-- switch that turned the line on: a geometry change, never a scroll) and placed
-- under the first column's text, across the rest of the row.
local function positionSubline(list, row)
    local line = row.subline
    if line == nil then return end
    local columns = list._columns
    local first = columns and columns[1] or nil
    local x = (first and first.x or 0)
    if first ~= nil and first.cell == "item" then x = x + iconSizeFor(list) + 4 end
    local base = list._baseRowHeight or 20
    if line._sublineX == x and line._sublineBase == base then return end
    line._sublineX, line._sublineBase = x, base
    call(line, "ClearAllPoints")
    call(line, "SetPoint", "LEFT", row, "LEFT", x, -base / 2)
    call(line, "SetPoint", "RIGHT", row, "RIGHT", -(UI.LIST_RIGHT_GUTTER or 8), -base / 2)
end

-- `row.subline` exists only while the line is on, so a provider that writes it when
-- present writes nothing into a list that turned it off; the region itself is kept
-- (`_sublineSpare`) and handed back when the line returns — WoW frames cannot be
-- destroyed, so a line built twice would be a leak.
local function ensureSubline(list, row)
    if row.subline == nil then
        row.subline = row._sublineSpare
            or UI.Label(row, { font = "small", color = "text.low", justify = "LEFT" })
        row._sublineSpare = nil
    end
    positionSubline(list, row)
    return row.subline
end

local function positionCells(list, row)
    local columns = list._columns
    if columns == nil then return end
    -- With a subline the cells keep the row's TOP band, half the line's height above
    -- the row's centre; without one they sit on the centre as they always did.
    local y = list._subline and (UI.LIST_SUBLINE_HEIGHT / 2) or 0
    for i = 1, #columns do
        local column = columns[i]
        local cell = row.cells[column.key]
        if cell ~= nil then
            if column.shown == false then
                if cell._columnShown ~= false then
                    cell._columnShown = false
                    call(cell, "Hide")
                end
            else
                local x, w = column.x or 0, column.w or column.width
                if cell._columnX ~= x or cell._columnY ~= y or cell._columnShown ~= true then
                    cell._columnX, cell._columnY = x, y
                    call(cell, "ClearAllPoints")
                    call(cell, "SetPoint", "LEFT", row, "LEFT", x, y)
                end
                if cell._columnW ~= w then
                    cell._columnW = w
                    if type(cell.SetCellWidth) == "function" then
                        cell:SetCellWidth(w)
                    else
                        call(cell, "SetWidth", w)
                    end
                end
                if cell._columnShown ~= true then
                    cell._columnShown = true
                    call(cell, "Show")
                end
            end
        end
    end
    if list._subline then positionSubline(list, row) end
end

local function recellRow(list, row)
    local columns = list._columns
    if columns == nil then return end
    for _, pool in pairs(row._cellPool) do pool.used = 0 end
    for key in pairs(row.cells) do row.cells[key] = nil end
    row._itemCell = nil

    for i = 1, #columns do
        local column = columns[i]
        local cell = acquireCell(list, row, column.cell, column)
        if cell ~= nil then
            row.cells[column.key] = cell
            -- A reused cell carries the previous column set's placement: forget it,
            -- so positionCells places it for THIS set.
            cell._columnX, cell._columnY, cell._columnW, cell._columnShown = nil, nil, nil, nil
            dressCell(cell, column.cell, column)
            if column.cell == "item" and row._itemCell == nil then row._itemCell = cell end
        end
    end
    positionCells(list, row)
    row._lowRaised = nil
    paintLowCells(list, row)

    -- Anything the previous column set used and this one does not is taken off the
    -- screen rather than left carrying the old provider's text.
    for kind, pool in pairs(row._cellPool) do
        for i = pool.used + 1, #pool do
            clearCell(kind, pool[i])
            call(pool[i], "Hide")
        end
    end
end

local function buildRow(list, slot)
    local row = createFrame("Button", list.body)
    if row == nil then return nil end
    row.cells = {}
    row._cellPool = {}
    row._cellCount = 0
    row._blank = true
    row._visible = true
    row._list = list

    -- FOUR GROUNDS, BY DRAW LAYER, each painted once here and only ever shown or
    -- hidden after: the resting row (BACKGROUND), the zebra band over it (BORDER),
    -- the hover (ARTWORK), and the selection above the hover (ARTWORK, created after
    -- it and lifted a sublevel where the client takes one) — so a selected row still
    -- reads selected under the pointer. Cell text is OVERLAY and draws over all four.
    if list._zebra then
        row.ground = createTexture(row, "BACKGROUND")
        if row.ground ~= nil then
            call(row.ground, "SetAllPoints", row)
            paintTexture(row.ground, "bg.row")
        end
        row.stripe = createTexture(row, "BORDER")
        if row.stripe ~= nil then
            call(row.stripe, "SetAllPoints", row)
            paintTexture(row.stripe, "bg.rowAlt")
            call(row.stripe, "Hide")
            row._stripeShown = false
        end
    end
    if list._hover then
        row.hover = createTexture(row, "ARTWORK")
        if row.hover ~= nil then
            call(row.hover, "SetAllPoints", row)
            paintTexture(row.hover, "bg.hover")
            call(row.hover, "Hide")
        end
    end
    row.selection = createTexture(row, "ARTWORK")
    if row.selection ~= nil then
        call(row.selection, "SetDrawLayer", "ARTWORK", 1)
        call(row.selection, "SetAllPoints", row)
        paintTexture(row.selection, "bg.active")
        call(row.selection, "Hide")
    end
    -- THE SELECTION MARK (design-6.1): the accent bar at the row's leading edge that
    -- a dropdown's current row and the selected nav row wear, over the bg.active
    -- ground. The ground alone sat 1.37:1 off a resting row, and with the pointer on
    -- another row it was the only thing saying which row the detail pane shows. The
    -- bar lies in the left gutter (UI.LIST_LEFT_GUTTER), clear of every cell, inside
    -- the card's edge where the list has one.
    row.selectMark = createTexture(row, "ARTWORK")
    if row.selectMark ~= nil then
        call(row.selectMark, "SetDrawLayer", "ARTWORK", 2)
        call(row.selectMark, "SetWidth", themeMark(2))
        local inset = list._edgeInset or 0
        call(row.selectMark, "SetPoint", "TOPLEFT", row, "TOPLEFT", inset, 0)
        call(row.selectMark, "SetPoint", "BOTTOMLEFT", row, "BOTTOMLEFT", inset, 0)
        paintTexture(row.selectMark, "select.mark")
        call(row.selectMark, "Hide")
    end

    -- The row's own state cell. It is a BADGE rather than a bare font string because
    -- the muted glyph is the theme's, and the badge is the one widget that renders a
    -- state's glyph without this file naming a character.
    row.blankMark = UI.Badge(row, { width = 14, state = "muted" })
    if row.blankMark ~= nil then
        call(row.blankMark, "ClearAllPoints")
        call(row.blankMark, "SetPoint", "LEFT", row, "LEFT", 0, 0)
    end

    function row:Index() return self._index end
    function row:Id() return self._id end
    function row:IsBlank() return self._blank == true end

    -- HOISTED handlers, installed once at construction and reading `self`. A closure
    -- per row per bind is the fourth way a list allocates while scrolling, and the
    -- other three are covered by the counter.
    call(row, "RegisterForClicks", "LeftButtonUp", "RightButtonUp")
    call(row, "SetScript", "OnClick", list._onRowClick)
    call(row, "SetScript", "OnDoubleClick", list._onRowActivate)
    call(row, "SetScript", "OnEnter", list._onRowEnter)
    call(row, "SetScript", "OnLeave", list._onRowLeave)

    positionRow(list, row, slot)
    recellRow(list, row)
    if list._subline then ensureSubline(list, row) end
    return row
end

local function resizePool(list)
    local base = themeRow(list._density, 20)
    list._baseRowHeight = base
    local rowHeight = base + (list._subline and UI.LIST_SUBLINE_HEIGHT or 0)
    list._rowHeight = rowHeight
    local body = list.body
    local height = list._bodyHeight or 0
    local visible = floor(height / rowHeight)
    if visible < 0 then visible = 0 end
    list._visible = visible
    local wanted = visible + 1

    for slot = 1, wanted do
        local row = list._rows[slot]
        if row == nil then
            row = buildRow(list, slot)
            if row == nil then break end
            list._rows[slot] = row
        else
            positionRow(list, row, slot)
        end
    end
    -- The pool NEVER shrinks: frames cannot be destroyed, so a window that grew and
    -- shrank again keeps the rows it built and simply stops using them.
    list._pool = 0
    for slot = 1, wanted do
        if list._rows[slot] == nil then break end
        list._pool = slot
    end
    for slot = list._pool + 1, #list._rows do hideRow(list._rows[slot]) end
    call(body, "SetHeight", height)
    if list.scrollBar ~= nil then list.scrollBar:SetTrackHeight(height) end
    -- An item icon is the row less four (16 regular, 12 compact), so a density change
    -- re-sizes the icons the pool already carries.
    local icon = iconSizeFor(list)
    if list._iconSize ~= icon then
        list._iconSize = icon
        for slot = 1, #list._rows do
            local pool = list._rows[slot]._cellPool.item
            if pool ~= nil then
                for i = 1, #pool do
                    local cell = pool[i]
                    if cell ~= nil and type(cell.SetIconSize) == "function" then
                        cell:SetIconSize(icon)
                    end
                end
            end
        end
    end
end

-- ── The state view ──────────────────────────────────────────────────────────

-- THE STATE STANDS IN FOR THE TABLE (kit-3, the states lane's handoff). An empty or
-- loading list used to keep its column heads over a void and put its title at the
-- body's top-left, so "Nothing here yet" read as a first row of the table. While a
-- state shows, the column heads step aside and the view is CENTRED in the card:
-- across the whole card when the header bar has nothing else on it, under the bar
-- when the bar carries the list's search box, which must stay reachable (a filter
-- that matched nothing is cleared from there).
local function headerKept(list)
    return list.search ~= nil and list._searchInHeader == true
        and list._filterable ~= false
end

-- The column heads (and the bar's own ground and rule, when nothing else is on it)
-- shown or hidden. Latched, so a refresh that keeps the state touches nothing.
local function showHeaderRow(list, shown)
    local keepBar = headerKept(list)
    if list._headerRowShown == shown and list._headerBarKept == keepBar then return end
    list._headerRowShown, list._headerBarKept = shown, keepBar
    if list.header ~= nil then
        call(list.header, (shown or keepBar) and "Show" or "Hide")
    end
    for i = 1, #list._headers do
        local header = list._headers[i]
        if shown and header._columnShown ~= false and header._column ~= nil then
            call(header, "Show")
        elseif not shown then
            call(header, "Hide")
        end
    end
end

local function placeStateView(list)
    local view = list.stateView
    if view == nil then return end
    local under = headerKept(list) and list.header or nil
    if list._stateAnchor == (under or list) then return end
    list._stateAnchor = under or list
    -- Pinned on BOTH corners: a view anchored at one corner has no width, and its
    -- wrapping sentences would have nothing to wrap against.
    local pad = themeSpace("md", 8)
    call(view, "ClearAllPoints")
    if under ~= nil then
        call(view, "SetPoint", "TOPLEFT", under, "BOTTOMLEFT", pad, -pad)
    else
        call(view, "SetPoint", "TOPLEFT", list, "TOPLEFT", pad, -pad)
    end
    call(view, "SetPoint", "BOTTOMRIGHT", list.body, "BOTTOMRIGHT", -pad, pad)
end

-- The loading model, ONE per list: its timed-out press reads THIS list again. Its
-- deadline is the state view's own (UI.STATE_LOADING_TIMEOUT); past it the view is
-- titled "No answer in time" and offers Read again, which asks the provider afresh.
local function loadingModelFor(list)
    return {
        titleResolver = UI.ListLoadingTitle,
        becauseResolver = UI.ListLoadingText,
        nextResolver = UI.ListLoadingNext,
        timeoutNextResolver = UI.ListTimedOutNext,
        timeoutAction = {
            captionResolver = UI.ListReadAgainCaption,
            -- The one way back from "No answer in time" to the wait (paintState).
            onClick = function()
                list._readAgain = true
                list:Refresh()
            end,
        },
    }
end

-- The no-match model, ONE per list. The Clear search press is offered only where the
-- list owns the box the query was typed in; a surface filtering through a box of its
-- own keeps that box's text, so the sentence alone says what to do.
local function noMatchModelFor(list)
    local model = {
        titleResolver = UI.ListNoMatchTitle,
        becauseResolver = UI.ListNoMatchText,
        nextResolver = UI.ListNoMatchNext,
    }
    list._noMatchAction = {
        captionResolver = UI.ListClearSearchCaption,
        onClick = function()
            if list.search ~= nil and type(list.search.SetContents) == "function" then
                list.search:SetContents("")
            end
            list:SetFilter("")
        end,
    }
    return model
end

local function filtering(list)
    local text = list._filter
    return type(text) == "string" and text ~= "" and list._filterable ~= false
end

local function showState(list, variant, model)
    if list.stateView == nil then
        list.stateView = UI.StateView(list, { placement = list._statePlacement or "center" })
        if list.stateView == nil then return false end
    end
    showHeaderRow(list, false)
    placeStateView(list)
    list._stateVariant = variant
    list.stateView:Set(variant, model)
    call(list.stateView, "Show")
    return true
end

local function hideState(list)
    list._stateVariant = nil
    showHeaderRow(list, true)
    if list.stateView == nil then return end
    call(list.stateView, "Hide")
end

local function paintState(list, count)
    local again = list._readAgain
    list._readAgain = nil
    if count > 0 then return hideState(list) end
    local provider = list._provider
    if provider ~= nil and type(provider.isLoading) == "function" then
        local ok, loading = pcall(provider.isLoading, provider)
        if ok and loading then
            -- A wait that is already on screen keeps its view and its deadline: a
            -- re-read that finds the provider still loading must not re-arm the
            -- clock, or a list repainted every few seconds never gives up. Once the
            -- deadline passed, the timed-out view stays too: only the player's Read
            -- again starts a new wait, never an incidental repaint.
            if not again and list.stateView ~= nil and list._stateVariant == "loading" then
                local shown = list:StateVariant()
                if shown == "loading" or shown == "error" then return true end
            end
            return showState(list, "loading", list._loadingModel)
        end
    end
    if provider == nil then return end
    local noMatch = list._noMatchModel
    if noMatch ~= nil and filtering(list) then
        if list._noMatchOwn then
            noMatch.action = list.search ~= nil and list._noMatchAction or nil
        end
        return showState(list, "empty", noMatch)
    end
    showState(list, "empty", list._emptyState)
end

-- ── Headers ─────────────────────────────────────────────────────────────────

local SORT_ARROW = "Interface\\Buttons\\UI-SortArrow"
-- Blizzard's own art and its own coordinates: Blizzard_AuctionUITemplates.xml's
-- column sort arrow is 9 x 8 at TexCoords (0, 0.5625, 0, 1), and
-- Blizzard_AuctionUI.lua's SortButton_UpdateArrow flips the vertical pair for a
-- reversed sort (A8-13: the arrow used to look the same both ways).
local SORT_ARROW_WIDTH, SORT_ARROW_HEIGHT = 9, 8
local SORT_ARROW_RIGHT = 0.5625

-- Defined with the caption's placement below; paintHeader re-bounds the caption
-- whenever its arrow comes or goes.
local boundCaption

local function paintSortArrow(header, direction)
    local mark = header.sortMark
    if mark == nil or header._arrowDirection == direction then return end
    header._arrowDirection = direction
    if direction == "desc" then
        call(mark, "SetTexCoord", 0, SORT_ARROW_RIGHT, 1, 0)
    else
        call(mark, "SetTexCoord", 0, SORT_ARROW_RIGHT, 0, 1)
    end
end

local function paintHeader(list, header)
    -- A column its caller DECLARED unsortable was built without a click and without
    -- a reason, and a pooled header that once served a sortable column must not show
    -- that column's arrow for it.
    local declared = header._column == nil or header._column.sortable ~= false
    local sortable = declared and list._sortable[header._columnKey] ~= false
    local arrow = false
    if header.sortMark ~= nil then
        if sortable and list._sortKey == header._columnKey then
            paintSortArrow(header, list._sortDir)
            call(header.sortMark, "Show")
            arrow = true
        else
            call(header.sortMark, "Hide")
        end
    end
    header._arrowShown = arrow
    if boundCaption ~= nil then boundCaption(header) end
    if not declared then return end
    if not sortable then
        header.unsortableReason = UI.ListUnsortableText
        header:SetReason("UI_LIST_UNSORTABLE", UI.ListUnsortableText())
        -- The click goes with the affordance: a header that still answered a click
        -- would be inert in a way the player cannot see.
        call(header, "SetScript", "OnClick", nil)
    elseif header.unsortableReason ~= nil then
        -- A REFUSAL BELONGS TO THE PROVIDER THAT REFUSED IT. `SetProvider` clears
        -- `_sortable`, and a same-shaped provider reuses these very header buttons —
        -- so without this arm the next section's list inherits the previous one's
        -- dead click and a reason line that contradicts it: a column that is silently
        -- unclickable and says so about a provider that is gone.
        --
        -- `_sortClick` is what goes back, not `list._onHeaderClick`: a column the
        -- caller DECLARED unsortable never had a handler, and restoring the shared
        -- one would hand it a sort it was built without.
        header.unsortableReason = nil
        header:SetReason(nil)
        call(header, "SetScript", "OnClick", header._sortClick)
    end
end

local function paintHeaders(list)
    for i = 1, #list._headers do paintHeader(list, list._headers[i]) end
end

local function markUnsortable(list, key)
    list._sortable[key] = false
    paintHeaders(list)
end

-- THE DECLARED ORDER (kit-6). A surface whose rows already come in an order — the
-- Ledger and Vendor history newest first — showed no arrow anywhere, because only a
-- header click set one: the player could not tell the order, or that the headers
-- sort. A list built with `sort = { key, dir, markOnly }`, or a provider carrying
-- `defaultSort` of the same shape (the provider's wins), starts every NEW provider in
-- that order with the arrow on its column:
--
--   markOnly = true   the provider's own order already IS this one, so the list only
--                     marks it and asks nothing; a refresh re-issues no sort until the
--                     player picks one, so a provider whose sort would reorder ties
--                     never moves a row the player did not ask to move.
--   otherwise         the list asks the provider for the order, exactly as a click
--                     would, and marks it only if the provider took it. A refusal of
--                     a DECLARED order is the surface's mistake, not the player's
--                     click, so it marks no column unsortable.
--
-- Never on a column declared unsortable, a key the set does not carry, or a provider
-- with no sort at all: an arrow over a column whose click then does nothing is the
-- inert-but-clickable header rule 7 removes.
local function applyDeclaredSort(list, provider)
    local spec = provider.defaultSort
    if type(spec) ~= "table" then spec = list._declaredSort end
    if type(spec) ~= "table" then return false end
    local key = spec.key or spec[1]
    if type(key) ~= "string" or type(provider.sort) ~= "function" then return false end
    local columns = list._columns
    local declared = false
    for i = 1, columns ~= nil and #columns or 0 do
        if columns[i].key == key then declared = columns[i].sortable ~= false end
    end
    if not declared then return false end
    local dir = (spec.dir or spec[2]) == "desc" and "desc" or "asc"
    if spec.markOnly == true then
        list._sortKey, list._sortDir, list._sortMarkOnly = key, dir, true
        return true
    end
    local ok, accepted = pcall(provider.sort, provider, key, dir)
    if not ok or accepted == false then return false end
    list._sortKey, list._sortDir, list._sortMarkOnly = key, dir, nil
    return true
end

-- The gap between a right-aligned caption's words and the arrow riding at their
-- left, and the room a caption leaves the arrow on its other side.
local SORT_ARROW_GAP = 2
local SORT_ARROW_ROOM = SORT_ARROW_WIDTH + SORT_ARROW_GAP

local function scriptOf(frame, name)
    if type(frame) ~= "table" or type(frame.GetScript) ~= "function" then return nil end
    local ok, fn = pcall(frame.GetScript, frame, name)
    if ok and type(fn) == "function" then return fn end
    return nil
end

-- The arrow rides beside the caption's WORDS: just right of them for a left-aligned
-- caption (Blizzard's own auction columns put it there: "Name ^", not "Name" with a
-- mark a column's width away), and just left of them for a right-aligned one, so
-- those words stay flush with the figures under them. MEASURED from the caption's
-- own width and clamped inside the header: a caption too long for its column keeps
-- the arrow inside the column rather than pushing it out.
local function placeSortMark(header)
    local mark = header.sortMark
    if mark == nil then return end
    call(mark, "ClearAllPoints")
    if not header._captionRight or header.caption == nil then
        local bound = header._captionBound
        if bound == nil then
            call(mark, "SetPoint", "RIGHT", header, "RIGHT", 0, 0)
            return
        end
        local width = tonumber(header._columnW) or 0
        local offset = bound + SORT_ARROW_GAP - 1
        if width > 0 and offset > width - SORT_ARROW_WIDTH then offset = width - SORT_ARROW_WIDTH end
        if offset < 0 then offset = 0 end
        call(mark, "SetPoint", "LEFT", header, "LEFT", offset, 0)
        return
    end
    local ink = 0
    if type(UI.TextWidth) == "function" then ink = UI.TextWidth(header.caption, 0) end
    local width = tonumber(header._columnW) or 0
    local room = width - SORT_ARROW_ROOM
    if room >= 0 and ink > room then ink = room end
    local offset = ink + SORT_ARROW_GAP
    if width > 0 and offset > width - SORT_ARROW_WIDTH then offset = width - SORT_ARROW_WIDTH end
    if offset < 0 then offset = 0 end
    call(mark, "SetPoint", "RIGHT", header, "RIGHT", -offset, 0)
end

-- Place each header at its column's laid-out x and width, hidden where the layout
-- dropped the column. Latched like positionCells.
--
-- NO MARK BETWEEN COLUMNS. The captions sit on the cells' own grid, so the gap
-- between two of them is the column gap (four units): a rule centred in it stood two
-- units off the words on either side and read as a pipe glued to them ("Profit|",
-- "|Age"). The bar, the rule under it and the aligned captions already read as one
-- header divided into columns, as the Dashboard's Recent table does.
--
-- Anchored at the bar's TOP and one unit short of its height (acquireHeader), so a
-- sortable head's hover ground never covers the rule under the bar.
local function positionHeaders(list)
    for i = 1, #list._headers do
        local header = list._headers[i]
        local column = header._column
        if column ~= nil then
            if column.shown == false then
                if header._columnShown ~= false then
                    header._columnShown = false
                    call(header, "Hide")
                end
            else
                local x, w = column.x or 0, column.w or column.width
                if header._columnX ~= x or header._columnShown ~= true then
                    header._columnX = x
                    call(header, "ClearAllPoints")
                    call(header, "SetPoint", "TOPLEFT", list.header, "TOPLEFT", x, 0)
                end
                if header._columnW ~= w then
                    header._columnW = w
                    call(header, "SetWidth", w)
                    boundCaption(header)
                end
                if header._columnShown ~= true then
                    header._columnShown = true
                    -- A head stays aside while a state view stands in for the rows
                    -- (showHeaderRow), and comes back with them. A head built while one
                    -- shows is hidden here: it was created shown, and the latched
                    -- showHeaderRow would never reach it.
                    call(header, list._headerRowShown ~= false and "Show" or "Hide")
                end
            end
        end
    end
end

-- A header's caption sits on the side its column's values do: numbers and money
-- right-justified, everything else left. Centred captions over right-aligned figures
-- were the table reading as two tables — and a right-aligned caption INSET by the
-- arrow's width read as the same fault eleven pixels smaller, so its words now end
-- where the figures do (the column's own right edge) and the arrow takes the room on
-- its other side. BOUNDED on both edges either way: a caption longer than its column
-- is cut at the column rather than drawn across the next one. The arrow's room is
-- given up only while the arrow SHOWS (the column the list is sorted by), so every
-- other caption keeps its column's whole width; a LEFT-aligned caption that carries
-- the arrow keeps the column less the arrow's room, and the arrow is placed just
-- after its measured words (`bound`). Latched: a repaint that moved no arrow, no
-- width and no word re-anchors nothing.
boundCaption = function(header)
    local caption = header.caption
    if caption == nil then return end
    local right = header._captionRight == true
    local room = header._arrowShown and SORT_ARROW_ROOM or 0
    local width = tonumber(header._columnW) or 0
    local bound = nil
    if room > 0 and not right then
        local ink = 0
        if type(UI.TextWidth) == "function" then ink = UI.TextWidth(caption, 0) end
        bound = math.ceil(ink) + 1
        if width > 0 and bound > width - room then bound = width - room end
        if bound < 0 then bound = 0 end
    end
    if header._captionRoom == room and header._captionSide == right
        and header._captionBound == bound and header._captionWidth == width then
        return
    end
    header._captionRoom, header._captionSide = room, right
    header._captionBound, header._captionWidth = bound, width
    call(caption, "ClearAllPoints")
    if right then
        call(caption, "SetPoint", "LEFT", header, "LEFT", room, 0)
        call(caption, "SetPoint", "RIGHT", header, "RIGHT", 0, 0)
        call(caption, "SetJustifyH", "RIGHT")
    elseif bound ~= nil then
        -- The caption keeps the whole column but the arrow's room; only the ARROW
        -- follows the words (placeSortMark reads `bound`). Bounding the caption to
        -- its own ink left it no slack for the client's pixel snapping or a larger
        -- small step after a scale broadcast, and either cut the last letter.
        call(caption, "SetPoint", "LEFT", header, "LEFT", 0, 0)
        call(caption, "SetPoint", "RIGHT", header, "RIGHT", -room, 0)
        call(caption, "SetJustifyH", "LEFT")
    else
        call(caption, "SetPoint", "LEFT", header, "LEFT", 0, 0)
        call(caption, "SetPoint", "RIGHT", header, "RIGHT", 0, 0)
        call(caption, "SetJustifyH", "LEFT")
    end
    call(caption, "SetWordWrap", false)
    placeSortMark(header)
end

-- THE HEADER'S TYPE (spec 1.2: column headers are font.small in text.mid). The caption
-- region is the button's own, made on demand the first time it carries a word, so it
-- is dressed here, once per region: the theme's registry then re-dresses it at the
-- small step on every scale broadcast.
local function dressCaption(header, caption)
    if header._smallCaption == caption then return end
    header._smallCaption = caption
    themeFont(caption, "small")
end

local function justifyCaption(header, column)
    local caption = header.caption
    if caption == nil and type(header.EnsureCaption) == "function" then
        caption = header:EnsureCaption()
    end
    if caption == nil then return end
    dressCaption(header, caption)
    header._captionRight = column.cell == "num" or column.cell == "money"
        or column.justify == "RIGHT"
    -- Whatever this button's caption was bound for before, it is bound again here.
    header._captionRoom, header._captionSide = nil, nil
    boundCaption(header)
end

-- THE HEADER POOL. WoW frames cannot be destroyed, so the header buttons are pooled
-- by column POSITION and re-dressed for whichever set they serve: a set that changes
-- shape re-captions the buttons it already has, and a width-only change (a scale
-- broadcast re-measuring the columns) never reaches here at all. Rebuilding them per
-- set was nine frames, nine font strings and forty-five textures a broadcast on the
-- Ledger, never returned.
local function acquireHeader(list, index)
    local header = list._headerPool[index]
    if header ~= nil then return header end
    -- BORDERLESS: a column head is a caption on the header bar, not an outlined press
    -- (kit-1). The ghost kind keeps its hover ground, which a sortable column still
    -- offers under the pointer and a declared-unsortable one never does. One unit
    -- short of the bar, so that ground stops above the rule under it.
    local height = list._headerHeight - 1
    if height < 1 then height = list._headerHeight end
    header = UI.Button(list.header, {
        kind = "ghost", border = false, height = height,
        onClick = list._onHeaderClick,
    })
    if header == nil then return nil end
    header._list = list
    -- The click this button was BUILT with (the sort handler behind UI.Button's own
    -- enabled-state guard), kept so a column that is sortable gets exactly that back.
    header._builtClick = scriptOf(header, "OnClick")
    list._headerPool[index] = header
    return header
end

local function configureHeader(list, header, column)
    header._columnKey = column.key
    header._column = column
    -- Whatever column this button served last, it is placed again for this one.
    header._columnX, header._columnW, header._columnShown = nil, nil, nil
    if column.titleId ~= nil then
        header:SetCaption(column.titleId)
    else
        header:SetKey(column.titleKey, column.titleFallback)
    end
    -- The handler this header serves its column with, kept so a refusal that removed
    -- it can put back exactly what was there — nil for a declared-unsortable column,
    -- which is the whole point of remembering it rather than the list's shared one.
    local sortable = column.sortable ~= false
    header._sortClick = sortable and header._builtClick or nil
    call(header, "SetScript", "OnClick", header._sortClick)
    -- A refusal belonged to the column this button served before.
    if header.unsortableReason ~= nil then
        header.unsortableReason = nil
        header:SetReason(nil)
    end
    if sortable and header.sortMark == nil then
        header.sortMark = createTexture(header, "OVERLAY")
        if header.sortMark ~= nil then
            call(header.sortMark, "SetTexture", SORT_ARROW)
            call(header.sortMark, "SetWidth", SORT_ARROW_WIDTH)
            call(header.sortMark, "SetHeight", SORT_ARROW_HEIGHT)
        end
    end
    if header.sortMark ~= nil then
        header._arrowDirection = nil
        paintSortArrow(header, "asc")
        call(header.sortMark, "Hide")
    end
    justifyCaption(header, column)
    paintHeader(list, header)
end

local function buildHeaders(list)
    for i = 1, #list._headers do list._headers[i] = nil end
    local columns = list._columns
    local count = columns ~= nil and #columns or 0
    for i = 1, count do
        local header = acquireHeader(list, i)
        if header ~= nil then
            configureHeader(list, header, columns[i])
            list._headers[#list._headers + 1] = header
        end
    end
    -- A pooled header this set does not use comes off the screen and forgets the
    -- column it served: hidden, never destroyed.
    for index, header in pairs(list._headerPool) do
        if index > count then
            header._column, header._columnKey = nil, nil
            header._columnX, header._columnW, header._columnShown = nil, nil, false
            call(header, "Hide")
        end
    end
    positionHeaders(list)
end

-- ── The slider ──────────────────────────────────────────────────────────────

local function maxOffset(list, count)
    local room = (count or 0) - list._visible
    if room < 0 then room = 0 end
    return room
end

-- The scrollbar mirrors the position. UI.ScrollBar latches both calls and carries
-- its own writing latch — the client's SetValue DISPATCHES OnValueChanged, and
-- without the latch a scroll would write the bar, which would write the scroll — so
-- a refresh that moved nothing costs two comparisons.
local function updateSlider(list, count)
    local bar = list.scrollBar
    if bar == nil then return end
    local needed = bar:SetRange(count, list._visible) and true or false
    bar:SetOffset(list._offsetRow)
    -- The rows give the band to the bar the moment it shows and take it back when it
    -- hides. A flip is a geometry change and re-anchors every pooled row once; a
    -- refresh that left the bar as it was costs this one comparison.
    local inset = needed and (list._barWidth or 0) or 0
    if list._rowInset ~= inset then
        list._rowInset = inset
        for slot = 1, #list._rows do positionRow(list, list._rows[slot], slot) end
    end
end

-- ── The refresh ─────────────────────────────────────────────────────────────

local function providerCount(list)
    local provider = list._provider
    if provider == nil then return 0 end
    local ok, n = pcall(provider.count, provider)
    if not ok then return 0 end
    n = tonumber(n)
    if n == nil or n < 0 then return 0 end
    return floor(n)
end

refresh = function(list)
    local count = providerCount(list)
    list._count = count

    local limit = maxOffset(list, count)
    if list._offsetRow > limit then list._offsetRow = limit end
    if list._offsetRow < 0 then list._offsetRow = 0 end
    updateSlider(list, count)
    paintState(list, count)

    if list._probeOpen then list._probeTicks = list._probeTicks + 1 end

    local pool = list._pool
    -- AN EMPTY LIST SHOWS NO ROW (A8-14). The blank mark is for a row a budgeted turn
    -- has not reached yet; an empty window used to show every pooled row with its
    -- muted dash, a column of dashes painted over the empty state's own sentence.
    if list._provider == nil or count == 0 or pool == 0 then
        for slot = 1, #list._rows do emptyRow(list, list._rows[slot]) end
        list._firstVisible, list._lastVisible = 0, 0
        list._resumeAt = nil
        return true
    end

    local first = list._offsetRow + 1
    local last = list._offsetRow + pool
    if last > count then last = count end
    list._firstVisible, list._lastVisible = first, last

    local maxRows = tonumber(UI.LIST_MAX_ROWS_PER_TURN) or 48
    if maxRows < 1 then maxRows = 1 end
    local budgetMs = tonumber(UI.LIST_BIND_BUDGET_MS) or 0
    -- The client's millisecond profiling clock, feature-detected: the deterministic
    -- row ceiling is the fallback and is what makes the behaviour testable outside
    -- WoW, exactly as Scanner.lua's work turns already are.
    local clock = _G.debugprofilestop
    local startedAt = nil
    if budgetMs > 0 and type(clock) == "function" then
        local ok, value = pcall(clock)
        if ok then startedAt = tonumber(value) end
    end

    local index = list._resumeAt
    if index == nil or index < first or index > last then index = first end

    local bound = 0
    while index <= last do
        if bound >= maxRows then break end
        -- ALWAYS AT LEAST ONE ROW A TURN (`bound > 0`), because a client slow enough
        -- to blow the budget on its first row would otherwise reschedule for ever
        -- and paint nothing at all.
        if startedAt ~= nil and bound > 0 then
            local ok, nowMs = pcall(clock)
            if ok and type(nowMs) == "number" and (nowMs - startedAt) > budgetMs then
                break
            end
        end
        bindRow(list, list._rows[index - list._offsetRow], index)
        bound = bound + 1
        index = index + 1
    end

    -- Everything left inside the WINDOW is blanked; everything past the data is
    -- taken off the screen.
    local dataSlots = last - list._offsetRow
    for slot = index - list._offsetRow, dataSlots do
        blankRow(list, list._rows[slot])
    end
    for slot = dataSlots + 1, #list._rows do emptyRow(list, list._rows[slot]) end
    -- A client whose body cannot clip its children would draw the partial row
    -- hanging under the list (A8-9); that row is hidden there instead of clipped.
    if not list._clips then
        local rowHeight = list._rowHeight or 20
        local limit = (list._bodyHeight or 0) + 0.5
        for slot = 1, dataSlots do
            if slot * rowHeight + list._offsetPx > limit then
                hideRow(list._rows[slot])
            end
        end
    end

    if index <= last then
        list._resumeAt = index
        list._resumeGeneration = list._generation
    else
        list._resumeAt = nil
    end
    return true
end

-- The containment, split from the SCHEDULING of it exactly as Scanner.lua's `runGuarded` is: a
-- raise inside the client's own frame loop propagates out of the addon entirely, and
-- a list is reached from a frame script on every one of its paths.
refreshGuarded = function(list)
    local ok = pcall(refresh, list)
    if not ok then
        list._resumeAt = nil
        return false
    end
    if list._resumeAt == nil then return true end
    return armContinuation(list)
end

local function buildContinuation(list)
    return function()
        list._continuationArmed = false
        if list._resumeAt == nil then return end
        -- A continuation superseded by a newer position is DROPPED, so a fast scroll
        -- never queues work for a place the player has left.
        if list._resumeGeneration ~= list._generation then
            list._resumeAt = nil
            return
        end
        refreshGuarded(list)
    end
end

armContinuation = function(list)
    if list._continuationArmed then return true end
    local fn = list._continueFn
    if type(fn) ~= "function" then
        fn = buildContinuation(list)
        list._continueFn = fn
        chargeAlloc(list, "closure")
    end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then
        -- No timer at all: finish the window inside this call rather than leaving
        -- rows blank until the next event. Bounded, because an unbounded loop over
        -- state a provider can move is a spin.
        local turns = 0
        while list._resumeAt ~= nil and turns < SYNC_TURN_CAP do
            turns = turns + 1
            if not pcall(refresh, list) then list._resumeAt = nil end
        end
        return true
    end
    local ok = pcall(timer.After, 0, fn)
    if not ok then
        list._resumeAt = nil
        return false
    end
    -- SET ONLY AFTER `After` RETURNED, the shipped scheduleRefresh discipline
    -- (AuctionTab.lua:1753-1759): a raise out of the arm would latch the flag and
    -- freeze the surface for the session.
    list._continuationArmed = true
    return true
end

local function buildCoalesce(list)
    return function()
        list._armed = false
        if not list._dirty then return end
        list._dirty = false
        refreshGuarded(list)
    end
end

-- ── Columns ─────────────────────────────────────────────────────────────────

local CELL_KINDS = { text = true, num = true, money = true, item = true, badge = true }
local DEFAULT_COLUMN_WIDTH = 80

-- Two column sets have the same STRUCTURE when every field a header or a cell is
-- BUILT from matches, in order: the key, the cell kind, the justification, the
-- title, the sort affordance and the colour a cell is made in. It is worth asking
-- because the answer decides whether a provider swap re-dresses the header pool and
-- re-cells the row pool: WoW frames cannot be destroyed, and the shell swaps providers
-- every time the player changes section.
local function columnsStructureEqual(a, b)
    if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then return false end
    for i = 1, #a do
        local left, right = a[i], b[i]
        if left.key ~= right.key or left.cell ~= right.cell
            or left.justify ~= right.justify
            or left.titleId ~= right.titleId or left.titleKey ~= right.titleKey
            or left.titleFallback ~= right.titleFallback
            or left.sortable ~= right.sortable or left.color ~= right.color then
            return false
        end
    end
    return true
end

-- The SAME set: the same structure at the same GEOMETRY (widths, flex, floors,
-- ceilings, drop order, measured samples). A set that differs only in geometry — a
-- section re-measuring its columns after a scale broadcast — is re-placed rather
-- than rebuilt.
local function columnsEqual(a, b)
    if not columnsStructureEqual(a, b) then return false end
    for i = 1, #a do
        local left, right = a[i], b[i]
        if left.width ~= right.width or left.flex ~= right.flex
            or left.lo ~= right.lo or left.hi ~= right.hi
            or left.rank ~= right.rank or left.sample ~= right.sample
            or left.lead ~= right.lead or left.inset ~= right.inset then
            return false
        end
    end
    return true
end

-- The width a money column takes when its caller states none: MEASURED from the
-- worst case the column must hold (UI.MoneyColumnWidth), so no hand-typed width can
-- truncate a ten-gold price again (A8-5).
local function measuredMoneyWidth()
    if type(UI.MoneyColumnWidth) ~= "function" then return DEFAULT_COLUMN_WIDTH end
    local ok, width = pcall(UI.MoneyColumnWidth)
    if ok and type(width) == "number" and width > 0 then return width end
    return DEFAULT_COLUMN_WIDTH
end

-- ── Columns measured from their content (`sample`) ──────────────────────────
--
-- A column that declares `sample` — the widest value it will hold, as a string or a
-- function answering one at call time ("Aug 30 15:33", "999,999") — takes the width
-- that value and its own caption need in the faces they are drawn in, so a date or a
-- count is never cut by a hand-typed width on a client whose face is wider (flags-10).
-- `width` is then a floor and `maxWidth` a ceiling. MEASURED THROUGH THE WIDGETS: one
-- probe label per face, written by a resolver that reads a file-level slot, so this
-- file still writes no text of its own (rule 5) and builds no closure per measurement.
-- Measured when a column set is handed over and again on a scale broadcast; never in
-- a bind.
-- A badge's word is drawn in the SMALL face after UI.BADGE_GLYPH_SLOT and an xs gap
-- (UI.Badge), so that is how its sample is measured: the body face and a 14 + 4 guess
-- gave every sampled badge column about 15 units it never drew at 1.4x.
local MEASURE_FACE = { text = "body", item = "body", badge = "small", num = "num",
    money = "num" }
local MEASURE_SLACK = 2
local measureProbes = {}
local measureHost = nil
local measuring = ""
local function measuringText() return measuring end

local function textWidthIn(face, text)
    if type(text) ~= "string" or text == "" then return 0 end
    if type(UI.Label) ~= "function" or type(UI.TextWidth) ~= "function" then return 0 end
    local probe = measureProbes[face]
    if probe == nil then
        if measureHost == nil then
            measureHost = createFrame("Frame", nil) or false
            if measureHost then call(measureHost, "Hide") end
        end
        probe = measureHost and UI.Label(measureHost, { font = face }) or false
        measureProbes[face] = probe
    end
    if not probe then return 0 end
    measuring = text
    probe:SetResolver(measuringText)
    measuring = ""
    local ok, width = pcall(UI.TextWidth, probe, 0)
    if not ok or type(width) ~= "number" then return 0 end
    return width
end

local function captionText(column)
    if column.titleId ~= nil and type(UI.ColumnLabel) == "function" then
        local ok, text = pcall(UI.ColumnLabel, column.titleId)
        if ok and type(text) == "string" then return text end
    end
    if column.titleKey ~= nil and type(label) == "function" then
        local ok, text = pcall(label, column.titleKey, column.titleFallback)
        if ok and type(text) == "string" then return text end
    end
    return nil
end

local function sampleText(sample)
    if type(sample) == "function" then
        local ok, text = pcall(sample)
        if ok and type(text) == "string" then return text end
        return nil
    end
    if type(sample) == "string" then return sample end
    return nil
end

local function measureSample(column, iconSize)
    local text = sampleText(column.sample)
    local need = textWidthIn(MEASURE_FACE[column.cell] or "body", text)
    if column.cell == "item" and need > 0 then need = need + (iconSize or 16) + 4 end
    if column.cell == "badge" and need > 0 then
        need = need + (tonumber(UI.BADGE_GLYPH_SLOT) or 12) + themeSpace("xs", 2)
        -- A sample that carries a reason after its word (the badge's own middle-dot
        -- separator, UI_STATUS_REASON "· %s", as Logistics' "Waiting · bank closed")
        -- also gets the room the badge puts around one: the sm gap before the reason,
        -- where the sample has only a space, and the xs inset after it.
        if text:find("\194\183", 1, true) then
            need = need + themeSpace("sm", 4) + themeSpace("xs", 2)
        end
    end
    -- The caption has to fit as well, with the arrow's room where it can be sorted.
    local caption = textWidthIn("small", captionText(column))
    if caption > 0 and column.sortable then caption = caption + SORT_ARROW_ROOM end
    if caption > need then need = caption end
    if need <= 0 then return nil end
    return math.ceil(need + MEASURE_SLACK)
end

-- The measured width within the column's own floor (`width`) and ceiling (`maxWidth`).
-- A money column's sample can only widen it: the sample is measured in the number
-- face without the coin icons, and a money cell narrower than the money measurement
-- loses denominations (owner decision 4), so that measurement is its floor and wins
-- over any ceiling.
local function sampledWidth(column, iconSize)
    local measured = measureSample(column, iconSize)
    local width = column.declared or DEFAULT_COLUMN_WIDTH
    if measured ~= nil and (column.declared == nil or measured > width) then width = measured end
    if column.ceiling ~= nil and width > column.ceiling then width = column.ceiling end
    if column.cell == "money" then
        local whole = measuredMoneyWidth()
        if width < whole then width = whole end
    end
    return width
end

-- A MEASURED COLUMN FOLLOWS THE MEASUREMENT. The measurement moves when the
-- legibility floor raises the number face a step, and a column that kept its
-- build-time width cut the next figure its provider bound at the new face (the worst
-- case: 116.5 px in a 116-px column). On a scale broadcast the list re-reads it for
-- the columns that took it — a money column with no width, and every column with a
-- `sample` — and re-lays through the geometry path, which re-places the headers and
-- cells it holds and builds nothing. A stated width is the caller's.
local settleBounds

local function followMeasuredWidths(list)
    local columns = list._columns
    if columns == nil then return false end
    local money, moved = nil, false
    for i = 1, #columns do
        local column = columns[i]
        local width = nil
        if column.measured then
            money = money or measuredMoneyWidth()
            width = money
        elseif column.sample ~= nil then
            width = sampledWidth(column, list._iconSize)
        end
        local changed = width ~= nil and column.width ~= width
        if changed then column.width = width end
        -- A money column's floor is the money measurement whatever it declared
        -- (settleBounds), so every money column settles again when that moves.
        if changed or column.cell == "money" then
            local lo, hi = column.lo, column.hi
            settleBounds(column)
            if changed or column.lo ~= lo or column.hi ~= hi then moved = true end
        end
    end
    if moved then list:Layout() end
    return moved
end

-- A positive number, or nil.
local function positive(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n <= 0 then return nil end
    return n
end

-- THE COLUMN DECLARATION. The provider contract's fields (key, title, cell, width,
-- justify, sortable) plus the table's geometry, every field optional:
--
--   flex       true, or a weight: the column takes a share of the width the others
--              leave, in proportion to its weight, between its floor and ceiling.
--              Every flex column shares; a set with none keeps its declared widths.
--   minWidth   the narrowest the column may become before another column drops
--              (`min` is its older name, read for a flex column). A flex column's
--              floor; a fixed column with one SHRINKS toward it when the width runs
--              out, before any column is dropped. Never below the money
--              measurement for a money column, which is never narrowed.
--   maxWidth   the widest the column may become: a flex column stops growing there,
--              a fixed column with one GROWS toward it once every flex column is full,
--              and a sampled column is never measured wider.
--   sample     the widest value the column holds (a string, or a function answering
--              one): the column is MEASURED from it and from its own caption. A
--              money column's sample only ever widens it past the money measurement.
--   dropOrder  n: when the width runs out this column drops n-th (1 first), before
--              any column that only states a `priority`.
--   priority   the older drop rule: 1 (the default) never drops; a higher number
--              drops first.
--   inset, lead, color   room before the column; `lead = false` to give up the
--              figure lead every column takes after a right-aligned figure
--              (UI.LIST_FIGURE_LEAD); and "text.low" for the L1 repaint.
--
-- Whatever the declaration, nothing is laid past the list's edge (layoutColumns'
-- last resort): a cut word keeps its whole text in the row's hover, a figure cut at
-- the body's edge keeps nothing.
--
-- settleBounds derives a column's floor (`lo`, the narrowest it becomes before
-- another column drops) and ceiling (`hi`, the widest it grows; nil is none) from its
-- width and what it declared, when the set is handed over and whenever a measurement
-- moves the width.
--
-- A MONEY COLUMN IS NEVER NARROWED (owner decision 4): a money cell narrower than its
-- figure drops denominations. A fixed one's floor is its width, whatever `minWidth`
-- it declared; a flex one's floor is at least the money measurement.
settleBounds = function(column)
    local money = column.cell == "money"
    if column.flex ~= nil then
        -- A flex column grows from its floor: the declared one, else its stated or
        -- measured width, else the default.
        local natural = ((column.sample ~= nil or column.measured) and column.width)
            or column.declared
        column.lo = column.floor or natural or DEFAULT_FLEX_MIN
        if money then
            local whole = measuredMoneyWidth()
            if column.lo < whole then column.lo = whole end
        end
        column.hi = column.ceiling
        if column.hi ~= nil and column.hi < column.lo then column.hi = column.lo end
    else
        if money or column.floor == nil then
            column.lo = column.width
        else
            column.lo = math.min(column.floor, column.width)
        end
        column.hi = column.ceiling ~= nil and math.max(column.ceiling, column.width) or nil
    end
    -- The older name for a flex column's floor.
    column.min = column.flex ~= nil and column.lo or nil
end

local DROP_ORDER_RANK = 100000

local function normalizeColumns(columns, iconSize)
    local out = {}
    for i = 1, #columns do
        local column = columns[i]
        if type(column) == "table" and type(column.key) == "string" then
            local kind = column.cell
            if type(kind) ~= "string" or not CELL_KINDS[kind] then kind = "text" end
            local declared = positive(column.width)
            local width = declared
            local measured = false
            local sample = nil
            if type(column.sample) == "string" or type(column.sample) == "function" then
                sample = column.sample
            end
            if width == nil and sample == nil then
                measured = kind == "money"
                width = measured and measuredMoneyWidth() or DEFAULT_COLUMN_WIDTH
            end
            local weight = nil
            if column.flex == true then
                weight = 1
            else
                weight = positive(column.flex)
            end
            local priority = math.floor(tonumber(column.priority) or 1)
            if priority < 1 then priority = 1 end
            local rank = priority > 1 and priority or 0
            local dropOrder = positive(column.dropOrder)
            if dropOrder ~= nil then rank = DROP_ORDER_RANK - math.floor(dropOrder) end
            local minWidth = positive(column.minWidth)
            local maxWidth = positive(column.maxWidth)
            local entry = {
                key = column.key,
                titleId = type(column.titleId) == "string" and column.titleId or nil,
                titleKey = column.titleKey,
                titleFallback = column.titleFallback,
                width = width,
                declared = declared,
                ceiling = maxWidth,
                -- The width is the measurement's, and follows it (followMeasuredWidths).
                measured = measured or nil,
                sample = sample,
                justify = column.justify,
                sortable = column.sortable ~= false,
                cell = kind,
                flex = weight,
                priority = priority,
                rank = rank,
                -- Extra room before the column, over the one gap every column gets:
                -- a right-justified figure beside a left-justified word reads as one
                -- phrase at four units ("12 of 40 selected").
                inset = (tonumber(column.inset) or 0) > 0 and tonumber(column.inset) or nil,
                color = type(column.color) == "string" and column.color or nil,
            }
            -- The figure lead is every column's (UI.ListColumnLead); an explicit
            -- `lead` either way is carried, since a column with an inset takes the
            -- lead only when it asks for it.
            if type(column.lead) == "boolean" then entry.lead = column.lead end
            entry.floor = minWidth or (weight ~= nil and positive(column.min) or nil)
            if sample ~= nil then entry.width = sampledWidth(entry, iconSize) end
            settleBounds(entry)
            out[#out + 1] = entry
        end
    end
    return out
end

-- ── What a declaration measures, for a surface that sizes itself from one ───
--
-- A surface that asks for its own width from its columns (a dock that is as wide as
-- its table at its widest) used to copy this file's arithmetic: the sample in its
-- face, the badge's glyph room, the caption's floor, the slack, the gutters and the
-- leads. Two copies of a measurement are two answers the first time one moves.
--
-- UI.ListColumnWidth(column[, iconSize]) -> width, floor, ceiling
--   The width the list gives ONE declaration: its sample's (and its caption's)
--   measure within its `width` and `maxWidth`, the money measurement for a money
--   column with no width, else what it declared (or the default). `floor` is the
--   narrowest it becomes before another column drops (a flex column grows from it),
--   `ceiling` the widest (nil for none). nil for something that is no declaration.
--
-- UI.ListDeclaredWidth(columns[, iconSize]) -> width
--   The whole table at its declared widest: every column at its width (a flex column
--   at its floor), the gaps, the figure leads and insets between them, both gutters
--   and the scrollbar's band. What a list needs to show every column uncut.
--
-- Both read the same normalisation a list runs on the set it is handed, and measure
-- through the same probes; call them when the columns are declared and again on a
-- scale broadcast, never in a bind.
function UI.ListColumnWidth(column, iconSize)
    if type(column) ~= "table" or type(column.key) ~= "string" then return nil end
    local entry = normalizeColumns({ column }, iconSize)[1]
    if entry == nil then return nil end
    return entry.width, entry.lo, entry.hi
end

function UI.ListDeclaredWidth(columns, iconSize)
    if type(columns) ~= "table" then return nil end
    local set = normalizeColumns(columns, iconSize)
    local width = UI.LIST_LEFT_GUTTER
    local previous = nil
    for i = 1, #set do
        local column = set[i]
        if previous ~= nil then
            width = width + UI.LIST_COLUMN_GAP + UI.ListColumnLead(column, previous)
        end
        width = width + (column.inset or 0)
            + (column.flex ~= nil and column.lo or column.width)
        previous = column
    end
    return width + UI.LIST_RIGHT_GUTTER + (UI.SCROLLBAR_WIDTH or 12)
end

-- ── The layout (spec section 2.2, "Responsive columns") ─────────────────────

-- The list's own width: what the client last said (OnSizeChanged / SetListSize),
-- else the frame's own, else what the caller built it with. nil where nothing has
-- said yet, which lays the columns out at their declared widths.
local function listWidth(list)
    if list._sizeW ~= nil then return list._sizeW end
    if type(list.GetWidth) == "function" then
        local ok, w = pcall(list.GetWidth, list)
        if ok and type(w) == "number" and w > 0 then return w end
    end
    return list._declaredWidth
end

-- A search box in the header strip sits over the columns' right end, so while it
-- shows the columns leave it the room (A8-13: the Ledger's box drew over three
-- headers). A box the caller placed in a strip of its own reserves nothing.
local function searchReserve(list)
    if list.search == nil or not list._searchInHeader or not list._filterable then
        return 0
    end
    return (list._searchWidth or 0) + UI.LIST_COLUMN_GAP
end

-- The narrowest a word column is cut to on the last resort: an icon and a few
-- letters, the rest of them in the row's hover.
local LAST_RESORT_WIDTH = 32

-- The width the shown columns' own widths may take: the list's, less the gutters,
-- the gaps, the figure leads and insets, the scrollbar's band and the search box.
local function columnRoom(list, columns, width)
    local n, extra, previous = 0, 0, nil
    for i = 1, #columns do
        local column = columns[i]
        if column.shown then
            n = n + 1
            extra = extra + UI.ListColumnLead(column, previous) + (column.inset or 0)
            previous = column
        end
    end
    local gaps = (n > 1 and (n - 1) * UI.LIST_COLUMN_GAP or 0) + extra
    return width - UI.LIST_LEFT_GUTTER - gaps - UI.LIST_RIGHT_GUTTER
        - (UI.SCROLLBAR_WIDTH or 12) - searchReserve(list), n
end

-- Hand `surplus` to the shown columns of one tier (flex columns by weight, or the
-- fixed columns that may grow, evenly), each stopping at its ceiling; what a capped
-- column cannot take goes round to the rest. Whole units only: a share's fraction
-- goes to the first column that still has room. Answers what is left over.
local function grow(columns, surplus, flexTier)
    for _ = 1, #columns do
        if surplus < 1 then break end
        local weights = 0
        for i = 1, #columns do
            local column = columns[i]
            local member = column.shown and ((flexTier and column.flex)
                or (not flexTier and not column.flex and column.hi ~= nil))
            if member and (column.hi == nil or column.w < column.hi) then
                weights = weights + (flexTier and column.flex or 1)
            end
        end
        if weights <= 0 then break end
        local given = 0
        for i = 1, #columns do
            local column = columns[i]
            local member = column.shown and ((flexTier and column.flex)
                or (not flexTier and not column.flex and column.hi ~= nil))
            if member and (column.hi == nil or column.w < column.hi) then
                local share = floor(surplus * (flexTier and column.flex or 1) / weights)
                if column.hi ~= nil and column.w + share > column.hi then
                    share = column.hi - column.w
                end
                column.w = column.w + share
                given = given + share
            end
        end
        surplus = surplus - given
        if given == 0 then
            -- Only fractions are left: the first column with room takes them whole.
            for i = 1, #columns do
                local column = columns[i]
                local member = column.shown and ((flexTier and column.flex)
                    or (not flexTier and not column.flex and column.hi ~= nil))
                if member and (column.hi == nil or column.w < column.hi) then
                    local share = surplus
                    if column.hi ~= nil and column.w + share > column.hi then
                        share = column.hi - column.w
                    end
                    column.w = column.w + share
                    surplus = surplus - share
                    if surplus < 1 then break end
                end
            end
            break
        end
    end
    return surplus
end

-- THE LAST RESORT: nothing declared can drop and the floors still do not fit. Every
-- shrinking column goes to its floor, then the flex columns and the word columns are
-- cut below theirs (rightmost first) to a few letters; a figure is never cut, flex or
-- not, because a money cell narrower than its figure loses denominations and a count
-- loses digits (owner decision 4). Answers the deficit still left.
local function cutWords(columns, deficit)
    for i = #columns, 1, -1 do
        if deficit <= 0 then break end
        local column = columns[i]
        local figure = column.cell == "money" or column.cell == "num"
        if column.shown and not figure
            and (column.flex or column.cell == "text" or column.cell == "item") then
            local room = column.w - LAST_RESORT_WIDTH
            if room > 0 then
                local cut = room < deficit and room or deficit
                column.w = column.w - cut
                deficit = deficit - cut
            end
        end
    end
    return deficit
end

-- Every shown column's x and width for the list's current width. In order, while the
-- columns do not fit: fixed columns that declared a `minWidth` shrink toward it; the
-- column with the highest drop rank is DROPPED — hidden, never destroyed — and the
-- pass runs again; and when nothing declared can drop, the last resort cuts word
-- columns and then drops the rightmost column but the first, so no cell is ever laid
-- past the list's edge (flags-10: a money column ran past the body and was clipped
-- mid-figure). When they fit, the flex columns share the rest up to their ceilings,
-- then the fixed columns that declared a `maxWidth` do. A dropped column comes back
-- the moment the width allows it. Runs on a size change, never inside a bind.
local function layoutColumns(list)
    local columns = list._columns
    if columns == nil then return false end
    for i = 1, #columns do
        local column = columns[i]
        column.shown = true
        column.forced = nil
        column.w = column.flex and column.lo or column.width
    end
    local width = listWidth(list)
    if width ~= nil then
        for _ = 1, #columns + 1 do
            local available, n = columnRoom(list, columns, width)
            local need, slack = 0, 0
            for i = 1, #columns do
                local column = columns[i]
                if column.shown then
                    column.w = column.flex and column.lo or column.width
                    need = need + column.w
                    if not column.flex then slack = slack + (column.width - column.lo) end
                end
            end
            if need <= available then
                local left = grow(columns, available - need, true)
                grow(columns, left, false)
                break
            end
            local deficit = need - available
            if slack >= deficit then
                -- Fixed columns that may shrink give the deficit back in proportion
                -- to what each can give, floored so the sum never overshoots.
                local keep = 1 - deficit / slack
                for i = 1, #columns do
                    local column = columns[i]
                    if column.shown and not column.flex and column.width > column.lo then
                        column.w = column.lo + floor((column.width - column.lo) * keep)
                    end
                end
                break
            end
            local victim = nil
            for i = 1, #columns do
                local column = columns[i]
                if column.shown and column.rank > 0
                    and (victim == nil or column.rank >= victim.rank) then
                    victim = column
                end
            end
            if victim ~= nil then
                victim.shown = false
            else
                for i = 1, #columns do
                    local column = columns[i]
                    if column.shown and not column.flex then column.w = column.lo end
                end
                deficit = cutWords(columns, deficit - slack)
                if deficit <= 0 then break end
                -- Still too wide: the rightmost column but the first one goes.
                local last = nil
                local first = true
                for i = 1, #columns do
                    local column = columns[i]
                    if column.shown then
                        if not first then last = column end
                        first = false
                    end
                end
                if last == nil or n <= 1 then
                    -- One column wider than the list: it takes the list's width.
                    for i = 1, #columns do
                        local column = columns[i]
                        if column.shown and available > 0 then column.w = available end
                    end
                    break
                end
                last.shown = false
                last.forced = true
            end
        end
    end
    local x = UI.LIST_LEFT_GUTTER
    local dropped = 0
    local previous = nil
    for i = 1, #columns do
        local column = columns[i]
        if column.shown then
            x = x + UI.ListColumnLead(column, previous) + (column.inset or 0)
            previous = column
            column.x = x
            x = x + column.w + UI.LIST_COLUMN_GAP
        else
            dropped = dropped + 1
        end
    end
    -- Read by every bind (hideDroppedCells), so a list that dropped nothing pays
    -- one comparison per row for it.
    list._dropped = dropped
    return true
end

-- ── UI.List ─────────────────────────────────────────────────────────────────

-- THE EMPTY STATE IS REQUIRED (T-L10, A8-14). A list with no empty state rendered a
-- lone muted glyph over a column of dashes; so a list is built with `emptyState` (a
-- UI.StateView model), or with `sectionId`, which takes the shell's own sentence for
-- that section (UI.StateModel("empty", sectionId)) — and a list given neither is not
-- built at all. UI.StateModel lives in Window.lua, which loads after this file, so it
-- is read at build time and feature-detected. An EMPTY model (`emptyState = {}`) is
-- a deliberate, stated choice rather than an omission: the pane around the list
-- renders its own empty sentence, and the list's view draws nothing over it.
local function emptyStateFor(opts)
    if type(opts.emptyState) == "table" then return opts.emptyState end
    if opts.sectionId ~= nil and type(UI.StateModel) == "function" then
        local ok, model = pcall(UI.StateModel, "empty", opts.sectionId)
        if ok and type(model) == "table" then return model end
    end
    return nil
end

local function setAnchors(frame, point)
    if type(point) ~= "table" then return end
    if type(point[1]) == "string" then
        call(frame, "SetPoint", point[1], point[2], point[3], point[4], point[5])
        return
    end
    for i = 1, #point do
        local one = point[i]
        if type(one) == "table" and type(one[1]) == "string" then
            call(frame, "SetPoint", one[1], one[2], one[3], one[4], one[5])
        end
    end
end

function UI.List(parent, opts)
    if type(opts) ~= "table" then opts = {} end
    local emptyState = emptyStateFor(opts)
    if emptyState == nil then return nil end
    -- Built UNSIZED and UNANCHORED: the size script below has to be in place before
    -- the frame gets a size, so the client's first layout reaches it (spec 2.2,
    -- "follow"). The size and the anchors are applied at the end of the build.
    --
    -- THE CARD (rule 8; spec 1.3, "list bodies get a border and a bg.panel ground").
    -- Every list is a bounded card unless its caller says it already sits in one:
    -- `bg = false` or `border = false`, or a token of its own for either.
    local ground = opts.bg
    if ground == nil or ground == true then ground = "bg.panel" end
    if ground == false then ground = nil end
    local edgeToken = opts.border
    if edgeToken == nil or edgeToken == true then edgeToken = "line.hard" end
    if edgeToken == false then edgeToken = nil end
    local frame = UI.Frame(parent, { bg = ground })
    if frame == nil then return nil end
    -- The card's edge is lifted over the rows, so a row's leading mark starts inside
    -- it rather than half under it.
    frame._edgeInset = edgeToken ~= nil and 1 or 0

    frame._rows = {}
    frame._headers = {}
    frame._headerPool = {}
    frame._dropped = 0
    frame._selected = {}
    frame._selectionOrder = {}
    frame._sortable = {}
    frame._columns = nil
    frame._provider = nil
    frame._emptyState = emptyState
    -- Where the list's own state stands: centred in the card (the default, the shape
    -- for a view that stands in for the rows), or "top" (`opts.statePlacement`) for a
    -- list in a pane too short to centre three lines in.
    frame._statePlacement = opts.statePlacement == "top" and "top" or "center"
    frame._loadingModel = loadingModelFor(frame)
    -- OPT-IN (`opts.noMatchState`): true takes the kit's "No matches" with its Clear
    -- search press, a table is the caller's own model, and nil keeps the empty state
    -- for a filtered list too, for a surface whose empty model already says which
    -- emptiness it is (the Ledger's).
    if opts.noMatchState == true then
        frame._noMatchModel, frame._noMatchOwn = noMatchModelFor(frame), true
    elseif type(opts.noMatchState) == "table" then
        frame._noMatchModel = opts.noMatchState
    end
    frame._hover = opts.hover ~= false
    frame._zebra = opts.zebra ~= false
    frame._declaredWidth = tonumber(opts.width)
    frame._selectionMode = opts.selectionMode or "single"
    frame._onActivate = type(opts.onActivate) == "function" and opts.onActivate or nil
    frame._onSelectionChanged = type(opts.onSelectionChanged) == "function"
        and opts.onSelectionChanged or nil
    frame._density = opts.density
    frame._subline = opts.subline == true
    -- The order every new provider starts in, with its arrow (applyDeclaredSort).
    frame._declaredSort = type(opts.sort) == "table" and opts.sort or nil
    frame._offsetRow, frame._offsetPx = 0, 0
    frame._appliedOffsetPx = 0
    frame._generation = 0
    frame._count = 0
    frame._pool = 0
    frame._visible = 0
    frame._structAlloc = 0
    frame._structAllocKind = nil
    frame._probeTicks = 0
    frame._probeOpen = false
    -- The report table is built ONCE and refilled, so reading the probe from inside
    -- a measured window cannot be what the window measures.
    frame._probeReport = { structAlloc = 0, structAllocDelta = 0, ticks = 0 }
    frame._firstVisible, frame._lastVisible = 0, 0
    -- HOISTED HERE, once per list. Both callbacks are pure re-entries into the
    -- refresh and carry no per-turn state, so one object serves every turn the list
    -- will ever take; the counter's third site exists for the build that lost one.
    frame._continueFn = buildContinuation(frame)
    frame._coalesceFn = buildCoalesce(frame)

    local height = tonumber(opts.height) or 0
    local headers = opts.headers ~= false
    frame._headerHeight = headers and themeRow("header", 22) or 0
    frame._bodyHeight = height - frame._headerHeight
    if frame._bodyHeight < 0 then frame._bodyHeight = 0 end

    -- ── The hoisted scripts ────────────────────────────────────────────────
    -- Built once per LIST and shared by every row, which is rule 4's fourth clause:
    -- a script closure per row would allocate one per pool resize and, worse, invite
    -- a per-bind one.
    --
    -- THE ROW OWNS THE MOUSE (A8-4). A modified click on a row whose item cell holds
    -- an item goes to the client's own link router FIRST — shift links it into chat,
    -- ctrl dresses it up — exactly as a click on Blizzard's own item buttons does;
    -- every other click selects. Both reads feature-detected: a client with neither
    -- IsModifiedClick nor HandleModifiedItemClick still selects.
    frame._onRowClick = function(row)
        local list = row._list
        if list == nil then return end
        local cell = row._itemCell
        local link = cell ~= nil and type(cell.ItemLink) == "function" and cell:ItemLink() or nil
        local modified, router = _G.IsModifiedClick, _G.HandleModifiedItemClick
        if link ~= nil and type(modified) == "function" and type(router) == "function" then
            local okLink, chat = pcall(modified, "CHATLINK")
            local okDress, dress = pcall(modified, "DRESSUP")
            if (okLink and chat) or (okDress and dress) then
                local ok, handled = pcall(router, link)
                if ok and handled then return end
            end
        end
        if row._id == nil then return end
        list:ToggleSelection(row._id)
    end
    -- The hover: the row's own ground, the L1 repaint of its low cells, and the item
    -- tooltip the item cell used to own — ours-only dismissal, like every hover in
    -- the toolkit, because the shared GameTooltip may carry another addon's content.
    frame._onRowEnter = function(row)
        local list = row._list
        if list == nil then return end
        row._hovered = true
        -- Which row the hover was said for, so a rebind under a still pointer can
        -- tell it has to be said again (rehover).
        row._hoverId = row._id
        if row.hover ~= nil and not row._blank then call(row.hover, "Show") end
        paintLowCells(list, row)
        if row._blank then return end
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.SetOwner) ~= "function" then return end
        local cell = row._itemCell
        local link = cell ~= nil and type(cell.ItemLink) == "function" and cell:ItemLink() or nil
        local id = cell ~= nil and cell._itemId or nil
        if link == nil and id == nil then
            -- NO ITEM TO SHOW: the row carries the whole text of every cell the
            -- client cut short instead — a task's title standing in for an item the
            -- client cannot name yet, a website-authored name in a narrow column.
            -- Then the provider's own lines for the row, where it has any.
            local cut = showCutText(list, row, tip)
            local lines = showHoverLines(list, row, tip, cut)
            row._tooltipShown = (cut or lines) or nil
            return
        end
        pcall(tip.SetOwner, tip, row, "ANCHOR_RIGHT")
        local shown = false
        if link ~= nil and type(tip.SetHyperlink) == "function" then
            shown = pcall(tip.SetHyperlink, tip, link)
        end
        if not shown and id ~= nil and type(tip.SetItemByID) == "function" then
            shown = pcall(tip.SetItemByID, tip, id)
        end
        if shown and type(tip.Show) == "function" then pcall(tip.Show, tip) end
        -- The provider's lines follow the item's own tooltip (which the row already
        -- owns, shown or not: SetOwner above took it).
        local lines = showHoverLines(list, row, tip, true)
        row._tooltipShown = (shown or lines) and true or nil
    end
    frame._onRowLeave = function(row)
        local list = row._list
        row._hovered = false
        if row.hover ~= nil then call(row.hover, "Hide") end
        if list ~= nil then paintLowCells(list, row) end
        -- Dismiss only a tooltip THIS row opened, and only while it is still ours.
        if not row._tooltipShown then return end
        row._tooltipShown = nil
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
        if type(tip.GetOwner) == "function" then
            local ok, owner = pcall(tip.GetOwner, tip)
            if ok and owner ~= nil and owner ~= row then return end
        end
        pcall(tip.Hide, tip)
    end
    frame._onRowActivate = function(row)
        local list = row._list
        if list == nil or list._onActivate == nil then return end
        if row._id == nil or row._index == nil then return end
        pcall(list._onActivate, row._id, row._index)
    end
    frame._onHeaderClick = function(header)
        local list = header._list
        if list == nil then return end
        local key = header._columnKey
        local direction = "asc"
        if list._sortKey == key and list._sortDir == "asc" then direction = "desc" end
        list:SortBy(key, direction)
    end

    frame.header = UI.Frame(frame, {
        height = frame._headerHeight,
        point = { { "TOPLEFT", frame, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", frame, "TOPRIGHT", 0, 0 } },
    })
    -- THE HEADER BAR (kit-1): one ground the width of the card, the captions on the
    -- rows' own column grid (positionHeaders) and a rule under it all. bg.window: one
    -- of rule L1's resting grounds, so a refused column's greyed caption still reads,
    -- and the one resting ground no row uses. On bg.rowAlt, the odd stripe's own
    -- tone, the bar read as one more row with a line under it; a step darker than the
    -- card's bg.panel body it reads as the table's head. The rule is a texture rather than
    -- UI.Divider, and that is an anchoring fact rather than a preference: the
    -- catalog's divider pins its own LEFT and RIGHT to its parent, so a caller adding
    -- a BOTTOMLEFT would over-constrain the y axis. Here the strip IS the bottom edge
    -- of the header.
    if headers and frame.header ~= nil then
        frame.headerGround = createTexture(frame.header, "BACKGROUND")
        if frame.headerGround ~= nil then
            call(frame.headerGround, "SetAllPoints", frame.header)
            paintTexture(frame.headerGround, "bg.window")
        end
        frame.headerRule = createTexture(frame.header, "OVERLAY")
        if frame.headerRule ~= nil then
            call(frame.headerRule, "SetHeight", 1)
            call(frame.headerRule, "SetPoint", "BOTTOMLEFT", frame.header, "BOTTOMLEFT", 0, 0)
            call(frame.headerRule, "SetPoint", "BOTTOMRIGHT", frame.header, "BOTTOMRIGHT", 0, 0)
            paintTexture(frame.headerRule, "line.hard")
        end
    end

    -- The body runs the header's whole width. The scrollbar's band at its right is
    -- RESERVED by the column layout (spec 1.3), so the columns never jump when the
    -- bar appears; the rows' grounds reach across it while the bar is hidden and
    -- stop at it while it shows (positionRow, updateSlider), so a short list's zebra
    -- and hover end where the header does instead of twelve units short of it.
    local scrollbarWidth = UI.SCROLLBAR_WIDTH or 12
    frame._barWidth = scrollbarWidth
    frame._rowInset = 0
    frame.body = UI.Frame(frame, {
        height = frame._bodyHeight,
        point = { { "TOPLEFT", frame.header or frame,
            frame.header and "BOTTOMLEFT" or "TOPLEFT", 0, 0 },
            { "TOPRIGHT", frame.header or frame,
                frame.header and "BOTTOMRIGHT" or "TOPRIGHT", 0, 0 } },
    })
    if frame.body == nil then return nil end
    -- The partial row clips at the body's edge where the client can clip; where it
    -- cannot, the refresh hides that row instead of leaving it hanging (A8-9).
    frame._clips = call(frame.body, "SetClipsChildren", true)

    -- The search box lives IN the header strip by default, at its right end, and the
    -- columns leave it the room while it shows (searchReserve). A caller that wants
    -- it elsewhere — the Ledger's chip row — names a parent and a point for it, and
    -- then the columns reserve nothing.
    frame._searchWidth = tonumber(opts.searchWidth) or 160
    if opts.search and (opts.searchParent ~= nil or (headers and frame.header ~= nil)) then
        frame._searchInHeader = opts.searchParent == nil
        frame.search = UI.SearchBox(opts.searchParent or frame.header, {
            width = frame._searchWidth,
            point = opts.searchPoint
                or { "RIGHT", frame.header, "RIGHT", -themeSpace("sm", 4), 0 },
            onChange = function(text) frame:SetFilter(text) end,
        })
    end

    -- The themed scrollbar (A8-13), in a LANE of its own over the band at the body's
    -- right. Not parented to the body: a scrollbar inside the row container would be
    -- a body descendant, and every pool census counts those. Not a bare sibling of
    -- the body either: the band is inside the body's box now, and a Slider laid over
    -- a sibling frame is a control over a frame, which the layout census flags. The
    -- lane is a plain frame and the bar fills it. `slider` stays its published name:
    -- the bar IS the client's Slider.
    frame.lane = UI.Frame(frame, {
        width = scrollbarWidth,
        point = { { "TOPRIGHT", frame.body, "TOPRIGHT", 0, 0 },
            { "BOTTOMRIGHT", frame.body, "BOTTOMRIGHT", 0, 0 } },
    })
    if frame.lane == nil then return nil end
    frame.scrollBar = UI.ScrollBar(frame.lane, {
        width = scrollbarWidth,
        point = { { "TOPLEFT", frame.lane, "TOPLEFT", 0, 0 },
            { "BOTTOMLEFT", frame.lane, "BOTTOMLEFT", 0, 0 } },
        onChange = function(offset) frame:ScrollTo(offset + 1) end,
    })
    frame.slider = frame.scrollBar

    -- THE CARD'S EDGE, on a frame of its own ABOVE the rows. An edge drawn on the
    -- list's own frame sits under every child: the header's ground would cover its
    -- top, and the rows its sides and, in a full window, its bottom. A plain frame
    -- over the whole card, lifted past the rows' level, takes no mouse and draws
    -- nothing but its four one-unit edges.
    if edgeToken ~= nil then
        frame.edge = UI.Frame(frame, {
            point = { { "TOPLEFT", frame, "TOPLEFT", 0, 0 },
                { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0 } },
        })
        if frame.edge ~= nil then
            local ok, level = pcall(frame.GetFrameLevel, frame)
            if ok and type(level) == "number" then
                call(frame.edge, "SetFrameLevel", level + EDGE_LEVEL_LIFT)
            end
            call(frame.edge, "EnableMouse", false)
            frame.edge.borderArm = themeBorder(frame.edge, edgeToken)
            frame.borderArm = frame.edge.borderArm
        end
    end

    -- The wheel, which is the only scroll path that does not go through the slider.
    -- Enabled on the ROOT so a wheel anywhere over the list scrolls it, including
    -- over the header, which is what every list in the client does.
    call(frame, "EnableMouseWheel", true)
    call(frame, "SetScript", "OnMouseWheel", function(self, delta)
        local step = UI.LIST_WHEEL_ROWS
        local shift = _G.IsShiftKeyDown
        if type(shift) == "function" then
            local ok, down = pcall(shift)
            if ok and down then step = self._visible end
        end
        if type(step) ~= "number" or step < 1 then step = 1 end
        self:ScrollTo(self._offsetRow + 1 - (tonumber(delta) or 0) * step)
    end)

    -- ── Methods ────────────────────────────────────────────────────────────

    function frame:Provider() return self._provider end
    function frame:Body() return self.body end
    function frame:Slider() return self.slider end
    function frame:SearchBox() return self.search end
    function frame:ScrollFrame() return self end
    function frame:PoolSize() return #self._rows end
    function frame:VisibleRows() return self._visible end
    function frame:Offset() return self._offsetRow end
    function frame:RowAt(slot) return self._rows[tonumber(slot) or 0] end
    -- Read off the VIEW rather than off a field this file writes: a state the view
    -- changed on its own (a loading deadline converting itself to an error) must
    -- not be reported as the state we last asked for.
    function frame:StateVariant()
        local view = self.stateView
        if view == nil then return nil end
        if type(view.IsShown) == "function" and not view:IsShown() then return nil end
        if type(view.Variant) ~= "function" then return self._stateVariant end
        return view:Variant()
    end
    function frame:StructAlloc() return self._structAlloc end
    function frame:StructAllocKind() return self._structAllocKind end
    function frame:SortKey() return self._sortKey end
    function frame:SortDirection() return self._sortDir end

    function frame:IdAt(slot)
        local row = self._rows[tonumber(slot) or 0]
        if row == nil then return nil end
        return row._id
    end

    function frame:VisibleRange()
        return self._firstVisible, self._lastVisible
    end

    function frame:Frames()
        local out = { self, self.header, self.body }
        for i = 1, #self._rows do out[#out + 1] = self._rows[i] end
        if self.lane ~= nil then out[#out + 1] = self.lane end
        if self.edge ~= nil then out[#out + 1] = self.edge end
        if self.slider ~= nil then out[#out + 1] = self.slider end
        if self.search ~= nil then out[#out + 1] = self.search end
        if self.stateView ~= nil then out[#out + 1] = self.stateView end
        return out
    end

    function frame:IsColumnSortable(key)
        if self._columns == nil then return false end
        if self._sortable[key] == false then return false end
        for i = 1, #self._columns do
            if self._columns[i].key == key then
                return self._columns[i].sortable ~= false
            end
        end
        return false
    end

    function frame:HeaderAt(key)
        for i = 1, #self._headers do
            if self._headers[i]._columnKey == key then return self._headers[i] end
        end
        return nil
    end

    -- The provider's own answer, forwarded rather than guessed, and UNSTABLE when it
    -- will not answer: on the legacy auction house there is no auction id at all and
    -- a row is addressed positionally into a page whose order the client does not
    -- promise, so "we do not know" and "stable" must never collapse into one word.
    function frame:IdIsStable()
        local provider = self._provider
        if provider == nil or type(provider.idIsStable) ~= "function" then
            return false
        end
        local ok, stable = pcall(provider.idIsStable, provider)
        return (ok and stable) and true or false
    end

    local function refuseProvider(list, model)
        list._provider = nil
        list._columns = nil
        list._count = 0
        list._firstVisible, list._lastVisible = 0, 0
        for slot = 1, #list._rows do hideRow(list._rows[slot]) end
        showState(list, "error", model)
        return false
    end

    function frame:SetProvider(provider)
        if type(provider) ~= "table"
            or type(provider.bind) ~= "function"
            or type(provider.count) ~= "function"
            or type(provider.columns) ~= "table"
            or #provider.columns == 0
            or not UI.IsRowCache(provider.cache) then
            return refuseProvider(self, NO_CACHE_MODEL)
        end
        local columns = normalizeColumns(provider.columns, iconSizeFor(self))
        if #columns == 0 then return refuseProvider(self, NO_CACHE_MODEL) end
        local sameShape = columnsEqual(self._columns, columns)
        local sameStructure = sameShape or columnsStructureEqual(self._columns, columns)
        local sameProvider = provider == self._provider
        self._provider = provider
        self._generation = self._generation + 1
        self._resumeAt = nil
        if not sameShape then
            self._columns = columns
            if sameStructure then
                -- ONLY THE GEOMETRY MOVED: the same headers and the same cells serve
                -- this set, re-placed at its widths. Nothing is built and no row is
                -- re-celled, so a scale broadcast that re-measures a section's
                -- columns costs a relayout and nothing more.
                for i = 1, #self._headers do
                    local header = self._headers[i]
                    for c = 1, #columns do
                        if columns[c].key == header._columnKey then
                            header._column = columns[c]
                        end
                    end
                end
                self:Layout()
            else
                layoutColumns(self)
                buildHeaders(self)
                for slot = 1, #self._rows do recellRow(self, self._rows[slot]) end
            end
        end

        if sameProvider then
            -- THE REFRESH PATH (A8-1): every surface repaints by handing back the
            -- provider it already gave, AFTER refilling it. The scroll, the sort, the
            -- filter and the selection all stay, and the filter and the sort are
            -- RE-ISSUED — both idempotent by the provider contract — because the
            -- refill rebuilt the provider's index in its natural order. The FILTER
            -- goes first: a provider's setFilter may rebuild its index from scratch,
            -- and a sort issued before it would be undone by it. The offset is
            -- clamped to the new count by the refresh.
            if self._filterable and type(provider.setFilter) == "function" then
                pcall(provider.setFilter, provider, self._filter or "")
            end
            -- A declared order the list only MARKS is the provider's natural one,
            -- which its refill just rebuilt: nothing to re-issue.
            if self._sortKey ~= nil and not self._sortMarkOnly
                and type(provider.sort) == "function" then
                local ok, accepted = pcall(provider.sort, provider, self._sortKey,
                    self._sortDir)
                if not ok or accepted == false then
                    self._sortKey, self._sortDir = nil, nil
                end
            end
            paintHeaders(self)
            -- Bound IN PLACE, in this call: no row is blanked first (T-L11), and a
            -- surface that reads its rows straight after its own repaint sees them.
            return refreshGuarded(self)
        end

        -- A DIFFERENT provider: a different list, and it starts at its own top.
        self._sortable = {}
        self._sortKey, self._sortDir, self._sortMarkOnly = nil, nil, nil
        self._offsetRow = 0
        self._filter = nil
        paintHeaders(self)
        -- Filterability is DISCOVERED, by clearing a filter the fresh provider does
        -- not have: an unfilterable list must be visibly unfilterable from the first
        -- frame rather than from the player's first keystroke.
        local setFilter = provider.setFilter
        local filterable = false
        if type(setFilter) == "function" then
            local ok, accepted = pcall(setFilter, provider, "")
            filterable = ok and accepted ~= false
        end
        local wasFilterable = self._filterable
        self._filterable = filterable
        if self.search ~= nil then
            if filterable then call(self.search, "Show") else call(self.search, "Hide") end
        end
        -- The box's room in the header comes and goes with the box.
        if wasFilterable ~= filterable and self._searchInHeader then self:Layout() end
        -- After the filter: a provider's setFilter may rebuild its index in its
        -- natural order, which would undo an order asked for before it.
        if applyDeclaredSort(self, provider) then paintHeaders(self) end
        return refreshGuarded(self)
    end

    -- The surfaces' repaint call: a same-position rebind, now, of every visible row,
    -- blanking none (T-L11). Invalidate is its coalesced twin for bursts of events.
    function frame:Refresh()
        self._generation = self._generation + 1
        self._resumeAt = nil
        return refreshGuarded(self)
    end

    -- Recompute the columns for the list's current width and re-place every header
    -- and cell. Runs on a size change and on a column-set change; never inside a
    -- bind, because it is geometry and the bind path must cost nothing.
    function frame:Layout()
        if not layoutColumns(self) then return false end
        positionHeaders(self)
        for slot = 1, #self._rows do positionCells(self, self._rows[slot]) end
        return true
    end

    function frame:ColumnShown(key)
        local columns = self._columns
        if columns == nil then return false end
        for i = 1, #columns do
            if columns[i].key == key then return columns[i].shown ~= false end
        end
        return false
    end

    function frame:ColumnWidth(key)
        local columns = self._columns
        if columns == nil then return nil end
        for i = 1, #columns do
            if columns[i].key == key then return columns[i].w or columns[i].width end
        end
        return nil
    end

    function frame:Invalidate()
        self._generation = self._generation + 1
        self._resumeAt = nil
        self._dirty = true
        if self._armed then return true end
        local fn = self._coalesceFn
        if type(fn) ~= "function" then
            fn = buildCoalesce(self)
            self._coalesceFn = fn
            chargeAlloc(self, "closure")
        end
        local timer = _G.C_Timer
        if type(timer) ~= "table" or type(timer.After) ~= "function" then
            self._dirty = false
            return refreshGuarded(self)
        end
        local ok = pcall(timer.After, 0, fn)
        if not ok then
            self._dirty = false
            return refreshGuarded(self)
        end
        self._armed = true
        return true
    end

    function frame:ScrollTo(index)
        local target = (tonumber(index) or 1) - 1
        local limit = maxOffset(self, self._count)
        if target > limit then target = limit end
        if target < 0 then target = 0 end
        self._offsetRow = target
        self._generation = self._generation + 1
        self._resumeAt = nil
        return refreshGuarded(self)
    end

    -- O(count) by construction, and stated rather than hidden: the list holds no
    -- index of its own, so finding a row by identity is a walk over the provider's
    -- own order. A provider that can answer faster publishes `indexOfId`.
    function frame:ScrollToId(id)
        local provider = self._provider
        if provider == nil or id == nil then return false end
        if type(provider.indexOfId) == "function" then
            local ok, index = pcall(provider.indexOfId, provider, id)
            if ok and tonumber(index) then return self:ScrollTo(tonumber(index)) end
        end
        local idFor = provider.idFor
        if type(idFor) ~= "function" then return false end
        for i = 1, self._count do
            local ok, value = pcall(idFor, provider, i)
            if ok and value == id then return self:ScrollTo(i) end
        end
        return false
    end

    -- Turn the subline on or off (see UI.LIST_SUBLINE_HEIGHT). A GEOMETRY change,
    -- like a density change: the rows grow or shrink, the pool is re-sized, every
    -- row's cells are placed again, and the window is re-bound. A line turned off is
    -- emptied as well as hidden (rule 4 of the surfaces: a hidden region keeps its
    -- text). Answers whether anything changed.
    function frame:SetSubline(on)
        on = on == true
        if self._subline == on then return false end
        self._subline = on
        for _, row in ipairs(self._rows) do
            if on then
                call(ensureSubline(self, row), "Show")
            elseif row.subline ~= nil then
                row.subline:SetResolver(BLANK_TEXT)
                call(row.subline, "Hide")
                row._sublineSpare, row.subline = row.subline, nil
            end
        end
        resizePool(self)
        for _, row in ipairs(self._rows) do positionCells(self, row) end
        self._generation = self._generation + 1
        self._resumeAt = nil
        refreshGuarded(self)
        return true
    end

    function frame:HasSubline() return self._subline == true end

    function frame:SetDensity(density)
        self._density = density
        -- A caller that names a density has made a layout decision; one that passes
        -- nil hands the choice back to the player's own setting, which the theme
        -- broadcast then keeps current.
        self._densityFollows = density == nil
        resizePool(self)
        self._generation = self._generation + 1
        self._resumeAt = nil
        return refreshGuarded(self)
    end

    -- The geometry seam (A8-9): the pool is sized from the list's CURRENT height and
    -- the columns from its current width. A caller that owns the list's size — a
    -- UI.Stack's fill slot — hands both here; a list that follows its frame hears
    -- them from OnSizeChanged instead, and `fromClient` says so: the client already
    -- sized the frame, so this sizes only what is inside it.
    function frame:SetListSize(width, height, fromClient)
        local w, h = tonumber(width), tonumber(height)
        -- A SIZE HANDED OVER SUPERSEDES THE SELF-MEASUREMENT IT RACED. One resize
        -- reaches a stack-filled list twice: its frame's OnSizeChanged arms a follow
        -- on the size the client saw then, and the stack's reflow hands over the size
        -- it computed. The follow used to run LAST and put the older size back (a
        -- 525-unit body in a 267-unit list). The caller's size is the newer fact, so
        -- the armed follow is told there is nothing left for it to apply.
        if not fromClient then self._pendingW, self._pendingH = nil, nil end
        if w ~= nil then self._sizeW = w end
        if h ~= nil then self._sizeH = h end
        if not fromClient then
            if w ~= nil then call(self, "SetWidth", w) end
            if h ~= nil then call(self, "SetHeight", h) end
        end
        if h ~= nil then
            self._bodyHeight = h - self._headerHeight
            if self._bodyHeight < 0 then self._bodyHeight = 0 end
            call(self.body, "SetHeight", self._bodyHeight)
        end
        resizePool(self)
        self:Layout()
        self._generation = self._generation + 1
        self._resumeAt = nil
        return refreshGuarded(self)
    end

    -- The pixel remainder, applied to every row at once and ONLY when it moved. It
    -- is the reason the pool is `visible + 1`; it is also the one geometry call the
    -- scroll path can make, which is why it is latched rather than run per refresh.
    function frame:SetPixelOffset(px)
        local value = tonumber(px) or 0
        if value < 0 then value = 0 end
        if value >= self._rowHeight then value = self._rowHeight - 1 end
        if self._appliedOffsetPx == value then return false end
        self._offsetPx = value
        self._appliedOffsetPx = value
        for slot = 1, #self._rows do positionRow(self, self._rows[slot], slot) end
        return true
    end

    function frame:SortBy(key, direction)
        local provider = self._provider
        if provider == nil then return false end
        local sort = provider.sort
        if type(sort) ~= "function" then
            markUnsortable(self, key)
            return false
        end
        local ok, accepted = pcall(sort, provider, key, direction)
        if not ok or accepted == false then
            markUnsortable(self, key)
            return false
        end
        self._sortKey = key
        self._sortDir = (direction == "desc") and "desc" or "asc"
        -- The provider was ASKED this time: from here a refresh re-issues it.
        self._sortMarkOnly = nil
        paintHeaders(self)
        return self:Invalidate()
    end

    -- The declared order, for a surface that decides it after the build: applied to
    -- the next provider the list is handed (see applyDeclaredSort).
    function frame:SetDefaultSort(spec)
        self._declaredSort = type(spec) == "table" and spec or nil
        return true
    end

    function frame:SortIsDeclaredOnly() return self._sortMarkOnly == true end

    function frame:SetFilter(text)
        local provider = self._provider
        if provider == nil then return false end
        local setFilter = provider.setFilter
        if type(setFilter) ~= "function" then
            self._filterable = false
            if self.search ~= nil then call(self.search, "Hide") end
            return false
        end
        local ok, accepted = pcall(setFilter, provider, text)
        if not ok or accepted == false then
            self._filterable = false
            if self.search ~= nil then call(self.search, "Hide") end
            return false
        end
        -- A NEW filter starts at the top of what it matched; the same filter again
        -- keeps the player's place (A8-1).
        local normalized = type(text) == "string" and text or ""
        local previous = type(self._filter) == "string" and self._filter or ""
        self._filter = text
        if normalized ~= previous then self._offsetRow = 0 end
        return self:Invalidate()
    end

    function frame:Filter() return self._filter end

    function frame:IsFilterable() return self._filterable == true end

    -- ── Selection ──────────────────────────────────────────────────────────

    function frame:IsSelected(id)
        return id ~= nil and self._selected[id] ~= nil
    end

    -- BUILDS A TABLE, which is why a read from inside a bind is charged to the
    -- structural counter: a provider doing this per row allocates one per row and
    -- has no other symptom.
    function frame:Selection()
        if self._binding then chargeAlloc(self, "table") end
        local out = {}
        local order = self._selectionOrder
        for i = 1, #order do
            local id = order[i]
            if self._selected[id] ~= nil then out[#out + 1] = id end
        end
        return out
    end

    local function repaintSelection(list)
        for slot = 1, list._pool do
            local row = list._rows[slot]
            if row ~= nil then paintSelection(list, row, row._id) end
        end
    end

    -- `opts.onSelectionChanged` IS HANDED THE LIST, NOT THE IDS. The selection is a
    -- table this file builds on demand (`Selection()` above charges an allocation for
    -- it), so announcing it as an argument would allocate one per change whether the
    -- caller read it or not; the caller asks for it instead, and a caller that only
    -- wants to know THAT the selection moved allocates nothing. A callback declaring
    -- `function(ids)` therefore indexes the list FRAME, which answers nil for `[1]` —
    -- a silent always-empty read, not an error.
    local function announceSelection(list)
        if list._onSelectionChanged == nil then return end
        pcall(list._onSelectionChanged, list)
    end

    function frame:SetSelection(ids)
        if self._selectionMode == "none" then return false end
        local wanted, order = {}, {}
        if type(ids) == "table" then
            for i = 1, #ids do
                local id = ids[i]
                if id ~= nil and wanted[id] == nil then
                    wanted[id] = true
                    order[#order + 1] = id
                end
            end
        end
        local changed = false
        for id in pairs(wanted) do
            if self._selected[id] == nil then changed = true end
        end
        for id in pairs(self._selected) do
            if wanted[id] == nil then changed = true end
        end
        self._selected = wanted
        self._selectionOrder = order
        repaintSelection(self)
        if changed then announceSelection(self) end
        return changed
    end

    function frame:ToggleSelection(id)
        if id == nil or self._selectionMode == "none" then return false end
        if self._selected[id] ~= nil then
            self._selected[id] = nil
            for i = #self._selectionOrder, 1, -1 do
                if self._selectionOrder[i] == id then
                    table.remove(self._selectionOrder, i)
                end
            end
        elseif self._selectionMode == "single" then
            self._selected = { [id] = true }
            self._selectionOrder = { id }
        else
            self._selected[id] = true
            self._selectionOrder[#self._selectionOrder + 1] = id
        end
        repaintSelection(self)
        announceSelection(self)
        return true
    end

    -- ── The allocation probe ───────────────────────────────────────────────

    function frame:BeginAllocProbe()
        self._probeStart = self._structAlloc
        self._probeTicks = 0
        self._probeOpen = true
        return true
    end

    function frame:EndAllocProbe()
        local report = self._probeReport
        report.structAlloc = self._structAlloc
        report.structAllocDelta = self._structAlloc - (self._probeStart or 0)
        report.ticks = self._probeTicks
        self._probeOpen = false
        return report
    end

    -- Test seam, and named for what it is: the suite drops the hoisted continuation
    -- closure to prove the counter's third site fires. Nothing shipped calls it.
    function frame:_DropContinuationClosure()
        self._continueFn = nil
        return true
    end

    -- The theme broadcast (A8-17): a density change used to reach only the lists
    -- built after it, so one session carried two row heights. A list on the
    -- player's own density re-reads it; one built with a density of its own keeps it.
    -- A scale change moves the measured money width (followMeasuredWidths).
    frame._densityFollows = opts.density == nil
    function frame:OnThemeChanged(kind)
        -- The fonts were re-dressed before any listener hears this (Theme.Reapply),
        -- so a sorted caption's words are measured again here and its arrow placed
        -- after them at the new size.
        if kind == nil or kind == "scale" then
            followMeasuredWidths(self)
            paintHeaders(self)
        end
        if kind ~= nil and kind ~= "density" then return end
        if not self._densityFollows then return end
        self:SetDensity(nil)
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    -- ── The list follows its frame (A8-9, spec 2.2 "follow") ─────────────────
    -- A list's pool used to come from its build-time `height` and never follow the
    -- frame, so a taller window added no rows and a shorter one hung rows off the
    -- bottom. OnSizeChanged now reaches SetListSize, DEBOUNCED to one C_Timer.After(0)
    -- per frame (the client fires it on every pixel of a drag), through a closure
    -- hoisted once per list; a size equal to the one applied costs nothing.
    frame._followFn = function()
        frame._followArmed = false
        local w, h = frame._pendingW, frame._pendingH
        frame._pendingW, frame._pendingH = nil, nil
        -- Nothing pending: a SetListSize from the list's owner landed after this was
        -- armed, and its size is newer than the one this would apply.
        if w == nil or h == nil then return end
        frame:SetListSize(w, h, true)
    end
    if opts.follow ~= false then
        call(frame, "SetScript", "OnSizeChanged", function(self, w, h)
            w, h = tonumber(w), tonumber(h)
            if w == nil or h == nil then return end
            if w == self._sizeW and h == self._sizeH then return end
            self._pendingW, self._pendingH = w, h
            if self._followArmed then return end
            local timer = _G.C_Timer
            if type(timer) ~= "table" or type(timer.After) ~= "function"
                or not pcall(timer.After, 0, self._followFn) then
                self:SetListSize(w, h, true)
                return
            end
            self._followArmed = true
        end)
    end

    -- The first pool comes from the declared height, so a list is usable the moment
    -- it is built; the size script above corrects it to the frame's own the first
    -- time the client lays it out.
    -- Recorded BEFORE the frame is sized: the size script compares against it, and a
    -- declared size the client then reports back is not a change.
    local width = tonumber(opts.width)
    frame._sizeW = width
    frame._sizeH = height > 0 and height or nil
    if width ~= nil then call(frame, "SetWidth", width) end
    if height > 0 then call(frame, "SetHeight", height) end
    setAnchors(frame, opts.point)
    resizePool(frame)
    layoutColumns(frame)
    return frame
end
