-- UI/List.lua — the virtualized list: a fixed row pool (`visible + 1` frames, sized only on
-- a geometry change, never during a scroll; no ScrollFrame and no OnUpdate), a provider
-- that owns the data and a `UI.RowCache` of display STRINGS (a provider without one is
-- refused), and a per-turn bind budget whose unreached rows are CLEARED, never left stale.
-- Nothing is allocated per tick (`list._structAlloc` counts this file's three degraded
-- sites). It writes no text (Widgets.lua holds the one SetText) and issues no query; a
-- refresh with the SAME provider keeps scroll, sort, filter and selection; the row owns
-- the mouse; the table is one recessed well (Theme.material "well") with one raised header
-- band, and the well fills whatever height the caller gives the list.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION at load and resolved to a string at call time: UI files
-- load BEFORE Locales\enUS.lua in every TOC, so a label captured here would be
-- nil for the session.
local label = BBB.LocaleLabel

local floor = math.floor

-- ── The budget ──────────────────────────────────────────────────────────────
--
-- On the namespace and READ per turn, so a surface can tighten its own. 2 ms is the
-- shipped `SCAN_WORK_BUDGET_MS`; 48 rows is above the ~29 a 560 px window shows. THE
-- VISIBLE WINDOW IS NEVER BUDGETED: every whole row the player can see is bound in the
-- call that moved it, and the budget applies only to the rows past it, so a slow client
-- never shows a blank visible row.
UI.LIST_BIND_BUDGET_MS = 2
UI.LIST_MAX_ROWS_PER_TURN = 48

-- One wheel notch, in rows. Shift is a whole page, which is the client's own
-- convention everywhere else in its UI.
UI.LIST_WHEEL_ROWS = 3

-- The table metrics (spec 2026-09-22 section 1.3): a left gutter of md, a column
-- gap of sm, and a right gutter of 8 before the scrollbar's band (UI.SCROLLBAR_WIDTH).
-- The band is RESERVED whether or not the bar is shown, so the columns do not jump
-- sideways the moment a list grows past its window.
UI.LIST_LEFT_GUTTER = 8
UI.LIST_COLUMN_GAP = 4
UI.LIST_RIGHT_GUTTER = 8
-- The room a column keeps in FRONT of it, on top of the gap, wherever the shown column
-- before it is a right-aligned figure and it is not one itself, so "- 2 – 12 h" never
-- reads as a range. EVERY COLUMN TAKES IT unless it declares `lead = false` or sets an
-- `inset` of its own (`lead = true` is still read); measured on the SHOWN neighbour, so a
-- dropped column cannot undo it.
UI.LIST_FIGURE_LEAD = 8

-- Whether a column's content ends at its right edge.
function UI.ListColumnRightAligned(column)
    if type(column) ~= "table" then return false end
    return column.cell == "num" or column.cell == "money" or column.cell == "moneyMark"
        or column.justify == "RIGHT"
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

-- THE SUBLINE (opt-in, `SetSubline`): a second line of small text under a row's cells, for
-- a list too narrow for the columns that say what a row IS (the auction dock's column).
-- Rows grow by this much; the provider writes the line in its own `bind` (rule 5).
UI.LIST_SUBLINE_HEIGHT = 14

-- The flex column's floor when a caller states none, and a fixed column's width
-- when a caller states none.
local DEFAULT_FLEX_MIN = 60

-- How far above the list's own frame level the flat arm's edge is lifted: past the body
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
-- One-line resolvers, as in UI/Widgets.lua: resolved at call time, in the shape
-- test_locales reads.

function UI.ListUnsortableText()
    return label("UI_LIST_UNSORTABLE", "this column cannot be sorted here.")
end

-- The list's own states say what, why and what next: a title, one sentence, and a press
-- where the list itself can act.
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

-- A search that matched nothing is not an empty list: a list built with
-- `noMatchState = true` says this instead (UI.List).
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
-- The memoized display strings, filled by the data owner when the data CHANGES and read by
-- `bind`: concatenation, `format`, SetText with a NUMBER and GetItemInfo all allocate and
-- belong to the fill path. STRINGS ONLY: a number would push its formatting back into
-- `bind` through SetText's coercion.
local ROW_CACHE_MARKER = "BBB.UI.RowCache/1"

-- A row with no value for the sorted key, so the gathered values hold no hole.
local NO_VALUE = {}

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
    -- The lower-cased words a filter reads, made on the first keystroke that reads a
    -- row's key and dropped with the words: a keystroke over a long list makes no copy.
    local lowered = {}
    local sortValues = {}
    local cache = { __rowCache = ROW_CACHE_MARKER, _reindexed = 0 }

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
        if row[key] ~= text then
            row[key] = text
            local low = lowered[i]
            if low ~= nil then low[key] = nil end
        end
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
        lowered[i] = nil
        return true
    end

    function cache:InvalidateAll()
        rows = {}
        lowered = {}
        return true
    end

    -- A provider's `sort`: orders `index` (row ordinals) by the column `key` holds, or by
    -- `valueOf(i, key)` where a string would order it wrongly (copper, a count). A row
    -- with no value sorts last either way, and equal values keep ordinal order, so the
    -- result does not depend on the order the index was in. Each row's value is read
    -- once, not twice per comparison, and an index already in that order is left as it
    -- is: a repaint that re-issues the standing sort costs one pass, not a sort.
    function cache:SortIndex(index, key, ascending, valueOf)
        if type(index) ~= "table" then return false end
        local up = ascending ~= false
        local values = sortValues
        local n = #index
        for p = 1, n do
            local i = index[p]
            local v
            if valueOf ~= nil then
                v = valueOf(i, key)
            else
                local row = rows[i]
                v = row and row[key]
            end
            if v == nil then v = NO_VALUE end
            values[i] = v
        end
        local function before(a, b)
            local av, bv = values[a], values[b]
            if av == bv then return a < b end
            if av == NO_VALUE then return false end
            if bv == NO_VALUE then return true end
            if up then return av < bv end
            return av > bv
        end
        local ordered = true
        for p = 2, n do
            if not before(index[p - 1], index[p]) then
                ordered = false
                break
            end
        end
        if not ordered then table.sort(index, before) end
        for p = 1, n do values[index[p]] = nil end
        return true
    end

    local function holdsText(i, key, hay, wanted, cached)
        if type(hay) ~= "string" then return false end
        local low
        if cached then
            local words = lowered[i]
            low = words and words[key]
            if low == nil then
                low = UI.SearchFold(hay)
                if words == nil then
                    words = {}
                    lowered[i] = words
                end
                words[key] = low
            end
        else
            low = UI.SearchFold(hay)
        end
        return low:find(wanted, 1, true) ~= nil
    end

    -- A provider's `setFilter`: rebuilds `index` as the ordinals 1..n whose `column` (a
    -- key, or a list of keys any one of which may match) holds `text`, ignoring case and
    -- accents in every shipped language (UI.SearchFold) and
    -- read as plain text, never a pattern. `valueOf(i, key)` reads a key whose words live
    -- off the cache. No text keeps every row. The index comes back in ordinal order, so
    -- the list puts a standing sort back on it (`_reindexed` tells it to).
    function cache:FilterIndex(index, n, column, text, valueOf)
        if type(index) ~= "table" then return false end
        local wanted = (type(text) == "string" and text ~= "") and UI.SearchFold(text) or nil
        local several = type(column) == "table"
        local write = 0
        for i = 1, tonumber(n) or 0 do
            local keep = wanted == nil
            if not keep then
                for k = 1, several and #column or 1 do
                    local key = several and column[k] or column
                    local hay
                    if valueOf ~= nil then
                        hay = valueOf(i, key)
                    else
                        local row = rows[i]
                        hay = row and row[key]
                    end
                    if holdsText(i, key, hay, wanted, valueOf == nil) then
                        keep = true
                        break
                    end
                end
            end
            if keep then
                write = write + 1
                index[write] = i
            end
        end
        for i = write + 1, #index do index[i] = nil end
        self._reindexed = self._reindexed + 1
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

local function themeColor(token, region)
    local theme = themeTable()
    if not theme or type(theme.color) ~= "function" then return nil end
    return theme.color(token, region)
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

-- A line exactly `opts.pixels` physical pixels thick (Theme.hairline), or nil.
local function themeHairline(parent, opts)
    local theme = themeTable()
    if not theme or type(theme.hairline) ~= "function" then return nil end
    local ok, texture = pcall(theme.hairline, parent, opts)
    if not ok or type(texture) ~= "table" then return nil end
    return texture
end

-- `units` on `frame`'s pixel grid (Theme.snap), or `units` on a build without it.
local function themeSnap(frame, units)
    local theme = themeTable()
    if not theme or type(theme.snap) ~= "function" then return units end
    local ok, snapped = pcall(theme.snap, frame, units)
    if not ok or type(snapped) ~= "number" or snapped <= 0 then return units end
    return snapped
end

-- `units` moved DOWN to a whole physical pixel of `frame`, never under one pixel, or
-- `units` on a build without the theme's pixel grid. The epsilon keeps a product that is
-- a whole pixel but for float noise from losing that pixel.
local function themeSnapDown(frame, units)
    local theme = themeTable()
    if not theme or type(theme.pixelRatio) ~= "function" then return units end
    local ok, ratio = pcall(theme.pixelRatio, frame)
    if not ok or type(ratio) ~= "number" or ratio <= 0 then return units end
    local pixels = floor(units * ratio + 1e-6)
    if pixels < 1 then return 1 / ratio end
    local snapped = pixels / ratio
    if snapped > units then return units end
    return snapped
end

-- The units `frame` draws as `pixels` physical pixels (Theme.px), or `fallback`.
local function themePx(frame, pixels, fallback)
    local theme = themeTable()
    if not theme or type(theme.px) ~= "function" then return fallback end
    local ok, units = pcall(theme.px, frame, pixels)
    if not ok or type(units) ~= "number" or units <= 0 then return fallback end
    return units
end

local function themeGlyph(name, pixels)
    local theme = themeTable()
    if not theme or type(theme.glyph) ~= "function" then return nil end
    local ok, glyph = pcall(theme.glyph, name, pixels)
    if not ok or type(glyph) ~= "table" or type(glyph.path) ~= "string" then return nil end
    return glyph
end

-- A named surface's recipe (Theme.material), or nil.
local function themeMaterial(name)
    local theme = themeTable()
    if not theme or type(theme.material) ~= "function" then return nil end
    local ok, recipe = pcall(theme.material, name)
    if not ok or type(recipe) ~= "table" then return nil end
    return recipe
end

-- UI.Material, or nil on a build where it did not load: every caller then draws flat.
local function materials()
    local material = UI.Material
    if type(material) ~= "table" then return nil end
    return material
end

-- One of UI.Material's builders, contained: nil where it is missing or raised.
local function build(kind, frame, opts)
    local material = materials()
    local builder = material and material[kind]
    if type(builder) ~= "function" then return nil end
    local ok, handle = pcall(builder, frame, opts)
    if not ok or type(handle) ~= "table" then return nil end
    return handle
end

-- A handle's one region, or nil where it drew none.
local function regionOf(handle)
    local regions = handle and handle.regions
    if type(regions) ~= "table" then return nil end
    return regions[1]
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
    local r, g, b, a = themeColor(token, texture)
    if r == nil then return false end
    local ok = call(texture, "SetColorTexture", r, g, b, alpha or a)
    -- The kit's paint registry, so UI.RepaintAll reaches the rows under a live host
    -- theme. An entry is made once per texture and rewritten in place after that, so a
    -- paint on the bind path allocates nothing once the pool has painted once.
    local paints = ok and UI._paints or nil
    if paints ~= nil then
        local entry = paints[texture]
        if entry == nil then
            entry = {}
            paints[texture] = entry
        end
        entry.token, entry.alpha = token, alpha
    end
    return ok
end

-- A glyph or art tinted in a token, in the same registry, marked as a tint.
local function tintTexture(texture, token)
    local r, g, b, a = themeColor(token, texture)
    if r == nil then return false end
    local ok = call(texture, "SetVertexColor", r, g, b, a)
    local paints = ok and UI._paints or nil
    if paints ~= nil then
        local entry = paints[texture]
        if entry == nil then
            entry = {}
            paints[texture] = entry
        end
        entry.token, entry.alpha, entry.vertex = token, nil, true
    end
    return ok
end

-- ── The structural allocation counter ───────────────────────────────────────
--
-- THREE SITES, each a DEGRADED ARM, so correct code reads 0 and any other reading names
-- a defect (test_ui_list forces each):
--   "table"   — `Selection()` BUILDS a table; charged only while a bind is in flight (a
--               provider reading the selection inside `bind`).
--   "concat"  — an id neither string nor number is coerced to key the selection set
--               (only a malformed provider).
--   "closure" — the continuation and coalescing callbacks are hoisted once per list; a
--               list that lost one rebuilds it.
local function chargeAlloc(list, kind)
    list._structAlloc = list._structAlloc + 1
    list._structAllocKind = kind
end

-- ── The cell factory ────────────────────────────────────────────────────────
--
-- Seven kinds, each built of catalog widgets (a list drawing its own text would be a second
-- SetText site). A money cell is TABLE money; a badge cell paints its WORD in text.hi and
-- leaves the hue to the glyph (rule L2); an item cell does NOT take the mouse (the row owns
-- its click, double-click and tooltip). The two composites, a text cell with an atlas glyph
-- and a figure with words before it and a mark after it, are `composite`'s (below).
local composite = { GLYPH = 14, GAP = 4, MARK = 10, LEAD_GAP = 3, CUT_MAX = 256,
    ELLIPSIS = "...", cuts = { n = 0 }, hues = {}, generation = 0, scale = 0 }

local function buildCell(row, kind, column, iconSize)
    local width = column.width
    if kind == "num" then
        return UI.Value(row, { width = width, justify = column.justify or "RIGHT",
            color = column.color })
    elseif kind == "money" then
        return UI.MoneyText(row, { mode = "table", width = width,
            justify = column.justify or "RIGHT", color = column.color,
            tight = row._list ~= nil and row._list._tightMoney == true })
    elseif kind == "item" then
        return UI.ItemCell(row, { width = width, interactive = false, mouse = false,
            size = iconSize })
    elseif kind == "badge" then
        return UI.Badge(row, { width = width, state = "muted", wordColor = "text",
            font = "body" })
    elseif kind == "glyph" then
        return composite.glyphCell(row, iconSize)
    elseif kind == "moneyMark" then
        return composite.moneyCell(row, iconSize)
    end
    -- `font`: a count spelled with words ("24 of 40") wears the figures' face.
    local cell = UI.Label(row, { width = width, justify = column.justify or "LEFT",
        color = column.color, cell = true, font = column.font })
    if cell ~= nil then cell._cellFont = column.font or "body" end
    return cell
end

-- A POOLED CELL IS DRESSED FOR THE COLUMN IT SERVES NOW: cells are pooled by kind, so the
-- justification and text colour are the column's, written every time a cell is handed to a
-- column (a column-set change, never a scroll), unconditionally.
local DEFAULT_JUSTIFY = { text = "LEFT", num = "RIGHT", money = "RIGHT" }

local function dressCell(cell, kind, column)
    if cell ~= nil and type(cell.Dress) == "function" then
        cell:Dress(column)
        return
    end
    local justify = DEFAULT_JUSTIFY[kind]
    if justify == nil or cell == nil then return end
    call(cell, "SetJustifyH", column.justify or justify)
    local font = column.font or "body"
    if cell._cellFont ~= nil and cell._cellFont ~= font then
        cell._cellFont = font
        UI.Theme.applyFont(cell, font)
    end
    -- A figure cell keeps its colour itself, so the muted glyph it may be showing
    -- stays in its own ink.
    if type(cell.SetInk) == "function" then
        cell:SetInk(column.color or "text.hi")
        return
    end
    local r, g, b, a = themeColor(column.color or "text.hi")
    if r ~= nil then call(cell, "SetTextColor", r, g, b, a) end
end

-- The empty display string, as a hoisted resolver rather than a value: a closure per
-- cleared cell would be an allocation on the blank path, and the blank path runs over
-- a whole window.
local BLANK_TEXT = function() return "" end

-- CLEARED THROUGH THE WIDGET'S OWN SETTER THAT CANNOT LATCH STALE. A provider binds a
-- cached string with the region's raw SetText (section 9.3), bypassing the widget's latch,
-- so a clear through `SetUntrusted("")` or `SetNumber(nil)` could see "no change" and
-- leave the provider's text under an unreached row. The text-bearing clear goes through
-- `SetResolver`, which re-resolves unconditionally; `blankRow`'s `_blank` latch keeps it
-- from costing twice.
local function clearCell(kind, cell)
    if cell == nil then return end
    if kind == "item" then
        cell:SetItem(nil)
    elseif kind == "badge" then
        cell:SetState("muted")
    elseif type(cell.ClearCell) == "function" then
        cell:ClearCell()
    elseif type(cell.SetResolver) == "function" then
        cell:SetResolver(BLANK_TEXT)
    end
end

-- ── Cut-short text on the row's hover ───────────────────────────────────────
--
-- A TRUNCATED text cell keeps its whole string on the region (GetText answers what was
-- set), so a row with no item can show the rest. Only shown text-bearing cells are read.
-- A variant's item cell answers for itself (`ItemCell:CutName`): its whole name where it
-- draws less than all of it, never its head joined to what it drew of the tail.
local function cutText(region)
    if type(region) ~= "table" or type(region.IsTruncated) ~= "function" then return nil end
    if type(region.IsShown) == "function" then
        local ok, visible = pcall(region.IsShown, region)
        if ok and not visible then return nil end
    end
    local ok, truncated = pcall(region.IsTruncated, region)
    if not (ok and truncated) then return nil end
    local read, text = pcall(region.GetText, region)
    if not (read and type(text) == "string" and text ~= "") then return nil end
    return text
end

-- An item cell's cut words: a variant's from the cell itself, any other name's from its
-- text region.
local function cutItemText(cell)
    if cell._boundTail ~= nil and type(cell.CutName) == "function" then
        local ok, name = pcall(cell.CutName, cell)
        return ok and name or nil
    end
    return cutText(cell.text)
end

-- One line of ours on the shared tooltip, by role, through the kit's one writer
-- (UI.TooltipLine: the client's white title, gold line, a pair's label and figure, a
-- note); plain where a build has no kit.
local function tipLine(tip, role, text, figure, indent)
    if type(UI.TooltipLine) == "function" then
        return UI.TooltipLine(tip, role, text, figure, indent)
    end
    if type(text) ~= "string" or text == "" then return false end
    return (pcall(tip.AddLine, tip, (indent and "  " or "") .. text))
end

-- The row takes the tooltip, its head (the tooltip's title) first.
local function openCutText(row, tip, head)
    pcall(tip.SetOwner, tip, row, "ANCHOR_RIGHT")
    if head ~= nil then tipLine(tip, "title", head) end
    return true
end

-- `head` (the provider's `hoverHead`, or nil) leads the first line written, and a column
-- in `headKeys` is not said again: the head carries its whole words. A head-key column
-- that was cut opens the tooltip with the head alone.
local function showCutText(list, row, tip, head, headKeys)
    local columns, cells = list._columns, row.cells
    if columns == nil or cells == nil or type(tip.AddLine) ~= "function" then return false end
    local shown, headCut = false, false
    for i = 1, #columns do
        local column = columns[i]
        local cell = column.shown ~= false and cells[column.key] or nil
        local region = nil
        if cell ~= nil and column.cell == "item" then
            region = cell.text
        elseif cell ~= nil and column.cell == "text" then
            region = cell
        elseif cell ~= nil and (column.cell == "badge" or column.cell == "glyph") then
            -- A status word its badge cut at the cell's edge (UI.Badge bounds it).
            region = cell.text
        end
        local text
        if cell ~= nil and column.cell == "item" then
            text = cutItemText(cell)
        elseif cell ~= nil and column.cell == "glyph" and type(cell.WasCut) == "function" and cell:WasCut() then
            text = cell:WholeText()
        else
            text = cutText(region)
        end
        if text ~= nil and head ~= nil and headKeys ~= nil and headKeys[column.key] then
            headCut = true
        elseif text ~= nil then
            -- The words the row cut short: the title where no head opened the tooltip,
            -- else a line under it.
            local first = not shown and head == nil
            if not shown then shown = openCutText(row, tip, head) end
            tipLine(tip, first and "title" or "line", text)
        end
    end
    if headCut and not shown then shown = openCutText(row, tip, head) end
    if shown and type(tip.Show) == "function" then pcall(tip.Show, tip) end
    return shown
end

-- Under an item's own tooltip, the words the row's columns cut short, one line each and
-- each once: an item cell's only where they are not the item's own name, which titles the
-- tooltip already (a recipe's name drawn on the item it makes). Answers whether any was
-- written.
local function addCutText(list, row, tip)
    local columns, cells = list._columns, row.cells
    if columns == nil or cells == nil or type(tip.AddLine) ~= "function" then return false end
    local wrote, said = false, list._cutSaid
    if said == nil then
        said = {}
        list._cutSaid = said
    end
    for i = 1, #columns do
        local column = columns[i]
        local cell = column.shown ~= false and cells[column.key] or nil
        local region = nil
        if cell ~= nil and column.cell == "text" then
            region = cell
        elseif cell ~= nil and (column.cell == "badge" or column.cell == "item"
            or column.cell == "glyph") then
            region = cell.text
        end
        local text
        if cell ~= nil and column.cell == "item" then
            text = cutItemText(cell)
        elseif cell ~= nil and column.cell == "glyph" and type(cell.WasCut) == "function" and cell:WasCut() then
            text = cell:WholeText()
        else
            text = cutText(region)
        end
        -- A variant's whole name, head and tail, is the name its link titles the tooltip with.
        if text ~= nil and column.cell == "item" and (cell._boundTail ~= nil
            and text == cell._boundName
            or type(UI.ItemName) == "function" and text == UI.ItemName(cell._itemId)) then
            text = nil
        end
        if text ~= nil and not said[text] then
            said[text] = true
            wrote = tipLine(tip, "line", text) or wrote
        end
    end
    for text in pairs(said) do said[text] = nil end
    if wrote and type(tip.Show) == "function" then pcall(tip.Show, tip) end
    return wrote
end

-- ── The provider's own lines on the row's hover ─────────────────────────────
--
-- A row has more to say than its columns hold (a refunded deposit, a column dropped at
-- this width). A provider answering `hoverLines` is asked when the pointer comes to a row:
--
--   function provider:hoverLines(id, index, write)
--       write:Head(text)             the head of the lines, the tooltip's white title
--       write:Pair(label, figure)    a label (text.mid) and its figure (white),
--                                    the figure at the tooltip's right edge
--       write:Text(text)             a sentence, in the tooltip's gold line, wrapped
--       write:Age(text)              a note on the pair above it: text.low,
--                                    indented one step
--   end
--
-- An item-less row's provider may also answer `hoverHead(id, index)`: one title line
-- that leads every hover the row shows, so every row's tooltip is titled
-- the same way. The columns named in `provider.hoverHeadKeys` are not repeated as
-- cut-short text, and one of them cut short shows the head alone. A row with nothing
-- else to say shows no tooltip.
--
-- The item tooltip's own registers (Tooltip.lua), after the item's tooltip where the row
-- has an item, else after the cut-short text. The strings are the PROVIDER's, written as
-- given (off-disk ones through its sanitizer first); the list reads no price, and `write`
-- is one table per list.

-- The tooltip takes the row as its owner the first time a line is written to one the row
-- has not opened yet, and the row's head (`_head`, still unwritten) goes first.
local function hoverOpen(write)
    if not write._opened then
        write._opened = true
        pcall(write._tip.SetOwner, write._tip, write._row, "ANCHOR_RIGHT")
    end
    local head = write._head
    if head ~= nil then
        write._head = nil
        tipLine(write._tip, "title", head)
    end
    write._wrote = true
end

local hoverWriter = {}
hoverWriter.__index = hoverWriter

function hoverWriter:Head(text)
    if type(text) ~= "string" or text == "" or self._tip == nil then return false end
    hoverOpen(self)
    return tipLine(self._tip, "title", text)
end

function hoverWriter:Pair(labelText, figure)
    if type(labelText) ~= "string" or labelText == "" or self._tip == nil then return false end
    hoverOpen(self)
    return tipLine(self._tip, "pair", labelText, figure)
end

function hoverWriter:Text(text)
    if type(text) ~= "string" or text == "" or self._tip == nil then return false end
    hoverOpen(self)
    return tipLine(self._tip, "line", text)
end

function hoverWriter:Age(text)
    if type(text) ~= "string" or text == "" or self._tip == nil then return false end
    hoverOpen(self)
    return tipLine(self._tip, "note", text, nil, true)
end

-- Ask the row's provider for its lines. `opened` says the tooltip is already the
-- row's (its item's tooltip, or its cut-short text); `head` is a head not written yet,
-- which leads the provider's first line. Answers whether any line was written.
local function showHoverLines(list, row, tip, opened, head)
    local provider = list._provider
    if provider == nil or type(provider.hoverLines) ~= "function" then return false end
    if row._id == nil or type(tip.AddLine) ~= "function" then return false end
    local write = list._hoverWrite
    if write == nil then
        write = setmetatable({}, hoverWriter)
        list._hoverWrite = write
    end
    write._tip, write._row, write._head = tip, row, head
    write._opened, write._wrote = opened and true or false, false
    pcall(provider.hoverLines, provider, row._id, row._index, write)
    local wrote = write._wrote
    write._tip, write._row, write._head = nil, nil, nil
    if wrote and type(tip.Show) == "function" then pcall(tip.Show, tip) end
    return wrote
end

-- The provider's head for an item-less row (`hoverHead`), or nil.
local function rowHead(list, row)
    local provider = list._provider
    if provider == nil or type(provider.hoverHead) ~= "function" or row._id == nil then
        return nil
    end
    local ok, text = pcall(provider.hoverHead, provider, row._id, row._index)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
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
-- low-toned cells to `text.mid` and puts them back when it rests. Latched per row. A
-- cell that draws a low ink of its own (an item cell's "Item N", a figure cell's muted
-- glyph) is told through its SetRaised and picks its ink itself; a text cell opts in by
-- its column declaring `color = "text.low"`.
local function paintLowCells(list, row)
    local raised = (row._hovered or row._selectedPaint) and true or false
    if row._lowRaised == raised then return end
    row._lowRaised = raised
    -- The subline is low-toned too (ensureSubline builds it so), and carries a row's
    -- source and age.
    if row.subline ~= nil then
        local r, g, b, a = themeColor(raised and "text.mid" or row._sublineRest or "text.low")
        if r ~= nil then call(row.subline, "SetTextColor", r, g, b, a) end
    end
    local columns = list._columns
    if columns == nil then return end
    for i = 1, #columns do
        local column = columns[i]
        local cell = row.cells[column.key]
        if cell ~= nil and type(cell.SetRaised) == "function" then
            cell:SetRaised(raised)
        elseif cell ~= nil and column.color == "text.low" then
            local r, g, b, a = themeColor(raised and "text.mid" or "text.low")
            if r ~= nil then call(cell, "SetTextColor", r, g, b, a) end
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
    local odd = index ~= nil and index % 2 == (row._stripeParity or 0)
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
-- hovered row says its hover again from what it shows now (the item now under the
-- pointer, or the same item's new figures and ages), and a row that empties under it
-- takes its tooltip away. Nothing is built: both scripts are the list's hoisted ones.
-- Answers whether the row was hovered.
local function rehover(list, row)
    if not row._hovered or list._resaying then return false end
    -- A menu or another control can take the shared tooltip between two paints.
    local tip = _G.GameTooltip
    if row._visible ~= false and type(tip) == "table" and type(tip.IsShown) == "function"
        and type(tip.GetOwner) == "function" then
        local ok, shown = pcall(tip.IsShown, tip)
        if ok and BBB.PlainValue(shown) then
            local read, owner = pcall(tip.GetOwner, tip)
            if not read or BBB.PlainValue(owner) ~= row then return true end
        end
    end
    -- Latched, so a provider that refreshes its own list from inside its hover cannot
    -- say it again within it.
    list._resaying = true
    pcall(list._onRowLeave, row)
    if row._visible ~= false then pcall(list._onRowEnter, row) end
    list._resaying = false
    return true
end

-- THE MODERN ENGINE REBUILDS A HOVERED ITEM'S TOOLTIP. When the item's data lands
-- (TOOLTIP_DATA_UPDATE) the client clears the tooltip and processes its info again, and
-- the lines a provider added after the row's SetHyperlink are not part of that info. One
-- Item post-call, registered at the first item hover where the client dispatches them,
-- writes them again for the hovered row that owns the tooltip; the row's own SetX runs
-- the post-calls too and writes its lines itself after, so the call stands aside then.
local rowTooltip = { armed = false }

-- The owner is read raw: any frame may own the shared tooltip.
function rowTooltip.onItem(tip, data)
    if type(tip) ~= "table" or tip ~= _G.GameTooltip or type(tip.GetOwner) ~= "function" then
        return
    end
    local ok, row = pcall(tip.GetOwner, tip)
    if ok then row = BBB.PlainValue(row) end
    if not ok or type(row) ~= "table" or rawget(row, "_settingTip")
        or not rawget(row, "_hovered") or not rawget(row, "_tooltipShown") then
        return
    end
    local list, cell = rawget(row, "_list"), rawget(row, "_itemCell")
    if type(list) ~= "table" or list._provider == nil then return end
    local shown = rawget(row, "_hoverItemId")
    if shown == nil then
        if type(cell) ~= "table" then return end
        shown = cell._itemId
    end
    -- An item the client will not name is not known to be the row's: nothing is added.
    data = BBB.PlainValue(data)
    local id = nil
    if type(data) == "table" then
        local held = data.id
        id = BBB.PlainValue(held)
        if held ~= nil and id == nil then return end
    end
    if row._id == nil or (id ~= nil and id ~= shown) then return end
    showHoverLines(list, row, tip, true)
    addCutText(list, row, tip)
end

-- The item a row is about where it draws no item cell (a task's title names it): the
-- provider's `hoverItem(id, index)`, an item id, a link or an item string, read per hover.
function rowTooltip.providerItem(list, row)
    local provider = list._provider
    if provider == nil or type(provider.hoverItem) ~= "function" or row._id == nil then
        return nil
    end
    local ok, item = pcall(provider.hoverItem, provider, row._id, row._index)
    if not ok then return nil end
    local id = tonumber(item)
    if id ~= nil then return id, nil end
    if type(item) == "string" then
        id = tonumber(item:match("item:(%d+)"))
        if id ~= nil then return id, item end
    end
    return nil
end

-- A client answer, or nil where the client hands it back as a secret.
function rowTooltip.plain(value) return BBB.PlainValue(value) end

-- A bare list's rows are listed, weakly, where Tooltip.lua reads the tooltip's owner.
function rowTooltip.bare(row)
    local owners = BBB.TooltipBareOwners
    if owners == nil then
        owners = setmetatable({}, { __mode = "k" })
        BBB.TooltipBareOwners = owners
    end
    owners[row] = true
end

-- The whole link of the item a row's provider names, for the chat box and the dressing
-- room, where the client answers one.
function rowTooltip.providerLink(list, row)
    local id, link = rowTooltip.providerItem(list, row)
    if id == nil then return nil end
    return rowTooltip.whole(link or id)
end

-- A version's item string as the whole link the client's router takes (UI/Widgets.lua).
function rowTooltip.whole(item)
    if type(UI.WholeItemLink) == "function" then return UI.WholeItemLink(item) end
    if type(item) == "string" and item:find("|H", 1, true) then return item end
    return nil
end

function rowTooltip.arm()
    if rowTooltip.armed or not BBB.HAS_MODERN_TOOLTIP then return end
    rowTooltip.armed = true
    local processor = _G.TooltipDataProcessor
    local types = type(_G.Enum) == "table" and _G.Enum.TooltipDataType or nil
    if type(processor) ~= "table" or type(processor.AddTooltipPostCall) ~= "function"
        or type(types) ~= "table" or types.Item == nil then
        return
    end
    pcall(processor.AddTooltipPostCall, types.Item, rowTooltip.onItem)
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

-- A row with NO data under it (past the end, or every row of an empty list): cleared and
-- hidden, unlike a blank row a budgeted turn has not reached. Cleared as well as hidden
-- (a hidden region keeps its text, and fences walk the tree). LATCHED.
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

-- A DROPPED COLUMN'S CELL STAYS DOWN: a text cell's SetUntrusted SHOWS its region, so a
-- bind writing a dropped column's cell would stand it back up past the row's edge. The
-- provider still writes it (a returning column shows its text); this hides it again.
-- Runs inside every bind, only while a column is dropped, building nothing.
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

local SELECT_MARK_PIXELS = 3

-- THE ROW GROUNDS STAND IN FROM THE WELL'S SIDES by its corner, so no square ground
-- crosses a rounded corner at the well's foot: the band between the corners is inside
-- the rounded shape at every height. One pixel on the flat arm, inside its edge; none
-- where the caller framed the list itself. The cells keep the columns' grid.
local function groundInset(list)
    local well = list.well
    if well == nil then return 0 end
    if not well.flat then
        local fill = type(well.parts) == "table" and well.parts.fill or nil
        local corner = fill ~= nil and tonumber(fill.corner) or nil
        if corner ~= nil and corner > 0 then return corner end
    end
    return themePx(list, 1, 1)
end

-- Every ground at the inset, re-placed whenever the pixel grid or the well's corner
-- moves; the selection mark stands just outside the grounds' leading edge, in the margin
-- the inset leaves, so the words keep their room after it. Latched per row.
local function placeGrounds(list, row)
    local inset = list._groundInset or 0
    if row._groundInset == inset then return end
    row._groundInset = inset
    local grounds = row._grounds
    for i = 1, #grounds do
        local texture = grounds[i]
        call(texture, "ClearAllPoints")
        call(texture, "SetPoint", "TOPLEFT", row, "TOPLEFT", inset, 0)
        call(texture, "SetPoint", "BOTTOMRIGHT", row, "BOTTOMRIGHT", -inset, 0)
    end
    local mark = row.selectMark
    if mark ~= nil then
        local x = inset - themePx(list, SELECT_MARK_PIXELS, SELECT_MARK_PIXELS)
        if x < 0 then x = inset end
        call(mark, "ClearAllPoints")
        call(mark, "SetPoint", "TOPLEFT", row, "TOPLEFT", x, 0)
        call(mark, "SetPoint", "BOTTOMLEFT", row, "BOTTOMLEFT", x, 0)
    end
end

-- THE SPARE ROOM: the well's floor past the last row is a surface, never rows that are
-- not there. A stripe is a row's own, so none stands where no row does; the room wears
-- the well's own grain, which the rows' floor leaves off under their words, and the
-- shade the rows over it throw on it. One frame at the list's own level, under every
-- child, with two regions, made with the list and only placed, shown or hidden after; it
-- takes no mouse. With no row at all it is the whole well, under the state.
local wellRoom = {}

function wellRoom.build(list)
    local well = list.well
    if well == nil or well.flat or type(UI.Frame) ~= "function" then return end
    local ok, level = pcall(list.GetFrameLevel, list)
    local frame = UI.Frame(list, { level = ok and type(level) == "number" and level or nil })
    if frame == nil then return end
    call(frame, "Hide")
    frame._roomShown = false
    local recipe = themeMaterial("well")
    frame.grain = build("grain", frame, { token = recipe and recipe.grain or "grain.well" })
    frame.shade = build("shade", frame, { token = recipe and recipe.shade or "shade",
        height = recipe and recipe.shadeDepth })
    list.room = frame
end

-- The room `top` units under the list's top, in from the well's corner on each side and
-- at its foot, as the row grounds are; with no `top`, where it last stood, after the
-- corner moved. Latched.
function wellRoom.place(list, top)
    local frame = list.room
    if frame == nil then return end
    top = top or frame._top
    local inset = list._groundInset or 0
    if top == nil or (frame._top == top and frame._inset == inset) then return end
    frame._top, frame._inset = top, inset
    call(frame, "ClearAllPoints")
    call(frame, "SetPoint", "TOPLEFT", list, "TOPLEFT", inset, -top)
    call(frame, "SetPoint", "BOTTOMRIGHT", list, "BOTTOMRIGHT", -inset, inset)
end

-- The room under the data, from slot `from` to the well's foot: none under a full window
-- of rows; the whole well where `from` is nil (no row stands). Latched.
function wellRoom.show(list, from)
    local frame = list.room
    if frame == nil then return end
    local top = nil
    if from == nil then
        top = list._headerRowShown == false and 0 or (list._headerHeight or 0)
    elseif from <= (list._visible or 0) then
        top = (list._headerHeight or 0) + (from - 1) * (list._rowHeight or 20)
    end
    wellRoom.place(list, top)
    local shown = top ~= nil
    if frame._roomShown ~= shown then
        frame._roomShown = shown
        call(frame, shown and "Show" or "Hide")
    end
end

-- The inset read again (a scale step, a resize the corner is clamped by) and every pooled
-- row re-placed where it moved.
local function settleGroundInset(list)
    local inset = groundInset(list)
    if list._groundInset == inset then return false end
    list._groundInset = inset
    for slot = 1, #list._rows do placeGrounds(list, list._rows[slot]) end
    wellRoom.place(list)
    return true
end

-- A row runs the body's whole width while the scrollbar is not needed, and stops at the
-- bar's band (`_rowInset`) while it is. The COLUMNS never move (their layout always
-- reserves the band); only the grounds reach across it.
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

-- Place a row's cells at the columns' laid-out x and width, hiding dropped ones. LATCHED
-- per cell. The subline's region is built the first time a row needs one (a geometry
-- change, never a scroll).
--
-- THE SUBLINE BELONGS TO ITS OWN ROW'S NAME: its top hangs `xs` under the first cell's
-- text (an item cell's name, else the cell itself) and it runs to the row's right gutter
-- and down to the row's foot, its words at the top of that box. With the cells in the
-- row's top band (positionCells), the wider gap is the one under the line, to the next
-- row, so a line is never read as the row below's. Latched on what it hangs from.
local function positionSubline(list, row)
    local line = row.subline
    if line == nil then return end
    local columns = list._columns
    local first = columns and columns[1] or nil
    local cell = first and row.cells[first.key] or nil
    local name = cell ~= nil and (cell.text or cell) or nil
    local gap = themeSpace("xs", 2)
    if line._sublineOn == (name or row) and line._sublineGap == gap then return end
    line._sublineOn, line._sublineGap = name or row, gap
    call(line, "ClearAllPoints")
    if name ~= nil then
        call(line, "SetPoint", "TOPLEFT", name, "BOTTOMLEFT", 0, -gap)
    else
        call(line, "SetPoint", "TOPLEFT", row, "LEFT", UI.LIST_LEFT_GUTTER, -gap)
    end
    call(line, "SetPoint", "BOTTOMRIGHT", row, "BOTTOMRIGHT", -(UI.LIST_RIGHT_GUTTER or 8), 0)
    call(line, "SetJustifyV", "TOP")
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
        -- Handed out under the row's current paint: the latch may already be raised.
        if row.subline ~= nil then
            local r, g, b, a = themeColor(row._lowRaised and "text.mid"
                or row._sublineRest or "text.low")
            if r ~= nil then call(row.subline, "SetTextColor", r, g, b, a) end
        end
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
                if column.cell == "item" and type(cell.SetIconHeld) == "function" then
                    cell:SetIconHeld(column.bare == true)
                end
                if column.cell == "moneyMark" and type(cell.SetGoldAt) == "function" then
                    cell:SetGoldAt(column.goldAt)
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
    row._grounds = {}
    row._blank = true
    row._visible = true
    row._list = list

    -- FOUR GROUNDS, BY DRAW LAYER, each painted once here and only ever shown or
    -- hidden after: the resting row (BACKGROUND), the zebra band over it (BORDER), and
    -- two washes of added light, the hover (ARTWORK) and the selection over it (a gold
    -- one fading from the leading edge), so a selected row still reads selected under
    -- the pointer. Light is added, so the hover lifts a selected row the way it lifts
    -- any other. Cell text is OVERLAY and draws over all four.
    local grounds = row._grounds
    if list._zebra then
        -- A list on its own floor (the well, whose ground is the odd row's) draws the
        -- stripe alone, on the rows that had the bg.row ground.
        if not list._floored then
            row.ground = createTexture(row, "BACKGROUND")
            if row.ground ~= nil then
                paintTexture(row.ground, "bg.row")
                grounds[#grounds + 1] = row.ground
            end
        end
        row.stripe = createTexture(row, list._floored and "BACKGROUND" or "BORDER")
        if row.stripe ~= nil then
            paintTexture(row.stripe, list._floored and "bg.row" or "bg.rowAlt")
            row._stripeParity = list._floored and 1 or 0
            call(row.stripe, "Hide")
            row._stripeShown = false
            grounds[#grounds + 1] = row.stripe
        end
    end
    if list._hover then
        row.hoverWash = build("wash", row, { token = "wash.row", layer = "ARTWORK", shown = false })
        row.hover = regionOf(row.hoverWash)
        if row.hover == nil then
            row.hover = createTexture(row, "ARTWORK")
            if row.hover ~= nil then paintTexture(row.hover, "bg.hover") end
        end
        if row.hover ~= nil then
            call(row.hover, "Hide")
            grounds[#grounds + 1] = row.hover
        end
    end
    row.selectionWash = build("wash", row, { token = "wash.row.select", fade = true,
        layer = "ARTWORK", sublevel = 1, shown = false })
    row.selection = regionOf(row.selectionWash)
    if row.selection == nil then
        row.selection = createTexture(row, "ARTWORK")
        if row.selection ~= nil then
            call(row.selection, "SetDrawLayer", "ARTWORK", 1)
            paintTexture(row.selection, "bg.active")
        end
    end
    if row.selection ~= nil then
        call(row.selection, "Hide")
        grounds[#grounds + 1] = row.selection
    end
    -- THE SELECTION MARK: the accent bar at the ground's leading edge (as a dropdown's
    -- current row and the selected nav row wear), in the left gutter clear of every cell;
    -- SELECT_MARK_PIXELS physical pixels wide.
    row.selectMark = themeHairline(row, { layer = "ARTWORK", sublevel = 2,
        token = "select.mark", pixels = SELECT_MARK_PIXELS, axis = "w" })
    if row.selectMark == nil then
        row.selectMark = createTexture(row, "ARTWORK")
        if row.selectMark ~= nil then
            call(row.selectMark, "SetDrawLayer", "ARTWORK", 2)
            call(row.selectMark, "SetWidth", themeMark(2))
            paintTexture(row.selectMark, "select.mark")
        end
    end
    if row.selectMark ~= nil then call(row.selectMark, "Hide") end
    placeGrounds(list, row)

    function row:Index() return self._index end
    function row:Id() return self._id end
    function row:IsBlank() return self._blank == true end
    -- The subline's ink while the row rests (`text.low` unless its binder says
    -- otherwise); a raised row lifts it to `text.mid` either way.
    function row:SetSublineInk(token)
        token = token == "text.mid" and "text.mid" or nil
        if self._sublineRest == token then return end
        self._sublineRest = token
        if self.subline ~= nil and not self._lowRaised then
            local r, g, b, a = themeColor(token or "text.low")
            if r ~= nil then call(self.subline, "SetTextColor", r, g, b, a) end
        end
    end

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

-- The row's own state cell, carried only by a slot past the visible rows, the one place
-- a budgeted turn can leave a row blank (the visible ones are always bound). It is a BADGE
-- rather than a bare font string because the muted glyph is the theme's, and the badge is
-- the one widget that renders a state's glyph without this file naming a character. Made
-- on a geometry change, never a scroll.
local function ensureBlankMark(row)
    if row.blankMark ~= nil or row._blankMarkTried then return end
    row._blankMarkTried = true
    row.blankMark = UI.Badge(row, { width = 14, state = "muted" })
    if row.blankMark == nil then return end
    call(row.blankMark, "ClearAllPoints")
    call(row.blankMark, "SetPoint", "LEFT", row, "LEFT", 0, 0)
    call(row.blankMark, row._blank and row._visible ~= false and "Show" or "Hide")
end

-- The row pitch on the list's pixel grid, so every zebra band is the same whole number of
-- pixels. Rounded DOWN: the surfaces size a body as N rows of the theme's pitch, and a
-- pitch rounded up would hold one row fewer there. The icon and the subline keep the
-- unsnapped row.
local function rowPitch(list)
    local base = themeRow(list._density, 20)
    return base, themeSnapDown(list, base + (list._subline and UI.LIST_SUBLINE_HEIGHT or 0))
end

local function resizePool(list)
    local base, rowHeight = rowPitch(list)
    list._baseRowHeight = base
    list._rowHeight = rowHeight
    local body = list.body
    local height = list._bodyHeight or 0
    -- A hair of tolerance: N snapped pitches summed and divided back land just under N.
    local visible = floor(height / rowHeight + 1e-6)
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
    -- shrank again keeps the rows it built and simply stops using them. A spare still
    -- takes the new pitch, as every other re-place in this file moves every pooled row.
    list._pool = 0
    for slot = 1, wanted do
        if list._rows[slot] == nil then break end
        list._pool = slot
        if slot > visible then ensureBlankMark(list._rows[slot]) end
    end
    for slot = list._pool + 1, #list._rows do
        local spare = list._rows[slot]
        positionRow(list, spare, slot)
        hideRow(spare)
    end
    -- THE CLIP AGREES WITH THE PITCH: the body (which clips) holds whole rows only, so at
    -- rest no row is cut mid-glyph at the list's foot; what is left under the last whole
    -- row is the well's own floor. The pool's spare row lies wholly under the clip until
    -- a pixel offset brings it up. A body shorter than one row keeps its height.
    local clip = visible > 0 and visible * rowHeight or height
    list._clipHeight = clip
    call(body, "SetHeight", clip)
    if list.scrollBar ~= nil then list.scrollBar:SetTrackHeight(clip) end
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

-- THE STATE STANDS IN FOR THE TABLE: while it shows, the column heads step aside and the
-- view is CENTRED across the card near its top (placeStateView), clear of the header bar
-- where the bar carries the list's search box (which must stay reachable).
local function headerKept(list)
    return list.search ~= nil and list._searchInHeader == true
        and list._filterable ~= false
end

-- The column heads and the band under them shown or hidden. A bar kept for its search
-- box keeps the box on the bare well, never an empty band. Latched, so a refresh that
-- keeps the state touches nothing.
local function showHeaderRow(list, shown)
    local keepBar = headerKept(list)
    if list._headerRowShown == shown and list._headerBarKept == keepBar then return end
    list._headerRowShown, list._headerBarKept = shown, keepBar
    if list.header ~= nil then
        call(list.header, (shown or keepBar) and "Show" or "Hide")
    end
    local band, lip = list.headerBand, list.headerLip
    if band ~= nil then band:SetShown(shown) end
    if lip ~= nil then lip:SetShown(shown) end
    if band == nil and list.headerGround ~= nil then
        call(list.headerGround, shown and "Show" or "Hide")
    end
    for i = 1, #list._headers do
        local header = list._headers[i]
        if shown and header._columnShown ~= false and header._column ~= nil then
            call(header, "Show")
        elseif not shown then
            call(header, "Hide")
        end
        local sep = header.separator
        if sep ~= nil then
            call(sep, (shown and header._sepWanted and header._columnShown == true)
                and "Show" or "Hide")
        end
    end
end

-- A list its stack fits (UI.Stack `fit`) tells the stack when what it needs moved; the
-- stack compares and reflows at most once a frame. A hidden list takes no room there, so
-- its stack never records its need and each telling would arm a reflow that moves
-- nothing: it keeps what it has to say until it is shown (the OnShow hook in UI.List).
local function tellStack(list)
    local owner = list._stackOwner
    if owner == nil or not list._stackFit or type(owner.NeedChanged) ~= "function" then
        return
    end
    if type(list.IsShown) == "function" then
        local ok, shown = pcall(list.IsShown, list)
        if ok and not shown then
            list._stackUntold = true
            return
        end
    end
    list._stackUntold = nil
    owner:NeedChanged(list)
end

-- A centred state's first line sits this far under the well's top; NeedHeight asks as
-- much again under its last, so a stack that fits the list to it holds a short well
-- round the sentence.
UI.LIST_STATE_MARGIN = 48

-- Where the state stands, on the well that fills the list's frame. A centred one is sized
-- to what it says and placed UI.LIST_STATE_MARGIN down; in a well too short for both
-- margins it fills the well and centres itself there. A top-placed one stays at the top
-- (or under the kept bar). A list built with `stateFill` has the view fill the well, its
-- block about two fifths down: a surface whose rows and their panel share one room.
-- Pinned on BOTH sides: a view anchored at one corner has no width, and its wrapping
-- sentences would have nothing to wrap against. Latched.
local function placeStateView(list)
    local view = list.stateView
    if view == nil or list._stateVariant == nil then return end
    -- The view's own inset is this step too (UI.StateView's default).
    local pad = themeSpace("md", 8)
    local floorTop = (headerKept(list) and list._headerHeight or 0) + pad
    local content = 0
    if type(view.ContentHeight) == "function" then
        local ok, h = pcall(view.ContentHeight, view)
        if ok and type(h) == "number" and h > 0 then content = h end
    end
    local margin = UI.LIST_STATE_MARGIN - pad
    -- A view that cannot say its height (a loading view with its bar) fills the card
    -- and centres itself, as it always did: a card sized round an unknown is a void
    -- with the sentence adrift below it.
    local fixed = not list._stateFill and list._statePlacement ~= "top" and content > 0
        and margin >= floorTop
        and content + 2 * margin <= list._headerHeight + list._bodyHeight
    local top = fixed and margin or floorTop
    if list._stateTop ~= top or list._stateFixed ~= fixed then
        list._stateTop, list._stateFixed = top, fixed
        list._stateHeight = nil
        call(view, "ClearAllPoints")
        call(view, "SetPoint", "TOPLEFT", list, "TOPLEFT", pad, -top)
        if fixed then
            call(view, "SetPoint", "TOPRIGHT", list, "TOPRIGHT", -pad, -top)
        else
            -- The list's own foot: the body ends at its last whole row.
            call(view, "SetPoint", "BOTTOMRIGHT", list, "BOTTOMRIGHT", -pad, pad)
        end
    end
    if fixed and content > 0 and list._stateHeight ~= content then
        list._stateHeight = content
        call(view, "SetHeight", content)
    end
    tellStack(list)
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

-- The no-match model, ONE per list; the Clear search press only where the list owns the
-- box the query was typed in.
local function noMatchModelFor(list)
    local model = {
        titleResolver = UI.ListNoMatchTitle,
        becauseResolver = UI.ListNoMatchText,
        nextResolver = UI.ListNoMatchNext,
    }
    list._noMatchAction = {
        captionResolver = UI.ListClearSearchCaption,
        onClick = function() list:ClearSearch() end,
    }
    return model
end

local function filtering(list)
    local text = list._filter
    return type(text) == "string" and text ~= "" and list._filterable ~= false
end

local function showState(list, variant, model)
    if list.stateView == nil then
        local view = UI.StateView(list, { placement = list._statePlacement or "center" })
        if view == nil then return false end
        list.stateView = view
        -- The view re-measures itself without the list (a wait that timed out grows a
        -- press, a scale step folds its sentences anew), so its own layout re-places it
        -- and the card that ends under it.
        local layout = view.Layout
        if type(layout) == "function" then
            view.Layout = function(self, ...)
                local height = layout(self, ...)
                placeStateView(list)
                return height
            end
        end
    end
    showHeaderRow(list, false)
    list._stateVariant = variant
    placeStateView(list)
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
    local own = list._hostState
    if own ~= nil then return showState(list, own.variant, own.model) end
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

-- THE SORT MARK is the atlas's sortUp / sortDown glyph in the accent, shown on the sorted
-- column alone, whose caption lifts to text.hi from the others' text.mid. A build
-- without the atlas draws Blizzard's own arrow instead: Blizzard_AuctionUITemplates.xml's
-- 9 x 8 at TexCoords (0, 0.5625, 0, 1), its vertical pair flipped for a reversed sort
-- (SortButton_UpdateArrow). Either way the caption leaves it the client arrow's room.
local SORT_ARROW = "Interface\\Buttons\\UI-SortArrow"
local SORT_ARROW_WIDTH, SORT_ARROW_HEIGHT = 9, 8
local SORT_ARROW_RIGHT = 0.5625
-- The two sort glyphs are drawn in the middle half of their cell
-- (scripts/make-glyph-atlas.mjs), so the mark samples that half and is the ink's size.
local SORT_GLYPH_SIZE = 8
local SORT_GLYPH_MARGIN = 0.25

-- Defined with the caption's placement below; paintHeader re-bounds the caption
-- whenever its arrow comes or goes.
local boundCaption
-- The columns the player hides (Retail and WoW Forever), defined with the layout below.
local away = {}

-- The middle of one atlas cell, as SetTexCoord's four numbers; nil for a malformed one.
local function glyphCrop(glyph)
    local l, r, t, b = glyph.left, glyph.right, glyph.top, glyph.bottom
    if type(l) ~= "number" or type(r) ~= "number" or type(t) ~= "number"
        or type(b) ~= "number" then
        return nil
    end
    local w, h = (r - l) * SORT_GLYPH_MARGIN, (b - t) * SORT_GLYPH_MARGIN
    return { l + w, r - w, t + h, b - h }
end

-- The glyph's size on the header's pixel grid, and the sheet for the pixels its whole
-- cell spans (twice the mark's): at its build and on a scale broadcast. Answers whether
-- the glyph's file is on the mark.
local function sizeSortMark(header)
    local mark = header.sortMark
    if mark == nil or header._sortGlyphs == nil then return false end
    local size = themeSnap(header, SORT_GLYPH_SIZE)
    if header._sortGlyphSize ~= size then
        header._sortGlyphSize = size
        call(mark, "SetWidth", size)
        call(mark, "SetHeight", size)
    end
    local theme = themeTable()
    local pixels = theme ~= nil and type(theme.glyphPixels) == "function"
        and theme.glyphPixels(header, size / (1 - 2 * SORT_GLYPH_MARGIN)) or nil
    local up = themeGlyph("sortUp", pixels)
    if up == nil then return header._sortGlyphFile ~= nil end
    if header._sortGlyphFile ~= up.path then
        local ok, accepted
        if theme ~= nil and type(theme.loadGlyph) == "function" then
            ok, accepted = pcall(theme.loadGlyph, mark, up.path)
        else
            ok, accepted = pcall(mark.SetTexture, mark, up.path)
        end
        if ok and accepted ~= false then header._sortGlyphFile = up.path end
    end
    return header._sortGlyphFile ~= nil
end

-- Once per header, when its mark is made: the glyph pair where the atlas answers and
-- the texture takes its file, else the client arrow.
local function dressSortMark(header)
    local mark = header.sortMark
    local up, down = themeGlyph("sortUp"), themeGlyph("sortDown")
    local asc = up ~= nil and glyphCrop(up) or nil
    local desc = down ~= nil and glyphCrop(down) or nil
    if asc ~= nil and desc ~= nil and up.path == down.path
        and type(mark.SetTexture) == "function" then
        header._sortGlyphs = { asc = asc, desc = desc }
        header._sortGlyphSize, header._sortGlyphFile = nil, nil
        if sizeSortMark(header) then
            tintTexture(mark, "accent")
            return
        end
    end
    header._sortGlyphs = nil
    call(mark, "SetTexture", SORT_ARROW)
    call(mark, "SetWidth", SORT_ARROW_WIDTH)
    call(mark, "SetHeight", SORT_ARROW_HEIGHT)
end

local function paintSortArrow(header, direction)
    local mark = header.sortMark
    if mark == nil or header._arrowDirection == direction then return end
    header._arrowDirection = direction
    local glyphs = header._sortGlyphs
    if glyphs ~= nil then
        local c = direction == "desc" and glyphs.desc or glyphs.asc
        call(mark, "SetTexCoord", c[1], c[2], c[3], c[4])
    elseif direction == "desc" then
        call(mark, "SetTexCoord", 0, SORT_ARROW_RIGHT, 1, 0)
    else
        call(mark, "SetTexCoord", 0, SORT_ARROW_RIGHT, 0, 1)
    end
end

local function paintHeader(list, header)
    -- A column DECLARED unsortable has no click and no reason, and a pooled header that
    -- once served a sortable column must not show that column's arrow.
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
    if declared then
        if not sortable then
            header.unsortableReason = UI.ListUnsortableText
            header:SetReason("UI_LIST_UNSORTABLE", UI.ListUnsortableText())
            -- The click goes with the affordance: a header that still answered a click
            -- would be inert in a way the player cannot see.
            away.click(list, header, nil)
        elseif header.unsortableReason ~= nil then
            -- A REFUSAL BELONGS TO THE PROVIDER THAT REFUSED IT: a same-shaped provider
            -- reuses these header buttons, so the reason and the dead click are reset.
            -- `_sortClick` goes back, never the shared handler (a declared-unsortable
            -- column had none).
            header.unsortableReason = nil
            header:SetReason(nil)
            away.click(list, header, header._sortClick)
        end
    end
    -- The greyed ink of a refused column is the button's own.
    local caption = header.caption
    if caption ~= nil and (type(header.IsUIEnabled) ~= "function" or header:IsUIEnabled()) then
        local r, g, b, a = themeColor(arrow and "text.hi" or "text.mid")
        if r ~= nil then call(caption, "SetTextColor", r, g, b, a) end
    end
end

local function paintHeaders(list)
    for i = 1, #list._headers do paintHeader(list, list._headers[i]) end
end

local function markUnsortable(list, key)
    list._sortable[key] = false
    paintHeaders(list)
end

-- THE DECLARED ORDER: a list built with `sort = { key, dir, markOnly }`, or a provider
-- carrying `defaultSort` (which wins), starts every NEW provider in that order with the
-- arrow on its column:
--   markOnly = true   the provider's order already IS this one: the list only marks it,
--                     and a refresh re-issues no sort until the player picks one.
--   otherwise         the list asks the provider, as a click would, and marks it only if
--                     taken; a refused DECLARED order marks no column unsortable.
-- Never on a declared-unsortable column, an unknown key, or a provider with no sort.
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
    if not declared or away.hides(list, key) then return false end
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

-- The arrow rides beside the caption's WORDS: just right of a left-aligned caption, just
-- left of a right-aligned one (whose words stay flush with the figures), MEASURED from the
-- caption and clamped inside the header.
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
    -- The words of a face drawn wider than measured reach left by UI.FaceRoom.
    if type(UI.FaceRoom) == "function" then ink = ink + UI.FaceRoom(ink) end
    local width = tonumber(header._columnW) or 0
    local room = width - SORT_ARROW_ROOM
    if room >= 0 and ink > room then ink = room end
    local offset = ink + SORT_ARROW_GAP
    if width > 0 and offset > width - SORT_ARROW_WIDTH then offset = width - SORT_ARROW_WIDTH end
    if offset < 0 then offset = 0 end
    call(mark, "SetPoint", "RIGHT", header, "RIGHT", -offset, 0)
end

-- How far a head's separator and hover reach into the gaps beside it: half of each gap
-- to a shown neighbour, the first head's hover on to the band's inset and the last
-- head's half a gap past its column. A head with no shown neighbour before it draws no
-- separator. Latched on what it reads.
-- A separator shows with its head and the band, and only where it has a gap to stand in.
local function showSeparator(list, header)
    local sep = header.separator
    if sep == nil then return end
    local shown = header._sepWanted == true and header._columnShown == true
        and list._headerRowShown ~= false
    call(sep, shown and "Show" or "Hide")
end

local function placeHeadEdges(list, header, before, after)
    local sep = header.separator
    if sep ~= nil then
        header._sepWanted = before ~= nil
        if before ~= nil and header._sepBefore ~= before then
            header._sepBefore = before
            local inset = themeSpace("sm", 4)
            call(sep, "ClearAllPoints")
            call(sep, "SetPoint", "TOP", header, "TOPLEFT", -before, -inset)
            call(sep, "SetPoint", "BOTTOM", header, "BOTTOMLEFT", -before, inset)
        end
        showSeparator(list, header)
    end
    local wash = header.hoverTexture
    if wash == nil or header.hoverWash == nil then return end
    local left = before or math.max(0, (header._columnX or 0) - (list._groundInset or 0))
    local right = after or (UI.LIST_COLUMN_GAP / 2)
    if header._washLeft == left and header._washRight == right then return end
    header._washLeft, header._washRight = left, right
    call(wash, "ClearAllPoints")
    call(wash, "SetPoint", "TOPLEFT", header, "TOPLEFT", -left, 0)
    call(wash, "SetPoint", "BOTTOMRIGHT", header, "BOTTOMRIGHT", right, 0)
end

-- Place each header at its column's x and width, hidden where dropped; latched. The
-- separators stand midway in the gaps between shown heads, short of the band's edges, in
-- the soft line: the captions keep the cells' grid.
local function positionHeaders(list)
    for i = 1, #list._headers do
        local header = list._headers[i]
        local column = header._column
        if column ~= nil then
            if column.shown == false then
                if header._columnShown ~= false then
                    header._columnShown = false
                    call(header, "Hide")
                    showSeparator(list, header)
                end
            else
                local x, w = column.x or 0, column.w or column.width
                if column.headAtInset then x, w = x - column.inset, w + column.inset end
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
                    -- (showHeaderRow); one built while it shows is hidden here.
                    call(header, list._headerRowShown ~= false and "Show" or "Hide")
                end
            end
        end
    end
    -- The gaps between the shown heads, in column order. A separator keeps clear of the
    -- words that reach its gap: a left caption's words start at its column and a right
    -- one's end at its column, so between two of a side it stands at the gap's far end
    -- from them, and between a figure and a word (the figure lead's wider gap) midway.
    -- A gap ends at the head's own left, which a `headAtInset` column moved.
    local previous, previousBefore = nil, nil
    for i = 1, #list._headers do
        local header = list._headers[i]
        local column = header._column
        if column ~= nil and column.shown ~= false then
            local before = nil
            if previous ~= nil then
                local pc = previous._column
                local prevRight = (pc.x or 0) + (pc.w or pc.width or 0)
                local gap = (header._columnX or column.x or 0) - prevRight
                if gap < 0 then gap = 0 end
                local leftWords = not UI.ListColumnRightAligned(column)
                local rightWords = UI.ListColumnRightAligned(pc)
                if leftWords and not rightWords then
                    before = gap
                elseif rightWords and not leftWords then
                    before = 0
                else
                    before = gap / 2
                end
                placeHeadEdges(list, previous, previousBefore, gap - before)
            end
            previous, previousBefore = header, before
        end
    end
    if previous ~= nil then placeHeadEdges(list, previous, previousBefore, nil) end
end

-- A header's caption sits on the side its column's values do (numbers and money right,
-- the rest left), BOUNDED on both edges so a long caption is cut at its column. A
-- right-aligned caption's words end at the column's edge with the arrow on its other side;
-- the arrow's room is given up only while it SHOWS, and a left-aligned caption carrying it
-- keeps the column less that room with the arrow after its measured words. Latched.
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
    header._captionRight = UI.ListColumnRightAligned(column)
    -- Whatever this button's caption was bound for before, it is bound again here.
    header._captionRoom, header._captionSide = nil, nil
    boundCaption(header)
end

-- THE HEADER POOL: pooled by column POSITION and re-dressed for whichever set they serve
-- (frames cannot be destroyed); a width-only change never reaches here.
local function acquireHeader(list, index)
    local header = list._headerPool[index]
    if header ~= nil then return header end
    -- The head's hover is added light across its column and half of each gap beside it,
    -- at once: it stands in the button's hover ground's place, which the button shows
    -- and hides as it always did, and the press keeps only its moving caption. Drawn on
    -- the band, under every caption, and placed against the head. Where it draws, the
    -- button is built with no square grounds of its own.
    local wash = build("wash", list.header, { token = "wash", shown = false })
    local region = regionOf(wash)
    local grounds = nil
    if region ~= nil then grounds = false end
    -- BORDERLESS AND FLAT: a column head is a caption on the band, the band's full
    -- height. Its click is the list's own (sortClick), and silent.
    header = UI.Button(list.header, {
        kind = "flat", border = false, height = list._headerHeight, textColor = "text.mid",
        sound = false, material = grounds,
    })
    if header == nil then return nil end
    header._list = list
    if region ~= nil then header.hoverWash, header.hoverTexture = wash, region end
    if header.pressTexture ~= nil then call(header.pressTexture, "Hide") end
    header.pressTexture, header._pressToken = nil, nil
    -- The separator before this head, midway in the gap (placeHeadEdges).
    header.separator = themeHairline(list.header, { layer = "ARTWORK", token = "line.soft",
        axis = "w", pixels = 1 })
    if header.separator ~= nil then call(header.separator, "Hide") end
    -- The click a sortable column gets back after a refusal.
    header._builtClick = list._onHeaderClick
    list._headerPool[index] = header
    return header
end

local function configureHeader(list, header, column)
    header._columnKey = column.key
    header._column = column
    -- The title's hover: what the column holds, where it declares a `hint` resolver.
    header._hintFn = type(column.hint) == "function" and column.hint or nil
    -- Whatever column this button served last, it is placed again for this one.
    header._columnX, header._columnW, header._columnShown = nil, nil, nil
    if column.titleId ~= nil then
        header:SetCaption(column.titleId)
    else
        header:SetKey(column.titleKey, column.titleFallback)
    end
    -- The handler this header serves its column with, kept so a refusal can put back
    -- exactly what was there (nil for a declared-unsortable column).
    local sortable = column.sortable ~= false
    header._sortClick = sortable and header._builtClick or nil
    away.click(list, header, header._sortClick)
    -- A refusal belonged to the column this button served before.
    if header.unsortableReason ~= nil then
        header.unsortableReason = nil
        header:SetReason(nil)
    end
    if sortable and header.sortMark == nil then
        header.sortMark = createTexture(header, "OVERLAY")
        if header.sortMark ~= nil then dressSortMark(header) end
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
    -- A list built with `headers = false` has no band to hold a caption.
    local count = (columns ~= nil and not list._headless) and #columns or 0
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
            header._sepWanted = false
            call(header, "Hide")
            if header.separator ~= nil then call(header.separator, "Hide") end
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
    -- The rows give the band to the bar when it shows and take it back when it hides; a
    -- flip re-anchors every pooled row once.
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

-- A STANDING SORT OUTLIVES A REBUILT INDEX: a filter, or a drill a surface runs through
-- its provider, rebuilds the index in ordinal order under a header arrow that still names
-- the sort. Re-issued once per rebuild (the cache's `_reindexed`), never per repaint.
local function keepSort(list)
    local provider = list._provider
    if provider == nil or list._sortKey == nil or list._sortMarkOnly then return end
    local cache = provider.cache
    local moved = type(cache) == "table" and cache._reindexed or nil
    if moved == nil or moved == list._sortedAt then return end
    list._sortedAt = moved
    if type(provider.sort) ~= "function" then return end
    local ok, accepted = pcall(provider.sort, provider, list._sortKey, list._sortDir)
    if not ok or accepted == false then
        list._sortKey, list._sortDir = nil, nil
        paintHeaders(list)
    end
end

refresh = function(list)
    keepSort(list)
    local count = providerCount(list)
    local was = list._count
    list._count = count

    local limit = maxOffset(list, count)
    if list._offsetRow > limit then list._offsetRow = limit end
    if list._offsetRow < 0 then list._offsetRow = 0 end
    updateSlider(list, count)
    paintState(list, count)
    if was ~= count then tellStack(list) end

    if list._probeOpen then list._probeTicks = list._probeTicks + 1 end

    local pool = list._pool
    -- AN EMPTY LIST SHOWS NO ROW: the blank mark is for a row a budgeted turn has not
    -- reached, never a column of dashes over the empty state.
    if list._provider == nil or count == 0 or pool == 0 then
        for slot = 1, #list._rows do emptyRow(list, list._rows[slot]) end
        wellRoom.show(list, nil)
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

    -- THE ROWS THE PLAYER SEES are bound in this call whatever the clock says: every
    -- whole row, and the partial one while a pixel offset shows it. The cap and the
    -- millisecond budget (counting this turn's whole work) apply only past them.
    local seen = list._offsetRow + list._visible
    if (list._offsetPx or 0) > 0 then seen = seen + 1 end
    local bound = 0
    while index <= last do
        if index > seen then
            if bound >= maxRows then break end
            -- At least one row a turn, or a client slow enough to spend the budget
            -- before its first row would reschedule for ever.
            if startedAt ~= nil and bound > 0 then
                local ok, nowMs = pcall(clock)
                if ok and type(nowMs) == "number" and (nowMs - startedAt) > budgetMs then
                    break
                end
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
    wellRoom.show(list, dataSlots + 1)
    -- A client whose body cannot clip its children would hang the partial row under the
    -- list, so that row is hidden instead.
    if not list._clips then
        local rowHeight = list._rowHeight or 20
        local bottom = (list._clipHeight or list._bodyHeight or 0) + 0.5
        for slot = 1, dataSlots do
            if slot * rowHeight + list._offsetPx > bottom then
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
    -- SET ONLY AFTER `After` RETURNED, as AuctionTab.lua's scheduleRefresh does: a raise
    -- out of the arm would latch the flag and freeze the surface.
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

local CELL_KINDS = { text = true, num = true, money = true, item = true, badge = true,
    glyph = true, moneyMark = true }
local DEFAULT_COLUMN_WIDTH = 80

-- Two column sets have the same STRUCTURE when every field a header or cell is BUILT from
-- matches, in order (key, cell kind, justification, title, sort affordance, colour): it
-- decides whether a provider swap re-dresses the header pool and re-cells the rows.
local function columnsStructureEqual(a, b)
    if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then return false end
    for i = 1, #a do
        local left, right = a[i], b[i]
        if left.key ~= right.key or left.cell ~= right.cell
            or left.justify ~= right.justify
            or left.titleId ~= right.titleId or left.titleKey ~= right.titleKey
            or left.titleFallback ~= right.titleFallback
            or left.sortable ~= right.sortable or left.color ~= right.color
            or left.font ~= right.font
            or left.glyphAfter ~= right.glyphAfter or left.cut ~= right.cut then
            return false
        end
    end
    return true
end

-- The SAME set: the same structure at the same GEOMETRY. A set differing only in geometry
-- (re-measured after a scale broadcast) is re-placed, not rebuilt.
local function columnsEqual(a, b)
    if not columnsStructureEqual(a, b) then return false end
    for i = 1, #a do
        local left, right = a[i], b[i]
        if left.width ~= right.width or left.flex ~= right.flex
            or left.lo ~= right.lo or left.hi ~= right.hi
            or left.rank ~= right.rank or left.sample ~= right.sample
            or left.lead ~= right.lead or left.inset ~= right.inset
            or left.headAtInset ~= right.headAtInset
            or left.wantW ~= right.wantW or left.yields ~= right.yields
            or left.shrinksFirst ~= right.shrinksFirst
            or left.held ~= right.held or left.figure ~= right.figure
            or left.goldAt ~= right.goldAt then
            return false
        end
    end
    return true
end

-- The form the columns being settled measure their money in: the compact form while a
-- narrow list settles its own (normalizeColumns and followMeasuredWidths set it).
local settlingTight = false

-- The width a money column takes when its caller states none, MEASURED from the worst
-- case it must hold (UI.MoneyColumnWidth) in one form.
local function moneyWidthIn(tight)
    if type(UI.MoneyColumnWidth) ~= "function" then return DEFAULT_COLUMN_WIDTH end
    local ok, width = pcall(UI.MoneyColumnWidth, tight == true)
    if ok and type(width) == "number" and width > 0 then return width end
    return DEFAULT_COLUMN_WIDTH
end

local function measuredMoneyWidth()
    return moneyWidthIn(settlingTight)
end

-- ── Columns measured from their content (`sample`) ──────────────────────────
--
-- A column declaring `sample` (its widest value: a string, or a function answering one)
-- takes the width that value and its caption need in their faces; `width` is then a floor
-- and `maxWidth` a ceiling. Measured through probe widgets (one per face, written by a
-- resolver reading a file-level slot: no text of our own, no closure per measure), when a
-- set is handed over and on a scale broadcast, never in a bind. A badge's word is measured
-- in the SMALL face after UI.BADGE_GLYPH_SLOT and an xs gap, as UI.Badge draws it.
local MEASURE_FACE = { text = "body", item = "body", badge = "body", num = "num",
    money = "num", glyph = "body", moneyMark = "num" }
local MEASURE_SLACK = 2
local measureProbes = {}
local measureHost = nil
local measuring = ""
local function measuringText() return measuring end

-- What each face measured, by text: every same-provider refresh re-normalizes its set,
-- and a sample like UI.WidestStamp measures a hundred candidates each time. A face's
-- widths are kept against the font its probe wears (Theme.Reapply re-dresses the probe
-- before any theme listener runs), so a scale change empties that face whoever measures
-- first; bounded, since a data-driven sample measures whatever its rows hold.
local measuredWidths = { n = 0 }
local MEASURED_WIDTHS_MAX = 512

local function forgetMeasuredWidths()
    measuredWidths = { n = 0 }
end

local function measureProbe(face)
    local probe = measureProbes[face]
    if probe == nil then
        if measureHost == nil then
            measureHost = createFrame("Frame", nil) or false
            if measureHost then call(measureHost, "Hide") end
        end
        probe = measureHost and UI.Label(measureHost, { font = face }) or false
        measureProbes[face] = probe
    end
    return probe
end

local function textWidthIn(face, text)
    if type(text) ~= "string" or text == "" then return 0 end
    if type(UI.Label) ~= "function" or type(UI.TextWidth) ~= "function" then return 0 end
    local probe = measureProbe(face)
    if not probe then return 0 end
    local path, size, flags
    if type(probe.GetFont) == "function" then
        local okFont, p, s, f = pcall(probe.GetFont, probe)
        if okFont then path, size, flags = p, s, f end
    end
    local byFace = measuredWidths[face]
    if byFace ~= nil and (byFace.path ~= path or byFace.size ~= size or byFace.flags ~= flags) then
        byFace = nil
        measuredWidths[face] = nil
    end
    local known = byFace and byFace.widths[text]
    if known ~= nil then return known end
    measuring = text
    probe:SetResolver(measuringText)
    measuring = ""
    local ok, width = pcall(UI.TextWidth, probe, 0)
    if not ok or type(width) ~= "number" then return 0 end
    if width <= 0 then return width end
    if measuredWidths.n >= MEASURED_WIDTHS_MAX then forgetMeasuredWidths() end
    if byFace == nil then
        byFace = { path = path, size = size, flags = flags, widths = {} }
        measuredWidths[face] = byFace
    end
    byFace.widths[text] = width
    measuredWidths.n = measuredWidths.n + 1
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

-- A function sample is handed the column's own measure (`measure(text) -> width`), so it
-- can answer the widest of its candidates in the face the cell draws in.
local function sampleText(sample, face)
    if type(sample) == "function" then
        local ok, text = pcall(sample, function(candidate) return textWidthIn(face, candidate) end)
        if ok and type(text) == "string" then return text end
        return nil
    end
    if type(sample) == "string" then return sample end
    return nil
end

local function measureSample(column, iconSize)
    local face = column.font or MEASURE_FACE[column.cell] or "body"
    local text = sampleText(column.sample, face)
    local need = textWidthIn(face, text)
    if column.cell == "item" and need > 0 then need = need + (iconSize or 16) + 4 end
    if column.cell == "glyph" and need > 0 then
        need = need + composite.GLYPH + (column.glyphGap or composite.GAP)
    end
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

-- A column's `want` measured: the words' own width (no slack, no caption) into
-- `column.wantW`, and for an item cell the icon's room beside them into `column.wantIcon`.
local function measureWant(column, iconSize)
    column.wantW, column.wantIcon = nil, nil
    if column.want == nil then return end
    local face = column.font or MEASURE_FACE[column.cell] or "body"
    local need = textWidthIn(face, sampleText(column.want, face))
    if need <= 0 then return end
    column.wantW = need
    if column.cell == "item" then column.wantIcon = (iconSize or 16) + themeSpace("sm", 4) end
end

-- What the column's words ask for across, with the item's icon, or 0 with no `want`.
local function wantWidth(column)
    if column.wantW == nil then return 0 end
    return column.wantW + (column.wantIcon or 0)
end

-- A column's measure under its caller's `hold`: never under the widest that measure has
-- taken while the caller keeps the same table. `kind` names the measure (a money form's
-- width, a sampled width, a floor).
local function heldMeasure(column, kind, value)
    local hold = column.hold
    if hold == nil or type(value) ~= "number" then return value end
    local slot = column.key .. "\1" .. kind
    local held = hold[slot]
    if type(held) == "number" and held > value then return held end
    hold[slot] = value
    return value
end

-- The measured width within the column's floor (`width`) and ceiling (`maxWidth`). A money
-- column's sample can only widen it: the money measurement is its floor and wins over any
-- ceiling (a narrower money cell loses denominations).
local function sampledWidth(column, iconSize)
    local measured = measureSample(column, iconSize)
    local width = column.declared or DEFAULT_COLUMN_WIDTH
    if measured ~= nil and (column.declared == nil or measured > width) then width = measured end
    if column.ceiling ~= nil and width > column.ceiling then width = column.ceiling end
    if column.cell == "money" then
        -- Kept for the other money form's measure (moneyNeed).
        column.sampled = width
        local whole = measuredMoneyWidth()
        if width < whole then width = whole end
    end
    return heldMeasure(column, "sample", width)
end

-- A money column declaring `figures`: the largest amount its rows draw in the money form
-- `tight`, as its cells spell it, beside its caption and any words its `sample` names. A
-- column of a few known figures never keeps the room the worst case of any amount would
-- need. Its coins are measured UI.LIST_FIGURES_COIN_ROOM times their named size, or its own
-- `coinRoom`: a client was seen drawing a coin that much larger than named, and a column
-- fitted to its figures has no other room to spare.
UI.LIST_FIGURES_COIN_ROOM = 1.35

local function figuresWidth(column, tight)
    if column.cell == "moneyMark" then
        return heldMeasure(column, "marked", composite.markedWidth(column))
    end
    local ok, copper = pcall(column.figures)
    local need = 0
    if ok and tonumber(copper) ~= nil and type(BBB.FormatMoneyIcons) == "function"
        and type(UI.CompactMoney) == "function" then
        local fine, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
        if fine and type(text) == "string" and BBB.PlainValue(text) ~= nil then
            local named = type(UI.CoinSize) == "function" and UI.CoinSize() or nil
            local room = column.coinRoom or UI.LIST_FIGURES_COIN_ROOM
            local size = named and math.ceil(named * room) or nil
            need = textWidthIn("num", UI.CompactMoney(text, size, nil, tight == true))
                + 2 * themeSpace("sm", 4)
        end
    end
    if column.sample ~= nil then
        local words = textWidthIn("num", sampleText(column.sample, "num"))
        if words > 0 and words + 2 * themeSpace("sm", 4) > need then
            need = words + 2 * themeSpace("sm", 4)
        end
    end
    local caption = textWidthIn("small", captionText(column))
    if caption > 0 and column.sortable then caption = caption + SORT_ARROW_ROOM end
    if caption > need then need = caption end
    local width = need > 0 and math.ceil(need + MEASURE_SLACK) or DEFAULT_COLUMN_WIDTH
    return heldMeasure(column, tight == true and "compact" or "spaced", width)
end

-- ── The composite cells ─────────────────────────────────────────────────────
--
-- "glyph": a text cell with an atlas glyph at its leading edge, or at its trailing edge
-- where its column says `glyphAfter`. A column with `cut = "middle"` keeps a name too wide
-- for it whole at its end: it cuts the part before the name's last " · " (or its first half
-- where it has none), so what tells two rows apart survives; the provider says the whole
-- name on the row's hover.
-- "moneyMark": a figure (the one money formatter's coins, their empty lower coins dropped)
-- with words before it and a slot for one mark after it. Its gold coin stands at the
-- column's own x on every row (`goldAt`, from the cell's right edge), so a column of
-- figures of every shape lines up gold over gold, and its silver stands after it as a gold
-- figure's would. The column declares `figures` (its largest amount), `lower` (an amount
-- whose coins after its gold are the widest its gold figures draw; any silver and copper where
-- it declares none) and `leadSample` (the widest words before a figure).

-- A cell's glyph in a palette token's ink, or in a state's hue ("warn", "info", "ok"),
-- painted again after a colour broadcast; after a scale broadcast every cut is made again and
-- every figure drawn again, at the new size.
composite.listener = {
    OnThemeChanged = function(_, kind)
        if kind == nil or kind == "colour" then
            composite.hues = {}
            composite.generation = composite.generation + 1
        end
        if kind == nil or kind == "scale" then
            composite.cuts = { n = 0 }
            composite.scale = composite.scale + 1
        end
    end,
}

function composite.hear()
    if not composite.heard and type(UI.OnThemeChange) == "function" then
        composite.heard = UI.OnThemeChange(composite.listener) == true
    end
end

function composite.tint(texture, token)
    if texture == nil or token == nil then return end
    if texture._tintToken == token and texture._tintGen == composite.generation then return end
    composite.hear()
    local theme = themeTable()
    local ok, r, g, b, a = false, nil, nil, nil, nil
    if theme and type(theme.color) == "function" then ok, r, g, b, a = pcall(theme.color, token) end
    if not ok or type(r) ~= "number" then
        local hue = composite.hues[token]
        if hue == nil then
            local fine, state = false, nil
            if theme and type(theme.state) == "function" then fine, state = pcall(theme.state, token) end
            hue = (fine and type(state) == "table" and type(state.r) == "number")
                and { state.r, state.g, state.b } or false
            composite.hues[token] = hue
        end
        if not hue then return end
        r, g, b, a = hue[1], hue[2], hue[3], 1
    end
    if call(texture, "SetVertexColor", r, g, b, a or 1) then
        texture._tintToken, texture._tintGen = token, composite.generation
    end
end

-- The glyph cell's parts laid at its width: the glyph's slot at one edge, the text in the rest.
function composite.layGlyph(cell)
    local gap = cell._glyphGap or composite.GAP
    local room = (cell._w or 0) - composite.GLYPH - gap
    if room < 1 then room = 1 end
    cell._room = room
    local glyph, text = cell.glyph, cell.text
    call(text, "ClearAllPoints")
    call(glyph, "ClearAllPoints")
    if cell._after then
        call(text, "SetPoint", "LEFT", cell, "LEFT", 0, 0)
        call(glyph, "SetPoint", "LEFT", cell, "LEFT", room + gap, 0)
    else
        call(glyph, "SetPoint", "LEFT", cell, "LEFT", 0, 0)
        call(text, "SetPoint", "LEFT", cell, "LEFT", composite.GLYPH + gap, 0)
    end
    call(text, "SetWidth", room)
end

function composite.glyphCell(row, iconSize)
    local cell = createFrame("Frame", row)
    if cell == nil then return nil end
    -- As a badge cell stands: a compact row's icon is lower than its words.
    call(cell, "SetHeight", math.max(iconSize or composite.GLYPH, themeRow("compact", 16)))
    cell.text = UI.Label(cell, { justify = "LEFT", cell = true })
    if cell.text == nil then return nil end
    composite.hear()
    cell.glyph = type(UI.Glyph) == "function" and UI.Glyph(cell, nil, { size = composite.GLYPH }) or nil
    cell._w = 0
    cell.SetGlyph, cell.SetIcon, cell.SetUntrusted, cell.SetResolver = composite.setGlyph,
        composite.setIcon, composite.setUntrusted, composite.setResolver
    cell.SetInk, cell.SetRaised, cell.SetTextColor = composite.setInk, composite.setRaised,
        composite.setTextColor
    cell.SetCellWidth, cell.Dress, cell.ClearCell = composite.setGlyphWidth, composite.dressGlyph,
        composite.clearGlyph
    cell.WholeText, cell.WasCut = composite.wholeText, composite.wasCut
    composite.layGlyph(cell)
    return cell
end

-- cell:SetGlyph(name, token): the atlas glyph `name` in `token`'s ink; nil takes it away.
function composite.setGlyph(self, name, token)
    local glyph = self.glyph
    if glyph == nil then return false end
    glyph._iconShown = nil
    local shown = name ~= nil and type(UI.SetGlyph) == "function" and UI.SetGlyph(glyph, name) or false
    call(glyph, shown and "Show" or "Hide")
    call(glyph, "SetAlpha", 1)
    if shown then composite.tint(glyph, token or self._glyphToken or "text.hi") end
    return shown
end

-- cell:SetIcon(icon, alpha): an item's own art (a file id or path) in the glyph's slot at
-- `alpha`, its bevel cropped; nil takes it away. A later SetGlyph points the slot at the atlas
-- again.
function composite.setIcon(self, icon, alpha)
    local glyph = self.glyph
    if glyph == nil then return false end
    if icon == nil or icon == "" then
        call(glyph, "Hide")
        return false
    end
    if glyph._iconShown ~= icon then
        if type(UI.ForgetGlyph) == "function" then UI.ForgetGlyph(glyph) end
        glyph._iconShown = call(glyph, "SetTexture", icon) and icon or nil
        call(glyph, "SetTexCoord", 0.07, 0.93, 0.07, 0.93)
        call(glyph, "SetVertexColor", 1, 1, 1, 1)
        glyph._tintToken = nil
    end
    call(glyph, "SetAlpha", alpha or 1)
    call(glyph, "Show")
    return true
end

function composite.setUntrusted(self, value, maxBytes)
    local ok = self.text:SetUntrusted(value, maxBytes)
    composite.cut(self)
    return ok
end

function composite.setResolver(self, fn)
    local ok = self.text:SetResolver(fn)
    composite.cut(self)
    return ok
end

function composite.setInk(self, token)
    if type(self.text.SetInk) == "function" then self.text:SetInk(token) end
end

function composite.setRaised(self, raised)
    if type(self.text.SetRaised) == "function" then return self.text:SetRaised(raised) end
    return false
end

function composite.setTextColor(self, r, g, b, a)
    call(self.text, "SetTextColor", r, g, b, a)
end

function composite.setGlyphWidth(self, width)
    width = tonumber(width) or 0
    if self._w == width then return end
    self._w = width
    call(self, "SetWidth", width)
    composite.layGlyph(self)
    -- A name is laid whole again and cut at this width where it no longer fits.
    if self._whole ~= nil then
        self.text:SetUntrusted(self._whole)
        composite.cut(self)
    end
end

function composite.dressGlyph(self, column)
    self._after, self._glyphGap = column.glyphAfter == true, column.glyphGap
    self._cutMiddle = column.cut == "middle"
    self._glyphToken = column.color or "text.hi"
    call(self.text, "SetJustifyH", column.justify or "LEFT")
    composite.setInk(self, column.color or "text.hi")
    composite.layGlyph(self)
end

function composite.clearGlyph(self)
    self.text:SetResolver(BLANK_TEXT)
    self._whole, self._wasCut = nil, nil
    call(self.glyph, "Hide")
end

function composite.wholeText(self) return self._whole end
function composite.wasCut(self) return self._wasCut == true end

-- A string's characters, an escaped bar and a UTF-8 sequence each one.
function composite.units(s)
    local out, i, n = {}, 1, #s
    while i <= n do
        local c = s:byte(i)
        local len = 1
        if c == 124 and s:byte(i + 1) == 124 then
            len = 2
        elseif c >= 0xF0 then
            len = 4
        elseif c >= 0xE0 then
            len = 3
        elseif c >= 0xC0 then
            len = 2
        end
        out[#out + 1] = s:sub(i, i + len - 1)
        i = i + len
    end
    return out
end

-- The widest form of `whole` that `text` draws within `room`: its head cut short before
-- the tail, else the tail's own end; nil where not even the ellipsis fits.
function composite.middle(text, whole, room)
    local at, from = nil, 1
    while true do
        local s, e = whole:find(" \194\183 ", from, true)
        if s == nil then break end
        at, from = s, e + 1
    end
    local head, tail
    if at ~= nil and at > 1 then
        head, tail = whole:sub(1, at - 1), whole:sub(at)
    else
        local all = composite.units(whole)
        local half = floor(#all / 2)
        head, tail = table.concat(all, "", 1, half), table.concat(all, "", half + 1)
    end
    local ellipsis, best = composite.ellipsis(), nil
    local units = composite.units(head)
    local lo, hi = 1, #units - 1
    while lo <= hi do
        local mid = floor((lo + hi) / 2)
        local candidate = table.concat(units, "", 1, mid) .. ellipsis .. tail
        text:SetUntrusted(candidate)
        if UI.TextWidth(text, 0) <= room then best, lo = candidate, mid + 1 else hi = mid - 1 end
    end
    if best ~= nil then return best end
    units = composite.units(tail)
    lo, hi = 0, #units - 1
    while lo <= hi do
        local mid = floor((lo + hi) / 2)
        local candidate = ellipsis .. table.concat(units, "", mid + 1)
        text:SetUntrusted(candidate)
        if UI.TextWidth(text, 0) <= room then best, hi = candidate, mid - 1 else lo = mid + 1 end
    end
    return best
end

function composite.ellipsis() return composite.ELLIPSIS end

-- A middle-cut cell's text cut where it does not fit its room, each cut kept for its text
-- and room until the text scale changes.
function composite.cut(cell)
    cell._whole, cell._wasCut = nil, nil
    local text = cell.text
    if not cell._cutMiddle or text == nil then return end
    local ok, shown = pcall(text.GetText, text)
    shown = ok and BBB.PlainValue(shown) or nil
    if type(shown) ~= "string" or shown == "" then return end
    cell._whole = shown
    local room = cell._room
    if type(room) ~= "number" or room <= 1 or UI.TextWidth(text, 0) <= room then return end
    local key = room .. "\1" .. shown
    local cuts = composite.cuts
    local cut = cuts[key]
    if cut == nil then
        cut = composite.middle(text, shown, room) or false
        if cuts.n >= composite.CUT_MAX then
            cuts = { n = 0 }
            composite.cuts = cuts
        end
        cuts[key], cuts.n = cut, cuts.n + 1
    end
    if cut then
        text:SetUntrusted(cut)
        cell._wasCut = true
    else
        text:SetUntrusted(shown)
    end
end

--- The widest middle cut of `whole` that `region` (a UI.Label taking untrusted words) draws
--- within `room`, the cell's rule outside a list: set on the label and answered; nil, the
--- label left whole, where not even the ellipsis fits.
function UI.MiddleCut(region, whole, room)
    if region == nil or type(region.SetUntrusted) ~= "function" or type(whole) ~= "string" or whole == ""
        or type(room) ~= "number" then
        return nil
    end
    local ok, cut = pcall(composite.middle, region, whole, room)
    cut = ok and type(cut) == "string" and cut or nil
    region:SetUntrusted(cut or whole)
    return cut
end

-- A figure's coins as the money cells draw them, its empty lower coins dropped, and the part
-- of them up to and through the gold coin ("" where it has none); nil for no figure.
function composite.figureText(copper)
    local n = tonumber(copper)
    if n == nil or n ~= n or n <= 0 or n > 1e12 or type(BBB.FormatMoneyIcons) ~= "function"
        or type(UI.CompactMoney) ~= "function" then
        return nil
    end
    local ok, line = pcall(BBB.FormatMoneyIcons, BBB, floor(n))
    if not ok or type(line) ~= "string" or BBB.PlainValue(line) == nil then return nil end
    line = line:gsub(" 0|TInterface\\MoneyFrame\\UI%-CopperIcon[^|]*|t$", "")
    line = line:gsub(" 0|TInterface\\MoneyFrame\\UI%-SilverIcon[^|]*|t$", "")
    local size = type(UI.CoinSize) == "function" and UI.CoinSize() or nil
    local text = UI.CompactMoney(line, size) or line
    local gold = text:find("GoldIcon", 1, true)
    local close = gold and text:find("|t", gold, true) or nil
    return text, close and text:sub(1, close + 1) or ""
end

--- A figure's coins as those cells draw them, its empty lower coins dropped, for a cell that
--- holds words on other rows; nil for no figure.
function UI.FigureText(copper)
    local text = composite.figureText(copper)
    return text
end

function composite.anyFigure() return 9999999 end
function composite.anySilver() return 9999 end

-- The part of `copper`'s coins after its gold coin, or the whole of them after a space where
-- it has no gold: what a figure draws after the column's gold x.
function composite.lowerText(copper)
    local text, prefix = composite.figureText(copper)
    if text == nil then return "" end
    if prefix == "" then return " " .. text end
    return text:sub(#prefix + 1)
end

-- A moneyMark column's width, and the x of its gold coin from the cell's right edge (goldAt).
function composite.markedWidth(column)
    local function amount(fn)
        if type(fn) ~= "function" then return nil end
        local ok, value = pcall(fn)
        return ok and tonumber(value) or nil
    end
    local lower = composite.lowerText(amount(column.lower) or 999999)
    local lowerW = lower ~= "" and textWidthIn("num", lower) or 0
    column.goldAt = composite.MARK + composite.GAP + math.ceil(lowerW)
    local _, prefix = composite.figureText(amount(column.figures) or composite.anyFigure())
    local need = ((prefix ~= nil and prefix ~= "") and textWidthIn("num", prefix) or 0) + column.goldAt
    -- A figure with no gold ends where the lower coins do, so the widest of them stands too.
    local under = composite.figureText(composite.anySilver())
    local small = (under and textWidthIn("num", under) or 0) + composite.MARK + composite.GAP
    if small > need then need = small end
    local lead = sampleText(column.leadSample, "body")
    local leadW = textWidthIn("body", lead)
    if leadW > 0 then need = need + leadW + composite.LEAD_GAP end
    need = need + 2 * themeSpace("sm", 4)
    local caption = textWidthIn("small", captionText(column))
    if caption > need then need = caption end
    return math.ceil(need + MEASURE_SLACK)
end

function composite.moneyCell(row, iconSize)
    local cell = createFrame("Frame", row)
    if cell == nil then return nil end
    call(cell, "SetHeight", iconSize or 16)
    cell.figure = UI.Label(cell, { font = "num", justify = "LEFT", cell = true })
    cell.lead = UI.Label(cell, { justify = "RIGHT", color = "text.mid", cell = true })
    cell.mark = UI.Label(cell, { justify = "CENTER", color = "text.mid", cell = true })
    if cell.figure == nil or cell.lead == nil or cell.mark == nil then return nil end
    composite.hear()
    cell.figure:SetResolver(function() return cell._figureText end)
    cell.lead:SetResolver(function() return cell._leadText end)
    cell.mark:SetResolver(function() return cell._markText end)
    cell._w, cell._ink = 0, "text.hi"
    cell.BindFigure, cell.SetGoldAt, cell.SetCellWidth = composite.bindFigure, composite.setGoldAt,
        composite.setMoneyWidth
    cell.SetInk, cell.SetRaised, cell.Dress, cell.ClearCell = composite.moneyInk, composite.moneyRaised,
        composite.dressMoney, composite.clearMoney
    cell.GoldX = composite.goldX
    composite.layMoney(cell)
    return cell
end

-- The figure placed so its gold coin ends at the column's x (a figure with no gold coin ends
-- where the gold figures' lower coins do), the words before it ending just short of it and
-- the mark in its slot at the right edge.
function composite.layMoney(cell)
    local w = cell._w or 0
    local goldAt = cell._goldAt or (composite.MARK + composite.GAP)
    local prefix = cell._prefix or ""
    local x = w - goldAt
    if prefix ~= "" then
        x = x - textWidthIn("num", prefix)
    elseif cell._figureText ~= nil then
        x = w - composite.MARK - composite.GAP - textWidthIn("num", cell._figureText)
    end
    if x < 0 then x = 0 end
    cell._x = x
    local figure, lead, mark = cell.figure, cell.lead, cell.mark
    call(figure, "ClearAllPoints")
    call(figure, "SetPoint", "LEFT", cell, "LEFT", x, 0)
    -- To the cell's edge, past the mark's slot: a coin a client draws wider than it measured
    -- runs on rather than cutting the figure.
    call(figure, "SetWidth", math.max(1, w - x))
    call(lead, "ClearAllPoints")
    call(lead, "SetPoint", "RIGHT", cell, "LEFT", x - composite.LEAD_GAP, 0)
    call(lead, "SetWidth", math.max(1, x - composite.LEAD_GAP))
    call(mark, "ClearAllPoints")
    call(mark, "SetPoint", "RIGHT", cell, "RIGHT", 0, 0)
    call(mark, "SetWidth", composite.MARK)
end

-- cell:BindFigure(copper, lead, mark): the figure (the em dash, muted, for none), the words
-- before it and the one mark after it, each nil for none.
function composite.bindFigure(self, copper, lead, mark)
    if self._bound and self._copper == copper and self._leadText == lead and self._markText == mark
        and self._scale == composite.scale then
        return self._figureOk == true
    end
    self._bound, self._copper, self._leadText, self._markText = true, copper, lead, mark
    self._scale = composite.scale
    local text, prefix = composite.figureText(copper)
    self._figureOk = text ~= nil
    self._figureText = text or UI.MONEY_MISSING
    self._prefix = text ~= nil and prefix or UI.MONEY_MISSING
    self.figure:Refresh()
    self.lead:Refresh()
    self.mark:Refresh()
    composite.moneyInk(self, self._ink)
    composite.layMoney(self)
    return self._figureOk
end

function composite.setGoldAt(self, goldAt)
    goldAt = tonumber(goldAt)
    if self._goldAt == goldAt then return end
    self._goldAt = goldAt
    composite.layMoney(self)
end

function composite.setMoneyWidth(self, width)
    width = tonumber(width) or 0
    if self._w == width then return end
    self._w = width
    call(self, "SetWidth", width)
    composite.layMoney(self)
end

-- The figure in `token`'s ink (the muted ink with no figure), the words and the mark in the
-- middle ink, all three low with it.
function composite.moneyInk(self, token)
    self._ink = token or "text.hi"
    local low = self._ink == "text.low"
    self.figure:SetInk((self._figureOk == false) and "text.low" or self._ink)
    self.lead:SetInk(low and "text.low" or "text.mid")
    self.mark:SetInk(low and "text.low" or "text.mid")
end

function composite.moneyRaised(self, raised)
    self.figure:SetRaised(raised)
    self.lead:SetRaised(raised)
    self.mark:SetRaised(raised)
    return true
end

function composite.dressMoney(self, column)
    self._goldAt = nil
    composite.moneyInk(self, column.color or "text.hi")
end

function composite.clearMoney(self)
    self._bound, self._copper, self._figureOk = nil, nil, nil
    self._figureText, self._leadText, self._markText, self._prefix = nil, nil, nil, nil
    self.figure:Refresh()
    self.lead:Refresh()
    self.mark:Refresh()
end

-- The x of the figure's gold coin's right edge from the cell's left edge, as laid.
function composite.goldX(self) return (self._w or 0) - (self._goldAt or (composite.MARK + composite.GAP)) end

-- A column's floor from what its rows hold now (`floorSample`, read as `sample` is): its
-- words and its caption, never under a `minWidth` it declares, so it shrinks to them
-- before another column drops. nil where nothing measures.
local function sampledFloor(column, iconSize)
    local wanted = column.sample
    column.sample = column.floorSample
    local least = measureSample(column, iconSize)
    column.sample = wanted
    if least ~= nil and column.minFloor ~= nil and least < column.minFloor then
        least = column.minFloor
    end
    -- A flex column's own `min` caps it: the words shown lower that floor, never raise it.
    if least ~= nil and column.floorCap ~= nil and least > column.floorCap then
        least = column.floorCap
    end
    return heldMeasure(column, "floor", least)
end

-- A MEASURED COLUMN FOLLOWS THE MEASUREMENT: on a scale broadcast (the legibility floor can
-- raise the number face) the list re-reads it for the columns that took it (a money column
-- with no width, every `sample` column) and re-lays through the geometry path. A stated
-- width is the caller's.
local settleBounds

local followMoneyForm

-- `formOnly`: a resize asks only whether the list's money form moved (followMoneyForm).
-- A set in its place is a provider's new one, its form decided before it is laid.
local function followMeasuredWidths(list, formOnly)
    if formOnly then return followMoneyForm(list, formOnly ~= true and formOnly or nil) end
    local columns = list._columns
    if columns == nil then return false end
    settlingTight = list._tightMoney == true
    local money, moved = nil, false
    for i = 1, #columns do
        local column = columns[i]
        local width = nil
        if column.measured then
            money = money or measuredMoneyWidth()
            width = money
        elseif column.figures ~= nil then
            width = figuresWidth(column, settlingTight)
        elseif column.sample ~= nil then
            width = sampledWidth(column, list._iconSize)
        end
        local changed = width ~= nil and column.width ~= width
        if changed then column.width = width end
        if column.want ~= nil then
            local before = column.wantW
            measureWant(column, list._iconSize)
            if column.wantW ~= before then moved = true end
        end
        if column.floorSample ~= nil and column.shrinkWait ~= nil then
            local least = sampledFloor(column, list._iconSize)
            if least ~= column.held then
                column.held = least
                changed = true
            end
        elseif column.floorSample ~= nil then
            local least = sampledFloor(column, list._iconSize)
            if least ~= column.floor then
                column.floor = least
                changed = true
            end
        end
        -- A money column's floor is the money measurement whatever it declared
        -- (settleBounds), so every money column settles again when that moves.
        if changed or column.cell == "money" then
            local lo, hi = column.lo, column.hi
            settleBounds(column)
            if changed or column.lo ~= lo or column.hi ~= hi then moved = true end
        end
    end
    settlingTight = false
    if moved then list:Layout() end
    return moved
end

-- A positive number, or nil.
local function positive(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n <= 0 then return nil end
    return n
end

-- THE COLUMN DECLARATION: the provider contract's fields (key, title, cell, width,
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
--              one, handed the column's `measure(text) -> width` to choose it with):
--              the column is MEASURED from it and from its own caption. A
--              money column's sample only ever widens it past the money measurement.
--   figures    a money column's own amounts: a function answering the largest copper
--              amount its rows draw (nil for none). The column is MEASURED from that
--              figure in its cells' form and from its caption, in place of the money
--              measurement, and follows it at every set handed over. A `sample` beside
--              it names the widest words its cells draw in a figure's place.
--   coinRoom   with `figures`: how many times their named size its coins are measured
--              (UI.LIST_FIGURES_COIN_ROOM where it states none).
--   floorSample  the widest value its rows hold NOW, read as `sample` is: the column's
--              floor, never under a `minWidth` it states (and on a flex column never over
--              its `min`), so a column sized for every value it can hold shrinks to the
--              ones it shows before another column drops.
--   hold       a table the caller keeps: while it is the same one, every measure the list
--              takes of the column (its figures in each money form, its sample, its
--              floor) is never less than the widest it has taken, so rows whose words or
--              figures shrink move no column. A fresh table measures afresh.
--   want       the widest words a column's rows hold now, read as `sample` is: never a
--              floor, but the room its words keep from what is decoration (a fixed column
--              that may shrink below them keeps them from the coins' spaces). The money
--              columns' spaces and the word gutters are laid only from room beyond it, a
--              fixed column with a `floorSample` gives the room past its rows' words to
--              it (settleWants), and an item column narrower than it beside the icon draws
--              its names without the icon (the item cell's SetIconHeld).
--   shrinksAfterDrops  true: the column shrinks toward its floor only once every column
--              ranked to drop before it has dropped, so its spare room never keeps one;
--              n: only once every column with a `dropOrder` up to n has dropped. Until
--              then a `floorSample` is the floor it may shrink to (none: it keeps its
--              width), and its `minWidth` the floor after.
--   dropOrder  n: when the width runs out this column drops n-th (1 first), before
--              any column that only states a `priority`.
--   shrinksFirst  true: a fixed column whose room past its floor holds no words (its floor
--              is its rows' own words), so where fixed columns must shrink it gives that
--              room before any other one shrinks toward a floor that cuts words.
--   yields     true: where the column stands only by shrinking a fixed column under its
--              width, it drops rather than cut a flex column's words (`want`) that stand
--              whole without it.
--   figure     true, or a width: a word column whose words are a count ("12 / 124").
--              The last resort never cuts it (true), or never under that width, the one
--              its counts need, so its caption gives way and its digits never do.
--   priority   the older drop rule: 1 (the default) never drops; a higher number
--              drops first.
--   inset, lead, color   room before the column; `lead = false` to give up the
--              figure lead every column takes after a right-aligned figure
--              (UI.LIST_FIGURE_LEAD); and "text.low" for the L1 repaint.
--   headAtInset  true: the head starts where the inset does, over the mark the cells
--              draw there, not at the words after it. A right-aligned column ignores it.
--
-- Nothing is laid past the list's edge (layoutColumns' last resort). settleBounds derives
-- a column's floor (`lo`) and ceiling (`hi`, nil for none) when a set is handed over and
-- whenever a measurement moves its width. A MONEY COLUMN IS NEVER NARROWED: a fixed one's
-- floor is its width, a flex one's at least the money measurement.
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

-- `tight`: a narrow list's money columns measure the compact form.
local function normalizeColumns(columns, iconSize, tight)
    settlingTight = tight == true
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
            local figures = (kind == "money" or kind == "moneyMark")
                and type(column.figures) == "function" and column.figures or nil
            if kind == "moneyMark" and figures == nil then figures = composite.anyFigure end
            if width == nil and sample == nil and figures == nil then
                measured = kind == "money"
                width = measured and measuredMoneyWidth() or DEFAULT_COLUMN_WIDTH
            end
            local weight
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
                figures = figures,
                coinRoom = positive(column.coinRoom),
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
                font = type(column.font) == "string" and column.font or nil,
                yields = column.yields == true or nil,
                -- `yields = "words"`: gives way to them whether or not a column shrank.
                yieldsWords = column.yields == "words" or nil,
                shrinksFirst = column.shrinksFirst == true or nil,
                figure = column.figure == true or positive(column.figure) or nil,
                hint = type(column.hint) == "function" and column.hint
                    or (type(UI.ColumnHint) == "function" and UI.ColumnHint(column.titleId))
                    or nil,
                hold = type(column.hold) == "table" and column.hold or nil,
                glyphAfter = column.glyphAfter == true or nil,
                glyphGap = tonumber(column.glyphGap),
                cut = column.cut == "middle" and "middle" or nil,
                lower = type(column.lower) == "function" and column.lower or nil,
                leadSample = column.leadSample,
                required = column.required == true or nil,
            }
            -- The figure lead is every column's (UI.ListColumnLead); an explicit
            -- `lead` either way is carried, since a column with an inset takes the
            -- lead only when it asks for it.
            if type(column.lead) == "boolean" then entry.lead = column.lead end
            if column.headAtInset == true and entry.inset ~= nil
                and not UI.ListColumnRightAligned(entry) then
                entry.headAtInset = true
            end
            -- The lowest drop rank still shown that holds its shrinking back.
            local after = column.shrinksAfterDrops
            if after == true then
                entry.shrinkWait = rank + 1
            elseif positive(after) ~= nil then
                entry.shrinkWait = DROP_ORDER_RANK - math.floor(positive(after))
            end
            entry.floor = minWidth or (weight ~= nil and positive(column.min) or nil)
            if figures ~= nil then
                entry.width = figuresWidth(entry, settlingTight)
            elseif sample ~= nil then
                entry.width = sampledWidth(entry, iconSize)
            end
            if column.floorSample ~= nil then
                entry.floorSample, entry.minFloor = column.floorSample, minWidth
                entry.floorCap = weight ~= nil and positive(column.min) or nil
                if entry.shrinkWait ~= nil then
                    entry.held = sampledFloor(entry, iconSize)
                else
                    entry.floor = sampledFloor(entry, iconSize) or entry.floor
                end
            end
            if type(column.want) == "string" or type(column.want) == "function" then
                entry.want = column.want
                measureWant(entry, iconSize)
            end
            settleBounds(entry)
            out[#out + 1] = entry
        end
    end
    settlingTight = false
    return out
end

-- ── What a declaration measures, for a surface that sizes itself from one ───
--
-- UI.ListDeclaredWidth(columns[, iconSize[, tight]]) -> width
--   The whole table at its declared widest: every column at its width (a flex column
--   at its floor), the gaps, the figure leads and insets between them, both gutters
--   and the scrollbar's band. What a list needs to show every column uncut. `tight`
--   measures the money columns in the compact form (UI.ListMoneyTight says where a list
--   draws it).
--
-- It uses the normalisation and probes a list runs on its set, so a surface never keeps
-- a second copy of the arithmetic; call it at declaration and on a scale broadcast,
-- never in a bind.
--
-- UI.ListMoneyNeeds(columns[, iconSize]) -> needs
--   What the set needs across at its floors in each money form, whole and after each
--   column the layout drops, in its drop order. Measured once per declaration; call it
--   again on a scale broadcast.
-- UI.ListMoneyTightFor(needs, width[, room]) -> tight
--   THE LIST'S MONEY FORM, the one rule every list draws by, at any width: the space after
--   each coin, but where the spaces would cost a column in `room` (the width, less a
--   search box in the header): compact (each coin set against the next figure) wherever
--   the spaced form would drop a column the compact form keeps, run through the layout's
--   own drop order, and where the spaces would cut a column the layout never drops and the
--   compact form cuts less. Where both forms keep the same columns the spaces stay, unless
--   they would take room a flex column's words want (its `want`). The
--   needs are the declaration's, never what the list draws now, so one width has one
--   answer and a resize never flaps at a boundary.
-- UI.ListMoneyTight(columns, width[, iconSize[, reserve]]) -> tight
--   The rule over a declaration, measured as a list measures it.

-- A normalized money column's width in the money form `tight`, from the floor it keeps
-- whatever the form (normalizeColumns and settleBounds, read in reverse).
local function moneyNeed(column, tight)
    if column.figures ~= nil then return figuresWidth(column, tight) end
    local money = moneyWidthIn(tight)
    local own
    if column.flex ~= nil then
        own = column.floor or (column.sample ~= nil and column.sampled) or column.declared or 0
    elseif column.sample ~= nil then
        own = column.sampled or 0
    elseif column.measured then
        own = 0
    else
        return column.width
    end
    return own > money and own or money
end

-- What a set normalized in the form `setTight` needs across in the form `tight`, its
-- columns at their declared widths, or at their floors (`least`: the layout's test before
-- it drops a column). A column `gone` marks by its index takes nothing.
-- A fixed column's floor: one that `shrinksAfterDrops` keeps its `floorSample` floor
-- (`held`; with none, its width) while `waiting` on a column still shown.
local function heldLeast(column, waiting)
    if not waiting then return column.lo end
    if column.held == nil then return column.width end
    return math.max(column.lo, math.min(column.held, column.width))
end

-- `column`'s floor in `set` with the columns `gone` marks set aside.
local function setLeast(set, column, gone)
    local waiting = false
    if column.shrinkWait ~= nil then
        for j = 1, #set do
            if not (gone ~= nil and gone[j]) and set[j].rank >= column.shrinkWait then
                waiting = true
            end
        end
    end
    return heldLeast(column, waiting)
end

local function setNeed(set, setTight, tight, least, gone)
    local other = (setTight == true) ~= (tight == true)
    local width = UI.LIST_LEFT_GUTTER
    local previous = nil
    for i = 1, #set do
        local column = set[i]
        if not (gone ~= nil and gone[i]) then
            if previous ~= nil then
                width = width + UI.LIST_COLUMN_GAP + UI.ListColumnLead(column, previous)
            end
            local own
            if other and column.cell == "money" then
                own = moneyNeed(column, tight)
            elseif column.flex ~= nil then
                own = column.lo
            elseif least then
                own = setLeast(set, column, gone)
            else
                own = column.width
            end
            width = width + (column.inset or 0) + own
            previous = column
        end
    end
    return width + UI.LIST_RIGHT_GUTTER + (UI.SCROLLBAR_WIDTH or 12)
end

-- The set's needs into `needs` (its one array reused), every column at its floor, in the
-- layout's own drop order (layoutColumns' victim: the highest rank, the later of equals):
-- `at[2k + 1]` spaced and `at[2k + 2]` compact with the first k droppable columns set
-- aside, for k from 0 to `drops`. `fs`/`fc` are the whole set, `ks`/`kc` the columns that
-- never drop. The columns are only read; what is set aside is marked in a scratch shared
-- by every call (nothing here calls out), so a needs table a caller keeps holds one array.
local dropScratch = { gone = {}, order = {} }

local function fillMoneyNeeds(set, setTight, needs)
    local gone, order = dropScratch.gone, dropScratch.order
    local at = needs.at or {}
    needs.at = at
    local drops = 0
    for i = 1, #set do
        gone[i] = false
        if set[i].rank > 0 then
            local slot = drops + 1
            while slot > 1 and set[order[slot - 1]].rank <= set[i].rank do
                order[slot] = order[slot - 1]
                slot = slot - 1
            end
            order[slot] = i
            drops = drops + 1
        end
    end
    -- `wx[k + 1]`: what the kept columns' words (`want`) ask for over their floors.
    local wx = needs.wx or {}
    needs.wx = wx
    for k = 0, drops do
        if k > 0 then gone[order[k]] = true end
        at[2 * k + 1] = setNeed(set, setTight, false, true, gone)
        at[2 * k + 2] = setNeed(set, setTight, true, true, gone)
        local extra = 0
        for i = 1, #set do
            local column = set[i]
            if not gone[i] then
                local short = wantWidth(column) - column.lo
                if short > 0 then extra = extra + short end
            end
        end
        wx[k + 1] = extra
    end
    for k = drops + 2, #wx do wx[k] = nil end
    for k = 2 * drops + 3, #at do at[k] = nil end
    for i = 1, #gone do gone[i] = nil end
    for k = 1, #order do order[k] = nil end
    needs.drops = drops
    needs.fs, needs.fc = at[1], at[2]
    needs.ks, needs.kc = at[2 * drops + 1], at[2 * drops + 2]
    return needs
end

function UI.ListMoneyNeeds(columns, iconSize)
    if type(columns) ~= "table" then return nil end
    return fillMoneyNeeds(normalizeColumns(columns, iconSize, false), false, {})
end

-- Where the spaced form holds at drop `k` (its need `need`): compact all the same when the
-- spaces would take room a kept flex column's words want (`want`), which compact hands it.
local function wordsShort(needs, k, need, compact, room)
    local wx = needs.wx
    local extra = type(wx) == "table" and tonumber(wx[k + 1]) or 0
    return extra > 0 and compact < need and need + extra > room
end

function UI.ListMoneyTightFor(needs, width, room)
    width = tonumber(width)
    if width == nil or type(needs) ~= "table" or type(needs.fs) ~= "number" then
        return false
    end
    room = tonumber(room) or width
    if needs.fs <= room then return wordsShort(needs, 0, needs.fs, needs.fc, room) end
    local at, drops = needs.at, tonumber(needs.drops)
    if type(at) == "table" and drops ~= nil then
        -- The first drop at which either form holds: compact where only it holds there.
        for k = 0, drops do
            if at[2 * k + 1] <= room then
                return wordsShort(needs, k, at[2 * k + 1], at[2 * k + 2], room)
            end
            if at[2 * k + 2] <= room then return true end
        end
    elseif needs.fc <= room then
        return true
    end
    return needs.ks > room and needs.kc < needs.ks
end

function UI.ListDeclaredWidth(columns, iconSize, tight)
    if type(columns) ~= "table" then return nil end
    return setNeed(normalizeColumns(columns, iconSize, tight), tight, tight)
end

function UI.ListMoneyTight(columns, width, iconSize, reserve)
    width = tonumber(width)
    if width == nil or type(columns) ~= "table" then return false end
    return UI.ListMoneyTightFor(UI.ListMoneyNeeds(columns, iconSize), width,
        width - (tonumber(reserve) or 0))
end

-- ONE PANE, ONE MONEY FORM: the lists and bars that draw money on one pane (up to three,
-- nil for none) take the compact form where any of them needs it, each held to it, and the
-- pane's own figures beside them spell what this answers.
local function needsTightMoney(drawer)
    if type(drawer) ~= "table" or type(drawer.MoneyNeedsTight) ~= "function" then return false end
    local ok, needs = pcall(drawer.MoneyNeedsTight, drawer)
    return ok and needs == true
end

local function holdTightMoney(drawer, tight)
    if type(drawer) == "table" and type(drawer.HoldMoneyTight) == "function" then
        pcall(drawer.HoldMoneyTight, drawer, tight)
    end
end

function UI.PaneMoneyTight(a, b, c)
    local tight = needsTightMoney(a) or needsTightMoney(b) or needsTightMoney(c)
    holdTightMoney(a, tight)
    holdTightMoney(b, tight)
    holdTightMoney(c, tight)
    return tight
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

-- A search box in the header strip sits over the columns' right end, so the columns leave
-- it the room; a box in a strip of its own reserves nothing.
local function searchReserve(list)
    if list.search == nil or not list._searchInHeader or not list._filterable then
        return 0
    end
    return (list._searchWidth or 0) + UI.LIST_COLUMN_GAP
end

-- The money form the list draws `set` (normalized in the list's present form) in at its
-- width now: UI.ListMoneyTight's rule, over the room its columns have (latched as the
-- list's own need), or compact while the pane it stands in holds it so (HoldMoneyTight).
local function moneyFormOf(list, set)
    local w = listWidth(list)
    if w == nil then return list._tightMoney == true or list._moneyHold == true end
    local own = false
    if set ~= nil then
        list._moneyNeeds = fillMoneyNeeds(away.kept(list, set), list._tightMoney == true,
            list._moneyNeeds or {})
        own = UI.ListMoneyTightFor(list._moneyNeeds, w, w - searchReserve(list))
    end
    list._ownTight = own
    return own or list._moneyHold == true
end

-- Every money cell the list built redraws in the form.
local function retightCells(list, tight)
    for slot = 1, #list._rows do
        local pool = list._rows[slot]._cellPool
        local money = pool and pool.money
        if money ~= nil then
            for i = 1, #money do
                local cell = money[i]
                if type(cell.SetTight) == "function" then cell:SetTight(tight) end
            end
        end
    end
end

-- A list whose width, room or set moves it across the rule takes the other money form: its
-- money columns settle at that form's measurement (a new `set` is measured again by its
-- caller) and every money cell it built redraws.
followMoneyForm = function(list, set)
    local tight = moneyFormOf(list, set or list._columns)
    if (list._tightMoney == true) == tight then return false end
    list._tightMoney = tight
    if set == nil then followMeasuredWidths(list) end
    retightCells(list, tight)
    return true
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

-- THE LAST RESORT, when nothing declared can drop and the floors still do not fit: every
-- shrinking column to its floor, then flex and word columns cut below theirs (rightmost
-- first); a figure is NEVER cut (money loses denominations, a count digits). Answers the
-- deficit left.
local function cutWords(columns, deficit)
    for i = #columns, 1, -1 do
        if deficit <= 0 then break end
        local column = columns[i]
        local figure = column.cell == "money" or column.cell == "num"
            or column.cell == "moneyMark" or column.figure == true
        if column.shown and not figure
            and (column.flex or column.cell == "text" or column.cell == "item"
                or column.cell == "glyph") then
            local least = tonumber(column.figure) or LAST_RESORT_WIDTH
            if least < LAST_RESORT_WIDTH then least = LAST_RESORT_WIDTH end
            local room = column.w - least
            if room > 0 then
                local cut = room < deficit and room or deficit
                column.w = column.w - cut
                deficit = deficit - cut
            end
        end
    end
    return deficit
end

-- THE WORD GUTTER: a column of words (text, an item's name, a badge's word) laid flush left,
-- followed by another flush-left column, keeps UI.LIST_TEXT_GUTTER between its words and
-- that column's, so two runs of words never read as one. What the gap, lead and inset do
-- not already give is laid after the column (its tail, in the list's own `_tails` by the
-- column's index) out of the width the layout has to spare, left to right, before any
-- column grows, and only where that room is twice what the gutters take. It never drops a
-- column nor narrows one below what its declaration asks: a table packed to its floors, or
-- near them, keeps the plain gap. Answers what is left for the columns.
UI.LIST_TEXT_GUTTER = 12
local WORD_CELLS = { text = true, item = true, badge = true, glyph = true }

-- What every word gutter of the shown columns would take.
local function tailsWanted(columns)
    local previous, wanted = nil, 0
    for i = 1, #columns do
        local column = columns[i]
        if column.shown then
            if previous ~= nil and WORD_CELLS[previous.cell]
                and not UI.ListColumnRightAligned(previous)
                and not UI.ListColumnRightAligned(column) then
                local short = UI.LIST_TEXT_GUTTER - UI.LIST_COLUMN_GAP
                    - UI.ListColumnLead(column, previous) - (column.inset or 0)
                if short > 0 then wanted = wanted + short end
            end
            previous = column
        end
    end
    return wanted
end

local function giveTails(columns, tails, surplus)
    -- Never out of the room a flex column's words want (`want`).
    local kept, measured = 0, nil
    for i = 1, #columns do
        local column = columns[i]
        if column.shown and column.flex then
            local short = wantWidth(column) - column.w
            if short > 0 then kept = kept + short end
            measured = column.wantW ~= nil and measured ~= false
        end
    end
    -- Only out of room to spare twice over, unless every growing column's words are
    -- measured (`want`, kept above): one unmeasured keeps as much again for its words, so
    -- a gutter is not what cuts a name.
    if surplus - kept < (measured and 1 or 2) * tailsWanted(columns) then return surplus end
    local previous, at = nil, nil
    for i = 1, #columns do
        local column = columns[i]
        if column.shown then
            if previous ~= nil and surplus >= 1 and WORD_CELLS[previous.cell]
                and not UI.ListColumnRightAligned(previous)
                and not UI.ListColumnRightAligned(column) then
                local short = UI.LIST_TEXT_GUTTER - UI.LIST_COLUMN_GAP
                    - UI.ListColumnLead(column, previous) - (column.inset or 0)
                if short > 0 then
                    local give = short < surplus and short or floor(surplus)
                    tails[at] = give
                    surplus = surplus - give
                end
            end
            previous, at = column, i
        end
    end
    return surplus
end

-- A flex column short of its words (`want`; an item's name alone, its icon yields) takes
-- what a fixed column holds past the words its own rows say (a `floorSample` floor),
-- rightmost first, whole units: room for words not on screen goes to words that are.
local function settleWants(columns)
    for i = 1, #columns do
        local column = columns[i]
        local short = column.shown and column.flex and column.wantW ~= nil
            and column.wantW - column.w or 0
        for j = #columns, 1, -1 do
            if short <= 0 then break end
            local giver = columns[j]
            if giver.shown and not giver.flex and giver.floorSample ~= nil
                and giver.w > giver.lo then
                local give = math.min(giver.w - giver.lo, math.ceil(short))
                giver.w = giver.w - give
                column.w = column.w + give
                short = short - give
            end
        end
    end
end

-- The floor a shown fixed column may shrink to now (nil: a flex column).
local function shrinkFloor(columns, column)
    if column.flex then return nil end
    local waiting = false
    if column.shrinkWait ~= nil then
        for i = 1, #columns do
            local other = columns[i]
            if other.shown and other.rank >= column.shrinkWait then waiting = true end
        end
    end
    return heldLeast(column, waiting)
end

-- Every shown column's x and width for the list's width. While they do not fit: fixed
-- columns with a `minWidth` shrink toward it; the highest drop rank is DROPPED (hidden) and
-- the pass repeats; with nothing left to drop, the last resort cuts word columns, then
-- drops the rightmost but the first, so no cell is laid past the edge. When they fit, flex
-- columns share the rest to their ceilings, then fixed columns with a `maxWidth`. A
-- dropped column returns when the width allows. `held`, a column laid as dropped. Answers
-- whether a fixed column shrank under its width to fit. On a size change, never in a bind.
local function fitColumns(list, columns, tails, width, held)
    local squeezed = false
    local hidden = away.of(list, columns)
    for i = 1, #columns do
        local column = columns[i]
        column.shown = column ~= held and not (hidden ~= nil and hidden[column.key] == true)
        column.forced = nil
        column.w = column.flex and column.lo or column.width
        tails[i] = 0
    end
    for i = #columns + 1, #tails do tails[i] = nil end
    if width ~= nil then
        for _ = 1, #columns + 1 do
            local available, n = columnRoom(list, columns, width)
            local need, slack = 0, 0
            for i = 1, #columns do
                local column = columns[i]
                if column.shown then
                    column.w = column.flex and column.lo or column.width
                    need = need + column.w
                    local least = shrinkFloor(columns, column)
                    if least ~= nil then slack = slack + (column.width - least) end
                end
            end
            if need <= available then
                local left = grow(columns, giveTails(columns, tails, available - need), true)
                grow(columns, left, false)
                break
            end
            local deficit = need - available
            if slack >= deficit then
                -- Fixed columns that may shrink give the deficit back in proportion
                -- to what each can give, floored so the sum never overshoots: those that
                -- shrink first (`shrinksFirst`) before the rest.
                local first = 0
                for i = 1, #columns do
                    local column = columns[i]
                    local least = column.shown and column.shrinksFirst
                        and shrinkFloor(columns, column) or nil
                    if least ~= nil and column.width > least then
                        first = first + (column.width - least)
                    end
                end
                local early = first < deficit and first or deficit
                local rest = deficit - early
                squeezed = true
                for i = 1, #columns do
                    local column = columns[i]
                    local least = column.shown and shrinkFloor(columns, column) or nil
                    if least ~= nil and column.width > least then
                        local keep
                        if column.shrinksFirst then
                            keep = 1 - early / first
                        else
                            keep = 1 - rest / (slack - first)
                        end
                        column.w = least + floor((column.width - least) * keep)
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
        settleWants(columns)
    end
    return squeezed
end

-- Whether a shown flex column draws narrower than its words (`want`, the icon aside).
local function wordsCut(columns)
    for i = 1, #columns do
        local column = columns[i]
        if column.shown and column.flex and column.wantW ~= nil
            and column.w + 0.5 < column.wantW then
            return true
        end
    end
    return false
end

-- Which of `columns` stand at `width`, each laid (fitColumns). A `yields` column standing only
-- by a fixed column's shrink gives way where the words are cut beside it and whole without it;
-- one that yields to "words" gives way there whatever it stands by.
local function fitShown(list, columns, tails, width)
    local squeezed = fitColumns(list, columns, tails, width, nil)
    if wordsCut(columns) then
        local held = nil
        for i = 1, #columns do
            local column = columns[i]
            if column.shown and ((squeezed and column.yields) or column.yieldsWords) then held = column end
        end
        if held ~= nil then
            fitColumns(list, columns, tails, width, held)
            if wordsCut(columns) then fitColumns(list, columns, tails, width, nil) end
        end
    end
end

--- The keys `declared` would show in `list` at its width now, in the money form the list would
--- draw it in, laid as a set handed over is laid; nothing on the list moves. A caller that holds
--- its columns' measures asks it before handing a set over. nil with no width. Then the width
--- each shown key would be laid at. `atWidth` asks for that width, one the list is not laid at yet.
function UI.ListShownFor(list, declared, atWidth)
    local width = type(list) == "table" and (tonumber(atWidth) or listWidth(list)) or nil
    if type(declared) ~= "table" or width == nil then return nil end
    local iconSize = iconSizeFor(list)
    local set = normalizeColumns(declared, iconSize, list._tightMoney)
    local tight = list._moneyHold == true or UI.ListMoneyTightFor(
        fillMoneyNeeds(away.kept(list, set), list._tightMoney == true, {}), width,
        width - searchReserve(list))
    if tight ~= (list._tightMoney == true) then set = normalizeColumns(declared, iconSize, tight) end
    fitShown(list, set, {}, width)
    local shown, widths = {}, {}
    for i = 1, #set do
        if set[i].shown then shown[set[i].key], widths[set[i].key] = true, set[i].w end
    end
    return shown, widths
end

local function layoutColumns(list)
    local columns = list._columns
    if columns == nil then return false end
    local tails = list._tails
    local width = listWidth(list)
    fitShown(list, columns, tails, width)
    local x = UI.LIST_LEFT_GUTTER
    local dropped = 0
    local previous = nil
    for i = 1, #columns do
        local column = columns[i]
        -- THE ICON YIELDS TO THE NAME: an item column too narrow for its words (`want`)
        -- beside the icon draws them without it.
        column.bare = column.wantIcon ~= nil and column.w ~= nil
            and column.w - column.wantIcon + 0.5 < column.wantW or nil
        if column.shown then
            x = x + UI.ListColumnLead(column, previous) + (column.inset or 0)
            previous = column
            column.x = x
            x = x + column.w + UI.LIST_COLUMN_GAP + tails[i]
        else
            dropped = dropped + 1
        end
    end
    -- Read by every bind (hideDroppedCells), so a list that dropped nothing pays
    -- one comparison per row for it.
    list._dropped = dropped
    return true
end

-- ── Columns the player hides (Retail and WoW Forever) ──────────────────────────
--
-- A list built with `columnsId` offers, on a right-click of its header, the kit's menu with a
-- check line for each column it may hide: never its first column, an item column, one with
-- no caption or one its declaration marks `required` (a figure's age, which the price rule
-- has every figure name). The profile keeps them (`db.profile.listColumns`,
-- `{ [columnsId] = "key,key" }`, at most UI.LIST_COLUMNS_MAX_LISTS lists): a hidden column is
-- laid out as a dropped one, its room going to the flex columns, and an order by it gives
-- way to the list's declared order, else to its first column's.
UI.LIST_COLUMNS_MAX_LISTS = 16
UI.LIST_COLUMNS_MAX_BYTES = 255

function away.offered(list)
    return BBB.FIRST_OPEN == true and type(list) == "table" and list._columnsId ~= nil
        and not list._headless
end

function away.store()
    local db = BBB.db
    if type(db) ~= "table" then return nil end
    local ok, raw = pcall(function() return db.profile.listColumns end)
    if ok and type(raw) == "table" then return raw end
    return nil
end

-- The keys the profile hides from `list`, as a set.
function away.read(list)
    local set = {}
    if not away.offered(list) then return set end
    local raw = away.store()
    local text = raw and raw[list._columnsId]
    if type(text) ~= "string" or #text > UI.LIST_COLUMNS_MAX_BYTES then return set end
    for key in text:gmatch("[^,]+") do set[key] = true end
    return set
end

-- Whether the column at `i` of `columns` may be hidden.
function away.hideable(columns, i)
    local column = columns[i]
    if i <= 1 or column.cell == "item" or column.required then return false end
    local caption = captionText(column)
    return type(caption) == "string" and caption ~= ""
end

-- The keys of `columns` hidden from `list` that may be hidden, as a set; nil for none.
function away.of(list, columns)
    if type(list) ~= "table" or type(columns) ~= "table" then return nil end
    -- Read on the first layout that asks, and again after any change (away.set), so two lists
    -- under one id follow each other.
    if list._away == nil or list._awayGen ~= away.gen then
        list._away, list._awayGen = away.read(list), away.gen
    end
    local set = list._away
    if next(set) == nil then return nil end
    local out = nil
    for i = 1, #columns do
        if set[columns[i].key] and away.hideable(columns, i) then
            out = out or {}
            out[columns[i].key] = true
        end
    end
    return out
end

function away.hides(list, key)
    local out = away.of(list, list._columns)
    return out ~= nil and out[key] == true
end

--- Whether the player hid column `key` of `list` (Retail and WoW Forever): a surface that
--- orders or lays its own column set reads it, so a column the player hid is neither its
--- order nor dropped from what it hands the list.
function UI.ListColumnHidden(list, key)
    return away.offered(list) and away.hides(list, key) or false
end

-- `set` less the columns hidden from `list`; `set` itself where none is.
function away.kept(list, set)
    local out = away.of(list, set)
    if out == nil then return set end
    local kept = {}
    for i = 1, #set do
        if not out[set[i].key] then kept[#kept + 1] = set[i] end
    end
    return kept
end

-- A head's click: on a list that hides columns, the right button opens their menu and the
-- left one sorts where the column sorts.
function away.click(list, header, click)
    if not away.offered(list) then
        call(header, "SetScript", "OnClick", click)
        return
    end
    header._sortPress = click
    if not header._awayWired then
        header._awayWired = true
        call(header, "RegisterForClicks", "LeftButtonUp", "RightButtonUp")
    end
    call(header, "SetScript", "OnClick", away.press)
end

function away.press(header, button)
    if button == "RightButton" then
        away.menu(header._list)
        return
    end
    if header._sortPress ~= nil then header._sortPress(header, button) end
end

-- The menu at the pointer: a line for each column of the shown set the list may hide, ticked
-- while it shows. Answers whether it opened.
function away.menu(list)
    local columns = type(list) == "table" and list._columns or nil
    if columns == nil or type(UI.Menu) ~= "function" then return false end
    local entries = { { kind = "title",
        text = function() return label("UI_LIST_COLUMNS", "Columns") end } }
    for i = 1, #columns do
        if away.hideable(columns, i) then
            local column = columns[i]
            local key = column.key
            entries[#entries + 1] = { kind = "check",
                text = function() return captionText(column) or key end,
                checked = function() return not away.hides(list, key) end,
                onToggle = function(on) away.set(list, key, not on) end }
        end
    end
    if #entries == 1 then return false end
    list._columnMenu = list._columnMenu or UI.Menu(list, {})
    return list._columnMenu ~= nil and list._columnMenu:Open(entries) == true
end

-- One column hidden or shown again: the profile written whole, the list laid out at once.
function away.set(list, key, hide)
    local db = BBB.db
    if type(db) ~= "table" or not away.offered(list) or key:find(",", 1, true) then
        return false
    end
    local set = away.read(list)
    set[key] = hide and true or nil
    local keys = {}
    for k in pairs(set) do keys[#keys + 1] = k end
    table.sort(keys)
    local text = keys[1] ~= nil and table.concat(keys, ",") or nil
    if text ~= nil and #text > UI.LIST_COLUMNS_MAX_BYTES then return false end
    local copy, lists = {}, 0
    for id, held in pairs(away.store() or {}) do
        if id ~= list._columnsId then
            copy[id] = held
            lists = lists + 1
        end
    end
    if text ~= nil and lists >= UI.LIST_COLUMNS_MAX_LISTS then return false end
    copy[list._columnsId] = text
    if next(copy) == nil then copy = nil end
    if not pcall(function() db.profile.listColumns = copy end) then return false end
    away.gen = (away.gen or 0) + 1
    list._away, list._awayGen = away.read(list), away.gen
    away.relay(list)
    return true
end

-- The list laid out again over what the player hides, as a resize lays it, and an order by
-- a column it now hides given up for the declared one, else the first column's.
function away.relay(list)
    if list._columns == nil then return end
    followMeasuredWidths(list, true)
    list:Layout()
    local provider = list._provider
    if list._sortKey ~= nil and away.hides(list, list._sortKey) and provider ~= nil then
        list._sortKey, list._sortDir, list._sortMarkOnly = nil, nil, nil
        if not applyDeclaredSort(list, provider) then
            local first = list._columns[1]
            if first ~= nil and first.sortable ~= false and type(provider.sort) == "function" then
                local ok, accepted = pcall(provider.sort, provider, first.key, "asc")
                if ok and accepted ~= false then list._sortKey, list._sortDir = first.key, "asc" end
            end
        end
        list._sortedAt = provider.cache and provider.cache._reindexed or nil
        paintHeaders(list)
    end
    list._generation = list._generation + 1
    list._resumeAt = nil
    refreshGuarded(list)
end

-- ── UI.ScrollFade ───────────────────────────────────────────────────────────
--
-- UI.ScrollFade(viewport, groundToken[, opts]) -> fade
--   For a page that scrolls in `viewport`: where the viewport cuts it and more lies beyond
--   an edge, the last UI.SCROLL_FADE_HEIGHT units at that edge fade into `groundToken` (the
--   tone behind the viewport), so no line is sliced mid-glyph. One band per edge, made
--   here, lifted over the page and off the mouse, and only shown or hidden after:
--     fade:Update(moreAbove, moreBelow)  each edge's band shown while more lies that way;
--                                        answers whether either moved
--     fade:Shown() -> above, below
--   opts: height (UI.SCROLL_FADE_HEIGHT), lift (frame levels over the viewport's own,
--   UI.SCROLL_FADE_LIFT), grain (the token of the grain over that ground: each band carries
--   it, faded with the band, so the edge keeps the ground's texture). Nil for a viewport
--   that cannot hold a frame. A client that draws no gradient draws no band (the page is
--   cut as plainly as before).
UI.SCROLL_FADE_HEIGHT = 14
UI.SCROLL_FADE_LIFT = 20

local scrollFade = {}
scrollFade.__index = scrollFade

function scrollFade:Update(moreAbove, moreBelow)
    moreAbove, moreBelow = moreAbove == true, moreBelow == true
    local moved = false
    if self._above ~= moreAbove then
        self._above, moved = moreAbove, true
        call(self.top, moreAbove and "Show" or "Hide")
    end
    if self._below ~= moreBelow then
        self._below, moved = moreBelow, true
        call(self.bottom, moreBelow and "Show" or "Hide")
    end
    return moved
end

function scrollFade:Shown() return self._above, self._below end

-- One edge's band: the ground opaque at the viewport's edge, nothing at the inner side,
-- with the ground's grain over it faded alike.
function scrollFade.band(viewport, edge, token, height, level, grain)
    local band = createFrame("Frame", viewport)
    if band == nil then return nil end
    -- Scenery: it lies over the page's own words on purpose.
    band._decoration = true
    call(band, "EnableMouse", false)
    if level ~= nil then call(band, "SetFrameLevel", level) end
    call(band, "SetHeight", height)
    call(band, "SetPoint", edge .. "LEFT", viewport, edge .. "LEFT", 0, 0)
    call(band, "SetPoint", edge .. "RIGHT", viewport, edge .. "RIGHT", 0, 0)
    local above = edge == "TOP"
    band.fade = build("sheen", band, { token = token, top = above and 1 or 0,
        bottom = above and 0 or 1, blend = "BLEND", layer = "OVERLAY" })
    if grain ~= nil then
        band.grain = build("grain", band, { token = grain, top = above and 1 or 0,
            bottom = above and 0 or 1, layer = "OVERLAY", sublevel = -5 })
    end
    call(band, "Hide")
    return band
end

function UI.ScrollFade(viewport, groundToken, opts)
    if type(viewport) ~= "table" then return nil end
    if type(opts) ~= "table" then opts = {} end
    local token = type(groundToken) == "string" and groundToken or "bg.window"
    local height = tonumber(opts.height) or UI.SCROLL_FADE_HEIGHT
    local level = nil
    if type(viewport.GetFrameLevel) == "function" then
        local ok, base = pcall(viewport.GetFrameLevel, viewport)
        if ok and type(base) == "number" then
            level = base + (tonumber(opts.lift) or UI.SCROLL_FADE_LIFT)
        end
    end
    local grain = type(opts.grain) == "string" and opts.grain or nil
    local top = scrollFade.band(viewport, "TOP", token, height, level, grain)
    local bottom = scrollFade.band(viewport, "BOTTOM", token, height, level, grain)
    if top == nil or bottom == nil then return nil end
    return setmetatable({ top = top, bottom = bottom, _above = false, _below = false },
        scrollFade)
end

-- ── UI.List ─────────────────────────────────────────────────────────────────

-- THE EMPTY STATE IS REQUIRED: `emptyState` (a UI.StateView model) or `sectionId` (the
-- shell's sentence for that section, UI.StateModel from Window.lua, which loads later, so
-- read at build and feature-detected); a list given neither is not built. `emptyState =
-- {}` is a stated choice: the pane around the list renders its own empty sentence.
local function emptyStateFor(opts)
    if type(opts.emptyState) == "table" then return opts.emptyState end
    if opts.sectionId ~= nil and type(UI.StateModel) == "function" then
        local ok, model = pcall(UI.StateModel, "empty", opts.sectionId)
        if ok and type(model) == "table" then return model end
    end
    return nil
end

-- A scale broadcast moved the pixel grid (the theme already re-sized every hairline and
-- re-cut the well): the row grounds and the select marks follow the well's corner, the
-- sort glyphs the grid, and the pool is re-sized only where the row pitch moved with it.
local function followPixelGrid(list)
    if settleGroundInset(list) then positionHeaders(list) end
    for _, header in pairs(list._headerPool) do sizeSortMark(header) end
    local _, pitch = rowPitch(list)
    if pitch == list._rowHeight then return false end
    resizePool(list)
    for slot = 1, #list._rows do positionCells(list, list._rows[slot]) end
    list._generation = list._generation + 1
    list._resumeAt = nil
    refreshGuarded(list)
    return true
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
    -- Built UNSIZED and UNANCHORED, so the size script below is in place before the frame
    -- has a size and the client's first layout reaches it.
    --
    -- THE WELL: every list sits in a recessed, rounded well (Theme.material "well") that
    -- fills its frame, unless its caller says it already sits in one (`bg = false`). A
    -- token of its own (`bg`) is the well's ground. Where the art cannot draw, the flat
    -- arm keeps the recipe's edge (`border` a token of its own, false for none), on a
    -- frame lifted over the rows so a full window of rows cannot paint over it.
    local framed = opts.bg == false
    local edgeToken = type(opts.border) == "string" and opts.border or nil
    local frame = UI.Frame(parent, {})
    if frame == nil then return nil end
    if not framed then
        local material = materials()
        local ok, well = false, nil
        if material ~= nil and type(material.surface) == "function" then
            -- No grain: the well's floor is every other row's ground, under its words. The
            -- left shade as deep as the corner the row grounds stand in by (groundInset).
            ok, well = pcall(material.surface, frame, "well", { grain = false,
                sideDepth = "corner" })
        end
        if ok and type(well) == "table" then
            frame.well = well
            if type(opts.bg) == "string" and well.parts.fill ~= nil then
                well.parts.fill:Paint(opts.bg)
            end
            if well.flat then
                local recipe = themeMaterial("well")
                if edgeToken == nil and opts.border ~= false then
                    edgeToken = recipe and recipe.flatEdge or "line.hard"
                end
                -- The recipe's own edge lies under the rows; the lifted one stands for it.
                if frame._borderPath ~= nil and type(UI.Theme) == "table"
                    and type(UI.Theme.paintBorder) == "function" then
                    pcall(UI.Theme.paintBorder, frame, "line.hard", 0)
                end
            else
                edgeToken = nil
            end
        else
            -- No material module at all: the flat ground the kit always drew.
            frame.bgTexture = createTexture(frame, "BACKGROUND")
            if frame.bgTexture ~= nil then
                call(frame.bgTexture, "SetAllPoints", frame)
                paintTexture(frame.bgTexture, type(opts.bg) == "string" and opts.bg
                    or "bg.well")
            end
            if edgeToken == nil and opts.border ~= false then edgeToken = "line.hard" end
        end
    else
        edgeToken = nil
    end
    -- The list draws its own floor, so its rows draw only the stripe (buildRow).
    frame._floored = frame.well ~= nil or frame.bgTexture ~= nil
    wellRoom.build(frame)

    frame._rows = {}
    frame._tails = {}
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
    -- `opts.stateFill`: a state keeps the list's whole card (placeStateView). NeedHeight
    -- still answers the state's own height, for a stack that fits the list to it.
    frame._stateFill = opts.stateFill == true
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
    -- `opts.itemHover = false`: a row's hover shows only its cut-short text and the
    -- provider's own lines, never the item's tooltip. `"bare"`: the item's tooltip with
    -- none of the addon's own rows on it (a list that must not read as a price lookup).
    frame._itemHover = opts.itemHover ~= false
    frame._itemBare = opts.itemHover == "bare"
    frame._zebra = opts.zebra ~= false
    frame._declaredWidth = tonumber(opts.width)
    frame._selectionMode = opts.selectionMode or "single"
    frame._onActivate = type(opts.onActivate) == "function" and opts.onActivate or nil
    frame._onSelectionChanged = type(opts.onSelectionChanged) == "function"
        and opts.onSelectionChanged or nil
    -- `opts.onContext(id, index, row)`: a right-click on a row picks that row (never lets
    -- one go) and then calls it, for a list that offers a menu over its rows.
    frame._onContext = type(opts.onContext) == "function" and opts.onContext or nil
    -- `opts.onRowPress(id, index)`: a plain left click on a row of a list that picks none.
    frame._onRowPress = type(opts.onRowPress) == "function" and opts.onRowPress or nil
    -- `opts.keepsPick(id)`: answering true, a click on the row already picked keeps it picked
    -- and changes nothing, as the game's own lists do, rather than letting it go.
    frame._keepsPick = type(opts.keepsPick) == "function" and opts.keepsPick or nil
    -- `opts.columnsId`: the list's own name for the columns the player hides (away).
    frame._columnsId = type(opts.columnsId) == "string" and opts.columnsId or nil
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
    -- The report table is built ONCE and refilled, so reading the probe inside a
    -- measured window is not what the window measures.
    frame._probeReport = { structAlloc = 0, structAllocDelta = 0, ticks = 0 }
    frame._firstVisible, frame._lastVisible = 0, 0
    -- HOISTED HERE, once per list. Both callbacks are pure re-entries into the
    -- refresh and carry no per-turn state, so one object serves every turn the list
    -- will ever take; the counter's third site exists for the build that lost one.
    frame._continueFn = buildContinuation(frame)
    frame._coalesceFn = buildCoalesce(frame)

    local height = tonumber(opts.height) or 0
    local headers = opts.headers ~= false
    frame._headless = not headers
    frame._headerHeight = headers and themeRow("header", 22) or 0
    frame._bodyHeight = height - frame._headerHeight
    if frame._bodyHeight < 0 then frame._bodyHeight = 0 end

    -- Whether the client says a modifier key is held.
    frame._keyHeld = function(key)
        if type(key) ~= "function" then return false end
        local ok, down = pcall(key)
        return (ok and down) and true or false
    end

    -- A press laid over one of the row's cells takes the hover alone, so the row keeps every
    -- click (`row._cellPress`): the press, where it is shown and under the pointer, else nil.
    local function cellPressUnder(row)
        local press = row._cellPress
        if type(press) ~= "table" or type(press.IsMouseOver) ~= "function"
            or type(press.IsVisible) ~= "function" then
            return nil
        end
        local okShown, visible = pcall(press.IsVisible, press)
        local okOver, over = pcall(press.IsMouseOver, press)
        if okShown and visible == true and okOver and over == true then return press end
        return nil
    end

    -- ── The hoisted scripts ────────────────────────────────────────────────
    -- Built once per LIST and shared by every row (a closure per row would allocate per
    -- pool resize). THE ROW OWNS THE MOUSE: a modified click on a row holding an item goes
    -- to the client's link router first (shift links, ctrl dresses); a right-click on a
    -- list with a context hook picks the row and calls the hook; every other click
    -- toggles the row's selection. Both reads are feature-detected.
    frame._onRowClick = function(row, button)
        local list = row._list
        if list == nil then return end
        local modified, router = _G.IsModifiedClick, _G.HandleModifiedItemClick
        local held, okLink, chat, okDress, dress = false, false, nil, false, nil
        if type(modified) == "function" then
            okLink, chat = pcall(modified, "CHATLINK")
            okDress, dress = pcall(modified, "DRESSUP")
            -- With no action the client answers whether any modifier is held.
            local okAny, any = pcall(modified)
            held = ((okLink and chat) or (okDress and dress) or (okAny and any)) and true or false
        end
        -- A client that answers nothing there still says which keys are down.
        if not held then
            held = frame._keyHeld(_G.IsShiftKeyDown) or frame._keyHeld(_G.IsControlKeyDown)
                or frame._keyHeld(_G.IsAltKeyDown)
        end
        if type(modified) == "function" then
            if (okLink and chat) or (okDress and dress) then
                -- The row's item is read only for a modified click: its own cell's link,
                -- else the item its provider names.
                local cell = row._itemCell
                local link = cell ~= nil and type(cell.ItemLink) == "function"
                    and cell:ItemLink() or nil
                if link == nil and list._itemHover then
                    link = rowTooltip.providerLink(list, row)
                elseif link ~= nil then
                    link = rowTooltip.whole(link)
                end
                if link ~= nil then
                    -- The click is the link's whatever the router answers: the client's
                    -- inserter answers false wherever no chat line took the link, after
                    -- a box of ours took it and picked its item.
                    if type(router) == "function" then pcall(router, link) end
                    return
                end
            end
        end
        if row._id == nil then return end
        -- A plain left click under the pointer on a row's press is that press's; any other
        -- click there is the row's.
        local cellPress = (button == nil or button == "LeftButton") and not held and cellPressUnder(row) or nil
        if cellPress ~= nil then
            local click = cellPress:GetScript("OnClick")
            if type(click) == "function" then pcall(click, cellPress, "LeftButton") end
            return
        end
        if button == "RightButton" and list._onContext ~= nil then
            -- The menu acts on what the list shows selected, so the row is picked first.
            if list._selected[row._id] == nil then
                if list._selectionMode == "multi" then
                    list:ToggleSelection(row._id)
                else
                    list:SetSelection({ row._id })
                end
            end
            pcall(list._onContext, row._id, row._index, row)
            return
        end
        if list._keepsPick ~= nil and list._selected[row._id] ~= nil then
            local ok, keep = pcall(list._keepsPick, row._id)
            if ok and keep == true then return end
        end
        if list._onRowPress ~= nil and list._selectionMode == "none" and not held
            and (button == nil or button == "LeftButton") then
            pcall(list._onRowPress, row._id, row._index)
            return
        end
        list:ToggleSelection(row._id)
    end
    -- The hover: the row's wash, at once, the L1 repaint of its low cells, and the item
    -- tooltip, with ours-only dismissal.
    frame._onRowEnter = function(row)
        local list = row._list
        if list == nil then return end
        row._hovered = true
        if row.hover ~= nil and not row._blank then call(row.hover, "Show") end
        paintLowCells(list, row)
        if row._blank then return end
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.SetOwner) ~= "function" then return end
        -- A list built with `itemHover = false` takes the row's item as absent here.
        local cell = list._itemHover and row._itemCell or nil
        local link = cell ~= nil and type(cell.ItemLink) == "function" and cell:ItemLink() or nil
        local id = cell ~= nil and cell._itemId or nil
        row._hoverItemId = nil
        if link == nil and id == nil and list._itemHover then
            id, link = rowTooltip.providerItem(list, row)
            row._hoverItemId = id
        end
        if link == nil and id == nil then
            -- NO ITEM TO SHOW: the row carries the whole text of every cell the
            -- client cut short instead — a task's title standing in for an item the
            -- client cannot name yet, a website-authored name in a narrow column.
            -- Then the provider's own lines for the row, where it has any, under the
            -- provider's head for the row.
            local head = rowHead(list, row)
            local headKeys = list._provider and list._provider.hoverHeadKeys
            if type(headKeys) ~= "table" then headKeys = nil end
            local cut = showCutText(list, row, tip, head, headKeys)
            local lines = showHoverLines(list, row, tip, cut, (not cut) and head or nil)
            row._tooltipShown = (cut or lines) or nil
            return
        end
        rowTooltip.arm()
        if list._itemBare then rowTooltip.bare(row) end
        pcall(tip.SetOwner, tip, row, "ANCHOR_RIGHT")
        local shown = false
        row._settingTip = true
        if link ~= nil and type(tip.SetHyperlink) == "function" then
            shown = pcall(tip.SetHyperlink, tip, link)
        end
        if not shown and id ~= nil and type(tip.SetItemByID) == "function" then
            shown = pcall(tip.SetItemByID, tip, id)
        end
        row._settingTip = false
        if shown and type(tip.Show) == "function" then pcall(tip.Show, tip) end
        -- The provider's lines follow the item's own tooltip (which the row already
        -- owns, shown or not: SetOwner above took it), then the words it cut short.
        local lines = showHoverLines(list, row, tip, true)
        local cut = addCutText(list, row, tip)
        row._tooltipShown = (shown or lines or cut) and true or nil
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
            if ok and owner ~= nil then
                owner = rowTooltip.plain(owner)
                if owner == nil or owner ~= row then return end
            end
        end
        pcall(tip.Hide, tip)
    end
    frame._onRowActivate = function(row)
        local list = row._list
        if list == nil or list._onActivate == nil then return end
        if row._id == nil or row._index == nil then return end
        -- A double click on a row's press was that press's click, as its first was.
        if cellPressUnder(row) ~= nil then return end
        pcall(list._onActivate, row._id, row._index)
    end
    -- A head's click, guarded as UI.Button guards its own (a greyed head answers nothing).
    -- Silent, as the client's own auction-house heads are: the turned mark is the answer.
    -- A column opens on the order its provider's `firstSort` names for it ("desc" for one a
    -- reader wants highest first), else ascending; a press on the sorted column reverses it.
    frame._onHeaderClick = function(header)
        if type(header.IsUIEnabled) == "function" and not header:IsUIEnabled() then return end
        local list = header._list
        if list == nil then return end
        local key = header._columnKey
        local provider = list._provider
        local first = type(provider) == "table" and type(provider.firstSort) == "table"
            and provider.firstSort[key] == "desc" and "desc" or "asc"
        local direction = first
        if list._sortKey == key and list._sortDir == first then
            direction = first == "asc" and "desc" or "asc"
        end
        list:SortBy(key, direction)
    end

    frame.header = UI.Frame(frame, {
        height = frame._headerHeight,
        point = { { "TOPLEFT", frame, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", frame, "TOPRIGHT", 0, 0 } },
    })
    -- THE HEADER BAND: one raised band the well's width, rounded with the well's top and
    -- lit from above (bg.card, a ground no row uses, with the card's top lip), the
    -- captions on the rows' column grid (positionHeaders). The band's tone against the
    -- well is the edge: no rule under it. A band with a tab row standing on it
    -- (`headerOpensUp`) is square on top and has no lip, so a chosen tab of its tone opens
    -- into it with no light seam and no dark notch at a corner.
    if headers and frame.header ~= nil then
        local well = frame.well
        local recipe = themeMaterial("well")
        local radius = (well ~= nil and not well.flat and recipe and recipe.radius) or 0
        local opensUp = opts.headerOpensUp == true
        local card = themeMaterial("card")
        local chrome = themeMaterial("chrome")
        frame.headerBand = build("fill", frame.header, { token = card and card.ground
            or "bg.card", radius = opensUp and 0 or radius, corners = "top",
            lit = chrome and chrome.lit })
        if frame.headerBand ~= nil then
            if not opensUp then
                frame.headerLip = build("lip", frame.header, { token = card and card.lip
                    or "lip", radius = radius })
            end
        else
            frame.headerGround = createTexture(frame.header, "BACKGROUND")
            if frame.headerGround ~= nil then
                call(frame.headerGround, "SetAllPoints", frame.header)
                paintTexture(frame.headerGround, "bg.card")
            end
        end
    end

    -- The body runs the header's whole width. The scrollbar's band at its right is
    -- RESERVED by the column layout (spec 1.3), so the columns never jump when the
    -- bar appears; the rows' grounds reach across it while the bar is hidden and
    -- stop at it while it shows (positionRow, updateSlider), so a short list's zebra
    -- and hover end where the header does instead of a band short of it.
    local scrollbarWidth = UI.SCROLLBAR_WIDTH or 12
    frame._barWidth = scrollbarWidth
    frame._rowInset = 0
    -- A headless list's header has no height, and the game gives a frame of no height no
    -- rectangle: anything hung from it is never drawn. Its body hangs from the list.
    local above = headers and frame.header or nil
    frame.body = UI.Frame(frame, {
        height = frame._bodyHeight,
        point = { { "TOPLEFT", above or frame, above and "BOTTOMLEFT" or "TOPLEFT", 0, 0 },
            { "TOPRIGHT", above or frame, above and "BOTTOMRIGHT" or "TOPRIGHT", 0, 0 } },
    })
    if frame.body == nil then return nil end
    -- The partial row clips at the body's edge where the client can clip; elsewhere the
    -- refresh hides it.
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

    -- The themed scrollbar, in a LANE of its own over the band at the body's right: not a
    -- body child (pool censuses count those) and not a bare sibling (a control over a
    -- frame, which the layout census flags). `slider` stays its published name.
    frame.lane = UI.Frame(frame, {
        width = scrollbarWidth,
        point = { { "TOPRIGHT", frame.body, "TOPRIGHT", 0, 0 },
            { "BOTTOMRIGHT", frame.body, "BOTTOMRIGHT", 0, 0 } },
    })
    if frame.lane == nil then return nil end
    -- A list stands on a well, its own or its caller's, whose ground is the track's own:
    -- the track takes the panel's tone there so the channel shows.
    frame.scrollBar = UI.ScrollBar(frame.lane, {
        width = scrollbarWidth,
        point = { { "TOPLEFT", frame.lane, "TOPLEFT", 0, 0 },
            { "BOTTOMLEFT", frame.lane, "BOTTOMLEFT", 0, 0 } },
        onChange = function(offset) frame:ScrollTo(offset + 1) end,
        track = "bg.panel",
    })
    frame.slider = frame.scrollBar

    -- THE FLAT ARM'S EDGE, on a frame of its own ABOVE the rows. An edge drawn on the
    -- list's own frame sits under every child: the header's band would cover its top,
    -- and the rows its foot. A plain frame over the whole well, lifted past the rows'
    -- level, takes no mouse and draws nothing but its four one-pixel edges.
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
        wellRoom.show(list, nil)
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
        local columns = normalizeColumns(provider.columns, iconSizeFor(self),
            self._tightMoney)
        if #columns == 0 then return refuseProvider(self, NO_CACHE_MODEL) end
        -- The form is the new set's: measured again only where it moves.
        if followMeasuredWidths(self, columns) then
            columns = normalizeColumns(provider.columns, iconSizeFor(self), self._tightMoney)
        end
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
            -- THE REFRESH PATH: a surface hands back the provider it already gave, after
            -- refilling it, and the scroll, sort, filter and selection stay. The filter
            -- and the sort are RE-ISSUED (idempotent), FILTER FIRST since a setFilter may
            -- rebuild the index; the offset is clamped by the refresh.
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
            self._sortedAt = provider.cache._reindexed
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
            call(self.search, "SetQuery", "", true)
            if filterable then call(self.search, "Show") else call(self.search, "Hide") end
        end
        -- The box's room in the header comes and goes with the box.
        if wasFilterable ~= filterable and self._searchInHeader then
            followMeasuredWidths(self, true)
            self:Layout()
        end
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

    -- The hovered row's hover said again from what the row shows now, through the
    -- re-enter a rebind under a still pointer takes: for a surface that
    -- repainted its rows in place under a resting pointer (an age tick, a rebuilt model
    -- that kept the item in its slot), whose tooltip would otherwise keep the old words.
    -- Answers whether a row was hovered.
    function frame:Rehover()
        for slot = 1, #self._rows do
            local row = self._rows[slot]
            if row._hovered and row._visible ~= false then return rehover(self, row) end
        end
        return false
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

    -- The money form the list draws now (UI.ListMoneyTight), for figures beside it that
    -- spell money the table's way.
    function frame:MoneyTight() return self._tightMoney == true end
    -- The form the list's own rule asks for at its width, whatever the pane holds it to.
    function frame:MoneyNeedsTight()
        if self._ownTight ~= nil then return self._ownTight end
        return self._tightMoney == true and self._moneyHold ~= true
    end
    -- Held compact by the pane it stands in (UI.PaneMoneyTight), or let go to its own
    -- rule; answers whether the form it draws moved.
    function frame:HoldMoneyTight(hold)
        hold = hold == true
        if (self._moneyHold == true) == hold then return false end
        self._moneyHold = hold
        return followMeasuredWidths(self, true) == true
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
    local function indexForId(self, id)
        local provider = self._provider
        if provider == nil or id == nil then return nil end
        if type(provider.indexOfId) == "function" then
            local ok, index = pcall(provider.indexOfId, provider, id)
            if ok and tonumber(index) then return tonumber(index) end
        end
        local idFor = provider.idFor
        if type(idFor) ~= "function" then return nil end
        for i = 1, self._count do
            local ok, value = pcall(idFor, provider, i)
            if ok and value == id then return i end
        end
    end

    function frame:ScrollToId(id)
        local index = indexForId(self, id)
        if not index then return false end
        return self:ScrollTo(index)
    end

    -- Scroll just far enough to show a whole row. Only a jump to a known task
    -- may clear a search that hides it.
    function frame:RevealId(id, clearFilter)
        if id == nil then return false end
        local index = indexForId(self, id)
        if not index and clearFilter and self._filterable and self._filter and self._filter ~= "" then
            self:ClearSearch()
            self:Refresh()
            index = indexForId(self, id)
        end
        if not index then return false end
        local first = self._offsetRow + 1
        local whole = math.max(1, self._visible or 0)
        if index < first then return self:ScrollTo(index) end
        if index >= first + whole then return self:ScrollTo(index - whole + 1) end
        return true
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

    -- THE WELL HELD TO THE FRAME, for a list whose neighbour's surface runs to the same
    -- foot: the well always fills the frame now, so this records the caller's ask and
    -- moves nothing. Answers whether the ask changed.
    function frame:SetCardFill(on)
        on = on == true
        if (self._cardFill == true) == on then return false end
        self._cardFill = on or nil
        return true
    end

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

    -- The geometry seam: the pool is sized from the CURRENT height and the columns from
    -- the current width. A caller that owns the size (a UI.Stack fill slot) hands both
    -- here; a list following its frame hears them from OnSizeChanged (`fromClient`: only
    -- what is inside is sized).
    function frame:SetListSize(newWidth, newHeight, fromClient)
        local w, h = tonumber(newWidth), tonumber(newHeight)
        -- A SIZE HANDED OVER SUPERSEDES THE SELF-MEASUREMENT IT RACED: a stack-filled list
        -- hears one resize twice, and the caller's size is the newer fact, so the armed
        -- follow is told it has nothing to apply.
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
        end
        followMeasuredWidths(self, true)
        -- The well's corner is clamped by the frame's thinner side.
        if self.well ~= nil then self.well:Recut() end
        if settleGroundInset(self) then positionHeaders(self) end
        resizePool(self)
        self:Layout()
        self._generation = self._generation + 1
        self._resumeAt = nil
        local done = refreshGuarded(self)
        -- A wait kept on screen is not repainted by the refresh, and its place follows
        -- the new height all the same.
        placeStateView(self)
        return done
    end

    -- The width the columns are laid out at (the last size handed over or heard), or nil.
    function frame:LaidWidth() return self._sizeW end

    -- WHAT IS PENDING, NOW: the follow of a size the client reported, a coalesced
    -- refresh, and the rows a budgeted turn left for the next frame, each run in this
    -- call, for a caller that shows the list this frame (a dock's tab switch) and wants
    -- it laid out before it draws. The armed timers find nothing left and return.
    -- Answers whether anything ran.
    function frame:Flush()
        local ran = false
        if self._followArmed and self._pendingW ~= nil and self._pendingH ~= nil then
            self._followFn()
            ran = true
        end
        if self._armed and self._dirty then
            self._dirty = false
            refreshGuarded(self)
            ran = true
        end
        local turns = 0
        while self._resumeAt ~= nil and turns < SYNC_TURN_CAP do
            turns = turns + 1
            if not pcall(refresh, self) then self._resumeAt = nil end
            ran = true
        end
        return ran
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
        self._sortedAt = provider.cache._reindexed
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

    -- THE HEIGHT THE CARD WANTS, for a stack that fits its fill child (UI.Stack `fit`):
    -- the header and every row, or the state standing in for them with its margins.
    -- nil where the list cannot say yet (no provider, a state view still unmeasured).
    function frame:NeedHeight()
        local count = self._count or 0
        if count > 0 then
            return (self._headerHeight or 0) + count * (self._rowHeight or 0)
        end
        local view = self.stateView
        if self._stateVariant == nil or view == nil
            or type(view.ContentHeight) ~= "function" then
            return nil
        end
        local ok, content = pcall(view.ContentHeight, view)
        content = ok and tonumber(content) or 0
        if content <= 0 then return nil end
        local pad = themeSpace("md", 8)
        if self._statePlacement == "top" then
            local floorTop = (headerKept(self) and self._headerHeight or 0) + pad
            return floorTop + content + pad
        end
        return content + 2 * (UI.LIST_STATE_MARGIN - pad)
    end

    -- THE SECTION'S OWN STATE IN THE LIST'S CARD: a section whose no-row states say more
    -- than an empty list can (a sweep reading with its bar, a house switched off) hands
    -- each one here, and the list draws it in its own view inside the card, the card
    -- ending under it, wherever it would have drawn its empty state. A view of the
    -- section's own laid over the body stood under or across an empty outlined card.
    -- Rows still show whenever there are any; nil hands the list's own states back.
    -- `variant` is a UI.StateView variant and `model` its model. Answers whether taken.
    function frame:SetState(variant, model)
        if variant ~= nil and (type(variant) ~= "string" or (model ~= nil
            and type(model) ~= "table")) then
            return false
        end
        local own = self._hostState
        if variant == nil then
            if own == nil then return true end
            self._hostState = nil
        else
            if own == nil then
                own = {}
                self._hostState = own
            end
            own.variant, own.model = variant, model
        end
        local count = self._count or 0
        if count > 0 then return true end
        if variant == nil then hideState(self) end
        paintState(self, count)
        return true
    end

    function frame:HostState()
        local own = self._hostState
        if own == nil then return nil end
        return own.variant, own.model
    end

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
        -- A NEW filter starts at the top of what it matched; the same filter again keeps
        -- the player's place.
        local normalized = type(text) == "string" and text or ""
        local previous = type(self._filter) == "string" and self._filter or ""
        self._filter = text
        if normalized ~= previous then self._offsetRow = 0 end
        return self:Invalidate()
    end

    function frame:Filter() return self._filter end

    function frame:ClearSearch()
        call(self.search, "SetQuery", "", true)
        call(self.search, "ClearFocus")
        return self:SetFilter("")
    end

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

    -- `opts.onSelectionChanged` IS HANDED THE LIST, NOT THE IDS: the selection is built on
    -- demand (`Selection()` charges an allocation), so the caller asks for it. A callback
    -- written `function(ids)` indexes the list frame and reads nil for `[1]`, silently.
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

    -- The theme broadcast: a list on the player's own density re-reads it (one built with
    -- its own keeps it); a scale change moves the measured money width
    -- (followMeasuredWidths).
    frame._densityFollows = opts.density == nil
    function frame:OnThemeChanged(kind)
        -- The fonts were re-dressed before any listener hears this (Theme.Reapply), so a
        -- sorted caption's words are re-measured and its arrow placed after them.
        if kind == nil or kind == "scale" then
            forgetMeasuredWidths()
            followMeasuredWidths(self)
            -- A new face moves what the spaced form needs.
            followMeasuredWidths(self, true)
            paintHeaders(self)
            followPixelGrid(self)
        end
        if kind == nil or kind == "colour" or kind == "color" then
            -- The captions' inks are re-read; each item cell re-tints its own frame.
            paintHeaders(self)
        end
        if kind ~= nil and kind ~= "density" then return end
        if not self._densityFollows then return end
        self:SetDensity(nil)
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    -- ── The list follows its frame (spec 2.2 "follow") ───────────────────────
    -- OnSizeChanged reaches SetListSize, DEBOUNCED to one C_Timer.After(0) per frame (the
    -- client fires it every pixel of a drag), through a closure hoisted once per list; a
    -- size equal to the one applied costs nothing.
    frame._followFn = function()
        frame._followArmed = false
        local w, h = frame._pendingW, frame._pendingH
        frame._pendingW, frame._pendingH = nil, nil
        -- Nothing pending: a SetListSize from the list's owner landed after this was
        -- armed, and its size is newer.
        if w == nil or h == nil then return end
        frame:SetListSize(w, h, true)
    end
    -- A need that moved while the list was hidden is told on the show.
    call(frame, "HookScript", "OnShow", function(self)
        if self._stackUntold then tellStack(self) end
    end)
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
    if frame.well ~= nil then frame.well:Recut() end
    frame._groundInset = groundInset(frame)
    resizePool(frame)
    layoutColumns(frame)
    return frame
end
