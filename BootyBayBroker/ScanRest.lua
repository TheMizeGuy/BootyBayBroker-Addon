-- ScanRest.lua — when the automatic whole-house scan goes out on Retail and WoW Forever, where
-- nothing of it is uploaded. The request holds the game's message gate until the house has
-- answered, and every search, post and purchase waits behind it, so where a price is held the
-- scan waits for the player to rest, or to look at a page that has nothing without it. It opens
-- no visit while it waits: another addon's answer is still read as the player's own
-- (ReplicateScan.lua readForeign).
local _, BBB = ...

local shared = BBB._scanShared or {}

-- How old the newest held price may be for the scan to wait.
local HELD_PRICE_SECONDS = 36 * 3600
-- The rest asked for: the ordinary one, the one while a Post, Buy next or Cancel next stands
-- ready, and the one where another addon's scan was the last this house answered.
local REST_SECONDS, REST_PRESS_SECONDS, REST_FOREIGN_SECONDS = 10, 30, 60
-- How often the readings that need more than the pointer are taken.
local LOOK_SECONDS = 0.25
-- The auction window's tabs hang this far under its frame.
local TAB_ROW_HEIGHT = 40

local SENT = "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT"
local EVENTS = { SENT, "GLOBAL_MOUSE_DOWN", "AUCTION_HOUSE_CLOSED" }
local PRESS_FAMILIES = { buy = true, post = true, cancel = true }

-- `waiting`: a scan is held back; `since`: the frame clock of the last activity; `foreign`:
-- the longer rest applies; `lookedAt`: the last look; `x`, `y`, `box`, `text`: the pointer and
-- the edit box with the keyboard, as last read.
local rest = { waiting = false, frame = nil }

local function clock()
    local now = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    if type(now) ~= "number" or now ~= now then return nil end
    return now
end

-- One contained read of an addon method; nil where it is absent or raises.
local function ask(name, arg)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, BBB, arg)
    if not ok then return nil end
    return value
end

local function over(frame, below)
    local ok, seen, answer = pcall(function()
        return frame:IsVisible(), frame:IsMouseOver(0, below, 0, 0)
    end)
    return ok and BBB.PlainValue(seen) == true and BBB.PlainValue(answer) == true
end

-- Our own surfaces a player works at the house from, each read apart: a missing one hides none.
local OURS = { function() return BBB.UI.DockById("auction").panel end,
    function() return BBB.UI.WindowFrame() end }

-- Whether the pointer is where the player works: over the game's auction window, its tab row
-- included, or over one of ours; anywhere while that window is hidden, where another addon may
-- draw the house.
local function pointerOverHouse()
    local house = rawget(_G, "AuctionHouseFrame")
    local ok, seen = pcall(function() return house:IsVisible() end)
    if not ok or BBB.PlainValue(seen) ~= true or over(house, -TAB_ROW_HEIGHT) then return true end
    for _, read in ipairs(OURS) do
        local found, frame = pcall(read)
        if found and frame ~= nil and over(frame, 0) then return true end
    end
    return false
end

local function pointerMoved()
    local ok, x, y = pcall(rawget(_G, "GetCursorPosition"))
    if not ok then return false end
    x, y = BBB.PlainValue(x), BBB.PlainValue(y)
    local moved = x ~= rest.x or y ~= rest.y
    rest.x, rest.y = x, y
    return moved
end

-- Whether the box with the keyboard, or its text, is another one than at the last look.
local function typed()
    local ok, box = pcall(rawget(_G, "GetCurrentKeyBoardFocus"))
    box = ok and type(box) == "table" and box or nil
    local text = nil
    if box ~= nil then
        local read, value = pcall(function() return box:GetText() end)
        text = read and BBB.PlainValue(value) or nil
    end
    local changed = box ~= nil and (not rawequal(box, rest.box) or text ~= rest.text)
    rest.box, rest.text = box, text
    return changed
end

-- A press that cannot be read is taken to stand ready.
local function pressReady()
    local ui = BBB.UI
    local read = type(ui) == "table" and ui.ConfirmPressOnOffer or nil
    if type(read) ~= "function" then return false end
    local ok, offered = pcall(read, PRESS_FAMILIES)
    return not ok or offered == true
end

local function scanTabInSight()
    local view = ask("ScanSectionView")
    return type(view) == "table" and BBB.PlainValue(view.shown) == true
        and BBB.PlainValue(view.foreignTab) ~= true
end

-- Whether the player looks at Market > Deals where every deal's price is too old.
local function dealsWantScan()
    local ui = BBB.UI
    local read = type(ui) == "table" and ui.MarketWantsScan or nil
    if type(read) ~= "function" then return false end
    local ok, wanted = pcall(read)
    return ok and wanted == true
end

local function gateShut()
    local ok, ready = pcall(function()
        return rawget(_G, "C_AuctionHouse").IsThrottledMessageSystemReady()
    end)
    return ok and BBB.PlainValue(ready) == false
end

-- The wait's end is told: a page may be saying that this scan is coming.
local function stop()
    if not rest.waiting then return end
    rest.waiting, rest.box, rest.text = false, nil, nil
    pcall(rest.frame.SetScript, rest.frame, "OnUpdate", nil)
    for _, event in ipairs(EVENTS) do pcall(rest.frame.UnregisterEvent, rest.frame, event) end
    ask("OnScanStateChanged")
end

-- One look: over where a scan runs, its allowance is spent or the switch went off, and
-- otherwise the scan goes out once the player has rested, or at once for a page that needs it.
local function look(now)
    if ask("ReplicateScanState") ~= nil or ask("ReplicateThrottleWait") ~= nil
        or ask("AutoscanEnabled") ~= true then
        return stop()
    end
    if typed() then rest.since = now end
    -- Waiting for the house is no rest: its answer is what the player looks at next. Nor is one
    -- Post that lists many auctions, one after another, with nothing of ours sent meanwhile.
    if gateShut() or ask("AHPostListingItem") ~= nil then
        rest.since = now
        return
    end
    -- Another addon's scan still owed its answer is the one to read.
    if shared.foreignScanOwed ~= nil and shared.foreignScanOwed() then return end
    if not (scanTabInSight() or dealsWantScan()) then
        local wanted = rest.foreign and REST_FOREIGN_SECONDS
            or pressReady() and REST_PRESS_SECONDS or REST_SECONDS
        if now - rest.since < wanted then return end
    end
    -- In this order nobody is told of a scan neither held back nor out.
    ask("StartReplicateScan", false)
    stop()
end

--- Whether this visit's automatic scan is held back for the player's rest.
function BBB:ScanWaitsForRest() return rest.waiting end

local function onUpdate()
    local now = rest.waiting and clock()
    if not now then return end
    if pointerMoved() and pointerOverHouse() then rest.since = now end
    if rest.lookedAt ~= nil and now - rest.lookedAt < LOOK_SECONDS then return end
    rest.lookedAt = now
    look(now)
end

local function onEvent(_, event)
    if not rest.waiting then return end
    if event == "AUCTION_HOUSE_CLOSED" then return stop() end
    if event == SENT or pointerOverHouse() then rest.since = clock() or rest.since end
end

local function ensureFrame()
    if rest.frame ~= nil then return rest.frame end
    local ok, frame = pcall(rawget(_G, "CreateFrame"), "Frame")
    if not ok or type(frame) ~= "table" then return nil end
    if not pcall(frame.SetScript, frame, "OnEvent", function(...) pcall(onEvent, ...) end) then
        return nil
    end
    rest.frame = frame
    return frame
end

-- Whether a price of this house young enough to work with is held, by any open source.
local function priceHeld()
    local at, now = ask("NewestPriceAt"), ask("ServerNow")
    return type(at) == "number" and type(now) == "number" and now - at <= HELD_PRICE_SECONDS
end

--- Asked as the house opens and the automatic scan is due (ReplicateScan.lua): true where the
--- scan waits for the player's rest, false where it goes out now.
function shared.restBeforeScan()
    stop()
    if shared.sweepDestination == nil or ask("ReplicateThrottleWait") ~= nil
        or ask("IsNeutralAuctionHouse") == true or ask("IsUnidentifiedAuctionHouse") == true then
        return false
    end
    local dest = shared.sweepDestination(ask("GetUploadRegionKey"))
    if dest == nil or dest == "export" or not priceHeld() then return false end
    local now, frame = clock(), ensureFrame()
    if now == nil or frame == nil then return false end
    rest.waiting, rest.since, rest.lookedAt = true, now, nil
    rest.foreign = shared.lastScanOrigin ~= nil and shared.lastScanOrigin() == "foreign"
    pointerMoved()
    typed()
    for _, event in ipairs(EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    if not pcall(frame.SetScript, frame, "OnUpdate", function() pcall(onUpdate) end) then
        stop()
        return false
    end
    return true
end
