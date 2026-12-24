-- The virtualized list: a fixed pool of row frames over a provider that owns the data and a
-- `UI.RowCache` of display strings. A scroll or a bind allocates nothing.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Kept as a function and called at draw time: UI files load before the locale files, so a word read
-- here would be nil.
local label = BBB.LocaleLabel

local floor = math.floor

-- ── The budget ──────────────────────────────────────────────────────────────
--   Read every turn, so a surface can tighten its own. Only rows past the visible window wait for
--   it: every whole row on screen is bound in the call that moved it.
UI.LIST_BIND_BUDGET_MS = 2
UI.LIST_MAX_ROWS_PER_TURN = 48

-- One wheel notch, in rows; with Shift it is a page.
UI.LIST_WHEEL_ROWS = 3

-- The scrollbar's band (UI.SCROLLBAR_WIDTH) comes after the right gutter and is reserved even with
-- no bar, so the columns do not jump when a list outgrows its window.
UI.LIST_LEFT_GUTTER = 8
UI.LIST_COLUMN_GAP = 4
UI.LIST_RIGHT_GUTTER = 8
-- Extra room before a column that follows a right-aligned figure and is not one itself, so that "-
-- 2 – 12 h" does not read as a range. `lead = false` or an `inset` of its own turns it off.
UI.LIST_FIGURE_LEAD = 8

function UI.ListColumnRightAligned(column)
    if type(column) ~= "table" then return false end
    return column.cell == "num" or column.cell == "money" or column.cell == "moneyMark"
        or column.justify == "RIGHT"
end

-- `previous` is the shown column before it, or nil. An `inset` already is the room its surface
-- chose, so the lead is added to it only with `lead = true`.
function UI.ListColumnLead(column, previous)
    if previous == nil or type(column) ~= "table" or column.lead == false then return 0 end
    if column.inset ~= nil and column.lead ~= true and (tonumber(column.inset) or 0) > 0 then
        return 0
    end
    if UI.ListColumnRightAligned(column) or not UI.ListColumnRightAligned(previous) then
        return 0
    end
    return UI.LIST_FIGURE_LEAD
end

-- `SetSubline` adds a second line of small text under a row's cells, for a list too narrow for the
-- columns that say what a row is. The provider writes it in `bind`.
UI.LIST_SUBLINE_HEIGHT = 14

-- Least width of the flex column where the caller states none.
local DEFAULT_FLEX_MIN = 60

-- Lifts the flat edge past the body (+1), its rows (+2) and what a row carries (+3), with room for
-- one more nested frame.
local EDGE_LEVEL_LIFT = 6

-- Turns a client without C_Timer may take in one call. Correct code never reaches it; without it a
-- provider that keeps moving its data would hang the client.
local SYNC_TURN_CAP = 256

-- ── The vocabularies ────────────────────────────────────────────────────────
--
-- One-line resolvers, as in UI/Widgets.lua: resolved at call time, in the shape
-- test_locales reads.

function UI.ListUnsortableText()
    return label("UI_LIST_UNSORTABLE", "this column cannot be sorted here.")
end

function UI.ListNoCacheTitle()
    return label("UI_LIST_NO_CACHE_TITLE", "This list cannot be drawn")
end

function UI.ListNoCacheText()
    return label("UI_LIST_NO_CACHE", "The addon gave this list rows it cannot show.")
end

-- No press can mend rows of the wrong shape, so this says where the player can carry on.
function UI.ListNoCacheNext()
    return label("UI_LIST_NO_CACHE_NEXT", "The rest of the window still works.")
end

function UI.ListLoadingTitle()
    return label("UI_LIST_LOADING_TITLE", "Reading the list")
end

function UI.ListLoadingText()
    return label("UI_LIST_LOADING_ROWS", "The rows are still coming in.")
end

function UI.ListLoadingNext()
    return label("UI_LIST_LOADING_NEXT", "They show here as soon as they arrive.")
end

function UI.ListReadAgainCaption()
    return label("UI_LIST_READ_AGAIN", "Read again")
end

function UI.ListTimedOutNext()
    return label("UI_LIST_TIMED_OUT_NEXT", "Press Read again to ask for the rows once more.")
end

-- Shown in place of the empty state by a list built with `noMatchState = true`.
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

-- Built once, because the empty state is reached on every rebind of an empty list.
local NO_CACHE_MODEL = { titleResolver = UI.ListNoCacheTitle,
    becauseResolver = UI.ListNoCacheText, nextResolver = UI.ListNoCacheNext }

-- ── UI.RowCache ─────────────────────────────────────────────────────────────
--   Display strings, filled when the data changes and only read by `bind`, because concatenation,
--   `format` and SetText with a number allocate. Strings only, for the same reason.
local ROW_CACHE_MARKER = "BBB.UI.RowCache/1"

-- Stands for a missing sort value, so the gathered values hold no hole.
local NO_VALUE = {}

function UI.RowCache(columns)
    -- The declared column keys catch a mistyped key. A cache built without columns takes any key.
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
    -- Folded words for the filter, made when a keystroke first reads them, so later keystrokes copy
    -- nothing.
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

    -- A provider's `sort`: orders `index` (row ordinals) by the column `key`, or by `valueOf(i,
    -- key)` where a string would order wrongly (copper, a count). A row with no value sorts last
    -- either way, and equal values keep ordinal order. An index already in order is left alone, so
    -- repeating the standing sort costs one pass.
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

    -- A provider's `setFilter`: rebuilds `index` as the ordinals 1..n whose `column` (a key, or a
    -- list of keys any of which may match) holds `text` as plain text, ignoring case and accents.
    -- No text keeps every row. The order is lost; `_reindexed` tells the list to sort again.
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

-- Goes by the marker: a table with the right method names need not have the invalidation the list
-- relies on.
function UI.IsRowCache(value)
    return type(value) == "table"
        and value.__rowCache == ROW_CACHE_MARKER
        and type(value.Set) == "function"
        and type(value.Get) == "function"
        and type(value.InvalidateRow) == "function"
        and type(value.InvalidateAll) == "function"
end

-- ── The design system, read at call time ────────────────────────────────────
--   Not captured at load, so that a list still draws, unpainted, where Theme.lua failed to load.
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

local function themeHairline(parent, opts)
    local theme = themeTable()
    if not theme or type(theme.hairline) ~= "function" then return nil end
    local ok, texture = pcall(theme.hairline, parent, opts)
    if not ok or type(texture) ~= "table" then return nil end
    return texture
end

local function themeSnap(frame, units)
    local theme = themeTable()
    if not theme or type(theme.snap) ~= "function" then return units end
    local ok, snapped = pcall(theme.snap, frame, units)
    if not ok or type(snapped) ~= "number" or snapped <= 0 then return units end
    return snapped
end

-- Rounds `units` down to whole physical pixels, never under one. The epsilon keeps float noise from
-- costing a pixel.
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

-- The units `frame` draws as `pixels` physical pixels, or `fallback`.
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

local function themeMaterial(name)
    local theme = themeTable()
    if not theme or type(theme.material) ~= "function" then return nil end
    local ok, recipe = pcall(theme.material, name)
    if not ok or type(recipe) ~= "table" then return nil end
    return recipe
end

-- nil where UI.Material did not load; every caller then draws flat.
local function materials()
    local material = UI.Material
    if type(material) ~= "table" then return nil end
    return material
end

local function build(kind, frame, opts)
    local material = materials()
    local builder = material and material[kind]
    if type(builder) ~= "function" then return nil end
    local ok, handle = pcall(builder, frame, opts)
    if not ok or type(handle) ~= "table" then return nil end
    return handle
end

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

-- Passes the exact argument count: RegisterForClicks rejects trailing nils.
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
    -- The registry lets UI.RepaintAll reach these textures when the theme changes. Its entry is
    -- made once per texture and reused, so painting during a bind allocates nothing.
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

-- As `paintTexture`, for a glyph or art tinted in a token.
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
-- - "table": a provider called `Selection()` inside `bind`
-- - "concat": an id is neither string nor number
-- - "closure": a list lost its hoisted callback and rebuilt it
-- Working code counts 0; test_ui_list forces each.
local function chargeAlloc(list, kind)
    list._structAlloc = list._structAlloc + 1
    list._structAllocKind = kind
end

-- ── The cell factory ────────────────────────────────────────────────────────
--   Every cell is a catalog widget, since only Widgets.lua may write text. An item cell takes no
--   mouse: the row owns the click, the double-click and the tooltip.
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
    -- `font`: a count spelled with words ("24 of 40") takes the figures' face.
    local cell = UI.Label(row, { width = width, justify = column.justify or "LEFT",
        color = column.color, cell = true, font = column.font })
    if cell ~= nil then cell._cellFont = column.font or "body" end
    return cell
end

-- Cells are pooled by kind, so the face, justification and colour are written again each time a
-- cell is handed to a column. A `fresh` one was built with them.
local DEFAULT_JUSTIFY = { text = "LEFT", num = "RIGHT", money = "RIGHT" }
-- The row's cells that still need their colour; `recellRow` inks them all at once.
local inked = { n = 0 }

local function dressCell(cell, kind, column, fresh)
    if type(cell.Dress) == "function" then
        cell:Dress(column)
        return
    end
    local justify = DEFAULT_JUSTIFY[kind]
    if justify == nil or fresh then return end
    -- The face goes first, because a font object can bring its own justification.
    local font = column.font or "body"
    if cell._cellFont ~= nil and cell._cellFont ~= font then
        cell._cellFont = font
        UI.Theme.applyFont(cell, font)
    end
    call(cell, "SetJustifyH", column.justify or justify)
    -- A figure cell keeps its own colour, so a muted glyph it is showing keeps its ink.
    cell._inkToken = column.color or "text.hi"
    inked.n = inked.n + 1
    inked[inked.n] = cell
end

-- Shared, so that clearing a cell allocates no closure.
local BLANK_TEXT = function() return "" end

-- A provider may bind with the region's raw SetText, which the widget does not see, so
-- `SetUntrusted("")` or `SetNumber(nil)` could find no change and leave the old text. SetResolver
-- always writes.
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
--   GetText returns the whole string of a truncated region, so the hover can show the rest.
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

-- An item name drawn in two parts answers for itself, so the hover never joins its head to a cut
-- tail.
local function cutItemText(cell)
    if cell._boundTail ~= nil and type(cell.CutName) == "function" then
        local ok, name = pcall(cell.CutName, cell)
        return ok and name or nil
    end
    return cutText(cell.text)
end

-- Plain text where a build has no `UI.TooltipLine`.
local function tipLine(tip, role, text, figure, indent)
    if type(UI.TooltipLine) == "function" then
        return UI.TooltipLine(tip, role, text, figure, indent)
    end
    if type(text) ~= "string" or text == "" then return false end
    return (pcall(tip.AddLine, tip, (indent and "  " or "") .. text))
end

local function openCutText(row, tip, head)
    pcall(tip.SetOwner, tip, row, "ANCHOR_RIGHT")
    if head ~= nil then tipLine(tip, "title", head) end
    return true
end

-- `head` leads the first line written. A cut column in `headKeys` is not repeated, since the head
-- carries its whole words; alone, it opens the tooltip with the head.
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
            -- The first cut text is the title where no head opened the tooltip.
            local first = not shown and head == nil
            if not shown then shown = openCutText(row, tip, head) end
            tipLine(tip, first and "title" or "line", text)
        end
    end
    if headCut and not shown then shown = openCutText(row, tip, head) end
    if shown and type(tip.Show) == "function" then pcall(tip.Show, tip) end
    return shown
end

-- Adds the words the row cut short under an item's own tooltip, each once. An item cell's are left
-- out where they are the item's name, which titles the tooltip already.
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
        -- A name with both head and tail is the one its link titles the tooltip with.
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
--   `provider:hoverLines(id, index, write)` adds lines through `write`: Head (title), Pair (label
--   and figure), Text (a sentence), Age (a note on the pair above). `provider:hoverHead(id, index)`
--   titles an item-less row's hover; columns in `hoverHeadKeys` are not repeated under it. Strings
--   are written as given, so the provider cleans text read from saved data first.

-- The first line written takes the tooltip for the row and puts the pending head before it.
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

-- `opened` says that the tooltip is already the row's; `head` is one not written yet. Returns
-- whether any line was written.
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

-- `text.low` cannot be read on a hovered or selected ground, so low-toned cells turn to `text.mid`
-- there. A text cell takes part where its column says `color = "text.low"`; a cell with a low ink
-- of its own picks it in SetRaised.
local function paintLowCells(list, row)
    local raised = (row._hovered or row._selectedPaint) and true or false
    if row._lowRaised == raised then return end
    row._lowRaised = raised
    -- The subline is low-toned too.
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

-- By data index, so that the bands move with their rows on a scroll.
local function paintStripe(row, index)
    local stripe = row.stripe
    if stripe == nil then return end
    local odd = index ~= nil and index % 2 == (row._stripeParity or 0)
    if row._stripeShown == odd then return end
    row._stripeShown = odd
    if odd then call(stripe, "Show") else call(stripe, "Hide") end
end

local function identityKey(list, id)
    local kind = type(id)
    if id == nil or kind == "string" or kind == "number" then return id end
    chargeAlloc(list, "concat")
    return tostring(id)
end

-- A wheel or a refresh rebinds the row under a still pointer, and the client fires no OnEnter for
-- that, so the hover is said again. Returns whether the row was hovered.
local function rehover(list, row)
    if not row._hovered or list._resaying then return false end
    -- A menu or another control may have taken the shared tooltip since.
    local tip = _G.GameTooltip
    if row._visible ~= false and type(tip) == "table" and type(tip.IsShown) == "function"
        and type(tip.GetOwner) == "function" then
        local ok, shown = pcall(tip.IsShown, tip)
        if ok and BBB.PlainValue(shown) then
            local read, owner = pcall(tip.GetOwner, tip)
            if not read or BBB.PlainValue(owner) ~= row then return true end
        end
    end
    -- A provider may refresh its own list from inside its hover; this stops the loop.
    list._resaying = true
    pcall(list._onRowLeave, row)
    if row._visible ~= false then pcall(list._onRowEnter, row) end
    list._resaying = false
    return true
end

-- When an item's data arrives (TOOLTIP_DATA_UPDATE), the modern client rebuilds its tooltip and
-- drops the lines added after SetHyperlink. An Item post-call writes them again for the hovered
-- row. It stands aside while the row itself sets the tooltip (`_settingTip`), which adds them
-- afterwards.
local rowTooltip = { armed = false }

-- Any frame may own the shared tooltip, so its fields are read with `rawget`.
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
    -- A secret id may be another item's, so nothing is added.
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

-- For a row that draws no item cell: `provider:hoverItem(id, index)` returns an item id, a link or
-- an item string.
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

function rowTooltip.plain(value) return BBB.PlainValue(value) end

-- Tooltip.lua adds nothing to an item tooltip whose owner is listed here. Weak keys.
function rowTooltip.bare(row)
    local owners = BBB.TooltipBareOwners
    if owners == nil then
        owners = setmetatable({}, { __mode = "k" })
        BBB.TooltipBareOwners = owners
    end
    owners[row] = true
end

-- The whole link, for the chat box and the dressing room, where the client has one.
function rowTooltip.providerLink(list, row)
    local id, link = rowTooltip.providerItem(list, row)
    if id == nil then return nil end
    return rowTooltip.whole(link or id)
end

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
    -- Tells a row not yet bound from one whose data is empty.
    if row.blankMark ~= nil then
        row.blankMark:SetState("muted")
        call(row.blankMark, "Show")
    end
end

-- For a slot with no data under it. Cleared as well as hidden, since a hidden region keeps its text
-- and the tests walk the tree.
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

-- SetUntrusted shows its region, so a bind that writes a dropped column's cell would put it back on
-- screen past the row's edge. Runs after each bind.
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
    -- Read by `Selection()`, which counts a table built during a bind.
    list._binding = true
    -- Contained per row, so one row that raises does not cost the others their paint.
    pcall(bind, provider, row, index)
    list._binding = false
    if (list._dropped or 0) > 0 then hideDroppedCells(list, row) end
    rehover(list, row)
end

-- ── The pool ────────────────────────────────────────────────────────────────

local SELECT_MARK_PIXELS = 3

-- The row grounds stand in from the well's sides by its corner radius, so that no square ground
-- crosses a rounded corner. The flat edge needs one pixel, a list with no well none.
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

-- The selection mark stands in the margin the inset leaves, clear of the words.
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

-- The empty floor under the last row gets the well's grain and shade, and no stripes, since a
-- stripe would look like a row. One frame at the list's own level, under every child; it takes no
-- mouse.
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

-- `top` units under the list's top, or where it last stood when `top` is nil.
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

-- `from` is the first empty slot, nil for no rows at all. Under a full window there is no room to
-- show.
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

-- Run after a scale step or a resize, which can move the corner.
local function settleGroundInset(list)
    local inset = groundInset(list)
    if list._groundInset == inset then return false end
    list._groundInset = inset
    for slot = 1, #list._rows do placeGrounds(list, list._rows[slot]) end
    wellRoom.place(list)
    return true
end

-- `_rowInset` is the scrollbar's band while the bar shows. Only the grounds use it; the columns
-- always leave the band free.
local function positionRow(list, row, slot)
    local top, inset, height = (slot - 1) * list._rowHeight + list._offsetPx, list._rowInset or 0,
        list._rowHeight
    local placed, at = list._placed, 3 * slot
    if placed[at - 2] == top and placed[at - 1] == inset and placed[at] == height then return end
    placed[at - 2], placed[at - 1], placed[at] = top, inset, height
    call(row, "ClearAllPoints")
    call(row, "SetPoint", "TOPLEFT", list.body, "TOPLEFT", 0, -top)
    call(row, "SetPoint", "TOPRIGHT", list.body, "TOPRIGHT", -inset, -top)
    call(row, "SetHeight", height)
end

-- Cells are pooled by kind inside the row. WoW frames cannot be destroyed, so building new ones at
-- each provider change would leak.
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
    if cell ~= nil then return cell, false end
    cell = buildCell(row, kind, column, iconSizeFor(list))
    pool[pool.used] = cell
    if cell ~= nil then
        -- A numbered handle, so the test harness's frame walk also reaches cells that are frames.
        row._cellCount = row._cellCount + 1
        row["cell" .. row._cellCount] = cell
    end
    return cell, true
end

-- The line hangs close under the first cell's text and runs to the row's foot, so the wider gap is
-- below it and it is not read as the next row's.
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

-- `row.subline` exists only while the line is on, so a provider can test for it. The region is kept
-- in `_sublineSpare`, since WoW frames cannot be destroyed.
local function ensureSubline(list, row)
    if row.subline == nil then
        row.subline = row._sublineSpare
            or UI.Label(row, { font = "small", color = "text.low", justify = "LEFT" })
        row._sublineSpare = nil
        -- The row may already be hovered or selected.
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
    -- With a subline the cells move up by half its height.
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
                if cell._columnX ~= x or cell._columnY ~= y then
                    if cell._columnX ~= nil then call(cell, "ClearAllPoints") end
                    cell._columnX, cell._columnY = x, y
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
    inked.n = 0

    for i = 1, #columns do
        local column = columns[i]
        local cell, fresh = acquireCell(list, row, column.cell, column)
        if cell ~= nil then
            row.cells[column.key] = cell
            -- A refused string hides a cell, and one built of parts may set its own width: forget
            -- both. The place still holds, because only the list sets it.
            cell._columnShown = nil
            if DEFAULT_JUSTIFY[column.cell] == nil then cell._columnW = nil end
            dressCell(cell, column.cell, column, fresh)
            if column.cell == "item" and row._itemCell == nil then row._itemCell = cell end
        end
    end
    UI.InkCells(inked, inked.n)
    positionCells(list, row)
    row._lowRaised = nil
    paintLowCells(list, row)

    -- Cells the previous columns used and these do not still hold the old text. The mark is set
    -- last, so that a cell whose clearing raised is cleared next time.
    for kind, pool in pairs(row._cellPool) do
        for i = pool.used + 1, #pool do
            local spare = pool[i]
            if spare._columnShown ~= "spare" then
                clearCell(kind, spare)
                call(spare, "Hide")
                spare._columnShown = "spare"
            end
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

    -- Four grounds by draw layer: the resting row (BACKGROUND), the stripe (BORDER), the hover and
    -- the selection (ARTWORK). The two washes add light, so a selected row still shows the hover.
    local grounds = row._grounds
    if list._zebra then
        -- The well's floor already has the `bg.rowAlt` colour, so only the `bg.row` rows draw a
        -- stripe.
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
    -- The accent bar stands in the left gutter, clear of every cell.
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
    -- The subline's ink while the row rests: `text.low`, or `text.mid`. A hovered or selected row
    -- shows `text.mid` either way.
    function row:SetSublineInk(token)
        token = token == "text.mid" and "text.mid" or nil
        if self._sublineRest == token then return end
        self._sublineRest = token
        if self.subline ~= nil and not self._lowRaised then
            local r, g, b, a = themeColor(token or "text.low")
            if r ~= nil then call(self.subline, "SetTextColor", r, g, b, a) end
        end
    end

    -- Shared handlers that read `self`: a closure per row would allocate.
    call(row, "RegisterForClicks", "LeftButtonUp", "RightButtonUp")
    call(row, "SetScript", "OnClick", list._onRowClick)
    call(row, "SetScript", "OnDoubleClick", list._onRowActivate)
    call(row, "SetScript", "OnEnter", list._onRowEnter)
    call(row, "SetScript", "OnLeave", list._onRowLeave)

    -- A build that the client cut off in combat may have left its place in this slot.
    list._placed[3 * slot] = nil
    positionRow(list, row, slot)
    recellRow(list, row)
    if list._subline then ensureSubline(list, row) end
    return row
end

-- Only a slot past the visible rows can be left blank by a budgeted turn, so only it carries this
-- mark.
local function ensureBlankMark(row)
    if row.blankMark ~= nil or row._blankMarkTried then return end
    row._blankMarkTried = true
    row.blankMark = UI.Badge(row, { width = 14, state = "muted" })
    if row.blankMark == nil then return end
    call(row.blankMark, "ClearAllPoints")
    call(row.blankMark, "SetPoint", "LEFT", row, "LEFT", 0, 0)
    call(row.blankMark, row._blank and row._visible ~= false and "Show" or "Hide")
end

-- Row pitch in whole pixels, so every stripe is the same height. Rounded down, because surfaces
-- size a body as N rows of the theme's pitch and a larger one would hold one row fewer.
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
    -- N rounded pitches, summed and divided back, land just under N.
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
    -- The pool never shrinks, since frames cannot be destroyed. An unused row still takes the new
    -- pitch, so it is right when it returns.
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
    -- The clipping body holds whole rows only, so no row is cut at the foot while the list rests.
    -- The spare row stays under the clip until a pixel offset brings it up. A body shorter than one
    -- row keeps its height.
    local clip = visible > 0 and visible * rowHeight or height
    list._clipHeight = clip
    call(body, "SetHeight", clip)
    if list.scrollBar ~= nil then list.scrollBar:SetTrackHeight(clip) end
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

-- Whether the header bar stays while a state view stands in for the rows: only where it carries the
-- search box, which must stay reachable.
local function headerKept(list)
    return list.search ~= nil and list._searchInHeader == true
        and list._filterable ~= false
end

-- Without the column heads their band goes too, so a bar kept for its search box is not an empty
-- strip.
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

-- A stack that fits its lists is told when this one's need moves. A hidden list has no room there,
-- so each telling would start a reflow that moves nothing; it waits for OnShow.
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

-- Space over and under a centred state, for `placeStateView` and NeedHeight.
UI.LIST_STATE_MARGIN = 48

-- A centred state is sized to its words, UI.LIST_STATE_MARGIN down; where the well is too short for
-- both margins, or with `stateFill`, it fills the well instead. Anchored on both sides, since its
-- wrapping sentences need a width.
local function placeStateView(list)
    local view = list.stateView
    if view == nil or list._stateVariant == nil then return end
    -- The same step as UI.StateView's own inset.
    local pad = themeSpace("md", 8)
    local floorTop = (headerKept(list) and list._headerHeight or 0) + pad
    local content = 0
    if type(view.ContentHeight) == "function" then
        local ok, h = pcall(view.ContentHeight, view)
        if ok and type(h) == "number" and h > 0 then content = h end
    end
    local margin = UI.LIST_STATE_MARGIN - pad
    -- A view that cannot say its height, such as a loading view with its bar, fills the well and
    -- centres itself.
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
            -- The list's foot, not the body's: the body ends at its last whole row.
            call(view, "SetPoint", "BOTTOMRIGHT", list, "BOTTOMRIGHT", -pad, pad)
        end
    end
    if fixed and content > 0 and list._stateHeight ~= content then
        list._stateHeight = content
        call(view, "SetHeight", content)
    end
    tellStack(list)
end

-- One per list, because its Read again press refreshes this list.
local function loadingModelFor(list)
    return {
        titleResolver = UI.ListLoadingTitle,
        becauseResolver = UI.ListLoadingText,
        nextResolver = UI.ListLoadingNext,
        timeoutNextResolver = UI.ListTimedOutNext,
        timeoutAction = {
            captionResolver = UI.ListReadAgainCaption,
            -- The only way from the timed-out view back to waiting; see `paintState`.
            onClick = function()
                list._readAgain = true
                list:Refresh()
            end,
        },
    }
end

-- Clear search is offered only where the list owns the search box.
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
        -- The view can change its height by itself (a wait that timed out adds a button, a scale
        -- step wraps its text anew), so its layout also places it again.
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
            -- A loading view already on screen keeps its deadline: starting it again at each
            -- repaint would let a list repainted every few seconds wait for ever. A timed-out view
            -- stays until the player presses Read again.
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

-- The client's own arrow, for a build without the glyph atlas. Its drawing fills 0.5625 of the
-- texture's width, and it is flipped for a descending sort.
local SORT_ARROW = "Interface\\Buttons\\UI-SortArrow"
local SORT_ARROW_WIDTH, SORT_ARROW_HEIGHT = 9, 8
local SORT_ARROW_RIGHT = 0.5625
-- scripts/make-glyph-atlas.mjs draws the two sort glyphs in the middle half of their cell, so the
-- mark samples that half.
local SORT_GLYPH_SIZE = 8
local SORT_GLYPH_MARGIN = 0.25

local boundCaption
-- The columns the player hides (Retail and WoW Forever); filled in below.
local away = {}

-- The middle of an atlas cell, as SetTexCoord's four numbers.
local function glyphCrop(glyph)
    local l, r, t, b = glyph.left, glyph.right, glyph.top, glyph.bottom
    if type(l) ~= "number" or type(r) ~= "number" or type(t) ~= "number"
        or type(b) ~= "number" then
        return nil
    end
    local w, h = (r - l) * SORT_GLYPH_MARGIN, (b - t) * SORT_GLYPH_MARGIN
    return { l + w, r - w, t + h, b - h }
end

-- Snaps the glyph to the pixel grid and picks the sheet for its size. Run when it is built and when
-- the scale changes. Returns whether the glyph's file is on the mark.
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

-- The atlas glyphs where the texture takes their file, else the client's arrow.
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
    -- A header is reused, so a column declared unsortable must not show the arrow of the one before
    -- it.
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
            -- Without this the greyed header would still take a click and do nothing.
            away.click(list, header, nil)
        elseif header.unsortableReason ~= nil then
            -- The refusal was the last provider's, and this header is reused. `_sortClick` goes
            -- back and not the shared handler, since a column declared unsortable never had one.
            header.unsortableReason = nil
            header:SetReason(nil)
            away.click(list, header, header._sortClick)
        end
    end
    -- A refused column's grey is the button's own.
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

-- The order a new provider starts in, from its `defaultSort` or the list's `sort = { key, dir,
-- markOnly }`. With `markOnly` the rows are in that order already, so only the arrow is shown and
-- no sort is asked for. A refused order leaves the column sortable.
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

local SORT_ARROW_GAP = 2
local SORT_ARROW_ROOM = SORT_ARROW_WIDTH + SORT_ARROW_GAP

-- The arrow stands right after a left-aligned caption's words, or right before a right-aligned
-- one's, whose words stay flush with the figures.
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
    -- The client may draw a face wider than it measures; UI.FaceRoom allows for that.
    if type(UI.FaceRoom) == "function" then ink = ink + UI.FaceRoom(ink) end
    local width = tonumber(header._columnW) or 0
    local room = width - SORT_ARROW_ROOM
    if room >= 0 and ink > room then ink = room end
    local offset = ink + SORT_ARROW_GAP
    if width > 0 and offset > width - SORT_ARROW_WIDTH then offset = width - SORT_ARROW_WIDTH end
    if offset < 0 then offset = 0 end
    call(mark, "SetPoint", "RIGHT", header, "RIGHT", -offset, 0)
end

-- A separator shows only with its head and the header band, and only where there is a gap to stand
-- in.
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
                    -- A state view may be standing in for the rows, with the heads hidden.
                    call(header, list._headerRowShown ~= false and "Show" or "Hide")
                end
            end
        end
    end
    -- A separator keeps clear of the words that reach its gap: at the far end between two columns
    -- aligned to one side, midway between a figure and a word. A `headAtInset` head starts left of
    -- its column, so the gap ends there.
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

-- Bounded on both edges, so that a long caption is cut at its column. The arrow's room is given up
-- only while the arrow shows.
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
    header._captionBound, header._captionWidth = bound, width
    if header._captionRoom ~= room or header._captionSide ~= right then
        header._captionRoom, header._captionSide = room, right
        call(caption, "ClearAllPoints")
        if right then
            call(caption, "SetPoint", "LEFT", header, "LEFT", room, 0)
            call(caption, "SetPoint", "RIGHT", header, "RIGHT", 0, 0)
            call(caption, "SetJustifyH", "RIGHT")
        else
            -- Only the arrow follows the measured words. A caption bounded to its measured width
            -- loses its last letter to pixel snapping or a larger scale step.
            call(caption, "SetPoint", "LEFT", header, "LEFT", 0, 0)
            call(caption, "SetPoint", "RIGHT", header, "RIGHT", room > 0 and -room or 0, 0)
            call(caption, "SetJustifyH", "LEFT")
        end
        call(caption, "SetWordWrap", false)
    end
    placeSortMark(header)
end

-- The button makes its caption region only when it first carries a word, so the font is set here,
-- once a region. The theme sets it again on a scale change.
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
    -- Forces `boundCaption` to place it again.
    header._captionRoom, header._captionSide = nil, nil
    boundCaption(header)
end

-- Headers are pooled by position and dressed for each column set, since frames cannot be destroyed.
local function acquireHeader(list, index)
    local header = list._headerPool[index]
    if header ~= nil then return header end
    -- The hover is a wash on the band that reaches half of each gap beside the head. The button
    -- shows and hides it as its own hover ground, so where it draws the button gets no grounds.
    local wash = build("wash", list.header, { token = "wash", shown = false })
    local region = regionOf(wash)
    local grounds = nil
    if region ~= nil then grounds = false end
    header = UI.Button(list.header, {
        kind = "flat", border = false, height = list._headerHeight, textColor = "text.mid",
        sound = false, material = grounds,
    })
    if header == nil then return nil end
    header._list = list
    if region ~= nil then header.hoverWash, header.hoverTexture = wash, region end
    if header.pressTexture ~= nil then call(header.pressTexture, "Hide") end
    header.pressTexture, header._pressToken = nil, nil
    header.separator = themeHairline(list.header, { layer = "ARTWORK", token = "line.soft",
        axis = "w", pixels = 1 })
    if header.separator ~= nil then call(header.separator, "Hide") end
    header._builtClick = list._onHeaderClick
    list._headerPool[index] = header
    return header
end

local function configureHeader(list, header, column)
    header._columnKey = column.key
    header._column = column
    -- `hint` returns what the column holds, for the title's hover.
    header._hintFn = type(column.hint) == "function" and column.hint or nil
    -- Makes `positionHeaders` set the width and fit the caption again.
    header._columnW = nil
    if column.titleId ~= nil then
        header:SetCaption(column.titleId)
    else
        header:SetKey(column.titleKey, column.titleFallback)
    end
    -- Kept so that a refused sort can be undone; nil for a column declared unsortable.
    local sortable = column.sortable ~= false
    header._sortClick = sortable and header._builtClick or nil
    away.click(list, header, header._sortClick)
    -- A refusal belonged to the last column.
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
    -- `headers = false` leaves no band to hold a caption.
    local count = (columns ~= nil and not list._headless) and #columns or 0
    for i = 1, count do
        local header = acquireHeader(list, i)
        if header ~= nil then
            configureHeader(list, header, columns[i])
            list._headers[#list._headers + 1] = header
        end
    end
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

-- The client's SetValue fires OnValueChanged, so writing the bar would scroll the list and write
-- the bar again; UI.ScrollBar's own latch stops that.
local function updateSlider(list, count)
    local bar = list.scrollBar
    if bar == nil then return end
    local needed = bar:SetRange(count, list._visible) and true or false
    bar:SetOffset(list._offsetRow)
    -- The rows' grounds take the bar's band while it is hidden.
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

-- A filter rebuilds the index in ordinal order while the header still shows the sort, so the sort
-- is asked for again, once per rebuild.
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
    -- The blank mark means a row not yet bound, so an empty list shows none.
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
    -- The client's millisecond clock. Without it only the row ceiling limits a turn.
    local clock = _G.debugprofilestop
    local startedAt = nil
    if budgetMs > 0 and type(clock) == "function" then
        local ok, value = pcall(clock)
        if ok then startedAt = tonumber(value) end
    end

    local index = list._resumeAt
    if index == nil or index < first or index > last then index = first end

    -- Every row the player can see, the partial one included, is bound now whatever the clock says.
    -- The budget applies only past them.
    local seen = list._offsetRow + list._visible
    if (list._offsetPx or 0) > 0 then seen = seen + 1 end
    local bound = 0
    while index <= last do
        if index > seen then
            if bound >= maxRows then break end
            -- At least one row a turn, or a slow client would reschedule for ever.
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

    local dataSlots = last - list._offsetRow
    for slot = index - list._offsetRow, dataSlots do
        blankRow(list, list._rows[slot])
    end
    for slot = dataSlots + 1, #list._rows do emptyRow(list, list._rows[slot]) end
    wellRoom.show(list, dataSlots + 1)
    -- A client that cannot clip children would draw the partial row under the list.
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

-- A raise inside a frame script would leave the addon, so the refresh is contained here.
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
        -- The list has moved since, so this work is dropped and a fast scroll queues none for rows
        -- already passed.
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
        -- No timer, so the window is finished in this call, within SYNC_TURN_CAP.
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
    -- Set only after `After` returned: a raise there would leave the flag set and freeze the list.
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

-- Whether the headers and cells built for one set serve the other. Compare every field a header or
-- cell is built from.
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

-- The same structure at the same geometry. A set that differs only in geometry is placed again, not
-- rebuilt.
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

-- Whether the columns being settled measure money in the compact form of a narrow list.
local settlingTight = false

-- A money column's width where the caller states none: the worst case it must hold.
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
--   `sample` is a column's widest value, a string or a function. The column takes the width that
--   value and its caption need; `width` is then a floor and `maxWidth` a ceiling. Measured when a
--   set is handed over and on a scale change, never in a bind.
local MEASURE_FACE = { text = "body", item = "body", badge = "body", num = "num",
    money = "num", glyph = "body", moneyMark = "num" }
local MEASURE_SLACK = 2
local measureProbes = {}
local measureHost = nil
local measuring = ""
local function measuringText() return measuring end

-- Widths by face and text, since a sample may try a hundred candidates at each refresh. A face is
-- emptied when its probe's font has changed, and the total is bounded because samples come from
-- data.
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

-- A function sample gets `measure(text) -> width` in the cell's face, to pick the widest of its
-- candidates.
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
        -- A middle dot separates a badge's word from its reason. The badge puts more room around it
        -- than the sample's space.
        if text:find("\194\183", 1, true) then
            need = need + themeSpace("sm", 4) + themeSpace("xs", 2)
        end
    end
    -- The caption must fit too, with the arrow's room where the column can be sorted.
    local caption = textWidthIn("small", captionText(column))
    if caption > 0 and column.sortable then caption = caption + SORT_ARROW_ROOM end
    if caption > need then need = caption end
    if need <= 0 then return nil end
    return math.ceil(need + MEASURE_SLACK)
end

-- `want` is measured without slack or caption into `wantW`, and an item's icon into `wantIcon`.
local function measureWant(column, iconSize)
    column.wantW, column.wantIcon = nil, nil
    if column.want == nil then return end
    local face = column.font or MEASURE_FACE[column.cell] or "body"
    local need = textWidthIn(face, sampleText(column.want, face))
    if need <= 0 then return end
    column.wantW = need
    if column.cell == "item" then column.wantIcon = (iconSize or 16) + themeSpace("sm", 4) end
end

local function wantWidth(column)
    if column.wantW == nil then return 0 end
    return column.wantW + (column.wantIcon or 0)
end

-- While the caller keeps the same `hold` table, a column never shrinks below the widest this
-- measure has been. `kind` names the measure.
local function heldMeasure(column, kind, value)
    local hold = column.hold
    if hold == nil or type(value) ~= "number" then return value end
    local slot = column.key .. "\1" .. kind
    local held = hold[slot]
    if type(held) == "number" and held > value then return held end
    hold[slot] = value
    return value
end

-- A money column's sample can only widen it: a narrower money cell would lose denominations, so its
-- measure wins over `maxWidth`.
local function sampledWidth(column, iconSize)
    local measured = measureSample(column, iconSize)
    local width = column.declared or DEFAULT_COLUMN_WIDTH
    if measured ~= nil and (column.declared == nil or measured > width) then width = measured end
    if column.ceiling ~= nil and width > column.ceiling then width = column.ceiling end
    if column.cell == "money" then
        -- Kept for the other money form (`moneyNeed`).
        column.sampled = width
        local whole = measuredMoneyWidth()
        if width < whole then width = whole end
    end
    return heldMeasure(column, "sample", width)
end

-- For a money column that declares `figures`, the largest amount its rows draw, so that it does not
-- keep room for the worst case of any amount. The client may draw a coin larger than its named
-- size, hence the coin room; `coinRoom` replaces it for one column.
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
--   "glyph" is text with an atlas glyph before it, or after it with `glyphAfter`. With `cut =
--   "middle"` a long name is cut before its last " · ", since its end is what tells two rows apart;
--   the row's hover says it whole.

-- A new colour paints the glyphs again; a new scale cuts every name and draws every figure again.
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
    -- A compact row's icon is lower than its words, so the cell is as high as a badge.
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

-- The atlas glyph `name` in `token`'s ink; nil takes it away.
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

-- An item's own art (a file id or path) in the glyph's slot, its bevel cropped; nil takes it away.
-- A later SetGlyph brings the atlas back.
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
    -- Laid whole again first, then cut only where it does not fit the new width.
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

-- Characters of a string; an escaped bar (`||`) and a UTF-8 sequence count as one.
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

-- The widest cut of `whole` that fits `room`: its head shortened, or only the end of its tail; nil
-- where not even the ellipsis fits.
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

-- Cuts are kept by text and room until the text scale changes, since finding one draws several
-- candidates.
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

--- The same middle cut for a label outside a list. Returns the cut text, or nil with the label left
--- whole where nothing fits.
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

-- The figure's coins without empty lower ones, and the part through its gold coin ("" with no
-- gold). nil for no figure.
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

--- The coins as a "moneyMark" cell draws them, for a cell that holds words on other rows; nil for
--- no figure.
function UI.FigureText(copper)
    local text = composite.figureText(copper)
    return text
end

function composite.anyFigure() return 9999999 end
function composite.anySilver() return 9999 end

-- What a figure draws after the column's gold coin.
function composite.lowerText(copper)
    local text, prefix = composite.figureText(copper)
    if text == nil then return "" end
    if prefix == "" then return " " .. text end
    return text:sub(#prefix + 1)
end

-- A "moneyMark" column's gold coins stand at one x on every row, `goldAt` from the cell's right
-- edge. `figures` returns its largest amount, `lower` the one whose coins after the gold are
-- widest, and `leadSample` the widest words before a figure.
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
    -- A figure with no gold may be wider than that.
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

-- The gold coin ends at the column's x. A figure with no gold ends where the others' lower coins
-- do.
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
    -- Runs over the mark's slot, because the client may draw a coin wider than it measured, and a
    -- narrower region would cut the figure.
    call(figure, "SetWidth", math.max(1, w - x))
    call(lead, "ClearAllPoints")
    call(lead, "SetPoint", "RIGHT", cell, "LEFT", x - composite.LEAD_GAP, 0)
    call(lead, "SetWidth", math.max(1, x - composite.LEAD_GAP))
    call(mark, "ClearAllPoints")
    call(mark, "SetPoint", "RIGHT", cell, "RIGHT", 0, 0)
    call(mark, "SetWidth", composite.MARK)
end

-- `copper` with no figure shows a muted dash; `lead` and `mark` are nil for none.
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

-- The right edge of the gold coin, from the cell's left edge.
function composite.goldX(self) return (self._w or 0) - (self._goldAt or (composite.MARK + composite.GAP)) end

-- A column's floor from the widest words its rows hold now (`floorSample`), never under its
-- `minWidth`. nil where nothing measures.
local function sampledFloor(column, iconSize)
    local wanted = column.sample
    column.sample = column.floorSample
    local least = measureSample(column, iconSize)
    column.sample = wanted
    if least ~= nil and column.minFloor ~= nil and least < column.minFloor then
        least = column.minFloor
    end
    -- On a flex column the words can only lower its own `min`.
    if least ~= nil and column.floorCap ~= nil and least > column.floorCap then
        least = column.floorCap
    end
    return heldMeasure(column, "floor", least)
end

-- A scale change can move the measurements, so the columns that took their width from one are
-- measured again. A stated width is the caller's.
local settleBounds

local followMoneyForm

-- With `formOnly` it asks only whether the money form moved; a column set in its place is a
-- provider's new one, not laid yet.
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
        -- A money column's floor is the money measurement whatever it declared, so it settles again
        -- too.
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

local function positive(value)
    if value == nil then return nil end
    local n = tonumber(value)
    if n == nil or n ~= n or n <= 0 then return nil end
    return n
end

-- The fields a column may declare are described in docs/addon/ui.md. A money column is never
-- narrowed, since it would lose denominations.
settleBounds = function(column)
    local money = column.cell == "money"
    if column.flex ~= nil then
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
    -- The older name of a flex column's floor.
    column.min = column.flex ~= nil and column.lo or nil
end

local DROP_ORDER_RANK = 100000

-- `tight`: money columns measure the compact form.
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
            local priority = 1
            if column.priority ~= nil then
                priority = math.floor(tonumber(column.priority) or 1)
                if priority < 1 then priority = 1 end
            end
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
                -- Without extra room, a right-aligned figure and the left-aligned word after it
                -- read as one phrase.
                inset = (tonumber(column.inset) or 0) > 0 and tonumber(column.inset) or nil,
                color = type(column.color) == "string" and column.color or nil,
                font = type(column.font) == "string" and column.font or nil,
                yields = column.yields == true or nil,
                -- Gives way to a flex column's words whether or not another column shrank.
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
            -- Kept even when false or redundant: a column with an inset takes the figure lead only
            -- when it asks.
            if type(column.lead) == "boolean" then entry.lead = column.lead end
            if column.headAtInset == true and entry.inset ~= nil
                and not UI.ListColumnRightAligned(entry) then
                entry.headAtInset = true
            end
            -- The column may not shrink to its floor while one of this drop rank or higher is
            -- shown.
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

-- ── Widths for a surface that sizes itself ─────────────────────────────────
--   `UI.ListDeclaredWidth` shows every column uncut. `UI.ListMoneyNeeds` measures a set, and
--   `UI.ListMoneyTightFor` picks its money form: spaces after the coins, or compact where the
--   spaces would drop or cut a column or take room a flex column's words want. It goes by the
--   declaration and not by what is drawn, so a resize never flickers between forms. Measure again
--   on a scale change, never in a bind.

-- A normalized money column's width in the form `tight`. Must mirror normalizeColumns and
-- settleBounds.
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

-- The width `set` needs in the money form `tight`: fixed columns at their width, flex ones at their
-- floor. `setTight` is the form it was normalized in.
local function setNeed(set, setTight, tight)
    local other = (setTight == true) ~= (tight == true)
    local width = UI.LIST_LEFT_GUTTER
    local previous = nil
    for i = 1, #set do
        local column = set[i]
        if previous ~= nil then
            width = width + UI.LIST_COLUMN_GAP + UI.ListColumnLead(column, previous)
        end
        local own
        if other and column.cell == "money" then
            own = moneyNeed(column, tight)
        elseif column.flex ~= nil then
            own = column.lo
        else
            own = column.width
        end
        width = width + (column.inset or 0) + own
        previous = column
    end
    return width + UI.LIST_RIGHT_GUTTER + (UI.SCROLLBAR_WIDTH or 12)
end

-- A fixed column's floor. While it is `waiting` for another column to drop it keeps its
-- `floorSample` floor (`held`), or its width where it has none.
local function heldLeast(column, waiting)
    if not waiting then return column.lo end
    if column.held == nil then return column.width end
    return math.max(column.lo, math.min(column.held, column.width))
end

-- `gone` marks the columns set aside.
local function setLeast(set, column, gone)
    local waiting = false
    for j = 1, #set do
        if not gone[j] and set[j].rank >= column.shrinkWait then waiting = true end
    end
    return heldLeast(column, waiting)
end

-- Fills `needs` for `UI.ListMoneyTightFor`: `at[2k + 1]` spaced and `at[2k + 2]` compact, with the
-- first k droppable columns gone. The order must match `fitColumns`: the highest rank first, the
-- later of equals. In the scratch, `floor` is false where it depends on which columns are gone, and
-- `money` is a money column's width in the form the set is not in. The scratch is shared, so a
-- column's `figures`, which is called here, must not measure another set.
local dropScratch = { gone = {}, order = {}, floor = {}, money = {}, right = {}, lead = {},
    short = {} }
local FIGURE_BEFORE = { cell = "num" }

local function fillMoneyNeeds(set, setTight, needs)
    local gone, order, n = dropScratch.gone, dropScratch.order, #set
    local floors, money, short = dropScratch.floor, dropScratch.money, dropScratch.short
    local right, lead = dropScratch.right, dropScratch.lead
    setTight = setTight == true
    local at = needs.at or {}
    needs.at = at
    local drops = 0
    for i = 1, n do
        local column = set[i]
        money[i] = column.cell == "money" and moneyNeed(column, not setTight)
        floors[i] = (column.flex ~= nil or column.shrinkWait == nil) and column.lo
        right[i] = UI.ListColumnRightAligned(column)
        lead[i] = UI.ListColumnLead(column, FIGURE_BEFORE)
        short[i] = wantWidth(column) - column.lo
        gone[i] = false
        if column.rank > 0 then
            local slot = drops + 1
            while slot > 1 and set[order[slot - 1]].rank <= column.rank do
                order[slot] = order[slot - 1]
                slot = slot - 1
            end
            order[slot] = i
            drops = drops + 1
        end
    end
    -- `wx[k + 1]`: what the kept columns' words want over their floors.
    local wx = needs.wx or {}
    needs.wx = wx
    local gap = UI.LIST_COLUMN_GAP
    for k = 0, drops do
        if k > 0 then gone[order[k]] = true end
        -- The width in the set's own money form, and in the other one.
        local own, other = UI.LIST_LEFT_GUTTER, UI.LIST_LEFT_GUTTER
        local extra, previous = 0, nil
        for i = 1, n do
            if not gone[i] then
                if previous ~= nil then
                    local before = right[previous] and lead[i] or 0
                    own, other = own + gap + before, other + gap + before
                end
                local inset, least = set[i].inset or 0, floors[i] or setLeast(set, set[i], gone)
                own, other = own + inset + least, other + inset + (money[i] or least)
                if short[i] > 0 then extra = extra + short[i] end
                previous = i
            end
        end
        own = own + UI.LIST_RIGHT_GUTTER + (UI.SCROLLBAR_WIDTH or 12)
        other = other + UI.LIST_RIGHT_GUTTER + (UI.SCROLLBAR_WIDTH or 12)
        at[2 * k + 1], at[2 * k + 2] = setTight and other or own, setTight and own or other
        wx[k + 1] = extra
    end
    for k = drops + 2, #wx do wx[k] = nil end
    for k = 2 * drops + 3, #at do at[k] = nil end
    needs.drops = drops
    needs.fs, needs.fc = at[1], at[2]
    needs.ks, needs.kc = at[2 * drops + 1], at[2 * drops + 2]
    return needs
end

function UI.ListMoneyNeeds(columns, iconSize)
    if type(columns) ~= "table" then return nil end
    return fillMoneyNeeds(normalizeColumns(columns, iconSize, false), false, {})
end

-- Whether the spaces would take room that a kept column's words want and the compact form leaves
-- them.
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
        -- The first drop at which either form fits decides.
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

-- Up to three lists and bars on one pane share one money form: compact where any of them needs it.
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

-- ── The layout ──────────────────────────────────────────────────────────────

-- The last size heard, else the frame's own, else the declared one. nil lays the columns at their
-- declared widths.
local function listWidth(list)
    if list._sizeW ~= nil then return list._sizeW end
    if type(list.GetWidth) == "function" then
        local ok, w = pcall(list.GetWidth, list)
        if ok and type(w) == "number" and w > 0 then return w end
    end
    return list._declaredWidth
end

-- A search box in the header stands over the columns' right end, so they leave it room.
local function searchReserve(list)
    if list.search == nil or not list._searchInHeader or not list._filterable then
        return 0
    end
    return (list._searchWidth or 0) + UI.LIST_COLUMN_GAP
end

-- The list's own need is kept in `_ownTight`, apart from the form its pane holds it to.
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

-- Changes the money form where the width, the room or the set calls for it. A new `set` is measured
-- again by its caller.
followMoneyForm = function(list, set)
    local tight = moneyFormOf(list, set or list._columns)
    if (list._tightMoney == true) == tight then return false end
    list._tightMoney = tight
    if set == nil then followMeasuredWidths(list) end
    retightCells(list, tight)
    return true
end

-- The narrowest a word column is cut to: an icon and a few letters, with the rest in the row's
-- hover.
local LAST_RESORT_WIDTH = 32

-- The width left for the columns themselves, and how many are shown.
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

-- Shares `surplus` among one tier's shown columns, each up to its ceiling: flex columns by weight,
-- or the fixed columns that may grow. Whole units only. Returns what is left over.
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
            -- Only fractions are left: the first column with room takes them.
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

-- Used when no declared column can drop and the floors do not fit. Cuts word columns below their
-- floors, rightmost first. A figure is never cut: money would lose denominations, a count its
-- digits. Returns the deficit left.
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

-- The space kept between two columns of left-aligned words, so that they do not read as one. It
-- comes only out of spare width, before any column grows; it never drops or narrows a column.
UI.LIST_TEXT_GUTTER = 12
local WORD_CELLS = { text = true, item = true, badge = true, glyph = true }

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
    -- Never out of the room a flex column's words want.
    local kept, measured = 0, nil
    for i = 1, #columns do
        local column = columns[i]
        if column.shown and column.flex then
            local short = wantWidth(column) - column.w
            if short > 0 then kept = kept + short end
            measured = column.wantW ~= nil and measured ~= false
        end
    end
    -- Needs twice the room while a growing column's words are not measured, so that a gutter does
    -- not cut a name.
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

-- A flex column short of its words takes room that a fixed column holds past its own rows' words,
-- rightmost first.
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

-- nil for a flex column.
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

-- Gives every shown column its width. While they do not fit, fixed columns shrink toward
-- `minWidth`, then the highest drop rank goes, then words are cut, then the rightmost column goes,
-- so nothing is laid past the edge. `held` is a column laid as dropped. Returns whether a fixed
-- column shrank.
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
                -- In proportion to what each can give, those with `shrinksFirst` before the rest.
                -- The widths are floored, so together they give enough.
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
                -- Still too wide: the rightmost column goes, but never the first.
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
                    -- One column wider than the list takes the list's width.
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

-- Whether a shown flex column is narrower than its words, the icon left out.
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

-- A column that `yields` drops where a flex column's words are cut beside it and whole without it.
-- Plain `yields` applies only where a fixed column had to shrink; "words" always.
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

--- Which keys of `declared` the list would show, and at what widths, without changing the list.
--- `atWidth` asks for a width it is not laid at yet. nil with no width.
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

-- Which of `columns` are shown, as bits; nil before their first layout.
function away.shownBits(columns)
    local bits = 0
    for i = 1, #columns do
        local shown = columns[i].shown
        if shown == nil then return nil end
        if shown then bits = bits + 2 ^ i end
    end
    return bits
end

-- Returns whether the list has columns, and whether one gave way or came back.
local function layoutColumns(list)
    local columns = list._columns
    if columns == nil then return false end
    local tails = list._tails
    local width = listWidth(list)
    local was = away.shownBits(columns)
    fitShown(list, columns, tails, width)
    local x = UI.LIST_LEFT_GUTTER
    local dropped = 0
    local previous = nil
    for i = 1, #columns do
        local column = columns[i]
        -- An item column too narrow for its words beside the icon draws them without it.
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
    -- Lets a bind skip hideDroppedCells at the cost of one comparison.
    list._dropped = dropped
    return true, was ~= nil and was ~= away.shownBits(columns)
end

-- ── Columns the player hides (Retail and WoW Forever) ──────────────────────────
--   A right-click on the header of a list built with `columnsId` offers them. Never the first
--   column, an item column, one with no caption or a `required` one, such as the age that every
--   price must carry. The profile keeps them in `listColumns`, `{ [columnsId] = "key,key" }`. A
--   hidden column is laid out as a dropped one.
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

function away.read(list)
    local set = {}
    if not away.offered(list) then return set end
    local raw = away.store()
    local text = raw and raw[list._columnsId]
    if type(text) ~= "string" or #text > UI.LIST_COLUMNS_MAX_BYTES then return set end
    for key in text:gmatch("[^,]+") do set[key] = true end
    return set
end

function away.hideable(columns, i)
    local column = columns[i]
    if i <= 1 or column.cell == "item" or column.required then return false end
    local caption = captionText(column)
    return type(caption) == "string" and caption ~= ""
end

-- The keys hidden from `list` that may be hidden, as a set; nil for none.
function away.of(list, columns)
    if type(list) ~= "table" or type(columns) ~= "table" then return nil end
    -- Read again after any change, so two lists with one id follow each other.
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

--- For a surface that orders or lays its own column set, so that it does not sort by a hidden
--- column. It must still hand that column to the list.
function UI.ListColumnHidden(list, key)
    return away.offered(list) and away.hides(list, key) or false
end

-- `set` without the hidden columns; `set` itself where there are none.
function away.kept(list, set)
    local out = away.of(list, set)
    if out == nil then return set end
    local kept = {}
    for i = 1, #set do
        if not out[set[i].key] then kept[#kept + 1] = set[i] end
    end
    return kept
end

-- On a list that hides columns, the right button opens their menu.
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

-- Returns whether the menu opened.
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

-- An order by a column now hidden gives way to the declared one, else to the first column's.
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
--   Where a scrolling page continues past `viewport`, its edge fades into `groundToken`, so no line
--   is cut through its letters. Call `fade:Update(moreAbove, moreBelow)` as the page moves.
--   `opts.grain` is the token of the grain on that ground. On a client that draws no gradient there
--   is no band.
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

function scrollFade.band(viewport, edge, token, height, level, grain)
    local band = createFrame("Frame", viewport)
    if band == nil then return nil end
    -- It lies over the page's words by design; this tells the layout checks so.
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

-- Every list needs an empty state: `emptyState`, or `sectionId` for that section's own. `emptyState
-- = {}` says that the pane around it draws one. Window.lua loads later, so UI.StateModel is looked
-- up here.
local function emptyStateFor(opts)
    if type(opts.emptyState) == "table" then return opts.emptyState end
    if opts.sectionId ~= nil and type(UI.StateModel) == "function" then
        local ok, model = pcall(UI.StateModel, "empty", opts.sectionId)
        if ok and type(model) == "table" then return model end
    end
    return nil
end

-- The theme has already resized the hairlines and the well, so the grounds, marks and glyphs
-- follow. The pool is resized only where the row pitch moved.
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
    -- Built with no size or anchor, so that the size script is set before the client's first
    -- layout. `bg = false` means that the caller already drew a well; any other `bg` is the well's
    -- ground. Where the art cannot draw, the edge goes on a frame above the rows, which would cover
    -- it.
    local framed = opts.bg == false
    local edgeToken = type(opts.border) == "string" and opts.border or nil
    local frame = UI.Frame(parent, {})
    if frame == nil then return nil end
    if not framed then
        local material = materials()
        local ok, well = false, nil
        if material ~= nil and type(material.surface) == "function" then
            -- No grain, since this floor lies under the words of every other row. The side shade is
            -- as deep as the corner that the row grounds keep clear of.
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
                -- The recipe's own edge lies under the rows, so it is cleared and the lifted one
                -- stands for it.
                if frame._borderPath ~= nil and type(UI.Theme) == "table"
                    and type(UI.Theme.paintBorder) == "function" then
                    pcall(UI.Theme.paintBorder, frame, "line.hard", 0)
                end
            else
                edgeToken = nil
            end
        else
            -- UI.Material did not load: a flat ground.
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
    -- The rows then draw only their stripe.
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
    -- "top" is for a pane too short to centre three lines in.
    frame._statePlacement = opts.statePlacement == "top" and "top" or "center"
    -- The state fills the well. NeedHeight still answers the state's own height.
    frame._stateFill = opts.stateFill == true
    frame._loadingModel = loadingModelFor(frame)
    -- true takes the kit's "No matches" with its Clear search button, and a table is the caller's
    -- own model. Without it a filtered list shows its empty state.
    if opts.noMatchState == true then
        frame._noMatchModel, frame._noMatchOwn = noMatchModelFor(frame), true
    elseif type(opts.noMatchState) == "table" then
        frame._noMatchModel = opts.noMatchState
    end
    frame._hover = opts.hover ~= false
    -- false: the hover shows no item tooltip. "bare": the item's tooltip without the addon's own
    -- rows, for a list that must not read as a price lookup.
    frame._itemHover = opts.itemHover ~= false
    frame._itemBare = opts.itemHover == "bare"
    frame._zebra = opts.zebra ~= false
    frame._declaredWidth = tonumber(opts.width)
    frame._selectionMode = opts.selectionMode or "single"
    frame._onActivate = type(opts.onActivate) == "function" and opts.onActivate or nil
    frame._onSelectionChanged = type(opts.onSelectionChanged) == "function"
        and opts.onSelectionChanged or nil
    -- `onContext(id, index, row)`: a right-click picks the row, never lets it go, and then calls
    -- this.
    frame._onContext = type(opts.onContext) == "function" and opts.onContext or nil
    -- `onRowPress(id, index)`: a plain left click on a list that picks no rows.
    frame._onRowPress = type(opts.onRowPress) == "function" and opts.onRowPress or nil
    -- `keepsPick(id)`: returning true keeps a picked row picked when it is clicked again.
    frame._keepsPick = type(opts.keepsPick) == "function" and opts.keepsPick or nil
    -- The list's name in the profile for the columns the player hides.
    frame._columnsId = type(opts.columnsId) == "string" and opts.columnsId or nil
    frame._density = opts.density
    frame._subline = opts.subline == true
    -- The order every new provider starts in.
    frame._declaredSort = type(opts.sort) == "table" and opts.sort or nil
    frame._offsetRow, frame._offsetPx = 0, 0
    frame._placed = {}
    frame._appliedOffsetPx = 0
    frame._generation = 0
    frame._count = 0
    frame._pool = 0
    frame._visible = 0
    frame._structAlloc = 0
    frame._structAllocKind = nil
    frame._probeTicks = 0
    frame._probeOpen = false
    -- Built once and refilled, so that reading the probe allocates nothing it would count.
    frame._probeReport = { structAlloc = 0, structAllocDelta = 0, ticks = 0 }
    frame._firstVisible, frame._lastVisible = 0, 0
    -- Built once per list; they hold no state of a turn.
    frame._continueFn = buildContinuation(frame)
    frame._coalesceFn = buildCoalesce(frame)

    local height = tonumber(opts.height) or 0
    local headers = opts.headers ~= false
    frame._headless = not headers
    frame._headerHeight = headers and themeRow("header", 22) or 0
    frame._bodyHeight = height - frame._headerHeight
    if frame._bodyHeight < 0 then frame._bodyHeight = 0 end

    frame._keyHeld = function(key)
        if type(key) ~= "function" then return false end
        local ok, down = pcall(key)
        return (ok and down) and true or false
    end

    -- A button laid over a cell (`row._cellPress`) takes only the hover, so the row gets every
    -- click. Returns that button while it is under the pointer.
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

    -- ── The shared scripts ─────────────────────────────────────────────────────
    --   Built once per list, since a closure per row would allocate. A modified click on a row with
    --   an item goes to the client's link handler first.
    frame._onRowClick = function(row, button)
        local list = row._list
        if list == nil then return end
        local modified, router = _G.IsModifiedClick, _G.HandleModifiedItemClick
        local held, okLink, chat, okDress, dress = false, false, nil, false, nil
        if type(modified) == "function" then
            okLink, chat = pcall(modified, "CHATLINK")
            okDress, dress = pcall(modified, "DRESSUP")
            -- Without an argument the client answers whether any modifier is held.
            local okAny, any = pcall(modified)
            held = ((okLink and chat) or (okDress and dress) or (okAny and any)) and true or false
        end
        -- For a client that answers nothing there.
        if not held then
            held = frame._keyHeld(_G.IsShiftKeyDown) or frame._keyHeld(_G.IsControlKeyDown)
                or frame._keyHeld(_G.IsAltKeyDown)
        end
        if type(modified) == "function" then
            if (okLink and chat) or (okDress and dress) then
                -- The row's item: its own cell's link, else the one its provider names.
                local cell = row._itemCell
                local link = cell ~= nil and type(cell.ItemLink) == "function"
                    and cell:ItemLink() or nil
                if link == nil and list._itemHover then
                    link = rowTooltip.providerLink(list, row)
                elseif link ~= nil then
                    link = rowTooltip.whole(link)
                end
                if link ~= nil then
                    -- The router's answer is ignored: the client returns false wherever no chat
                    -- line took the link, even after one of our own boxes took it.
                    if type(router) == "function" then pcall(router, link) end
                    return
                end
            end
        end
        if row._id == nil then return end
        -- A plain left click over a cell's button is that button's; any other click is the row's.
        local cellPress = (button == nil or button == "LeftButton") and not held and cellPressUnder(row) or nil
        if cellPress ~= nil then
            local click = cellPress:GetScript("OnClick")
            if type(click) == "function" then pcall(click, cellPress, "LeftButton") end
            return
        end
        if button == "RightButton" and list._onContext ~= nil then
            -- The menu acts on the selection, so the row is picked first.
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
    frame._onRowEnter = function(row)
        local list = row._list
        if list == nil then return end
        row._hovered = true
        if row.hover ~= nil and not row._blank then call(row.hover, "Show") end
        paintLowCells(list, row)
        if row._blank then return end
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.SetOwner) ~= "function" then return end
        -- `itemHover = false` counts as no item.
        local cell = list._itemHover and row._itemCell or nil
        local link = cell ~= nil and type(cell.ItemLink) == "function" and cell:ItemLink() or nil
        local id = cell ~= nil and cell._itemId or nil
        row._hoverItemId = nil
        if link == nil and id == nil and list._itemHover then
            id, link = rowTooltip.providerItem(list, row)
            row._hoverItemId = id
        end
        if link == nil and id == nil then
            -- With no item, the hover shows the provider's head, the text the cells cut short, then
            -- the provider's lines.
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
        -- The row already owns the tooltip, so the provider's lines go under the item's own, then
        -- the cut words.
        local lines = showHoverLines(list, row, tip, true)
        local cut = addCutText(list, row, tip)
        row._tooltipShown = (shown or lines or cut) and true or nil
    end
    frame._onRowLeave = function(row)
        local list = row._list
        row._hovered = false
        if row.hover ~= nil then call(row.hover, "Hide") end
        if list ~= nil then paintLowCells(list, row) end
        -- Hides only a tooltip that this row opened and still owns.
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
        -- Both clicks of a double click over a cell's button were that button's.
        if cellPressUnder(row) ~= nil then return end
        pcall(list._onActivate, row._id, row._index)
    end
    -- `provider.firstSort[key] = "desc"` opens a column with its highest first. A click on the
    -- sorted column reverses it.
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
    -- `headerOpensUp` is for a band with a tab row on it: square and without the light top lip, so
    -- that the chosen tab joins it with no seam.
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

    -- The body runs the header's full width; positionRow keeps the rows off the scrollbar's band
    -- while the bar shows.
    local scrollbarWidth = UI.SCROLLBAR_WIDTH or 12
    frame._barWidth = scrollbarWidth
    frame._rowInset = 0
    -- The client gives a frame of no height no rectangle, and nothing anchored to it is drawn. So
    -- the body of a list with no header hangs from the list.
    local above = headers and frame.header or nil
    frame.body = UI.Frame(frame, {
        height = frame._bodyHeight,
        point = { { "TOPLEFT", above or frame, above and "BOTTOMLEFT" or "TOPLEFT", 0, 0 },
            { "TOPRIGHT", above or frame, above and "BOTTOMRIGHT" or "TOPRIGHT", 0, 0 } },
    })
    if frame.body == nil then return nil end
    -- Where the client cannot clip, the refresh hides the partial row.
    frame._clips = call(frame.body, "SetClipsChildren", true)

    -- The search box stands in the header, and the columns leave it room. With `searchParent` it
    -- stands elsewhere and they do not.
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

    -- The scrollbar has a frame of its own: the layout tests count the body's children and flag a
    -- control laid over a sibling frame. `slider` is its published name.
    frame.lane = UI.Frame(frame, {
        width = scrollbarWidth,
        point = { { "TOPRIGHT", frame.body, "TOPRIGHT", 0, 0 },
            { "BOTTOMRIGHT", frame.body, "BOTTOMRIGHT", 0, 0 } },
    })
    if frame.lane == nil then return nil end
    -- The track takes the panel's tone, since its usual one is the well's ground and would not
    -- show.
    frame.scrollBar = UI.ScrollBar(frame.lane, {
        width = scrollbarWidth,
        point = { { "TOPLEFT", frame.lane, "TOPLEFT", 0, 0 },
            { "BOTTOMLEFT", frame.lane, "BOTTOMLEFT", 0, 0 } },
        onChange = function(offset) frame:ScrollTo(offset + 1) end,
        track = "bg.panel",
    })
    frame.slider = frame.scrollBar

    -- An edge on the list's own frame would lie under the header band and the rows, so it gets a
    -- frame above them.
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

    -- On the list itself, so that the wheel also works over the header.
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
    -- Asks the view, which can change by itself: a wait that times out becomes an error.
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

    -- False where the provider does not say. On the older auction house a row is only a position in
    -- a page whose order the client does not promise.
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
        -- The new set may change the money form; it is measured again only then.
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
                -- Only the widths moved, so the same headers and cells are placed again and nothing
                -- is built.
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
            -- The same provider handed back, refilled: scroll, sort, filter and selection stay. The
            -- filter goes first, because it may rebuild the index and undo the sort.
            if self._filterable and type(provider.setFilter) == "function" then
                pcall(provider.setFilter, provider, self._filter or "")
            end
            -- With `markOnly` the refill already is in that order.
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
            -- Bound in this call and blanking no row, so a caller can read its rows straight after.
            return refreshGuarded(self)
        end

        -- A different provider is a different list, so it starts at the top.
        self._sortable = {}
        self._sortKey, self._sortDir, self._sortMarkOnly = nil, nil, nil
        self._offsetRow = 0
        self._filter = nil
        paintHeaders(self)
        -- Clearing a filter shows whether the provider can filter at all, so the search box is
        -- hidden before the player types.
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
        -- The search box takes room in the header, so the columns are laid out again.
        if wasFilterable ~= filterable and self._searchInHeader then
            followMeasuredWidths(self, true)
            self:Layout()
        end
        -- After the filter, which may rebuild the index in its natural order.
        if applyDeclaredSort(self, provider) then paintHeaders(self) end
        return refreshGuarded(self)
    end

    -- Rebinds every visible row now. For bursts of events use Invalidate, which waits for the next
    -- frame.
    function frame:Refresh()
        self._generation = self._generation + 1
        self._resumeAt = nil
        return refreshGuarded(self)
    end

    -- Says the hovered row's tooltip again after a surface changed its rows under a still pointer.
    -- Returns whether a row was hovered.
    function frame:Rehover()
        for slot = 1, #self._rows do
            local row = self._rows[slot]
            if row._hovered and row._visible ~= false then return rehover(self, row) end
        end
        return false
    end

    -- Never called in a bind, which must stay cheap. A bind may write by which columns are shown
    -- (ColumnShown), so the rows are bound again when one gives way or comes back.
    function frame:Layout()
        local laid, moved = layoutColumns(self)
        if not laid then return false end
        positionHeaders(self)
        for slot = 1, #self._rows do positionCells(self, self._rows[slot]) end
        if moved then self:Refresh() end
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

    -- For figures beside the list that must spell money the same way.
    function frame:MoneyTight() return self._tightMoney == true end
    -- The form the list needs at its width, whatever its pane holds it to.
    function frame:MoneyNeedsTight()
        if self._ownTight ~= nil then return self._ownTight end
        return self._tightMoney == true and self._moneyHold ~= true
    end
    -- Set by UI.PaneMoneyTight. Returns whether the form drawn changed.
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

    -- Walks every row unless the provider has a faster `indexOfId`.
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

    -- Scrolls just far enough to show the whole row. `clearFilter` may clear a search that hides
    -- it, so only a jump to a known row passes it.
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

    -- A line turned off is emptied as well as hidden, since a hidden region keeps its text. Returns
    -- whether anything changed.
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

    -- The well always fills the frame, so this only records what the caller asked for.
    function frame:SetCardFill(on)
        on = on == true
        if (self._cardFill == true) == on then return false end
        self._cardFill = on or nil
        return true
    end

    function frame:SetDensity(density)
        self._density = density
        -- nil hands the choice back to the player's own setting, which the theme then keeps
        -- current.
        self._densityFollows = density == nil
        resizePool(self)
        self._generation = self._generation + 1
        self._resumeAt = nil
        return refreshGuarded(self)
    end

    -- For a caller that owns the size, such as a UI.Stack slot. `fromClient` means that the frame
    -- already has it, so only what is inside is laid out.
    function frame:SetListSize(newWidth, newHeight, fromClient)
        local w, h = tonumber(newWidth), tonumber(newHeight)
        -- A size from the owner is newer than the one the client reported for the same resize, so
        -- the pending one is dropped.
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
        -- The well's corner is limited by the frame's thinner side.
        if self.well ~= nil then self.well:Recut() end
        if settleGroundInset(self) then positionHeaders(self) end
        resizePool(self)
        self:Layout()
        self._generation = self._generation + 1
        self._resumeAt = nil
        local done = refreshGuarded(self)
        -- The refresh does not repaint a wait already on screen, but its place depends on the
        -- height.
        placeStateView(self)
        return done
    end

    -- The last width handed over or heard, or nil.
    function frame:LaidWidth() return self._sizeW end

    -- Runs what waits for the next frame now (a reported size, a refresh, rows left unbound), for a
    -- caller that shows the list this frame. The timers then find nothing to do. Returns whether
    -- anything ran.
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

    -- Moves every row by part of a row, only when `px` changed; the pool's one spare row fills the
    -- gap.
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
        -- The provider was asked this time, so a refresh asks it again.
        self._sortMarkOnly = nil
        self._sortedAt = provider.cache._reindexed
        paintHeaders(self)
        return self:Invalidate()
    end

    -- Takes effect with the next provider.
    function frame:SetDefaultSort(spec)
        self._declaredSort = type(spec) == "table" and spec or nil
        return true
    end

    function frame:SortIsDeclaredOnly() return self._sortMarkOnly == true end

    -- The height that shows every row, or the state with its margins, for a stack that fits its
    -- list. nil where the list cannot say yet.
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

    -- A section's own state (a UI.StateView variant and its model), drawn in place of the list's
    -- while there are no rows. A nil `variant` hands the list's own states back. Returns whether it
    -- was taken.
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
        -- A new filter starts at the top; the same one again keeps the player's place.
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

    -- Builds a table, so a call inside a bind is counted as a fault.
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

    -- `onSelectionChanged` gets the list, not the ids: call `list:Selection()` for them.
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

    -- For the tests only: forces the counter's "closure" case.
    function frame:_DropContinuationClosure()
        self._continueFn = nil
        return true
    end

    -- A list built with its own density keeps it.
    frame._densityFollows = opts.density == nil
    function frame:OnThemeChanged(kind)
        -- The fonts are already the new ones here, so every width is measured afresh.
        if kind == nil or kind == "scale" then
            forgetMeasuredWidths()
            followMeasuredWidths(self)
            -- The new widths may call for the other money form.
            followMeasuredWidths(self, true)
            paintHeaders(self)
            followPixelGrid(self)
        end
        if kind == nil or kind == "colour" or kind == "color" then
            paintHeaders(self)
        end
        if kind ~= nil and kind ~= "density" then return end
        if not self._densityFollows then return end
        self:SetDensity(nil)
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    -- ── The list follows its frame ─────────────────────────────────────────────
    --   The client fires OnSizeChanged for every pixel of a drag, so it is handled once a frame.
    frame._followFn = function()
        frame._followArmed = false
        local w, h = frame._pendingW, frame._pendingH
        frame._pendingW, frame._pendingH = nil, nil
        -- The list's owner set a size after this was armed, and that one is newer.
        if w == nil or h == nil then return end
        frame:SetListSize(w, h, true)
    end
    -- A need that moved while the list was hidden is told now.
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

    -- Recorded before the frame is sized, so that the size script does not take the declared size
    -- for a change.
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
