-- Shows a scan on the Scan tab's own word and mark, whichever dock tab the player is on (Retail and
-- WoW Forever). It lays nothing out: the tab is as wide as "Scan 100%" from the start.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local S = {}
UI.ScanTab = S

-- The houses remembered: more than an account plays at.
local HOUSES_MAX = 12
-- A stored time past this says nothing.
local SECONDS_MAX = 3600

-- `startedAt` is the visit record's start, `percent` the share last said, `kept` set once its time
-- is stored, `seen` once the Scan tab stood in sight after it ended.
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

--- In seconds, from the request to the prices. Nil where no whole scan of the house `key` is on
--- record.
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

-- The endings, in `ReplicateScan.lua`'s words, that the Scan tab has a line for: the warning leads
-- the player to that line. A visit that ended before its request went out is none of them.
local PRICED_NOTHING = {
    ["replicate-empty"] = true, ["replicate-refused"] = true, ["replicate-timeout"] = true,
    ["throttle-dropped"] = true, ["replicate-list-gone"] = true,
    ["replicate-cut-short"] = true, ["replicate-unresolved"] = true,
    ["replicate-row-cap"] = true, ["no-consent"] = true,
}

-- Retail keeps prices alone, so a read there is judged by its ending and the rows it priced.
local function readWhole(last)
    if last.priced ~= nil then return last.priced == "whole" end
    return last.stopReason == "replicate-complete" and (tonumber(last.rowsBanked) or 0) > 0
end

-- Never 100 before the scan is over, and never a step back where the list grew under the read.
local function share(live)
    local percent = tonumber(live.percent)
    if percent ~= nil then
        visit.percent = math.max(visit.percent or 0, math.min(99, math.max(0, percent)))
    end
    return visit.percent
end

local function inSight()
    local view = ask("ScanSectionView")
    return type(view) == "table" and view.shown == true
end

-- Stores the visit's time once, and answers whether a warning is owed: only where the player
-- pressed for the scan or nothing prices the realm, and until the tab is seen.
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

-- Still while it waits on something other than its own pace.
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
    -- A row too narrow for the share keeps the mark for the whole scan.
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

-- Our tab in the game's own bottom row, for a player on one of the game's pages.
local function drawHouseTab(live)
    local owed = type(live) == "table" and live.requested == true and live.read ~= true
    if drawn.owed == owed or type(UI.SetHouseTabWaiting) ~= "function" then return end
    drawn.owed = owed
    UI.SetHouseTabWaiting(owed)
end

-- Chained, because others hear the same notice.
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

--- Runs at every notice of the scan, and whenever the dock draws its scan section anew.
function S.Refresh()
    listen()
    local live = ask("ReplicateScanState")
    drawHouseTab(live)
    if type(live) == "table" then
        if not visit.live then visit = { live = true } end
        visit.manual = live.manual == true
        -- The record opens once the visit has met the house; another addon's scan has none until it
        -- settles.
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
