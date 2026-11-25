-- ScreenExport.lua — lane D of the live lanes: after StoreExport writes a sweep into the
-- upload store, draw that envelope as a strip of dark cells, two pixels tall along the top
-- edge, that the desktop app reads off the game window, the one reload-free way out
-- (docs/addon-design.md decision 25).
-- Invariants: only what the upload store holds is sent, never a standalone install's
-- store; nothing is drawn unless the kill switch, the player's /bbb screen toggle and the
-- helper's APP_INFO.screenCapture all allow it; ScreenExport.serialize's Lua-literal
-- grammar, the client's zlib stream of it, and the frame cells (the calibration preamble,
-- then "BBS2" ... Fletcher-32) are the contract screen_link.rs decodes. Nothing readable
-- is drawn: the strip is the whole footprint, and /bbb screen and the desktop app's
-- Settings are where the player learns of it. Combat, loading screens and the pointer at
-- the top edge hide the strip and hold its frame.
local _, BBB = ...

local ScreenExport = {}
BBB.ScreenExport = ScreenExport

-- The upload store's export-stored registry, from the scan files' load-time hand-off
-- (ScanStore.lua `shared`), never from BBB: the listener is handed the stored envelope.
local registerStored = type(BBB._scanShared) == "table"
    and BBB._scanShared.registerExportStoredListener or nil

-- One cell is one physical pixel, which the scale trick in `draw` makes exact.
local CELL_PX = 1
local STRIP_ROWS = 2
-- About three helper reads a frame at its pace while a message is on screen.
local FRAME_HOLD_SECONDS = 0.125
local CYCLES_PER_PASS = 2
local MAX_PASSES = 3
local HOLD_RESTART_SECONDS = 30
-- A pass longer than this is not drawn: the SavedVariables flush carries that sweep. The
-- helper keeps a message until no frame of it has shown for minutes, so the bound is the
-- strip's own time on screen, sized so a whole WoW Forever sweep fits a laptop display.
local MAX_PASS_SECONDS = 120
-- A pass's first preparation runs over frames, never inside one: this many bytes of the
-- statement are written a turn, and the cell pool grows by CELLS_PER_TURN; the client's
-- compression and its read-back then take a turn each.
local PREP_BYTES_PER_TURN = 131072
local CELLS_PER_TURN = 1024
local WRAPPER_SCHEMA = 1
local MAGIC = "BBS2"
-- magic 4 + cellPx 1 + rows 1 + cols 2 + encoding 1 + messageId 4 + frameIndex 2
-- + frameCount 2 + length 2
local HEADER_BYTES = 19
-- Fletcher-32, Pack.lua's.
local TRAILER_BYTES = 4
-- Every frame opens with these cells, lit and dark in turn, so the reader learns this
-- display's two levels of each channel before it reads a byte.
local PREAMBLE = { 7, 0, 7, 0 }
-- A lit channel's level; a dark one is black. Low, so the strip reads as a dark edge.
local LIT = 0.25
local ENCODING_PLAIN, ENCODING_ZLIB = 0, 1
-- The UI's reference height: one UI unit at effective scale 1 is physicalHeight / 768
-- pixels on every client.
local UI_REFERENCE_HEIGHT = 768
-- The header must sit in the first cell row, where the helper looks for it.
local MIN_COLS = 64
local MAX_FRAMES = 65535
-- The share of the screen's height, from its top, where the pointer pauses the strip:
-- a player pointing up there is looking there.
local POINTER_GUARD = 1 / 16
local MAX_DEPTH = 8
-- Stamps remembered per market; a market evicted here is at worst sent once more.
local SENT_KEEP = 8

ScreenExport.CELL_PX = CELL_PX
ScreenExport.STRIP_ROWS = STRIP_ROWS
ScreenExport.FRAME_HOLD_SECONDS = FRAME_HOLD_SECONDS
ScreenExport.CYCLES_PER_PASS = CYCLES_PER_PASS
ScreenExport.MAX_PASSES = MAX_PASSES
ScreenExport.HOLD_RESTART_SECONDS = HOLD_RESTART_SECONDS
ScreenExport.MAX_PASS_SECONDS = MAX_PASS_SECONDS
ScreenExport.PREP_BYTES_PER_TURN = PREP_BYTES_PER_TURN
ScreenExport.CELLS_PER_TURN = CELLS_PER_TURN
ScreenExport.HEADER_BYTES = HEADER_BYTES
ScreenExport.TRAILER_BYTES = TRAILER_BYTES
ScreenExport.PREAMBLE = PREAMBLE
ScreenExport.LIT = LIT
ScreenExport.ENCODING_PLAIN = ENCODING_PLAIN
ScreenExport.ENCODING_ZLIB = ENCODING_ZLIB
ScreenExport.POINTER_GUARD = POINTER_GUARD
ScreenExport.MAGIC = MAGIC

-- ── The Lua-literal writer ──────────────────────────────────────────────────

local function escapeByte(c)
    if c == "\n" then return "\\n" end
    if c == "\"" then return "\\\"" end
    if c == "\\" then return "\\\\" end
    return ("\\%03d"):format(c:byte())
end

local ESCAPED = "[%z\1-\31\"\\\127]"

local function quoteString(s)
    return "\"" .. (s:gsub(ESCAPED, escapeByte)) .. "\""
end

-- A string value as three pieces, the text itself uncopied where nothing in it needs an
-- escape (a packed export chunk never does).
local function writeString(s, out)
    out[#out + 1] = "\""
    if s:find(ESCAPED) then
        out[#out + 1] = (s:gsub(ESCAPED, escapeByte))
    else
        out[#out + 1] = s
    end
    out[#out + 1] = "\""
end

-- A paced write (`pace`, from a pass's preparation) yields its coroutine once it has
-- written its turn's bytes; nil writes the whole value at once.
local function spend(pace, bytes)
    pace.spent = pace.spent + bytes
    if pace.spent >= pace.budget then
        pace.spent = 0
        coroutine.yield()
    end
end

local function formatNumber(n)
    if n ~= n or n == math.huge or n == -math.huge then return nil end
    if n == math.floor(n) and n > -2 ^ 53 and n < 2 ^ 53 then
        if n == 0 then return "0" end
        return ("%.0f"):format(n)
    end
    return ("%.17g"):format(n)
end

-- Numbers sort before strings, each in its own natural order.
local function keyBefore(a, b)
    local ta, tb = type(a), type(b)
    if ta ~= tb then return ta == "number" end
    return a < b
end

local writeValue

local function writeTable(t, out, depth, seen, pace)
    if depth >= MAX_DEPTH or seen[t] then return false end
    seen[t] = true
    out[#out + 1] = "{"
    local n = 0
    while rawget(t, n + 1) ~= nil do
        n = n + 1
        if n > 1 then out[#out + 1] = "," end
        if not writeValue(rawget(t, n), out, depth + 1, seen, pace) then return false end
    end
    local keys = {}
    local k = next(t)
    while k ~= nil do
        local tk = type(k)
        if tk == "string" then
            keys[#keys + 1] = k
        elseif tk == "number" then
            if k ~= math.floor(k) or not formatNumber(k) then return false end
            if k < 1 or k > n then keys[#keys + 1] = k end
        else
            return false
        end
        k = next(t, k)
    end
    table.sort(keys, keyBefore)
    for i = 1, #keys do
        if n > 0 or i > 1 then out[#out + 1] = "," end
        local key = keys[i]
        out[#out + 1] = "["
        out[#out + 1] = type(key) == "string" and quoteString(key) or formatNumber(key)
        out[#out + 1] = "]="
        if not writeValue(rawget(t, key), out, depth + 1, seen, pace) then return false end
    end
    out[#out + 1] = "}"
    seen[t] = nil
    return true
end

writeValue = function(v, out, depth, seen, pace)
    local tv = type(v)
    if tv == "string" then
        writeString(v, out)
        if pace then spend(pace, #v) end
    elseif tv == "number" then
        local text = formatNumber(v)
        if not text then return false end
        out[#out + 1] = text
        if pace then spend(pace, #text) end
    elseif tv == "boolean" then
        out[#out + 1] = v and "true" or "false"
    elseif tv == "table" then
        return writeTable(v, out, depth, seen, pace)
    else
        return false
    end
    return true
end

-- `value` as a Lua literal, or nil when it holds anything the grammar cannot carry.
function ScreenExport.serialize(value)
    local out = {}
    if not writeValue(value, out, 0, {}) then return nil end
    return table.concat(out)
end

-- ── The payload ─────────────────────────────────────────────────────────────

local function enumValue(group, name, fallback)
    local ok, value = pcall(function() return rawget(_G, "Enum")[group][name] end)
    if ok and type(value) == "number" then return value end
    return fallback
end

-- RFC 1950's two header bytes: deflate, a window of at most 32 KiB, no preset
-- dictionary, and the check that makes them a multiple of 31.
local function zlibHeader(s)
    local cmf, flg = s:byte(1, 2)
    if not (cmf and flg) then return false end
    return cmf % 16 == 8 and cmf < 128 and math.floor(flg / 32) % 2 == 0
        and (cmf * 256 + flg) % 31 == 0
end

local function encodingUtil()
    local util = rawget(_G, "C_EncodingUtil")
    if type(util) ~= "table" or type(rawget(util, "CompressString")) ~= "function"
        or type(rawget(util, "DecompressString")) ~= "function" then
        return nil
    end
    return util
end

-- The client's zlib stream of `text`, or nil. The default level: the size-optimized one
-- buys a few percent of stream for several times the time inside one frame.
local function compressText(text)
    local util = encodingUtil()
    if not util then return nil end
    local ok, packed = pcall(util.CompressString, text, enumValue("CompressionMethod", "Zlib", 1),
        enumValue("CompressionLevel", "Default", 0))
    if not ok or type(packed) ~= "string" or #packed < 6 or not zlibHeader(packed) then
        return nil
    end
    return packed
end

-- Whether the client's reader turns `packed` back into exactly `text`.
local function readsBack(text, packed)
    local util = encodingUtil()
    if not util then return false end
    local ok, back = pcall(util.DecompressString, packed, enumValue("CompressionMethod", "Zlib", 1))
    return ok and back == text
end

-- `text` as the frames carry it, and its encoding: the client's zlib stream of it when
-- the client has one that reads back to the same text, else the text itself.
function ScreenExport.encodePayload(text)
    local packed = compressText(text)
    if packed and readsBack(text, packed) then return packed, ENCODING_ZLIB end
    return text, ENCODING_PLAIN
end

-- ── Framing ─────────────────────────────────────────────────────────────────

local function u16(n)
    return string.char(math.floor(n / 256) % 256, n % 256)
end

local function u32(n)
    return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256,
        math.floor(n / 256) % 256, n % 256)
end

-- One frame's byte stream: header, `chunk`, and the checksum over both.
function ScreenExport.frameBytes(messageId, frameIndex, frameCount, chunk, encoding, cols)
    local body = MAGIC .. string.char(CELL_PX, STRIP_ROWS) .. u16(cols)
        .. string.char(encoding) .. u32(messageId) .. u16(frameIndex) .. u16(frameCount)
        .. u16(#chunk) .. chunk
    local s2, s1 = BBB.Pack.fletcher32(body)
    return body .. u16(s2) .. u16(s1)
end

-- Three bytes are exactly eight cells, so the stream is read a 24-bit group at a time.
local CELL_SHIFT = { 8 ^ 7, 8 ^ 6, 8 ^ 5, 8 ^ 4, 8 ^ 3, 8 ^ 2, 8, 1 }

-- Fill `out[first..cellCount]` with the cell values of `bytes`, black past its end.
local function fillCells(bytes, first, cellCount, out)
    local cell = first - 1
    for i = 1, #bytes, 3 do
        local b1, b2, b3 = bytes:byte(i, i + 2)
        local word = b1 * 65536 + (b2 or 0) * 256 + (b3 or 0)
        for s = 1, 8 do
            cell = cell + 1
            if cell > cellCount then return out end
            out[cell] = math.floor(word / CELL_SHIFT[s]) % 8
        end
    end
    for c = cell + 1, cellCount do out[c] = 0 end
    return out
end

-- `out[1..cellCount]`: the cell values (0..7) of `bytes`, three bits a cell, most
-- significant first, black past its end.
function ScreenExport.cellValues(bytes, cellCount, out)
    return fillCells(bytes, 1, cellCount, out)
end

-- `out[1..cellCount]`: a frame as it is painted, the preamble and then its bytes.
function ScreenExport.frameCells(bytes, cellCount, out)
    for i = 1, #PREAMBLE do out[i] = PREAMBLE[i] end
    return fillCells(bytes, #PREAMBLE + 1, cellCount, out)
end

-- The grid for a display, or nil when one cannot carry a frame: cols, rows, cells,
-- the payload capacity a frame, and the strip's own scale under a UIParent of
-- effective scale `uiScale`.
function ScreenExport.geometry(physicalWidth, physicalHeight, uiScale)
    local w, h, ui = tonumber(physicalWidth), tonumber(physicalHeight), tonumber(uiScale)
    if not (w and h and ui) then return nil end
    if w ~= w or h ~= h or ui ~= ui then return nil end
    if w <= 0 or h <= 0 or ui <= 0 or w == math.huge or h == math.huge
        or ui == math.huge then
        return nil
    end
    local cols = math.floor(w / CELL_PX)
    if cols < MIN_COLS then return nil end
    local cells = cols * STRIP_ROWS
    return {
        cols = cols,
        rows = STRIP_ROWS,
        cells = cells,
        capacity = math.floor((cells - #PREAMBLE) * 3 / 8) - HEADER_BYTES - TRAILER_BYTES,
        scale = UI_REFERENCE_HEIGHT / (h * ui),
    }
end

-- ── State ───────────────────────────────────────────────────────────────────

local strip
local cellTextures, cellPainted, cellBuffer = {}, {}, {}
-- The pool's layout: the columns it is anchored for, how many of its cells are anchored
-- so, and how many from the first are shown.
local pool = { cols = nil, laid = 0, shown = 0 }
local active
-- The capture being prepared for its first pass, one at a time; no pass starts beside it.
local preparing
-- Queued requests, `{ key, retry, prepared }`, one per market; `prepared` is what a
-- preparation a forced pass stopped had already encoded.
local pending = {}
-- Passes drawn this session, by market: `{ stamp, count }` for the stamp last drawn.
local passes = {}
-- Stamps whose pass would outlast MAX_PASS_SECONDS this session, by market: only the
-- SavedVariables flush carries them, which /bbb screen says.
local leftToReload = {}
-- Set by the event watcher; combat is also read off InCombatLockdown, which answers
-- for a fight that began before the watcher existed.
local pauses = { combat = false, loading = false }
local watcher
-- Bumped on every start and stop, so a hold timer armed for a transmission that has
-- since ended finds a different number and does nothing.
local generation = 0
-- Numbers every transmission this session, so a stamp drawn again is told apart from
-- the pass that drew it first.
local passSerial = 0
-- The last capture serialized and encoded, so a retry pass of the same envelope does not
-- pay the whole-sweep serialize and the client's compression again inside one frame.
local encoded = {}

local function globalRead(name)
    if not BBB.db then return nil end
    local ok, value = pcall(function() return BBB.db.global[name] end)
    if not ok then return nil end
    return value
end

local function toggleOn()
    local ok, value = pcall(function() return BBB.db.global.screenExportEnabled end)
    if not ok or not BBB.db then return false end
    return value ~= false
end

local function helperReads()
    if type(BBB.HelperScreenCapture) ~= "function" then return false end
    local ok, reads = pcall(BBB.HelperScreenCapture, BBB)
    return ok and reads == true
end

local function exportOpen()
    if BBB.SCREEN_EXPORT_ENABLED ~= true then return false end
    if not toggleOn() then return false end
    if type(BBB.IsStandalone) ~= "function" then return false end
    local ok, standalone = pcall(BBB.IsStandalone, BBB)
    if not ok or standalone ~= false then return false end
    -- Nothing is drawn while the desktop app withholds the market lane (Bridge.lua
    -- SweepKeptHere), an export made before it included.
    if type(BBB.SweepKeptHere) == "function" and BBB:SweepKeptHere() then return false end
    return helperReads()
end

local function uploadEnvelope(key)
    local exports = globalRead("exports")
    if type(exports) ~= "table" then return nil end
    local envelope = exports[key]
    return type(envelope) == "table" and envelope or nil
end

local function validStamp(stamp)
    return type(stamp) == "number" and stamp > 0 and stamp < 2 ^ 53
        and stamp == math.floor(stamp)
end

local function sentStamp(key)
    local sent = globalRead("screenSent")
    return type(sent) == "table" and sent[key] or nil
end

-- Whether the desktop app has acknowledged `key`'s capture stamped `stamp` or a later one.
local function confirmed(key, stamp)
    if type(BBB.HelperScreenReceivedThrough) ~= "function" then return false end
    local ok, received = pcall(BBB.HelperScreenReceivedThrough, BBB, key)
    return ok and validStamp(received) and validStamp(stamp) and received >= stamp
end

local function physicalSize()
    local ok, w, h = BBB.ClientCallAll(rawget(_G, "GetPhysicalScreenSize"))
    if not ok then return nil end
    return w, h
end

local function uiParentScale()
    local parent = rawget(_G, "UIParent")
    if type(parent) ~= "table" or type(parent.GetEffectiveScale) ~= "function" then
        return nil
    end
    local ok, scale = pcall(parent.GetEffectiveScale, parent)
    if not ok then return nil end
    return tonumber(scale)
end

local function frameClock()
    return tonumber(BBB.ClientCall(rawget(_G, "GetTime")))
end

-- Whether the pointer sits in the top POINTER_GUARD of the screen. GetCursorPosition
-- answers in UIParent's units times its effective scale.
local function pointerNearTop()
    local parent = rawget(_G, "UIParent")
    if type(parent) ~= "table" or type(parent.GetHeight) ~= "function" then return false end
    local ok, _, y = BBB.ClientCallAll(rawget(_G, "GetCursorPosition"))
    local okHeight, height = pcall(parent.GetHeight, parent)
    local scale = uiParentScale()
    y, height = tonumber(y), okHeight and tonumber(height) or nil
    if not (ok and y and height and scale) or height <= 0 then return false end
    return y >= height * scale * (1 - POINTER_GUARD)
end

local function holding()
    if pauses.combat or pauses.loading then return true end
    if BBB.ActionKit.inCombat("open") then return true end
    return pointerNearTop()
end

local function newMessageId()
    -- Mixes the RNG's own next value into the seed, so seeding never replays an
    -- earlier sequence on a client whose clock repeats.
    local seed = (tonumber(BBB:ServerNow()) or 0)
        + (frameClock() or 0) * 1000
        + math.random(0, 1048575)
    if type(math.randomseed) == "function" then
        pcall(math.randomseed, math.floor(seed) % 2147483647)
    end
    return math.random(0, 65535) * 65536 + math.random(0, 65535)
end

-- ── Drawing ─────────────────────────────────────────────────────────────────

local function hideStrip()
    if strip then pcall(strip.Hide, strip) end
end

local onWatchedEvent

-- The frame that hears the holds and the auction house opening, built with the strip:
-- nothing is held or retried before a first transmission. Each registration is pcall'd,
-- because RegisterEvent raises on an event the client does not publish, and a hold's
-- start is heard only where its end is too, so no hold can begin that nothing ends.
local function ensureWatcher(create)
    if watcher then return end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" then return end
    watcher = frame
    pcall(frame.SetScript, frame, "OnEvent", function(_, event) onWatchedEvent(event) end)
    for _, pair in ipairs({ { "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED" },
        { "LOADING_SCREEN_DISABLED", "LOADING_SCREEN_ENABLED" } }) do
        if pcall(frame.RegisterEvent, frame, pair[1]) then
            pcall(frame.RegisterEvent, frame, pair[2])
        end
    end
    pcall(frame.RegisterEvent, frame, "AUCTION_HOUSE_SHOW")
end

local function ensureStrip()
    if strip then return true end
    local create = rawget(_G, "CreateFrame")
    local parent = rawget(_G, "UIParent")
    if type(create) ~= "function" or type(parent) ~= "table" then return false end
    local ok, frame = pcall(create, "Frame", nil, parent)
    if not ok or type(frame) ~= "table" then return false end
    frame:Hide()
    frame:SetFrameStrata("TOOLTIP")
    frame:SetFrameLevel(1000)
    if frame.EnableMouse then frame:EnableMouse(false) end
    frame:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    strip = frame
    ensureWatcher(create)
    return true
end

-- Anchor up to `limit` more of the pool's cells for `geom`, creating them only when a
-- wider display needs more; a change of columns anchors the pool again from the first.
local function growPool(geom, limit)
    local cols, cells = geom.cols, geom.cells
    if pool.cols ~= cols then pool.cols, pool.laid = cols, 0 end
    local last = math.min(cells, pool.laid + limit)
    for i = pool.laid + 1, last do
        local tex = cellTextures[i]
        if not tex then
            tex = strip:CreateTexture(nil, "ARTWORK")
            tex:SetSize(CELL_PX, CELL_PX)
            cellTextures[i] = tex
        end
        local index = i - 1
        tex:ClearAllPoints()
        tex:SetPoint("TOPLEFT", strip, "TOPLEFT", (index % cols) * CELL_PX,
            -math.floor(index / cols) * CELL_PX)
        if i > pool.shown then tex:Show() end
        cellPainted[i] = nil
    end
    if last > pool.laid then pool.laid = last end
    if last > pool.shown then pool.shown = last end
end

-- Anchor the pool at `geom` and show exactly its cells; a cell already shown is left be.
local function layout(geom)
    local cells = geom.cells
    growPool(geom, cells)
    for i = pool.shown + 1, cells do cellTextures[i]:Show() end
    for i = cells + 1, math.max(pool.shown, #cellTextures) do cellTextures[i]:Hide() end
    pool.shown = cells
    strip:SetSize(geom.cols * CELL_PX, geom.rows * CELL_PX)
end

local function paint(cells)
    for i = 1, cells do
        local v = cellBuffer[i]
        if cellPainted[i] ~= v then
            cellTextures[i]:SetColorTexture(math.floor(v / 4) * LIT,
                math.floor(v / 2) % 2 * LIT, v % 2 * LIT, 1)
            cellPainted[i] = v
        end
    end
end

-- ── Transmission ────────────────────────────────────────────────────────────

local function stop()
    generation = generation + 1
    active = nil
    preparing = nil
    hideStrip()
end

local function markSent(key, stamp)
    local sent = BBB.GlobalTable and BBB:GlobalTable("screenSent")
    if not sent then return end
    sent[key] = stamp
    local held = {}
    for heldKey, heldStamp in pairs(sent) do
        held[#held + 1] = { key = heldKey, at = tonumber(heldStamp) or 0 }
    end
    if #held <= SENT_KEEP then return end
    table.sort(held, function(a, b)
        if a.at == b.at then return tostring(a.key) < tostring(b.key) end
        return a.at < b.at
    end)
    for i = 1, #held - SENT_KEEP do sent[held[i].key] = nil end
end

-- Record a pass begun for `key` at `stamp`, keeping the SENT_KEEP newest markets.
local function notePass(key, stamp, count)
    passes[key] = { stamp = stamp, count = count }
    local held = {}
    for heldKey, record in pairs(passes) do
        held[#held + 1] = { key = heldKey, at = record.stamp }
    end
    if #held <= SENT_KEEP then return end
    table.sort(held, function(a, b)
        if a.at == b.at then return tostring(a.key) < tostring(b.key) end
        return a.at < b.at
    end)
    for i = 1, #held - SENT_KEEP do passes[held[i].key] = nil end
end

local startNext, tick

local STATEMENT = "BootyBayBrokerScreenExport = "

local function wrapperOf(key, gameVersion, character, envelope)
    return { schema = WRAPPER_SCHEMA, key = key, gameVersion = gameVersion,
        character = character, envelope = envelope }
end

local function holdEncoding(key, envelope, gameVersion, character, payload, encoding)
    encoded = { envelope = envelope, key = key, gameVersion = gameVersion,
        character = character, payload = payload, encoding = encoding }
end

-- ── A capture's first preparation, over frames ──────────────────────────────

local prepTurn

-- Whether `prep` is still the preparation in hand, of what the upload store holds, on a
-- lane that may draw.
local function prepWanted(prep)
    return preparing == prep and exportOpen()
        and rawequal(uploadEnvelope(prep.key), prep.envelope)
end

-- Put `request` at the head of the queue, in place of any later request for its market.
local function requeueFirst(request)
    for i = #pending, 1, -1 do
        if pending[i].key == request.key then
            request.retry = request.retry or pending[i].retry
            table.remove(pending, i)
        end
    end
    table.insert(pending, 1, request)
end

-- The encoding is held and the request goes back to the head of the queue, where the
-- pass start finds it.
local function prepDone(prep, payload, encoding)
    holdEncoding(prep.key, prep.envelope, prep.gameVersion, prep.character, payload, encoding)
    preparing = nil
    requeueFirst(prep.request)
    startNext()
end

-- The next turn of `prep`, contained: a raise would leave `preparing` standing and block
-- every later message until a reload. A client that refuses the timer gets the rest now.
local function armPrep(prep)
    local armed = BBB.ClientAfter(0, function()
        if preparing ~= prep then return end
        if not pcall(prepTurn, prep) then
            pending = {}
            stop()
        end
    end)
    if not armed then prepTurn(prep, true) end
end

-- One turn: PREP_BYTES_PER_TURN of the statement and CELLS_PER_TURN of the cell pool;
-- once written, the client's compression; then its read-back, and the pass. `unbounded`
-- runs every step left in this call.
prepTurn = function(prep, unbounded)
    repeat
        if not prepWanted(prep) then
            if preparing == prep then preparing = nil end
            return startNext()
        end
        if prep.stage == "write" then
            if strip then growPool(prep.geom, CELLS_PER_TURN) end
            local ok, whole = coroutine.resume(prep.writer)
            local over = coroutine.status(prep.writer) == "dead"
            if not ok or (over and not whole) then
                preparing = nil
                return startNext()
            end
            if over then
                prep.text = table.concat(prep.out)
                prep.out, prep.writer, prep.stage = nil, nil, "compress"
            end
        elseif prep.stage == "compress" then
            prep.packed = compressText(prep.text)
            if not prep.packed then return prepDone(prep, prep.text, ENCODING_PLAIN) end
            prep.stage = "check"
        elseif readsBack(prep.text, prep.packed) then
            return prepDone(prep, prep.packed, ENCODING_ZLIB)
        else
            return prepDone(prep, prep.text, ENCODING_PLAIN)
        end
    until not unbounded
    armPrep(prep)
end

-- Begin preparing `request`'s capture; its first turn runs now. What a stopped
-- preparation of the same capture had already encoded is taken up where it stood.
local function beginPrep(request, key, envelope, gameVersion, character, geom)
    ensureStrip()
    local prep = { request = request, key = key, envelope = envelope,
        gameVersion = gameVersion, character = character, geom = geom }
    local held = request.prepared
    request.prepared = nil
    if held and rawequal(held.envelope, envelope) and held.gameVersion == gameVersion
        and held.character == character then
        prep.text, prep.packed = held.text, held.packed
        prep.stage = held.packed and "check" or "compress"
    else
        local out = { STATEMENT }
        local pace = { spent = 0, budget = PREP_BYTES_PER_TURN }
        local wrapper = wrapperOf(key, gameVersion, character, envelope)
        prep.out, prep.stage = out, "write"
        prep.writer = coroutine.create(function()
            return writeValue(wrapper, out, 0, {}, pace)
        end)
    end
    preparing = prep
    prepTurn(prep)
end

-- A forced pass is taking the strip from `prep`: its request goes back to the head of the
-- queue, with the statement and stream it holds once its statement is whole (a partly
-- written one is begun again), so the forced pass loses no capture.
local function requeuePrep(prep)
    local request = prep.request
    request.prepared = prep.text and { envelope = prep.envelope,
        gameVersion = prep.gameVersion, character = prep.character, text = prep.text,
        packed = prep.packed } or nil
    requeueFirst(request)
end

-- Arm the next tick of `tx`. Contained, because a raise inside a timer would leave
-- `active` standing and block every later message until a reload.
local function arm(tx)
    local mine = generation
    local armed = BBB.ClientAfter(FRAME_HOLD_SECONDS, function()
        if mine ~= generation or active ~= tx then return end
        if not pcall(tick, tx) then
            pending = {}
            stop()
        end
    end)
    if not armed then
        pending = {}
        stop()
    end
end

-- `read` when the desktop app's acknowledgement ended the pass; only a forced pass
-- says how it ended.
local function finish(tx, read)
    markSent(tx.key, tx.stamp)
    stop()
    -- No retry pass follows an acknowledged stamp or its last pass: release the encoding.
    local record = passes[tx.key]
    if rawequal(encoded.envelope, tx.envelope)
        and (read or not record or record.count >= MAX_PASSES) then
        encoded = {}
    end
    if tx.forced then
        BBB:Print(read and BBB.LocaleLabel("CMD_SCREEN_SEND_READ",
            "The desktop app read the scan from the game window.")
            or BBB.LocaleLabel("CMD_SCREEN_SEND_DONE",
            "Drawn. If the desktop app read it, /bbb screen says so within a minute."))
    end
    startNext()
end

-- The UI scale to draw `tx` at, or nil once it should end: the desktop app has
-- acknowledged it (finished), or a gate closed or its envelope left the upload store
-- (stopped; the queue behind it re-asks its own gates). A forced pass of a stamp
-- acknowledged before it began runs whole: reading it again leaves the acknowledgement
-- where it was.
local function stillWanted(tx)
    if not tx.confirmedAtStart and confirmed(tx.key, tx.stamp) then
        finish(tx, true)
        return nil
    end
    local ui = uiParentScale()
    if exportOpen() and rawequal(uploadEnvelope(tx.key), tx.envelope) and ui and ui > 0 then
        return ui
    end
    stop()
    startNext()
    return nil
end

-- Paint and show showing `step` of `tx` (frame `step % frameCount`) and arm its hold.
local function draw(tx, step, ui)
    strip:SetScale(UI_REFERENCE_HEIGHT / (tx.physicalHeight * ui))
    local index = step % tx.frameCount
    local capacity = tx.geom.capacity
    local chunk = tx.payload:sub(index * capacity + 1, (index + 1) * capacity)
    ScreenExport.frameCells(ScreenExport.frameBytes(tx.messageId, index, tx.frameCount, chunk,
        tx.encoding, tx.geom.cols), tx.geom.cells, cellBuffer)
    paint(tx.geom.cells)
    tx.step, tx.frameIndex = step, index
    strip:Show()
    arm(tx)
end

-- Hold `tx` where it stands, hidden when `hide`.
local function hold(tx, hide)
    if hide then hideStrip() end
    if not tx.holding then
        tx.holding, tx.heldSince = true, frameClock()
    end
    arm(tx)
end

-- One frame's hold has passed: hold again, resume, or show the next.
tick = function(tx)
    local ui = stillWanted(tx)
    if not ui then return end
    if holding() then return hold(tx, true) end
    -- A frame nobody could see (the interface hidden) is held, not skipped.
    if strip:IsShown() then
        local okVisible, visible = pcall(strip.IsVisible, strip)
        if okVisible and visible == false then return hold(tx, false) end
    end
    if tx.holding then
        local now, since = frameClock(), tx.heldSince
        tx.holding, tx.heldSince = false, nil
        if now and since and now - since <= HOLD_RESTART_SECONDS then
            return draw(tx, tx.step, ui)
        end
        -- Long enough that the helper may have let the message go: begin it again.
        tx.messageId = newMessageId()
        return draw(tx, 0, ui)
    end
    if tx.step + 1 < tx.steps then return draw(tx, tx.step + 1, ui) end
    finish(tx)
end

-- Begin a pass over `request.key`'s upload envelope, re-asking every gate. A stamp
-- already drawn this session is drawn again only on a retry, and never past MAX_PASSES.
-- A forced pass (/bbb screen send) skips those and the sent and acknowledged refusals,
-- replaces the pass in flight only once every other gate has passed (a preparation it
-- stops goes back in line, requeuePrep), and is not counted. Answers the transmission,
-- or false and "large" when the size limit refused.
local function start(request)
    if not exportOpen() then return false end
    local key, forced = request.key, request.forced == true
    local envelope = uploadEnvelope(key)
    if not envelope or not validStamp(envelope.scannedAt) then return false end
    local stamp = envelope.scannedAt
    local acknowledged = confirmed(key, stamp)
    local record = passes[key]
    local drawn = record and record.stamp == stamp and record.count or 0
    if not forced then
        if acknowledged then
            if rawequal(encoded.envelope, envelope) then encoded = {} end
            return false
        end
        if drawn >= MAX_PASSES or (drawn > 0 and not request.retry) then return false end
        if drawn == 0 and sentStamp(key) == stamp then return false end
    end
    local gameVersion = BBB:GetGameVersion()
    if type(gameVersion) ~= "string" then return false end
    if envelope.gameVersion ~= nil and envelope.gameVersion ~= gameVersion then return false end
    local name, realm = BBB:GetPlayerName(), BBB:GetUploadRealmName()
    if type(name) ~= "string" or type(realm) ~= "string" then return false end
    local character = name .. "-" .. realm
    local w, h = physicalSize()
    local ui = uiParentScale()
    local geom = ScreenExport.geometry(w, h, ui)
    if not geom then return false end
    local payload, encoding = encoded.payload, encoded.encoding
    if not (rawequal(encoded.envelope, envelope) and encoded.key == key
        and encoded.gameVersion == gameVersion and encoded.character == character) then
        -- A queued pass prepares over frames and comes back here; the forced one the
        -- player typed answers now.
        if not forced then
            beginPrep(request, key, envelope, gameVersion, character, geom)
            return false
        end
        local body = ScreenExport.serialize(wrapperOf(key, gameVersion, character, envelope))
        if not body then return false end
        payload, encoding = ScreenExport.encodePayload(STATEMENT .. body)
        holdEncoding(key, envelope, gameVersion, character, payload, encoding)
    end
    local frameCount = math.ceil(#payload / geom.capacity)
    if frameCount > MAX_FRAMES
        or frameCount * CYCLES_PER_PASS * FRAME_HOLD_SECONDS > MAX_PASS_SECONDS then
        -- A forced refusal leaves the status line alone: that stamp may have gone out
        -- whole at an earlier display size. No retry follows a refused stamp, so its
        -- encoding goes.
        if not forced then
            leftToReload[key] = stamp
            encoded = {}
        end
        return false, "large"
    end
    if not ensureStrip() then return false end
    if forced and (active or preparing) then
        local stopped = preparing
        stop()
        if stopped then requeuePrep(stopped) end
    end
    layout(geom)
    generation = generation + 1
    passSerial = passSerial + 1
    if not forced then notePass(key, stamp, drawn + 1) end
    local tx = {
        serial = passSerial,
        key = key, stamp = stamp, envelope = envelope, payload = payload,
        encoding = encoding, geom = geom,
        physicalHeight = tonumber(h), frameCount = frameCount,
        steps = frameCount * CYCLES_PER_PASS, step = 0, frameIndex = 0,
        messageId = newMessageId(), pass = forced and drawn or drawn + 1,
        forced = forced, confirmedAtStart = acknowledged,
    }
    active = tx
    if holding() then
        hold(tx, true)
    else
        draw(tx, 0, ui)
    end
    return tx
end

startNext = function()
    while not active and not preparing and #pending > 0 do
        start(table.remove(pending, 1))
    end
end

local function queue(key, retry)
    for i = #pending, 1, -1 do
        if pending[i].key == key then
            retry = retry or pending[i].retry
            table.remove(pending, i)
        end
    end
    pending[#pending + 1] = { key = key, retry = retry and true or false }
    -- Started on the next frame rather than inside the sweep's own store turn, which
    -- already carries the row packing.
    local mine = generation
    if active or preparing then return end
    if not BBB.ClientAfter(0, function()
        if mine == generation and not active and not pcall(startNext) then
            pending = {}
            stop()
        end
    end) then
        pending = {}
    end
end

-- StoreExport wrote `envelope` under `key` into the upload store. A new envelope is a new
-- capture, whatever was drawn of the one it replaced.
local function onStored(key, envelope)
    if type(key) ~= "string" or type(envelope) ~= "table" then return end
    if encoded.key == key then encoded = {} end
    passes[key] = nil
    leftToReload[key] = nil
    if not exportOpen() then return end
    if not rawequal(uploadEnvelope(key), envelope) then return end
    local stamp = envelope.scannedAt
    if not validStamp(stamp) or sentStamp(key) == stamp then return end
    if type(rawget(_G, "GetPhysicalScreenSize")) ~= "function" then return end
    if active and active.key == key then stop() end
    queue(key, false)
end

-- Each stamp drawn this session and not yet acknowledged gets one more pass; one the
-- desktop app has acknowledged since lets its held encoding go.
local function retryUnconfirmed()
    if not exportOpen() then return end
    for key, record in pairs(passes) do
        local envelope = uploadEnvelope(key)
        local current = envelope and envelope.scannedAt == record.stamp
        if current and confirmed(key, record.stamp) then
            if rawequal(encoded.envelope, envelope) then encoded = {} end
        elseif current and record.count < MAX_PASSES and not (active and active.key == key)
            and not (preparing and preparing.key == key)
        then
            queue(key, true)
        end
    end
end

onWatchedEvent = function(event)
    if event == "AUCTION_HOUSE_SHOW" then return retryUnconfirmed() end
    if event == "PLAYER_REGEN_DISABLED" then
        pauses.combat = true
    elseif event == "PLAYER_REGEN_ENABLED" then
        pauses.combat = false
    elseif event == "LOADING_SCREEN_ENABLED" then
        pauses.loading = true
    elseif event == "LOADING_SCREEN_DISABLED" then
        pauses.loading = false
    end
    -- A hold begins at once; the next tick resumes when it ends.
    if active and holding() then
        if not active.holding then
            active.holding, active.heldSince = true, frameClock()
        end
        hideStrip()
    end
end

-- The seam's `(nil)` is a withdrawal: the session's identity reset, or the exports it
-- wrote under a key that turned out to be the wrong market. Nothing more is drawn.
if type(registerStored) == "function" then
    registerStored(function(key, envelope)
        if key ~= nil then return onStored(key, envelope) end
        pending = {}
        leftToReload = {}
        encoded = {}
        stop()
    end)
end

-- ── The player's surface ────────────────────────────────────────────────────

-- The strip frame, the transmission in flight, the queue's length, the passes drawn this
-- session, whether a capture is being prepared and whether an encoding is held, for the
-- frame-walking suite.
function ScreenExport.state()
    local drawn = {}
    for key, record in pairs(passes) do
        drawn[key] = { stamp = record.stamp, count = record.count }
    end
    return { strip = strip, textures = cellTextures, active = active, pending = #pending,
        passes = drawn, preparing = preparing ~= nil, encodingHeld = encoded.payload ~= nil,
        pauses = { combat = pauses.combat, loading = pauses.loading } }
end

--- The player's switch as `/bbb screen` and the Settings page read it.
function BBB:ScreenExportEnabled()
    return toggleOn()
end

function BBB:SetScreenExportEnabled(on)
    local okWas, was = pcall(function() return self.db.global.screenExportEnabled ~= false end)
    local ok = pcall(function() self.db.global.screenExportEnabled = on and true or false end)
    if not on then
        pending = {}
        encoded = {}
        stop()
    elseif okWas and not was then
        -- A sweep stored while the lane was off is still in the upload store, and the
        -- watcher exists only with the strip: offer what the store holds now, through the
        -- same gate a fresh store takes.
        ensureStrip()
        local okExports, exports = pcall(function() return self.db.global.exports end)
        if okExports and type(exports) == "table" then
            for key, envelope in pairs(exports) do onStored(key, envelope) end
        end
    end
    return ok
end

-- Whether `/bbb help` offers the arm: the kill switch, an install that is not
-- standalone, and a scan lane that can write the upload store at all (plain Era has
-- none, so nothing could ever be sent there).
function BBB:ScreenExportOffered()
    if BBB.SCREEN_EXPORT_ENABLED ~= true then return false end
    local ok, standalone = pcall(self.IsStandalone, self)
    if not ok or standalone ~= false then return false end
    local okLane, lane = pcall(self.IsScanUploadSupported, self)
    return okLane and lane == true
end

-- Whether a sweep stored now would be drawn and read: every gate a pass opens on except
-- the ones its own stamp decides (sent, acknowledged, too large to draw). The capture
-- line and the sync presses ask it before telling the player to reload.
function BBB:ScreenExportCarriesScans()
    if type(rawget(_G, "GetPhysicalScreenSize")) ~= "function" then return false end
    return exportOpen() and self:ScreenExportOffered()
end

-- The pass drawing now while the desktop app has not acknowledged its stamp, as
-- `{ pass, key, stamp, secondsLeft }`, `pass` unique to that pass this session and the
-- seconds rounded up, or nil. The seconds leave out any hold still to come (combat, a
-- loading screen).
function BBB:ScreenExportSending()
    local tx = active
    if not tx or confirmed(tx.key, tx.stamp) then return nil end
    local left = math.ceil((tx.steps - tx.step) * FRAME_HOLD_SECONDS)
    return { pass = tx.serial, key = tx.key, stamp = tx.stamp,
        secondsLeft = math.max(1, left) }
end

-- A market key as the player reads it: this character's own realm in the client's display
-- spelling (the key holds the space-stripped one), "US/CAMWOW US2 Realm 6 PvP-Alliance"
-- as /bbb status's identity row has it; another realm's key as stored.
local function spelledKey(self, key)
    local region, realm, suffix = key:match("^(.-/)(.+)(%-[^%-/]+)$")
    if not region then return key end
    local okOwn, own = pcall(self.GetRealmName, self)
    if not okOwn or realm ~= own then return key end
    local okShown, shown = pcall(self.GetDisplayRealmName, self)
    if not okShown or type(shown) ~= "string" or shown == "" then return key end
    return region .. shown .. suffix
end

-- The one line `/bbb screen` prints, or with `forStatus`, the `/bbb status` row, which
-- is nil when it has nothing to say: on with nothing sent yet, or a saved section that
-- cannot be read. A sent stamp reads as received once the desktop app acknowledges it;
-- `/bbb screen` names a newer sweep left to the reload first.
function BBB:ScreenExportStatusText(forStatus)
    if forStatus and not pcall(function() return self.db.global.screenExportEnabled end) then
        return nil
    end
    if BBB.SCREEN_EXPORT_ENABLED ~= true or not toggleOn() then
        return BBB.LocaleLabel("SCREEN_OFF", "screen export: off")
    end
    -- The rest of exportOpen, for the player who typed the command: "on" alone would
    -- promise a strip that never draws. The status row keeps its own rungs.
    if not forStatus then
        local okAlone, alone = pcall(self.IsStandalone, self)
        if okAlone and alone == true then
            return BBB.LocaleLabel("SCREEN_STANDALONE",
                "screen export: not used, since this install runs without the desktop app")
        end
        -- A version or region with no scan lane (plain Era) never has a scan to send.
        local okLane, lane = pcall(self.IsScanUploadSupported, self)
        if okLane and lane ~= true then
            return BBB.LocaleLabel("SCREEN_NO_SCAN_LANE",
                "screen export: not used, since auction scan sharing is not available for"
                .. " this game version or region")
        end
        if not helperReads() then
            return BBB.LocaleLabel("SCREEN_NOT_READ",
                "screen export: on, but the desktop app is not reading the game window; turn"
                .. " on Read scans from the game window in its Settings")
        end
    end
    local sent = globalRead("screenSent")
    local lastKey, lastAt
    if type(sent) == "table" then
        for key, at in pairs(sent) do
            if type(key) == "string" and validStamp(at) and (not lastAt or at > lastAt) then
                lastKey, lastAt = key, at
            end
        end
    end
    -- A sweep too long for the strip, newer than anything sent: the player deciding
    -- whether to /reload must not read "nothing to send" or an older market's line, on
    -- the status row either.
    for _, stamp in pairs(leftToReload) do
        if not lastAt or stamp >= lastAt then
            return BBB.LocaleLabel("SCREEN_LEFT_TO_RELOAD",
                "screen export: on, but the last scan is too large to draw; /reload sends it")
        end
    end
    if lastKey then
        if confirmed(lastKey, lastAt) then
            return BBB.FormatLabel("SCREEN_STATUS_RECEIVED",
                "screen export: %s, scanned %s: received by the desktop app",
                spelledKey(self, lastKey), self:ScanAgeText(lastAt))
        end
        return BBB.FormatLabel("SCREEN_STATUS", "screen export: %s, scanned %s: sent, unconfirmed",
            spelledKey(self, lastKey), self:ScanAgeText(lastAt))
    end
    if forStatus then return nil end
    return BBB.LocaleLabel("SCREEN_NOTHING", "screen export: on, nothing to send yet")
end

-- `/bbb screen send`, off the help list: the newest export in the upload store drawn
-- again as a forced pass, for testing the desktop app's read. Answers the one line the
-- arm prints; a gate that holds is named the way `/bbb screen` names it.
function BBB:ScreenExportSendNow()
    if not exportOpen() or not self:ScreenExportOffered() then
        return self:ScreenExportStatusText(false)
    end
    local exports = globalRead("exports")
    local newestKey, newestAt
    if type(exports) == "table" then
        for key, envelope in pairs(exports) do
            local at = type(envelope) == "table" and envelope.scannedAt or nil
            if type(key) == "string" and validStamp(at) and (not newestAt or at > newestAt
                or (at == newestAt and key < newestKey)) then
                newestKey, newestAt = key, at
            end
        end
    end
    if not newestKey then
        return BBB.LocaleLabel("CMD_SCREEN_SEND_NONE",
            "No scan to send yet; scan the auction house first.")
    end
    -- Contained as the queue's own start is: a raise must not leave `active` standing.
    local ok, tx, why = pcall(start, { key = newestKey, forced = true })
    if not ok then
        pending = {}
        stop()
    elseif tx and rawequal(active, tx) then
        return BBB.FormatLabel("CMD_SCREEN_SEND_DRAWING",
            "Drawing the last scan along the top edge for the desktop app: %d frames,"
                .. " about %d seconds.",
            tx.frameCount, math.ceil(tx.frameCount * CYCLES_PER_PASS * FRAME_HOLD_SECONDS))
    elseif why == "large" then
        return BBB.LocaleLabel("SCREEN_LEFT_TO_RELOAD",
            "screen export: on, but the last scan is too large to draw; /reload sends it")
    end
    return self:ScreenExportStatusText(false)
end
