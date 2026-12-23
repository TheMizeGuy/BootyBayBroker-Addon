-- UI/ScanTab.lua — a scan shows on the Scan tab's own word, whichever of the dock's tabs the
-- player is on (Retail and WoW Forever: `_Mainline.toc` alone lists this file). A mark turns
-- beside "Scan" while the house has not answered; then the word is "Scan 42%" while the
-- listings are read; then "Scan" again. The share is the scan lane's own, which the Scan tab's
-- bar fills by too (ReplicateScanState's `percent`); while nothing says how long the list is, as
-- at the start of a first scan, the mark turns on. A page-by-page read turns the mark too, and
-- holds it still while it waits. A scan that priced nothing leaves a warning mark until the tab
-- is opened, only where the player pressed for it or nothing prices the realm. While the house
-- owes the answer our tab in the game's own bottom row turns the same mark.
--
-- It writes through UI/AHDock.lua's doors (UI.SetDockTabWord, UI.SetDockTabMark,
-- UI.SetHouseTabWaiting), only what changed, and lays nothing out: the tab is as wide as
-- "Scan 100%" from the row's build on.
--
-- How long a house's last whole scan took is kept per house in the account file
-- (`global.scanner.houses`), for the Scan tab's waiting line.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local S = {}
UI.ScanTab = S

-- The houses remembered: more than one account plays at.
local HOUSES_MAX = 12
-- A stored time past this says nothing.
local SECONDS_MAX = 3600

-- The visit being watched: `startedAt` its record's start, `percent` the share last said, `kept`
-- once its time is stored, `seen` once the Scan tab stood in sight after it ended.
local visit = { live = false }
-- What the tab was last told.
local drawn = {}

local function ask(name, ...)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, BBB, ...)
    if not ok then return nil end
    return value
end

local function whole(value, low, high)
    if type(value) ~= "number" or value ~= math.floor(value) then return nil end
    if value < low or value > high then return nil end
    return value
end

-- ── How long this house's last scan took ────────────────────────────────────

local function houseRow(key)
    if type(key) ~= "string" then return nil end
    local scanner = ask("GlobalTable", "scanner")
    local kept = type(scanner) == "table" and scanner.houses or nil
    local row = type(kept) == "table" and kept[key] or nil
    return type(row) == "table" and row or nil
end

--- How many seconds the last whole scan of the house `key` names took, from its request to its
--- prices, or nil where none is on record.
function BBB:LastScanTook(key)
    local row = houseRow(key)
    return row and whole(row.seconds, 1, SECONDS_MAX) or nil
end

local function keepHouse(last)
    local scanner = ask("GlobalTable", "scanner")
    local now, started = ask("ServerNow"), last.visitStartedAt
    if type(scanner) ~= "table" or type(last.key) ~= "string" or type(now) ~= "number"
        or type(started) ~= "number" then
        return
    end
    local seconds = whole(math.floor(now - started), 1, SECONDS_MAX)
    if seconds == nil then return end
    if type(scanner.houses) ~= "table" then scanner.houses = {} end
    scanner.houses[last.key] = { at = math.floor(now), seconds = seconds }
    local count, oldest, oldestAt = 0, nil, nil
    for key, row in pairs(scanner.houses) do
        count = count + 1
        local at = type(row) == "table" and whole(row.at, 0, 2 ^ 53) or 0
        if key ~= last.key and (oldest == nil or at < oldestAt) then oldest, oldestAt = key, at end
    end
    if count > HOUSES_MAX and oldest ~= nil then scanner.houses[oldest] = nil end
end

-- ── The visit in flight, and how the last one ended ─────────────────────────

-- The endings the Scan tab reads as a scan that stopped or fell short, by the lane's own words
-- (ReplicateScan.lua). A visit that ended before its request went out is none of them, nor is
-- one the tab has no line for: the warning leads to that line.
local PRICED_NOTHING = {
    ["replicate-empty"] = true, ["replicate-refused"] = true, ["replicate-timeout"] = true,
    ["throttle-dropped"] = true, ["replicate-list-gone"] = true,
    ["replicate-cut-short"] = true, ["replicate-unresolved"] = true,
    ["replicate-row-cap"] = true, ["no-consent"] = true,
}

-- Whether that visit read the whole house: the record says so once the store took the read, and
-- a Retail read, which keeps prices alone, by its ending and the rows it priced from.
local function readWhole(last)
    if last.priced ~= nil then return last.priced == "whole" end
    return last.stopReason == "replicate-complete" and (tonumber(last.rowsBanked) or 0) > 0
end

-- The lane's share, never 100 before the scan is over and never a step back where the list grew
-- under the read; nil until something says how long the list is.
local function share(live)
    local percent = tonumber(live.percent)
    if percent ~= nil then
        visit.percent = math.max(visit.percent or 0, math.min(99, math.max(0, percent)))
    end
    return visit.percent
end

-- Whether the Scan tab itself stands in sight.
local function inSight()
    local view = ask("ScanSectionView")
    return type(view) == "table" and view.shown == true
end

-- What the last visit left behind: its time kept once, and whether a warning is owed.
local function warned()
    if visit.startedAt == nil then return false end
    local last = ask("ReplicateLastVisit")
    if type(last) ~= "table" or last.visitStartedAt ~= visit.startedAt then return false end
    if readWhole(last) then
        if not visit.kept then
            visit.kept = true
            keepHouse(last)
        end
        return false
    end
    if last.priced ~= "none" and not PRICED_NOTHING[last.stopReason] then return false end
    if visit.seen or inSight() then
        visit.seen = true
        return false
    end
    if not visit.manual and ask("HasPrices") == true then return false end
    return type(UI.ScanVerdictStands) == "function" and UI.ScanVerdictStands(last) == true
end

-- The page-by-page read's mark: still while it waits on something other than its own pace.
local function walkMark()
    local walk = ask("BrowseWalkState")
    if type(walk) ~= "table" then return nil end
    local hold = walk.phase == "held" and walk.hold or nil
    if hold ~= nil and hold ~= "gate" and hold ~= "pace" then return "paused" end
    return "busy"
end

-- ── The tab ─────────────────────────────────────────────────────────────────

local function percentText(n)
    return BBB.FormatLabel("UI_DOCK_TAB_SCAN_PERCENT", "Scan %d%%", n)
end

local function word()
    return drawn.percent ~= nil and percentText(drawn.percent) or nil
end

local function widest() return percentText(100) end

local function draw(percent, mark)
    if type(UI.SetDockTabWord) ~= "function" then return end
    -- A narrow row that cannot keep the share's width keeps the mark for the whole scan.
    if percent ~= nil and UI.DockTabHolds("scan") == true then mark = nil else percent = nil end
    if drawn.percent ~= percent then
        drawn.percent = percent
        UI.SetDockTabWord("scan", word)
    end
    if drawn.mark ~= mark then
        drawn.mark = mark
        UI.SetDockTabMark("scan", mark)
    end
end

-- Our own tab in the game's bottom row, for a player on one of the game's pages: it turns the
-- same mark while the house owes our request its answer and takes no other.
local function drawHouseTab(live)
    local owed = type(live) == "table" and live.requested == true and live.read ~= true
    if drawn.owed == owed or type(UI.SetHouseTabWaiting) ~= "function" then return end
    drawn.owed = owed
    UI.SetHouseTabWaiting(owed)
end

-- Chained, never claimed: Auctioning's hold and the Scan section hear the same notice.
local function listen()
    if S.listening then return end
    S.listening = true
    local previous = BBB.OnScanStateChanged
    BBB.OnScanStateChanged = function(...)
        if type(previous) == "function" then pcall(previous, ...) end
        S.Refresh()
        return true
    end
    -- Prices that come in after a failed scan take its warning away (warned).
    if type(BBB.RegisterPriceSourcesListener) == "function" then
        BBB:RegisterPriceSourcesListener(S.Refresh)
    end
end

--- Bring the tab up to what the scan lane says now: at every notice of the lane's and at every
--- edge the dock draws its scan section anew.
function S.Refresh()
    listen()
    local live = ask("ReplicateScanState")
    drawHouseTab(live)
    if type(live) == "table" then
        if not visit.live then visit = { live = true } end
        visit.manual = live.manual == true
        -- Its record, which opens once the visit has met the house; another addon's answer has
        -- none until it settles.
        if visit.startedAt == nil and live.foreign ~= true then
            local last = ask("ReplicateLastVisit")
            if type(last) == "table" and last.stopReason == nil then
                visit.startedAt = last.visitStartedAt
            end
        end
        draw(share(live), "busy")
        return
    end
    visit.live = false
    local warn = warned()
    draw(nil, walkMark() or (warn and "warn") or nil)
end

if type(UI.SetDockTabWord) == "function" then UI.SetDockTabWord("scan", word, widest) end
