-- ScreenExport.lua — lane D of the live lanes: the scan export, drawn as a strip of
-- coloured cells the desktop app reads off the game window (owner 2026-10-14,
-- docs/superpowers/specs/2026-10-14-live-lanes.md § 5).
--
-- ── Why ─────────────────────────────────────────────────────────────────────
--
-- SavedVariables flush only on /reload, logout or quit, so a sweep banked at the
-- auctioneer reaches the helper's file reader only after one of them. This is the one
-- reload-free way OUT: the SAME envelope the helper's SavedVariables reader would see,
-- written as a Lua literal and painted onto the screen, frame by frame, for the helper
-- to capture. The ingest wire is unchanged: the helper hands what it decodes to the
-- ingestion the file reader feeds, with that path's dedupe, tamper rules and consent.
--
-- ── What is sent, and when ──────────────────────────────────────────────────
--
-- It listens on Scanner.lua's export-stored seam (`BBB:RegisterExportStoredListener`),
-- which hands `(key, envelope)` each time StoreExport writes a sweep into the upload
-- store and `(nil)` on a withdrawal. A transmission is queued only when ALL of these hold:
--   * the kill switch `BBB.SCREEN_EXPORT_ENABLED` (Constants.lua) is on;
--   * the player toggle `db.global.screenExportEnabled` is not false (`/bbb screen`);
--   * the install is NOT standalone (`BBB:IsStandalone`): a standalone install keeps
--     its sweeps in a store the helper never reads, so it never draws a strip;
--   * the desktop app says it reads the strip (`BBB:HelperScreenCapture`, its own kill
--     switch, a build that can capture and the player's Settings switch), so nothing
--     is drawn where nothing reads;
--   * the envelope IS the table the UPLOAD store (`db.global.exports[key]`) holds —
--     never the standalone store's summary;
--   * its `scannedAt` is not one an earlier session finished drawing
--     (`db.global.screenSent[key]`; that session's SavedVariables flush carried it);
--   * the client can state its physical size (`GetPhysicalScreenSize`), without which
--     no cell can be placed on a pixel the helper will find.
-- A withdrawal, `/bbb screen off`, or any gate closing between frames stops the strip
-- at once. A newer sweep of the market in flight replaces that transmission.
--
-- ── Passes and the acknowledgement ──────────────────────────────────────────
--
-- A PASS shows the frame sequence CYCLES_PER_PASS times under one message id, so a frame
-- the helper missed (a poll gap, an alt-tab) is caught on the next showing; the helper
-- ignores a part it already holds. The helper acknowledges what it read in
-- `APP_INFO.screenReceivedThrough` (`BBB:HelperScreenReceivedThrough`), which reaches the
-- game at the next live slot or /reload. A stamp is confirmed only once that says at
-- least its `scannedAt`; until then it is drawn once more at each AUCTION_HOUSE_SHOW, at
-- most MAX_PASSES passes a session, and then left for the SavedVariables flush. The pass
-- count lives in memory: after a /reload the flush has already carried the export.
--
-- ── Holds ───────────────────────────────────────────────────────────────────
--
-- While the player is in combat (PLAYER_REGEN_DISABLED until PLAYER_REGEN_ENABLED) or a
-- loading screen is up (LOADING_SCREEN_ENABLED until LOADING_SCREEN_DISABLED) the strip
-- is hidden and the current frame held; while the interface is hidden (Alt+Z) the frame
-- is held where it stands, since nobody could capture it. A hold longer than
-- HOLD_RESTART_SECONDS starts the transmission over from frame 0 under a new message id.
--
-- ── The payload ─────────────────────────────────────────────────────────────
--
--   BootyBayBrokerScreenExport = {["character"]="<Name>-<Realm>",["envelope"]={...},
--       ["gameVersion"]="<slug>",["key"]="<key>",["schema"]=1}
--
-- written by `ScreenExport.serialize`, a Lua-literal writer inside the grammar the
-- helper's no-VM parser (luaval.rs) reads: strings double-quoted with `\n`, `\"`, `\\`
-- and every other control byte as a three-digit `\ddd`; integers in plain decimal
-- (`%.0f`, never `%d`, whose C long is 32 bits on Windows); booleans; nested tables
-- with the array part positional and every other key bracketed, in sorted order so the
-- same table always writes the same bytes. Anything else (a function, NaN, a cycle) is
-- refused rather than approximated.
--
-- ── The strip ───────────────────────────────────────────────────────────────
--
-- One frame of textures at the TOP-LEFT of UIParent, strata TOOLTIP, level 1000, mouse
-- disabled, scaled so one UI unit is one physical pixel:
-- `SetScale(768 / (physicalHeight * UIParent:GetEffectiveScale()))`, re-applied every
-- frame so a UI-scale change mid-transmission cannot move a cell. A grid of
-- `floor(physicalWidth / CELL_PX)` x STRIP_ROWS cells of CELL_PX pixels, row-major. A
-- cell is one of eight pure colours and carries three bits, most significant first:
-- value = R*4 + G*2 + B, each channel 0 or 1. A frame's byte stream is
--
--   "BBS1" | version 1 | cellPx | messageId u32 | frameIndex u16 | frameCount u16 |
--   payloadLength u16 | payload | Fletcher-16 (s2, s1; sums modulo 255) over all of it
--
-- big-endian, then black cells to the end of the grid. Each frame holds for
-- FRAME_HOLD_SECONDS; after the pass's last showing the strip hides and the stamp is
-- recorded as sent.
-- The textures are a POOL built once at a geometry and repainted in place (a cell is
-- touched only when its colour changes), so a transmission allocates nothing per frame.
-- A one-line caption under the strip says SCREEN_SENDING, naming no recipient.
local _, BBB = ...

local ScreenExport = {}
BBB.ScreenExport = ScreenExport

local CELL_PX = 4
local STRIP_ROWS = 24
local FRAME_HOLD_SECONDS = 0.5
local CYCLES_PER_PASS = 2
local MAX_PASSES = 3
local HOLD_RESTART_SECONDS = 30
local FORMAT_VERSION = 1
local WRAPPER_SCHEMA = 1
local MAGIC = "BBS1"
-- magic 4 + version 1 + cellPx 1 + messageId 4 + frameIndex 2 + frameCount 2 + length 2
local HEADER_BYTES = 16
local TRAILER_BYTES = 2
-- The UI's reference height: one UI unit at effective scale 1 is physicalHeight / 768
-- pixels on every client.
local UI_REFERENCE_HEIGHT = 768
-- The magic must sit in the first cell row, where the helper looks for it.
local MIN_COLS = 16
local MAX_FRAMES = 65535
local MAX_DEPTH = 8
-- Stamps remembered per market; a market evicted here is at worst sent once more.
local SENT_KEEP = 8

ScreenExport.CELL_PX = CELL_PX
ScreenExport.STRIP_ROWS = STRIP_ROWS
ScreenExport.FRAME_HOLD_SECONDS = FRAME_HOLD_SECONDS
ScreenExport.CYCLES_PER_PASS = CYCLES_PER_PASS
ScreenExport.MAX_PASSES = MAX_PASSES
ScreenExport.HOLD_RESTART_SECONDS = HOLD_RESTART_SECONDS
ScreenExport.HEADER_BYTES = HEADER_BYTES
ScreenExport.TRAILER_BYTES = TRAILER_BYTES
ScreenExport.MAGIC = MAGIC

-- ── The Lua-literal writer ──────────────────────────────────────────────────

local function escapeByte(c)
    if c == "\n" then return "\\n" end
    if c == "\"" then return "\\\"" end
    if c == "\\" then return "\\\\" end
    return ("\\%03d"):format(c:byte())
end

local function quoteString(s)
    return "\"" .. (s:gsub("[%z\1-\31\"\\\127]", escapeByte)) .. "\""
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

local function writeTable(t, out, depth, seen)
    if depth >= MAX_DEPTH or seen[t] then return false end
    seen[t] = true
    out[#out + 1] = "{"
    local n = 0
    while rawget(t, n + 1) ~= nil do
        n = n + 1
        if n > 1 then out[#out + 1] = "," end
        if not writeValue(rawget(t, n), out, depth + 1, seen) then return false end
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
        if not writeValue(rawget(t, key), out, depth + 1, seen) then return false end
    end
    out[#out + 1] = "}"
    seen[t] = nil
    return true
end

writeValue = function(v, out, depth, seen)
    local tv = type(v)
    if tv == "string" then
        out[#out + 1] = quoteString(v)
    elseif tv == "number" then
        local text = formatNumber(v)
        if not text then return false end
        out[#out + 1] = text
    elseif tv == "boolean" then
        out[#out + 1] = v and "true" or "false"
    elseif tv == "table" then
        return writeTable(v, out, depth, seen)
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

-- ── Framing ─────────────────────────────────────────────────────────────────

-- Fletcher-16 over `s`: (s2, s1), both sums modulo 255.
function ScreenExport.fletcher16(s)
    local s1, s2 = 0, 0
    for i = 1, #s do
        s1 = (s1 + s:byte(i)) % 255
        s2 = (s2 + s1) % 255
    end
    return s2, s1
end

local function u16(n)
    return string.char(math.floor(n / 256) % 256, n % 256)
end

local function u32(n)
    return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256,
        math.floor(n / 256) % 256, n % 256)
end

-- One frame's byte stream: header, `chunk`, and the checksum over both.
function ScreenExport.frameBytes(messageId, frameIndex, frameCount, chunk)
    local body = MAGIC .. string.char(FORMAT_VERSION, CELL_PX) .. u32(messageId)
        .. u16(frameIndex) .. u16(frameCount) .. u16(#chunk) .. chunk
    local s2, s1 = ScreenExport.fletcher16(body)
    return body .. string.char(s2, s1)
end

-- Three bytes are exactly eight cells, so the stream is read a 24-bit group at a time.
local CELL_SHIFT = { 8 ^ 7, 8 ^ 6, 8 ^ 5, 8 ^ 4, 8 ^ 3, 8 ^ 2, 8, 1 }

-- Fill `out[1..cellCount]` with the cell values (0..7) of `bytes`, black past its end.
function ScreenExport.cellValues(bytes, cellCount, out)
    local cell = 0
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
        capacity = math.floor(cells * 3 / 8) - HEADER_BYTES - TRAILER_BYTES,
        scale = UI_REFERENCE_HEIGHT / (h * ui),
    }
end

-- ── State ───────────────────────────────────────────────────────────────────

local strip, captionFrame, caption
local cellTextures, cellPainted, cellBuffer = {}, {}, {}
local layoutCols
local active
-- Queued requests, `{ key, retry }`, one per market.
local pending = {}
-- Passes drawn this session, by market: `{ stamp, count }` for the stamp last drawn.
local passes = {}
-- Set by the event watcher; combat is also read off InCombatLockdown, which answers
-- for a fight that began before the watcher existed.
local pauses = { combat = false, loading = false }
local watcher
-- Bumped on every start and stop, so a hold timer armed for a transmission that has
-- since ended finds a different number and does nothing.
local generation = 0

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

local function holding()
    if pauses.combat or pauses.loading then return true end
    local lockdown = rawget(_G, "InCombatLockdown")
    if type(lockdown) ~= "function" then return false end
    local ok, locked = pcall(lockdown)
    return ok and locked == true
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
    if captionFrame then pcall(captionFrame.Hide, captionFrame) end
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
    local okCaption, holder = pcall(create, "Frame", nil, parent)
    if not okCaption or type(holder) ~= "table" then return false end
    for _, f in ipairs({ frame, holder }) do
        f:Hide()
        f:SetFrameStrata("TOOLTIP")
        f:SetFrameLevel(1000)
        if f.EnableMouse then f:EnableMouse(false) end
    end
    frame:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    holder:SetPoint("TOPLEFT", frame, "BOTTOMLEFT", 0, -2)
    holder:SetSize(1, 1)
    local text = holder:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("TOPLEFT", holder, "TOPLEFT", 4, 0)
    strip, captionFrame, caption = frame, holder, text
    ensureWatcher(create)
    return true
end

-- Anchor the pool at `geom`, growing it only when a wider display needs more cells.
local function layout(geom)
    local cols, cells = geom.cols, geom.cells
    if layoutCols ~= cols then
        for i = 1, cells do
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
            cellPainted[i] = nil
        end
        layoutCols = cols
    end
    for i = 1, cells do cellTextures[i]:Show() end
    for i = cells + 1, #cellTextures do cellTextures[i]:Hide() end
    strip:SetSize(cols * CELL_PX, geom.rows * CELL_PX)
end

local function paint(cells)
    for i = 1, cells do
        local v = cellBuffer[i]
        if cellPainted[i] ~= v then
            cellTextures[i]:SetColorTexture(math.floor(v / 4), math.floor(v / 2) % 2, v % 2, 1)
            cellPainted[i] = v
        end
    end
end

-- ── Transmission ────────────────────────────────────────────────────────────

local function stop()
    generation = generation + 1
    active = nil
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

local function finish(tx)
    markSent(tx.key, tx.stamp)
    stop()
    startNext()
end

-- The UI scale to draw `tx` at, or nil once it should end: the desktop app has
-- acknowledged it (finished), or a gate closed or its envelope left the upload store
-- (stopped; the queue behind it re-asks its own gates).
local function stillWanted(tx)
    if confirmed(tx.key, tx.stamp) then
        finish(tx)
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
    local chunk = tx.text:sub(index * capacity + 1, (index + 1) * capacity)
    ScreenExport.cellValues(ScreenExport.frameBytes(tx.messageId, index, tx.frameCount, chunk),
        tx.geom.cells, cellBuffer)
    paint(tx.geom.cells)
    tx.step, tx.frameIndex = step, index
    caption:SetText(BBB.FormatLabel("SCREEN_SENDING", "BootyBayBroker: saving your scan… %d %%",
        math.floor((step + 1) * 100 / tx.steps)))
    strip:Show()
    captionFrame:Show()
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
local function start(request)
    if not exportOpen() then return false end
    local key = request.key
    local envelope = uploadEnvelope(key)
    if not envelope or not validStamp(envelope.scannedAt) then return false end
    local stamp = envelope.scannedAt
    if confirmed(key, stamp) then return false end
    local record = passes[key]
    local drawn = record and record.stamp == stamp and record.count or 0
    if drawn >= MAX_PASSES or (drawn > 0 and not request.retry) then return false end
    if drawn == 0 and sentStamp(key) == stamp then return false end
    local gameVersion = BBB:GetGameVersion()
    if type(gameVersion) ~= "string" then return false end
    if envelope.gameVersion ~= nil and envelope.gameVersion ~= gameVersion then return false end
    local name, realm = BBB:GetPlayerName(), BBB:GetUploadRealmName()
    if type(name) ~= "string" or type(realm) ~= "string" then return false end
    local body = ScreenExport.serialize({
        schema = WRAPPER_SCHEMA,
        key = key,
        gameVersion = gameVersion,
        character = name .. "-" .. realm,
        envelope = envelope,
    })
    if not body then return false end
    local w, h = physicalSize()
    local ui = uiParentScale()
    local geom = ScreenExport.geometry(w, h, ui)
    if not geom then return false end
    local text = "BootyBayBrokerScreenExport = " .. body
    local frameCount = math.ceil(#text / geom.capacity)
    if frameCount > MAX_FRAMES then return false end
    if not ensureStrip() then return false end
    layout(geom)
    generation = generation + 1
    notePass(key, stamp, drawn + 1)
    active = {
        key = key, stamp = stamp, envelope = envelope, text = text, geom = geom,
        physicalHeight = tonumber(h), frameCount = frameCount,
        steps = frameCount * CYCLES_PER_PASS, step = 0, frameIndex = 0,
        messageId = newMessageId(), pass = drawn + 1,
    }
    if holding() then
        hold(active, true)
    else
        draw(active, 0, ui)
    end
    return true
end

startNext = function()
    while not active and #pending > 0 do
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
    if active then return end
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
    passes[key] = nil
    if not exportOpen() then return end
    if not rawequal(uploadEnvelope(key), envelope) then return end
    local stamp = envelope.scannedAt
    if not validStamp(stamp) or sentStamp(key) == stamp then return end
    if type(rawget(_G, "GetPhysicalScreenSize")) ~= "function" then return end
    if active and active.key == key then stop() end
    queue(key, false)
end

-- Each stamp drawn this session and not yet acknowledged gets one more pass.
local function retryUnconfirmed()
    if not exportOpen() then return end
    for key, record in pairs(passes) do
        local envelope = uploadEnvelope(key)
        if record.count < MAX_PASSES and envelope and envelope.scannedAt == record.stamp
            and not confirmed(key, record.stamp) and not (active and active.key == key)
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
if type(BBB.RegisterExportStoredListener) == "function" then
    BBB:RegisterExportStoredListener(function(key, envelope)
        if key ~= nil then return onStored(key, envelope) end
        pending = {}
        stop()
    end)
end

-- ── The player's surface ────────────────────────────────────────────────────

-- The strip and caption frames, the transmission in flight, the queue's length and the
-- passes drawn this session, for the frame-walking suite.
function ScreenExport.state()
    local drawn = {}
    for key, record in pairs(passes) do
        drawn[key] = { stamp = record.stamp, count = record.count }
    end
    return { strip = strip, captionFrame = captionFrame, caption = caption,
        textures = cellTextures, active = active, pending = #pending, passes = drawn,
        pauses = { combat = pauses.combat, loading = pauses.loading } }
end

function BBB:SetScreenExportEnabled(on)
    local okWas, was = pcall(function() return self.db.global.screenExportEnabled ~= false end)
    local ok = pcall(function() self.db.global.screenExportEnabled = on and true or false end)
    if not on then
        pending = {}
        stop()
    elseif okWas and not was then
        -- Codex review of #552: a sweep that finished while the switch was off is still
        -- in the upload store, and the auction-house watcher only exists once the strip
        -- does, so turning the lane on offers what the store holds now, through the same
        -- gate a fresh store takes (sent stamps and closed lanes still refuse).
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

-- The one line `/bbb screen` prints, or with `forStatus`, the `/bbb status` row, which
-- is nil when it has nothing to say: on with nothing sent yet, or a saved section that
-- cannot be read. A sent stamp reads as received once the desktop app acknowledges it.
function BBB:ScreenExportStatusText(forStatus)
    if forStatus and not pcall(function() return self.db.global.screenExportEnabled end) then
        return nil
    end
    if BBB.SCREEN_EXPORT_ENABLED ~= true or not toggleOn() then
        return BBB.LocaleLabel("SCREEN_OFF", "screen export: off")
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
    if lastKey then
        if confirmed(lastKey, lastAt) then
            return BBB.FormatLabel("SCREEN_STATUS_RECEIVED",
                "screen export: %s, scanned %s: received by the desktop app",
                lastKey, self:ScanAgeText(lastAt))
        end
        return BBB.FormatLabel("SCREEN_STATUS", "screen export: %s, scanned %s: sent, unconfirmed",
            lastKey, self:ScanAgeText(lastAt))
    end
    if forStatus then return nil end
    return BBB.LocaleLabel("SCREEN_NOTHING", "screen export: on, nothing to send yet")
end
