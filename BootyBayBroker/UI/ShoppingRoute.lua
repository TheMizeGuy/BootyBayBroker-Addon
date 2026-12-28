-- UI/ShoppingRoute.lua — what the Shopping page says of a line a press of ours wrote (Bought.lua's
-- record), on Retail and WoW Forever. On one the leveling route's Shop missing wrote, what the route
-- counted one unit at stands where an empty max price says "Any price", and a listing a fifth or more
-- above it is amber: a figure to hold the listings against, never a limit. On any such line the stock
-- goes on with what the player's other characters hold (WhoHasIt.lua). A line the player made stays as
-- it is. It takes the names UI/Shopping.lua shares and hands its own to that file and to
-- UI/ShoppingFrames.lua on `own`, as UI/ShoppingCosts.lua does.

local _, BBB = ...

local UI = BBB.UI

local shopping = BBB._shoppingShared
local TEXT, own = shopping.TEXT, shopping.own
local call, ask, isLocal, taskByUid = shopping.call, shopping.ask, shopping.isLocal, shopping.taskByUid
local setResolver, clearLabel, setShown = shopping.setResolver, shopping.clearLabel, shopping.setShown
local shownFlag, unitOf = shopping.shownFlag, shopping.unitOf

function TEXT.routeExpects(money) return BBB.FormatLabel("SHOP_ROUTE_EXPECTS", "Your route expects %s", money) end

-- ── Whose line it is ────────────────────────────────────────────────────────

-- The list line behind row `task`, as Bought.lua reads one; filled again at each question.
local line = {}

local function written(task)
    if type(task) ~= "table" or not isLocal(task) or task.scope ~= "shopping" then return false end
    line.id = tonumber(tostring(task.taskUid):match("%.(%d+)$"))
    line.itemId, line.suffix, line.retailKey = task.itemId, task.suffix, task.retailKey
    line.qty, line.rev = task.requestedQty, task.revision
    return ask("BoughtLineWritten", line)
end

-- What the route counted one of row `task`'s item at, and when that price was read; nil for a line no
-- route's press wrote as it stands, and while the pane has no price of the item to draw itself.
function own.countedOf(task)
    local wrote, copper, at = written(task)
    if wrote ~= true or copper == nil or own.lineQuote(task) == nil then return nil end
    return copper, at
end

-- ── What the route counted ──────────────────────────────────────────────────

local function countedWords()
    local figures = own.figures
    local words = TEXT.routeExpects(ask("FormatMoneyIcons", figures.counted) or "")
    local age = figures.countedAt ~= nil and ask("ScanAgeText", figures.countedAt) or nil
    if type(age) ~= "string" or age == "" then return words end
    return words .. BBB.JoinSeparator() .. age
end

-- On the line under an empty max price box, `source`: whether the route's figure stands there.
function own.paintCounted(source, task)
    local copper, at = own.countedOf(task)
    if copper == nil then return false end
    own.figures.counted, own.figures.countedAt = copper, at
    return setResolver(source, countedWords)
end

-- Those words on their line, `source`, in `room`: folded in two where one line cannot hold them, as the
-- market ages fold. Answers the height they then take, nil on one line and for other words.
function own.foldCounted(source, room)
    local two = rawequal(source._resolver, countedWords) and UI.TextWidth(source, 0) > room
    call(source, "SetWordWrap", two)
    if not two then return nil end
    call(source, "SetMaxLines", 2)
    return own.linesHeight(source, 2)
end

-- The unit prices of the first `count` listings shown: amber from a fifth above what the route counted on.
function own.inkUnits(detail, band, count)
    local counted = own.countedOf(taskByUid(own.selectedUid()))
    for index = 1, count do
        local cell = detail.band[index] and detail.band[index].unitPrice or nil
        local unit = counted ~= nil and tonumber(unitOf(band[index])) or nil
        call(cell, "SetInk", unit ~= nil and unit * 5 >= counted * 6 and "tip.reason" or "text.hi")
    end
end

-- ── What the other characters hold ──────────────────────────────────────────

local function othersWords() return own.figures.others end

local function stockWithOthers()
    local f = own.figures
    if (f.stock or 0) <= 0 and (f.coming or 0) <= 0 then return f.others end
    return TEXT.stockLine(f.stock, f.coming) .. BBB.JoinSeparator() .. f.others
end

-- The other characters' stores are read in steps after the login: the page is painted once more then.
local function awaitOthers()
    if own.othersDue then return end
    own.othersDue = BBB.ClientAfter(1, function()
        own.othersDue = nil
        own.scheduleRefresh()
    end) and true or nil
end

-- How long the holders' words stand before they are read again, in seconds: whoever holds the goods is
-- logged out, so only their age moves.
local OTHERS_STAND = 60
-- Their own line's least height.
local OTHERS_LINE = 16

-- The holders' words for row `task`, kept on `own.figures` for the pane's width to place: `othersAll` of
-- item `othersOf`, `othersShort` with one of them by name, and `others`, what the last pane had room for.
function own.paintOthers(detail, task, itemId)
    local figures, now = own.figures, own.frameClock()
    if itemId == nil or written(task) ~= true then
        figures.othersOf, figures.othersAll = nil, nil
    elseif figures.othersOf ~= itemId or now - figures.othersAt >= OTHERS_STAND then
        local text, read = ask("OthersHoldText", itemId)
        figures.othersAll, figures.othersShort, figures.othersAt = text, nil, now
        -- Not read yet is no answer to keep.
        figures.othersOf = read ~= false and itemId or nil
        if read == false then awaitOthers() end
    end
    own.fitOthers(detail, tonumber(call(detail.identity, "GetWidth")) or 0)
end

-- Behind the stock where one line of `width` holds both; else on a line of its own, which this answers with
-- the height it takes, there with one holder by name where two have no room. A pane showing no line has none.
function own.fitOthers(detail, width)
    local figures, row = own.figures, detail.identity
    local under = row.others
    if figures.othersAll ~= nil and shownFlag(row) then
        figures.others = figures.othersAll
        setResolver(detail.stock, stockWithOthers)
        if width > 0 and UI.TextWidth(detail.stock, 0) > width then
            if under == nil then
                under = UI.Label(row, { font = "small", color = "text.mid" })
                row.others = under
            end
            if (figures.stock or 0) > 0 or (figures.coming or 0) > 0 then
                setResolver(detail.stock, own.FIGURE_TEXT.stock)
            else
                clearLabel(detail.stock)
            end
            setResolver(under, othersWords)
            if UI.TextWidth(under, 0) > width then
                figures.othersShort = figures.othersShort or ask("OthersHoldShort", figures.othersOf)
                figures.others = figures.othersShort
                setResolver(under, othersWords)
            end
            setShown(under, true)
            return under, math.max(OTHERS_LINE, math.ceil(tonumber(call(under, "GetStringHeight")) or 0) + 2)
        end
    end
    if under ~= nil then
        clearLabel(under)
        setShown(under, false)
    end
    return nil
end
