-- Constants.lua — flavor detection, capability flags, region/realm keying, the shared
-- formatters (locale, palette, digits, ages) and the cross-file tunables.
-- The first addon file in every TOC and uses no library, so nothing here may assume
-- Core, the locale tables or UI/Theme.lua exist yet: those are read at call time.

local ADDON_NAME, BBB = ...

BBB.ADDON_NAME = ADDON_NAME

local GetAddOnMetadata = (C_AddOns and C_AddOns.GetAddOnMetadata) or _G.GetAddOnMetadata
-- The manifest's `## Version:`, as the client read it at this session's load.
local manifestVersion = GetAddOnMetadata and GetAddOnMetadata(ADDON_NAME, "Version")
BBB.version = manifestVersion or "dev"

-- The release these files were packaged as. ci.yml, the packager and test_toc.lua read
-- this line as text and hold it equal to every TOC's `## Version:`.
BBB.PACKAGE_VERSION = "0.98.0"

-- The readers each file hands Introspect.lua at load, by name; Introspect.lua, the last
-- of the addon's own sources, takes this table off BBB and publishes BBB._introspect.
BBB._seams = {}

-- Every TOC's `## X-Website:` names this same address.
BBB.WEBSITE_URL = "https://bootybaybroker.com"
BBB.WEBSITE_HOST = BBB.WEBSITE_URL:match("^%a+://([^/]+)") or BBB.WEBSITE_URL
-- The website's form for reporting a problem.
BBB.FEEDBACK_URL = BBB.WEBSITE_URL .. "/feedback"

-- ── Locale resolution ───────────────────────────────────────────────────────
-- Dot functions, so a file may capture the function at load and still resolve the
-- string at call time: Locales\enUS.lua loads after most files, and a label read at
-- module load is nil for the whole session.

-- The locale string for `key`, else `fallback`. `BBB.L` is read on every call.
function BBB.LocaleLabel(key, fallback)
    local L = BBB.L
-- A partly loaded or hand-edited locale file can leave a non-table here or a
-- non-string under a key; callers concatenate the answer, so both fall back.
    if type(L) ~= "table" then return fallback end
    local value = L[key]
    if type(value) ~= "string" then return fallback end
    return value
end

-- LocaleLabel plus string.format, under pcall: a translated template with the wrong
-- conversions raises, and inside a render path that blanks the whole frame. Falls
-- back to the English template with the same arguments, then to it unformatted.
function BBB.FormatLabel(key, fallback, ...)
    local L = BBB.L
-- A non-string value falls back too: format would silently coerce a number.
    local translated = type(L) == "table" and L[key] or nil
    local template = type(translated) == "string" and translated or fallback
    local ok, text = pcall(string.format, template, ...)
    if ok then return text end
    ok, text = pcall(string.format, fallback, ...)
    if ok then return text end
    return fallback
end

-- What AUC_STATUS_JOIN puts between two facts in this client's language, which is where a
-- composed sentence breaks: the Russian client's face draws no middle dot, so Russian joins
-- with another mark.
function BBB.JoinSeparator()
    local joined = BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", "\1", "\2")
    local sep = type(joined) == "string" and joined:match("\1(.-)\2") or nil
    return (sep ~= nil and sep ~= "") and sep or " · "
end

-- ── Colours for text this addon writes outside its own window ──────────────
-- Chat, the bag line and tooltip rows use the window palette (UI/Theme.lua), read
-- at call time and fail-soft: a missing or odd answer yields the caller's literal.
-- `kind` is "state" (ok, warn, danger, info, muted; follows the colour-vision
-- palette) or "token" (text.mid, accent). Answers "RRGGBB".
-- Raises freely; PaletteHex pcalls it.
local function paletteLookup(kind, id)
    local theme = BBB.UI and BBB.UI.Theme
    if kind == "state" then return theme.state(id).hex end
    return theme.hex(id)
end

function BBB.PaletteHex(kind, id, fallback)
    local ok, hex = pcall(paletteLookup, kind, id)
    if ok and type(hex) == "string" then
        local digits = hex:match("^#?(%x%x%x%x%x%x)$")
        if digits then return digits end
    end
    return fallback
end

-- `text` wrapped whole in a palette colour escape. Colour never carries state
-- alone: the words say it.
function BBB.PaletteText(kind, id, fallback, text)
    return "|cff" .. BBB.PaletteHex(kind, id, fallback) .. tostring(text) .. "|r"
end

-- The same palette as r, g, b in 0..1, for a client call that takes channels
-- (GameTooltip:AddLine and AddDoubleLine). The fallback is three numbers.
function BBB.PaletteRGB(kind, id, r, g, b)
    local digits = BBB.PaletteHex(kind, id, nil)
    if not digits then return r, g, b end
    return tonumber(digits:sub(1, 2), 16) / 255, tonumber(digits:sub(3, 4), 16) / 255,
        tonumber(digits:sub(5, 6), 16) / 255
end

-- ── Numbers and durations in the client's own spelling ──────────────────────
-- Blizzard's localized globals carry the digit-group separator and one-letter time
-- units per locale. Read at call time and feature-detected: a co-resident addon can
-- overwrite a global with anything.

-- The client's LARGE_NUMBER_SEPERATOR (Blizzard's spelling), else ",". An empty
-- string is kept (esES, frFR and ruRU group nothing); one containing a digit is
-- refused, because GroupDigits' loop would never end.
function BBB.DigitGroupSeparator()
    local separator = rawget(_G, "LARGE_NUMBER_SEPERATOR")
    if type(separator) == "string" and #separator <= 4 and not separator:find("%d") then
        return separator
    end
    return ","
end

-- `text` with its leading digit run (after an optional minus) grouped in threes:
-- "1234567" -> "1,234,567". The rest of the string is kept.
function BBB.GroupDigits(text)
    if type(text) ~= "string" then return text end
    local separator = BBB.DigitGroupSeparator()
    if separator == "" then return text end
    local replacement = "%1" .. separator:gsub("%%", "%%%%") .. "%2"
-- One group per pass; gsub's count ends the loop.
    local hits = 1
    while hits > 0 do
        text, hits = text:gsub("^(%-?%d+)(%d%d%d)", replacement)
    end
    return text
end

-- The client's one-letter time units, one global per unit: each is a FORMAT string
-- for one count, "%d h" on enUS and "%d ч." on ruRU.
local DURATION_UNIT_GLOBALS = {
    day = "DAY_ONELETTER_ABBR", hour = "HOUR_ONELETTER_ABBR",
    minute = "MINUTE_ONELETTER_ABBR", second = "SECOND_ONELETTER_ABBR",
}

-- The locale keys for the same four, for a client that publishes none. Each key is
-- a literal beside its fallback, the pair the locale scanner reads.
local DURATION_UNIT_KEYS = {
    day = function(n) return BBB.FormatLabel("TIME_UNIT_DAYS", "%d d", n) end,
    hour = function(n) return BBB.FormatLabel("TIME_UNIT_HOURS", "%d h", n) end,
    minute = function(n) return BBB.FormatLabel("TIME_UNIT_MINUTES", "%d m", n) end,
    second = function(n) return BBB.FormatLabel("TIME_UNIT_SECONDS", "%d s", n) end,
}

-- Whether a client unit template is one this formatter may hand a count to: exactly
-- one conversion, and that one `%d`. A replaced global answering "%s %s" or "%d%d"
-- would otherwise raise, or print a count twice.
local function oneCountTemplate(template)
    if type(template) ~= "string" or #template > 32 then return false end
    local body = template:gsub("%%%%", "")
    local _, conversions = body:gsub("%%", "")
    return conversions == 1 and body:find("%%d") ~= nil
end

-- `n` of one unit ("day", "hour", "minute" or "second"), "3 h": the client's own
-- one-letter template where it publishes a usable one, else the locale key. nil for
-- a unit this does not know.
function BBB.DurationUnitText(unit, n)
    local fromKey = DURATION_UNIT_KEYS[unit]
    if not fromKey then return nil end
    local template = rawget(_G, DURATION_UNIT_GLOBALS[unit])
    if oneCountTemplate(template) then
        local ok, text = pcall(string.format, template, n)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    return fromKey(n)
end

-- ── One age, written one way ────────────────────────────────────────────────
-- Every "how long ago" a player reads is built here. Under a minute is "just now";
-- a still age drops a trailing zero unit ("3 d", never "3 d 0 h"); the ticking form
-- (WoW Forever's continuous prices) keeps zero seconds so the line does not jump.

-- The span alone ("3 h", "3 d 2 h"), or nil for a non-finite or negative count and
-- for anything under a minute.
--   opts.units    1 (default): the largest whole unit, floored; 2: that unit and
--                 the next one down, the lower dropped when zero.
--   opts.ticking  two units, and under an hour minutes and seconds.
function BBB.AgeSpanText(seconds, opts)
    seconds = tonumber(seconds)
    if not seconds or seconds ~= seconds or seconds < 0 or seconds >= 2 ^ 53 then
        return nil
    end
    seconds = math.floor(seconds)
    if seconds < 60 then return nil end
    local ticking = type(opts) == "table" and opts.ticking == true
    local two = ticking or (type(opts) == "table" and opts.units == 2)
    local unit = BBB.DurationUnitText
    local days = math.floor(seconds / 86400)
    local hours = math.floor(seconds / 3600)
    local minutes = math.floor(seconds / 60)
    local top, lower
    if days > 0 then
        top, lower = unit("day", days), two and hours % 24 > 0 and unit("hour", hours % 24)
    elseif hours > 0 then
        top, lower = unit("hour", hours), two and minutes % 60 > 0 and unit("minute", minutes % 60)
    elseif ticking then
        top, lower = unit("minute", minutes), unit("second", seconds % 60)
    else
        top = unit("minute", minutes)
    end
    if type(top) ~= "string" then return nil end
    if type(lower) == "string" then return top .. " " .. lower end
    return top
end

-- "just now" under a minute, else "<span> ago" in the locale's own word order ("vor
-- 3 h", "il y a 3 h", "3 h назад"). nil only for a count that is not a readable age.
function BBB.AgeAgoText(seconds, opts)
    seconds = tonumber(seconds)
    if not seconds or seconds ~= seconds or seconds < 0 or seconds >= 2 ^ 53 then
        return nil
    end
    if seconds < 60 then return BBB.LocaleLabel("STATUS_AGE_JUST_NOW", "just now") end
    local span = BBB.AgeSpanText(seconds, opts)
    if not span then return nil end
    return BBB.FormatLabel("UI_AGE_AGO", "%s ago", span)
end

-- The same, measured from an epoch stamp to the server clock, or nil when either is
-- unreadable or the stamp is dated ahead of the clock: a freshness claim nobody can
-- make is no claim, and the caller decides how to say so.
function BBB:AgeSinceText(stamp, opts)
    stamp = tonumber(stamp)
    if not stamp or stamp ~= stamp or stamp <= 0 or stamp >= 2 ^ 53 then return nil end
    local now = type(self.ServerNow) == "function" and self:ServerNow() or nil
    if type(now) ~= "number" or now ~= now or stamp > now then return nil end
    return BBB.AgeAgoText(now - stamp, opts)
end

-- ── One name per price source ───────────────────────────────────────────────
-- A task list names each figure's source by a legend entry's `name`: "literal"
-- (typed into the rule), a built-in token ("market", "minbuyout", or the "db"
-- spellings other price tools use) or the player's own custom source, which passes
-- through as typed.
-- Each key is a literal beside its fallback for the locale scanner; lower case,
-- because every reader splices the word into "<name> · <age>".
local SOURCE_WORDS = {
    yourPrice = function() return BBB.LocaleLabel("UI_SOURCE_YOUR_PRICE", "your price") end,
    market = function() return BBB.LocaleLabel("UI_SOURCE_MARKET", "market value") end,
    minBuyout = function() return BBB.LocaleLabel("UI_SOURCE_MIN_BUYOUT", "min buyout") end,
    historical = function()
        return BBB.LocaleLabel("UI_SOURCE_HISTORICAL", "historical price")
    end,
    regionMarket = function()
        return BBB.LocaleLabel("UI_SOURCE_REGION_MARKET", "region market value")
    end,
    regionHistorical = function()
        return BBB.LocaleLabel("UI_SOURCE_REGION_HISTORICAL", "region historical price")
    end,
    regionSaleAvg = function()
        return BBB.LocaleLabel("UI_SOURCE_REGION_SALE_AVG", "region sale average")
    end,
    vendorSell = function()
        return BBB.LocaleLabel("UI_SOURCE_VENDOR_SELL", "vendor sell price")
    end,
    vendorBuy = function() return BBB.LocaleLabel("UI_SOURCE_VENDOR_BUY", "vendor price") end,
    crafting = function() return BBB.LocaleLabel("UI_SOURCE_CRAFTING", "crafting cost") end,
}

-- Token (lower-cased) to word. "literal" is the protocol's reserved legend name for a
-- compiled constant (packages/protocol WORKFLOW_PLAN_LITERAL_LEGEND_NAME); "manual"
-- is the site's built-in for a price the player set by hand. Both are "your price".
local SOURCE_TOKENS = {
    literal = "yourPrice", manual = "yourPrice",
    market = "market", dbmarket = "market",
    minbuyout = "minBuyout", dbminbuyout = "minBuyout",
    historical = "historical", dbhistorical = "historical",
    regionmarket = "regionMarket", dbregionmarketavg = "regionMarket",
    regionhistorical = "regionHistorical", dbregionhistorical = "regionHistorical",
    regionsaleavg = "regionSaleAvg", dbregionsaleavg = "regionSaleAvg",
    vendorsell = "vendorSell", vendorbuy = "vendorBuy",
    crafting = "crafting",
}

-- The name a player reads for a legend entry's `name`, and whether it is one of the
-- built-ins: `word, true` for a token this map knows (a locale string, safe to draw
-- as it is), `name, false` for anything else (the player's own custom source, which
-- came off disk and must still be sanitized by whatever draws it), nil for a
-- non-string. Display only: it reads no price, and the legend entry is not changed.
function BBB.SourceDisplayName(name)
    if type(name) ~= "string" then return nil, false end
    local word = SOURCE_TOKENS[name:lower()]
    if word then return SOURCE_WORDS[word](), true end
    return name, false
end

-- "<source> · <age>", the attribution every task figure carries; an unreadable age
-- reads "unknown" rather than vanishing. nil for a non-string name; the second
-- return says whether the name was a built-in.
function BBB:SourceAttributionText(name, asOf)
    local display, builtIn = BBB.SourceDisplayName(name)
    if display == nil then return nil, false end
    local age = self:AgeSinceText(asOf)
        or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
    return BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s", display, age), builtIn
end

-- ── Stored numbers: one rule for a tunable nobody can read ──────────────────
-- Every tunable is a plain BBB field with a load-time `X = X or default`, and
-- AppData.lua (desktop-written, last in every TOC) or another addon can overwrite it,
-- so the READER decides what an unreadable value means. tonumber passes NaN and the
-- infinities through and each fails open its own way (PUC-Rio's math.max keeps a NaN
-- operand), so both readers treat a non-finite value as unreadable. Classify by the
-- comparison the value feeds, never by its name:
--   StoredBound  — a window, floor, ceiling or threshold: falls back to the shipped
--                  default, because zero inverts it (no wait, no cap).
--   StoredBudget — a count of a consumable: falls back to 0. It takes no fallback
--                  argument on purpose (SCAN_MAX_RESUMES ships 5, falls back to 0).
-- An explicit finite value, 0 included, is returned as written; a range clamp stays
-- with the caller.
local function readableNumber(value)
    local v = tonumber(value)
    if not v or v ~= v or v >= math.huge or v <= -math.huge then return nil end
    return v
end

-- `shipped` is returned verbatim and not checked, because two callers pass something
-- other than their declared default, and this list of them is closed:
--   Scanner.lua SCAN_PACE_GOOD_FPS                 -> math.huge (never reached)
--   Scanner.lua SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS -> the general keepBetter window
-- Before adding a third, join every declaration (unconditional and line-wrapped ones
-- included) against every `StoredBound(BBB.X, f)` call and diff the defaults.
function BBB.StoredBound(value, shipped)
    local v = readableNumber(value)
    if v == nil then return shipped end
    return v
end

function BBB.StoredBudget(value)
    local v = readableNumber(value)
    if v == nil then return 0 end
    return v
end

-- A string from outside this addon (a typed `/bbb` token, an AppData.lua field) made
-- safe to render: every `|` is stripped, because it introduces WoW's colour, texture
-- and hyperlink escapes, every run of control bytes is one space, so the text cannot
-- start a second chat line, and the length is capped (ECHO_MAX by default).
BBB.ECHO_MAX = 20

-- The cut backs off UTF-8 continuation bytes (0x80..0xBF), so the byte cap never
-- splits a codepoint; it only ever shrinks the string.
function BBB.SafeEcho(token, limit)
    token = tostring(token or ""):gsub("|", "")
    token = token:gsub("[%z\1-\31\127]+", " ")
-- Through StoredBound: AppData.lua can assign over ECHO_MAX.
    limit = tonumber(limit) or BBB.StoredBound(BBB.ECHO_MAX, 20)
-- Clamped at zero: `sub`'s negative end index counts from the tail, so a negative
-- bound would keep nearly everything.
    if limit < 0 then limit = 0 end
    if #token > limit then
        local cut = limit
        while cut > 0 do
            local b = token:byte(cut + 1)
            if not b or b < 0x80 or b > 0xBF then break end
            cut = cut - 1
        end
        token = token:sub(1, cut)
    end
    return token
end

-- `text` folded for a case-blind comparison of names: the kit's fold (UI.FoldText), read at
-- call time, which also lowers the accented and Cyrillic capitals the client's lower() leaves
-- as they are; lower() where the kit has none.
function BBB.FoldCase(text)
    local fold = type(BBB.UI) == "table" and BBB.UI.FoldText or nil
    if type(fold) == "function" then return fold(text) end
    return text:lower()
end

-- `value`, or nil where the client handed it back as a secret: `type` answers a secret's
-- real type, and a comparison, arithmetic, truth test or setter call on one raises. The
-- predicate is asked inside a pcall, and one that raises cannot vouch for the value.
function BBB.PlainValue(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    return value
end

-- Whether the client says combat lockdown holds; false where it has no such call or it raised.
function BBB.ClientInCombat()
    local lockdown = rawget(_G, "InCombatLockdown")
    if type(lockdown) ~= "function" then return false end
    local ok, inCombat = pcall(lockdown)
    return ok and BBB.PlainValue(inCombat) == true
end

-- Hands `fault` to the client's error handler (an error-capture addon may replace it) and
-- answers it; a handler that raises costs only its own report.
function BBB.ClientFault(fault)
    local get = rawget(_G, "geterrorhandler")
    if type(get) == "function" then
        local ok, handler = pcall(get)
        if ok and type(handler) == "function" then pcall(handler, fault) end
    end
    return fault
end

-- Whether `frame` stands on the player's screen, which a shown flag does not prove: another
-- addon may keep one of Blizzard's windows shown and out of sight (scaled to nothing, at alpha
-- 0, with no points, under a hidden parent, or moved off the screen). Shown and visible first,
-- off IsVisible where the frame has it, else IsShown, with `unread` (false unless given) the
-- answer where that reading is not plain. On Retail and WoW Forever three more rungs, each of
-- which vetoes only on a plain answer: an effective alpha above ON_SCREEN_ALPHA_FLOOR, an
-- effective scale against UIParent's above ON_SCREEN_SCALE_FLOOR, and a rectangle of positive
-- size that meets the screen's. A frame with no points and no rectangle is not drawn; one with
-- points and no rectangle yet is not read. The screen is the larger of GetScreenWidth's (and
-- GetScreenHeight's) and UIParent's own size: an addon that insets UIParent narrows the second
-- and not the first.
BBB.ON_SCREEN_ALPHA_FLOOR = 0.05
BBB.ON_SCREEN_SCALE_FLOOR = 0.1

local SCREEN = {}

function SCREEN.index(object, key) return object[key] end

-- `ok` and up to four answers; ok is false where the call raised or an answer is a secret.
function SCREEN.plain(ok, a, b, c, d)
    if not ok then return false end
    if (a ~= nil and BBB.PlainValue(a) == nil) or (b ~= nil and BBB.PlainValue(b) == nil)
        or (c ~= nil and BBB.PlainValue(c) == nil) or (d ~= nil and BBB.PlainValue(d) == nil) then
        return false
    end
    return true, a, b, c, d
end

-- A method's plain answers: nil where the object has no such method, false where it raised or
-- answered a secret, else true and the answers.
function SCREEN.ask(object, method)
    if type(object) ~= "table" then return nil end
    local found, fn = pcall(SCREEN.index, object, method)
    if not found or type(fn) ~= "function" then return nil end
    return SCREEN.plain(pcall(fn, object))
end

function SCREEN.number(object, method)
    local ok, value = SCREEN.ask(object, method)
    if not ok or type(value) ~= "number" or value ~= value then return nil end
    return value
end

function SCREEN.global(name)
    local fn = rawget(_G, name)
    if type(fn) ~= "function" then return nil end
    local ok, value = SCREEN.plain(pcall(fn))
    if not ok or type(value) ~= "number" or value ~= value then return nil end
    return value
end

-- true, false, or nil where the shown state is not read plain.
function SCREEN.visible(frame)
    local ok, value = SCREEN.ask(frame, "IsVisible")
    if ok == nil then ok, value = SCREEN.ask(frame, "IsShown") end
    if not ok then return nil end
    return value == true or value == 1
end

function SCREEN.modern()
    if type(BBB.GetGameVersion) ~= "function" then return false end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end

function SCREEN.larger(a, b)
    if a == nil or (b ~= nil and b > a) then return b end
    return a
end

-- false where a plain reading puts the frame out of the player's sight; true otherwise.
function SCREEN.drawn(frame)
    local alpha = SCREEN.number(frame, "GetEffectiveAlpha")
    if alpha ~= nil and alpha <= BBB.ON_SCREEN_ALPHA_FLOOR then return false end
    local root = rawget(_G, "UIParent")
    local scale = SCREEN.number(frame, "GetEffectiveScale")
    local rootScale = SCREEN.number(root, "GetEffectiveScale")
    local ratio = scale ~= nil and rootScale ~= nil and rootScale > 0 and scale / rootScale or nil
    if ratio ~= nil and ratio <= BBB.ON_SCREEN_SCALE_FLOOR then return false end
    local ok, left, bottom, width, height = SCREEN.ask(frame, "GetRect")
    if not ok then return true end
    if left == nil and bottom == nil and width == nil and height == nil then
        return SCREEN.number(frame, "GetNumPoints") ~= 0
    end
    if type(left) ~= "number" or type(bottom) ~= "number" or type(width) ~= "number"
        or type(height) ~= "number" or ratio == nil then
        return true
    end
    if not (width > 0 and height > 0) then return false end
    local screenWidth = SCREEN.larger(SCREEN.global("GetScreenWidth"),
        SCREEN.number(root, "GetWidth"))
    local screenHeight = SCREEN.larger(SCREEN.global("GetScreenHeight"),
        SCREEN.number(root, "GetHeight"))
    if screenWidth == nil or screenHeight == nil then return true end
    local x0, y0 = left * ratio, bottom * ratio
    return x0 + width * ratio > 0 and y0 + height * ratio > 0 and x0 < screenWidth
        and y0 < screenHeight
end

function BBB.OnScreen(frame, unread)
    if type(frame) ~= "table" then return false end
    local visible = SCREEN.visible(frame)
    if visible == false then return false end
    local answer = visible == true or (visible == nil and unread == true)
    if not answer or not SCREEN.modern() then return answer end
    local ok, drawn = pcall(SCREEN.drawn, frame)
    return not ok or drawn ~= false
end

-- GetBuildInfo()'s 4th return is the interface number; major = floor(iface / 10000)
-- (1 Vanilla, 2 TBC, 3 Wrath, 4 Cata, 5 Mists, >= 10 Retail). pcall'd because this
-- runs at file scope in the first addon file: a raise here would leave every accessor
-- below uncreated. nil is supported (GetGameVersion falls to classic-era). The secret
-- test sits inside the pcall: `tonumber` of a secret raises.
local function buildInterface(f)
    local _, _, _, iface = f()
    iface = tonumber(BBB.PlainValue(iface))
    -- Only a whole number in the band every client's interface lies in is a reading: NaN,
    -- an infinity, zero or a negative would key a WoW Forever client as another edition.
    if iface and iface >= 10000 and iface < 1000000 and iface == math.floor(iface) then
        return iface
    end
    return nil
end

local function interfaceNumber()
    local f = _G.GetBuildInfo
    if type(f) ~= "function" then return nil end
    local ok, iface = pcall(buildInterface, f)
    if not ok then return nil end
    return iface
end
BBB.INTERFACE = interfaceNumber()

-- ── Flavor detection ────────────────────────────────────────────────────────
-- WOW_PROJECT_ID == WOW_PROJECT_MAINLINE means Retail, with two guards. Both globals
-- must be present: an unidentifiable client falls to Classic, where every lane with
-- no Era pool stays shut. And the interface number may VETO a MAINLINE claim: WoW
-- Forever runs the modern engine over Classic content and may answer MAINLINE, and
-- keying it `retail` would take its sweeps off the upload, its only price source. An absent
-- reading is not a contradiction: only a positive reading overturns the id.
local function retailClient(iface)
    local projectId = _G.WOW_PROJECT_ID
    if projectId == nil or _G.WOW_PROJECT_MAINLINE == nil then return false end
    if projectId ~= _G.WOW_PROJECT_MAINLINE then return false end
    if iface and math.floor(iface / 10000) < 10 then return false end
    return true
end

BBB.IS_RETAIL  = retailClient(BBB.INTERFACE)
BBB.IS_CLASSIC = not BBB.IS_RETAIL

-- The interface number, re-read while the load-time read got nothing. A refusal is
-- not memoized (one unreadable instant at load would key a TBC or MoP client as
-- classic-era for the session); a success is, so a healthy client pays one call.
-- BBB.INTERFACE stays a plain field so the harness can set or clear it.
-- The nil-to-answer edge calls BBB.OnIdentitySettled (Core.lua repairs what OnEnable
-- wired once), late-bound and pcall'd because this file depends on nothing. The memo
-- is written first: everything the hook runs asks for the version again.
local function currentInterface()
    local iface = BBB.INTERFACE
    if iface then return iface end
    iface = interfaceNumber()
    if iface then
        BBB.INTERFACE = iface
        -- IS_RETAIL is a load-time capture other files read as a plain field, so it
        -- is repaired here when the reading arrives, before the announcement.
        BBB.IS_RETAIL = retailClient(iface)
        BBB.IS_CLASSIC = not BBB.IS_RETAIL
        local settled = BBB.OnIdentitySettled
        if settled then pcall(settled, BBB) end
    end
    return iface
end

-- ── KILL SWITCH: in-game price delivery ────────────────────────────────────
-- The server decides how long a price window lasts (a Classic scan earns one; Retail
-- is delivered under a stamped TTL), the desktop decides what is delivered, and this
-- flag decides only whether the addon renders it. It grants nothing: a delivered
-- chunk carries its own `expiresAt`, re-checked at read time in Bridge.lua. False
-- severs every price source at once and deletes nothing. Read at call time.
BBB.IN_GAME_PRICE_DELIVERY_ENABLED = true

-- ── Kill switch: the farm documents ────────────────────────────────────────
-- False and Bridge.lua takes none of the four farm documents' lines, so every farm surface
-- reads the data files beside the addon as it did before the lane.
-- Read as each line arrives.
BBB.FARM_DOCUMENTS_DELIVERY_ENABLED = true

-- ── The widest HORIZON either price lane will honour ────────────────────────
-- Bounds the DISTANCE from now to a chunk's `expiresAt`, so a hand-edited stamp
-- cannot make a window permanent. Seven days plus the producer's one-hour clock-skew
-- allowance: exactly what a conforming desktop may write (RETAIL_DELIVERY_MAX_TTL_SECS
-- + RETAIL_DELIVERY_CLOCK_SLACK_SECS; CLASSIC_GRANT_MAX_LEAD_SECS on Classic).
-- Scanner.lua's scan-fresh window derives from it too. A stamp past it is refused,
-- never clamped. Read through StoredBound at call time: AppData.lua may lower the
-- horizon (0 refuses every delivered chunk) and can never lift it.
local PRICE_WINDOW_HARD_MAX = 7 * 24 * 60 * 60 + 60 * 60

BBB.PRICE_WINDOW_MAX_SECONDS = BBB.PRICE_WINDOW_MAX_SECONDS or PRICE_WINDOW_HARD_MAX

function BBB.PriceWindowMaxSeconds()
    local v = BBB.StoredBound(BBB.PRICE_WINDOW_MAX_SECONDS, PRICE_WINDOW_HARD_MAX)
    if type(v) ~= "number" or v ~= v then return PRICE_WINDOW_HARD_MAX end
    if v > PRICE_WINDOW_HARD_MAX then return PRICE_WINDOW_HARD_MAX end
    if v < 0 then return 0 end
    return v
end

-- ── Peer prices (lane B) ────────────────────────────────────────────────────
-- How long a guildmate's or groupmate's scan may price this client's surfaces, on
-- every edition (a peer's reading is one instant). PeerPrices.lua reads it through
-- StoredBound under a three-hour ceiling: AppData.lua may lower it, never lift it.
BBB.PEER_PRICE_WINDOW_SECONDS = BBB.PEER_PRICE_WINDOW_SECONDS or 3 * 60 * 60

-- How old a held min buyout may be and still give a verdict without a search (Bridge.lua
-- PriceQuoteShowsCheaper, AHPost.lua steps.heldUnderMin, the dock's delivered line): the
-- longest delivery interval a lane has, eight hours, and two hours of slack, so a price
-- still gives its verdict at the end of its own cycle.
BBB.HELD_VERDICT_MAX_AGE_SECONDS = 10 * 3600

-- The same for a BootyBayBroker Data min buyout under a waiting bag row, and for nothing else
-- (AHPost.lua steps.heldMaxAge): one daily file's cycle, the next file built up to 25 hours on
-- and 11 more for its review and the player's update.
BBB.HELD_VERDICT_DATA_MAX_AGE_SECONDS = 36 * 3600

-- On WoW Forever (Bridge.lua farUnder, ScanStore.lua's level pass): the share of its own
-- reading's level under which a min buyout does not value an item, and the fewest listings
-- a reading needs to be judged. Read through StoredBound at call time.
BBB.PRICE_LOW_OUTLIER_PERCENT = BBB.PRICE_LOW_OUTLIER_PERCENT or 20
BBB.PRICE_LOW_OUTLIER_MIN_LISTINGS = BBB.PRICE_LOW_OUTLIER_MIN_LISTINGS or 10

-- A bait listing (BaitListing.lua, Retail and WoW Forever): how many times the bait's units
-- the price above it must hold, how far over that price its levels are still counted, a
-- percent, and the least step in price grains; the step's own percent is the player's
-- setting (Preferences.lua "sell.bait.percent").
BBB.BAIT_WALL_RATIO = 10
BBB.BAIT_WALL_BAND_PERCENT = 5
BBB.BAIT_MIN_STEP_GRAINS = 3
-- The most units a run may hold where only the player's own stock stands past it
-- (BBB.BaitSoleVerdict): more than a few cheap units there is a market, not a bait.
BBB.BAIT_SOLE_MAX_RUN_UNITS = 20

-- The in-game SHELL kill switch, here so it is readable on a build where the shell
-- failed to load. False severs the window, the auction-house dock and the minimap
-- launcher; it grants nothing (the slash commands and `/bbb tasks` stand, and
-- `_G.BBB_ToggleWindow` answers false). Read at call time through UI.ShellEnabled().
BBB.UI_SHELL_ENABLED = true

-- Which auction house this realm runs: the SOLE generation discriminator, published
-- here so every TOC and every early file can reach it. Never a flavor table: the
-- legacy globals stay exported on clients running the modern house.
--   1. Scanner.lua's AUCTION_HOUSE_SCRIPT_DEPRECATED latch, where set: modern. Reads
--      the latch only and declines when it is unset.
--   2. IsUsingLegacyAuctionClient, Blizzard's own discriminator.
--   3. Feature detection: exactly one of C_AuctionHouse / QueryAuctionItems is an
--      answer; both or neither is `unknown`, which disarms every auction-house
--      adapter visibly rather than guessing.
-- A raising discriminator reads `unknown` here (a post at the wrong namespace costs
-- money) but `legacy` in Scanner.lua's crawl predicate (a wrong crawl costs a visit).
function BBB:AuctionGeneration()
    if type(self.AuctionScriptDeprecated) == "function" then
        local ok, latched = pcall(self.AuctionScriptDeprecated, self)
        if ok and latched then return "modern" end
    end
    local probe = _G.IsUsingLegacyAuctionClient
    if type(probe) == "function" then
        local ok, isLegacy = pcall(probe)
        if ok then return isLegacy and "legacy" or "modern" end
    end
    local hasModern = _G.C_AuctionHouse ~= nil
    local hasLegacy = _G.QueryAuctionItems ~= nil
    if hasModern and not hasLegacy then return "modern" end
    if hasLegacy and not hasModern then return "legacy" end
    return "unknown"
end

-- On-disk shape version of the envelopes this addon writes into SavedVariables
-- (exports, characters, bmah), stamped as a NAMED field `svSchema` so an older helper
-- ignores it. The desktop reads tuples with an exact-length parser and skips an
-- envelope stamped above its MAX_SUPPORTED_SV_SCHEMA (savedvars.rs): bump only when an
-- older desktop build cannot read the shape. 2 is the flat `auctionsFlat` scan row
-- container. `db.global.svSchema` (Core:StampSchema) is a DB-root stamp; only the
-- first-login note reads it, for whether it was there at load.
-- SCAN_SV_SCHEMA_PACKED is the scan envelope's packed shape (`auctionsPacked`,
-- Scanner.lua), written only when BBB:HelperMaxSvSchema() says the helper reads it;
-- character and BMAH envelopes stay at SV_SCHEMA.
-- SCAN_SV_SCHEMA_VARIANTS is the packed envelope whose rows may carry a sixth cell, the
-- listing's variant id (WoW Forever), stamped only on an envelope that carries one and
-- only when BBB:HelperMaxSvSchema() says the helper reads it.
-- SCAN_SV_SCHEMA_LARGE is the same packed shape stamped on every scan envelope of more than
-- SCAN_WHOLE_READ_ROWS rows, the most every desktop app reads whole: an older one cuts a
-- larger file at that many rows in file order, and skips this stamp whole instead. An export
-- grows past those rows only while BBB:HelperMaxSvSchema() reads the stamp (ScanStore.lua).
BBB.SV_SCHEMA = 2
BBB.SCAN_SV_SCHEMA_PACKED = 3
BBB.SCAN_SV_SCHEMA_VARIANTS = 4
BBB.SCAN_SV_SCHEMA_LARGE = 5
BBB.SCAN_WHOLE_READ_ROWS = 200000

-- The modern tooltip data API is the modern engine's (Retail and WoW Forever).
-- Classic clients from TBC up publish TooltipDataProcessor, but no Classic tooltip
-- carries TooltipDataHandlerMixin, so a post-call registered there is never
-- dispatched; GameTooltip.ProcessInfo is the real discriminator. Every member
-- Tooltip.lua dereferences is checked too, because a namespace without its member
-- registers nothing silently (`~= nil`: Enum.TooltipDataType.Item is 0). Each level
-- is type-checked: this runs at file scope, where a raise stops Constants.lua.
local function modernTooltipClient()
    local tooltip = _G.GameTooltip
    if type(tooltip) ~= "table" or type(tooltip.ProcessInfo) ~= "function" then
        return false
    end
    if _G.C_TooltipInfo == nil then return false end
    local processor = _G.TooltipDataProcessor
    if type(processor) ~= "table" or processor.AddTooltipPostCall == nil then
        return false
    end
    local util = _G.TooltipUtil
    if type(util) ~= "table" or util.GetDisplayedItem == nil then return false end
    local enum = _G.Enum
    local dataType = type(enum) == "table" and enum.TooltipDataType or nil
    return type(dataType) == "table" and dataType.Item ~= nil
end

BBB.HAS_MODERN_TOOLTIP = modernTooltipClient()

-- Protocol game-version enum (mirror packages/protocol GameVersion), by interface
-- major. Retail collapses every mainline patch to "retail".
local MAJOR_TO_VERSION = {
    [1] = "classic-era",
    [2] = "tbc",
    [3] = "wrath",
    [4] = "cata",
    [5] = "mists",
}

-- Major 1 is two products: 1.13-1.15 Classic Era (Hardcore and Season of Discovery
-- are told apart by a region prefix) and 1.60+ WoW Forever, its own economy. A
-- half-open band, so a 1.16-1.59 reading belongs to neither.
local FOREVER_INTERFACE_MIN = 16000
local FOREVER_INTERFACE_MAX = 20000

local function versionForInterface(iface)
    if iface >= FOREVER_INTERFACE_MIN and iface < FOREVER_INTERFACE_MAX then
        return "forever"
    end
    local major = math.floor(iface / 10000)
    if major >= 10 then return "retail" end
    return MAJOR_TO_VERSION[major]
end

function BBB:GetGameVersion()
    -- The reading first: Forever may answer MAINLINE, and a project-id shortcut would
    -- key it `retail`. Live behind currentInterface's memo, never the load capture.
    local iface = currentInterface()
    if iface then
        local v = versionForInterface(iface)
        if v then return v end
    end
    if BBB.IS_RETAIL then return "retail" end
    -- Unknown Classic client: fall back to era (the lowest-risk Classic key).
    return "classic-era"
end

-- The interface number GetGameVersion could not place (a major with no
-- MAJOR_TO_VERSION row on a non-Retail client), or nil. The slug still falls back to
-- classic-era there; this lets a diagnostic say so instead of looking like an
-- ordinary Era client. A 10+ major under a Classic project id is reported too: only a
-- hooked or garbage GetBuildInfo produces it. Forever needs no row of its own because
-- it shares major 1. The retail flag is read off the receiver so a scoped copy of the
-- addon table can redirect it.
function BBB:UnmappedInterface()
    if self.IS_RETAIL then return nil end
    local iface = currentInterface()
    if not iface then return nil end
    local major = math.floor(iface / 10000)
    if MAJOR_TO_VERSION[major] then return nil end
    return iface
end

-- The game version as the identity surfaces spell it (`/bbb status`, the auction
-- panel, `/bbb probe`'s header): the slug, qualified with the raw interface only where
-- nothing could place it. `plain` is the probe's: its output is diffed across runs and
-- locales, so it gets the wire slug and the shipped English. Players read the other
-- two, so they get the locale table and `forever` shown as "WoW Forever". The wording
-- is spelled twice on purpose: the locale scanner reads the literal at each
-- FormatLabel call, and test_constants pins the two equal.
local function displayVersion(slug, plain)
    if plain or slug ~= "forever" then return slug end
    return BBB.LocaleLabel("GAME_VERSION_FOREVER", "WoW Forever")
end

function BBB:GameVersionToken(plain)
    local slug = displayVersion(self:GetGameVersion(), plain)
    local iface = self:UnmappedInterface()
    if not iface then return slug end
    if plain then return ("%s (interface %s)"):format(slug, iface) end
    return BBB.FormatLabel("GAME_VERSION_UNMAPPED", "%s (interface %s)", slug, iface)
end

-- ── Region / realm / faction keying ─────────────────────────────────────────
-- region: uppercase code, optionally prefixed for special modes (HC-/SoD-).
-- realm (Classic): "<Realm>-<Faction>" because Classic AHs are faction-split.
-- Live clients, Retail and Classic, answer the base ids 1..5; the 41-45 and 81-85
-- rows Blizzard's Cfg_Regions also labels US/KR/EU/TW/CN are forward insurance.
-- PTR/test, arena, MDI and unlabelled ids stay UNMAPPED on purpose: region is the only
-- discriminator an upload carries, so mapping one would land a test economy in the
-- live append-only market table. Mapping one needs an ingest-side quarantine key first.
local REGION_BY_ID = {
    [1] = "US", [2] = "KR", [3] = "EU", [4] = "TW", [5] = "CN",
    [41] = "US", [42] = "KR", [43] = "EU", [44] = "TW", [45] = "CN",
    [81] = "US", [82] = "KR", [83] = "EU", [84] = "TW", [85] = "CN",
}

-- WoW Forever's beta is the one exception: its rows live in a pool no other client
-- writes, and before launch the beta population is the whole population. Observed, not
-- inferred: the beta client answers GetCurrentRegion() = 90 with an empty region name
-- on the US test portal, and its one megaserver house keys to US. 91-95 stay out of it
-- (92-95: FOREVER_FAMILY_REGION_BY_ID); a second row needs a second observation
-- (test_constants pins the count).
local FOREVER_TEST_REGION_BY_ID = { [90] = "US" }

-- WoW Forever's own region family in Blizzard's Cfg_Regions, by Blizzard's labels (decision
-- 114). 91, labelled US, is left out: which clients answer it is unread.
local FOREVER_FAMILY_REGION_BY_ID = { [92] = "KR", [93] = "EU", [94] = "TW", [95] = "CN" }

-- Blizzard's "WoW Forever PTR" region.
local FOREVER_PTR_REGION_ID = 70

-- The realm ladder (Identity.lua), installed by the one manifest that lists that file,
-- Retail's and WoW Forever's; nil on every other client, which keeps the rules below.
local identityLadder

-- Defined below: the region of the shipped realm row the player's GUID names, and the
-- public-test check.
local foreverRowRegion, isPublicTestClient

-- A ladder that raises answers nothing: every realm read fails closed rather than out.
local function ladderAnswer(read, self, ...)
    local ok, answer = pcall(identityLadder[read], self, ...)
    if ok then return answer end
    return nil
end

-- The carve-out ends at the Forever launch (2026-11-04T23:00:00Z): after it a beta or
-- PTR client is a copy beside a live population whose scans are the canonical feed.
-- Both halves (the public-test exemption and the region-90 row) close together, and an
-- unreadable clock is outside the window.
local FOREVER_BETA_UPLOAD_UNTIL = 1793833200

local function foreverBetaWindowOpen()
    local now = BBB:ServerNow()
    return type(now) == "number" and now < FOREVER_BETA_UPLOAD_UNTIL
end

-- The region the helper read from this install's `.build.info` (`APP_INFO.clientRegion`,
-- Bridge's HelperClientRegion), consulted on Forever only after the client's own id
-- mapped nothing, since an unmapped id closes every Forever lane. Install metadata, not
-- authorization; a post-launch public-test client is refused before it. Resolved at
-- call time because Bridge.lua loads later.
local function helperClientRegion()
    local f = BBB.HelperClientRegion
    if type(f) ~= "function" then return nil end
    local ok, region = pcall(f, BBB)
    if ok and (region == "US" or region == "EU") then return region end
    return nil
end

-- Whether the desktop app's collection policy is loaded: anything but a plain true from
-- Bridge.lua's CollectionPolicyAbsent counts as loaded.
local function policyLoaded()
    local f = BBB.CollectionPolicyAbsent
    if type(f) ~= "function" then return true end
    local ok, absent = pcall(f, BBB)
    return not (ok and absent == true)
end

-- WoW Forever's region where the client's own id mapped nothing (docs/addon-design.md
-- decision 114), and what keyed it (BBB:RegionVia). The desktop app's install region; else
-- nothing while a collection policy is loaded. Only an install with neither, which no lane
-- can upload from, reads further, and not while the ladder's build is unread, on a
-- public-test client (`ptr`, the caller's one reading) or under id 70: the region of the
-- shipped row naming its GUID's realm, else a 92, 94 or 95 id (93 only vetoes), and nothing
-- where the id contradicts the row.
local function foreverRegionAfterId(id, ptr)
    local a = helperClientRegion()
    if a then return a, "app" end
    if policyLoaded() then return nil, "none" end
    if identityLadder and BBB.INTERFACE == nil then return nil, "none" end
    if ptr or id == FOREVER_PTR_REGION_ID then return nil, "none" end
    local g, f = foreverRowRegion(), FOREVER_FAMILY_REGION_BY_ID[id]
    if g and f and f ~= g then return nil, "conflict" end
    if g then return g, "realm" end
    if f and f ~= "EU" then return f, "family" end
    return nil, "none"
end

-- Whether a WoW Forever ruleset reading the client cannot give closes every lane.
-- Off until the Hardcore release: an absent C_GameRules or IsHardcoreActive, a raise and
-- a non-boolean answer all read as a normal ruleset, so no live Forever lane closes on
-- an imperfect reading; a positive `true` still keys `HC-`. Turn it on for the Hardcore
-- release, once a live client has shown a clean boolean (`/bbb probe`'s `hardcore`
-- cell). Read at call time.
BBB.FOREVER_RULESET_FAIL_CLOSED = false

-- WoW Forever's ruleset reading: "HC-" on Hardcore, "" on a normal ruleset, and under
-- the strict rule nil when the client cannot say (namespace or member absent, a raise, a
-- non-boolean answer). On Forever a missed prefix is the dangerous direction: its scans
-- are the canonical feed, so a Hardcore character keyed as normal would write into the
-- normal market. The member read is pcall'd with the call, because a hostile `__index`
-- raises on the read alone.
local function readHardcoreActive(rules)
    return rules.IsHardcoreActive
end

local function readForeverRuleset()
    local rules = _G.C_GameRules
    if type(rules) ~= "table" then return nil end
    local read, f = pcall(readHardcoreActive, rules)
    if not read or type(f) ~= "function" then return nil end
    local ok, active = pcall(f)
    if not ok then return nil end
    active = BBB.PlainValue(active)
    if active == true then return "HC-" end
    if active == false then return "" end
    return nil
end

-- Whether a reading this session came back unreadable and none has answered since.
local rulesetUnreadableSeen = false

-- With the strict rule off an unreadable reading is "" and nothing else runs. Under it,
-- the unreadable-to-readable edge calls BBB.OnRulesetReadable (Core.lua re-runs the
-- one-shot login steps that refused); the flag is cleared before the call so the
-- repair's own reads cannot announce the edge again.
local function foreverRulesetPrefix()
    local prefix = readForeverRuleset()
    if prefix == nil then
        if not BBB.FOREVER_RULESET_FAIL_CLOSED then return "" end
        rulesetUnreadableSeen = true
    elseif rulesetUnreadableSeen then
        rulesetUnreadableSeen = false
        local readable = BBB.OnRulesetReadable
        if type(readable) == "function" then pcall(readable, BBB) end
    end
    return prefix
end

-- Special-mode prefix. Hardcore and Season of Discovery run on the Vanilla client with
-- their own economies, so they key distinct regions. An absent API yields the base
-- region: on Era a missed prefix closes the upload lanes rather than redirecting one
-- (Era's only upload lanes need an explicit `SoD-`) and keeps the sweep in the plain
-- key's local store (LocalSweepOnlyMarket); failing closed on a missing API would shut the
-- live TBC and MoP lanes for nothing. Forever takes foreverRulesetPrefix's reading; no
-- Forever Hardcore market exists, so every lane refuses `HC-` there (IsForeverHardcore).
local function specialModePrefix()
    if not BBB.IS_CLASSIC then return "" end
    if BBB:GetGameVersion() == "forever" then return foreverRulesetPrefix() end
    -- Hardcore: C_GameRules.IsHardcoreActive() on modern Classic clients.
    -- Type before index: a truthy non-table would raise on the member read.
    local cgr = _G.C_GameRules
    if type(cgr) == "table" and type(cgr.IsHardcoreActive) == "function" then
        local ok, active = pcall(cgr.IsHardcoreActive)
        if ok and BBB.PlainValue(active) then return "HC-" end
    end
    -- Season of Discovery: an active C_Seasons season equal to
    -- Enum.SeasonID.SeasonOfDiscovery; `sod ~= nil` keeps a renamed member from silently
    -- classifying every SoD realm as Era. Gated on a classic-era READING
    -- (currentInterface(), not the fallback): TBC and MoP publish the same API, and a
    -- `SoD-` key over a TBC sweep maps to `sod-classic` and puts TBC rows in the SoD
    -- pool. A silent SoD client loses the prefix, which closes its upload lane and keeps
    -- its sweep in the plain key's local store. Types are checked at every depth:
    -- GetRegionKey feeds `/bbb status` and RecordRealm.
    local cs = _G.C_Seasons
    local enum = _G.Enum
    local seasonId = type(enum) == "table" and enum.SeasonID or nil
    if BBB:GetGameVersion() == "classic-era" and currentInterface()
        and type(cs) == "table" and type(cs.GetActiveSeason) == "function"
        and type(seasonId) == "table" then
        local sod = seasonId.SeasonOfDiscovery
        local ok, season = pcall(cs.GetActiveSeason)
        season = ok and BBB.PlainValue(season) or nil
        if sod ~= nil and season ~= nil and season == sod then
            return "SoD-"
        end
    end
    return ""
end

function BBB:GetRegionKey()
    -- pcall'd: this key starts the `/bbb status` line and RecordRealm, so a raise would
    -- cost both. The US display fallback stays for an unresolvable id; upload identity
    -- stays fail-closed in GetUploadRegionKey.
    local f = _G.GetCurrentRegion
    local ok, id = false, nil
    if type(f) == "function" then ok, id = pcall(f) end
    id = ok and BBB.PlainValue(id) or nil
    local code = id and REGION_BY_ID[id] or nil
    -- On Forever an unmapped id resolves as GetUploadRegionKey resolves it: this is the
    -- price-bucket half of GetDataKey, and another spelling would look every delivered
    -- chunk up under the wrong region.
    if not code and (ok or identityLadder) and BBB:GetGameVersion() == "forever" then
        if foreverBetaWindowOpen() then code = FOREVER_TEST_REGION_BY_ID[id] end
        if not code then
            -- A row's or a family id's answer only where the upload key would take it, so
            -- the two agree under FOREVER_RULESET_FAIL_CLOSED.
            local found, via = foreverRegionAfterId(id, isPublicTestClient())
            if via == "app" or (found and specialModePrefix() ~= nil) then code = found end
        end
    end
    -- Under FOREVER_RULESET_FAIL_CLOSED an unreadable Forever ruleset keeps the base
    -- spelling here; the upload accessor refuses it.
    return (specialModePrefix() or "") .. (code or "US")
end

-- Upload authorization never inherits GetRegionKey's US fallback: a missing, raising or
-- unknown region API disables every collection lane.
-- A public-test client cannot be told from live by region id, and the helper installs
-- into `_ptr_`/`_beta_` directories under live slugs, so PTR captures would upload as
-- live market data; IsPublicTestClient (the OnlyBetaAndPTR directive) refuses them. It
-- fails OPEN (absent API => live): a missing build API is not an identity ambiguity.
function isPublicTestClient()
    local f = _G.IsPublicTestClient
    if type(f) ~= "function" then return false end
    local ok, isPtr = pcall(f)
    return ok and BBB.PlainValue(isPtr) == true
end

-- Exposed so /bbb status can name this refusal apart from an unresolved region.
function BBB:IsPublicTestClient()
    return isPublicTestClient()
end

-- The upload region and what keyed it: "id", "app", "realm" or "family"; "conflict" where
-- WoW Forever's own id contradicted the realm's row; "none" otherwise.
local function resolveUploadRegion()
    -- Refused here, the one identity boundary every upload-bound record crosses; the
    -- display accessor GetRegionKey still renders a key on a PTR client. WoW Forever's
    -- beta is exempt until launch (FOREVER_BETA_UPLOAD_UNTIL): it has no live realm to
    -- be confused with. Every other client, the Classic Era PTR included, is refused.
    local foreverBeta = BBB:GetGameVersion() == "forever" and foreverBetaWindowOpen()
    local ptr = isPublicTestClient()
    if ptr and not foreverBeta then return nil, "none" end
    -- Under the ladder an unread build keys no upload: a WoW Forever client may answer
    -- MAINLINE, and until its build reads it would upload as Retail.
    if identityLadder and BBB.INTERFACE == nil then return nil, "none" end
    local f, ok, id = _G.GetCurrentRegion, false, nil
    if type(f) == "function" then ok, id = pcall(f) end
    -- An absent or raising call answers nothing; under the ladder WoW Forever still
    -- takes foreverRegionAfterId's answer below, as it does for an unmapped id.
    if not ok and not (identityLadder and BBB:GetGameVersion() == "forever") then
        return nil, "none"
    end
    id = ok and BBB.PlainValue(id) or nil
    local code, via = id and REGION_BY_ID[id] or nil, "id"
    -- The Forever beta's own id, only after the base map declined and only inside the
    -- pre-launch window; the same id on any other client stays unmapped.
    if not code and foreverBeta then
        code = FOREVER_TEST_REGION_BY_ID[id]
    end
    if not code and BBB:GetGameVersion() == "forever" then
        code, via = foreverRegionAfterId(id, ptr)
    end
    if not code then return nil, via == "conflict" and via or "none" end
    -- nil only under FOREVER_RULESET_FAIL_CLOSED: an unreadable ruleset is an
    -- unresolved identity.
    local prefix = specialModePrefix()
    if prefix == nil then return nil, "none" end
    return prefix .. code, via
end

local function uploadRegionKey()
    return (resolveUploadRegion())
end

-- Fail-closed region identity for every collection payload: the exact region value
-- that authorized the capture.
function BBB:GetUploadRegionKey()
    return uploadRegionKey()
end

-- What keys the upload region as it resolves now, for /bbb probe: "id", "app", "realm",
-- "family", "conflict" or "none".
function BBB:RegionVia()
    local _, via = resolveUploadRegion()
    return via
end

-- Read a client global whose absence, wrong type and raise must all mean "cannot
-- answer": type-check, then pcall. `_G.X and X()` probes truthiness only, and a truthy
-- non-function another addon left there raised out of whichever surface asked. This
-- tuple form answers `false` and nothing after it when the client cannot answer. A
-- callable table is refused on purpose: that is how an addon hooks a global, and a hook
-- this addon cannot vet is not the client answering.
local function clientCallAll(f, ...)
    if type(f) ~= "function" then return false end
    return pcall(f, ...)
end

-- The first return, or nil. Truncates on purpose: `tonumber(UnitLevel(...))` would put
-- a second return in tonumber's base slot, and 5.1-family VMs coerce rather than raise
-- (`tonumber(60, 8)` is 48), a silent wrong level. Both forms are published as dot
-- functions for the other files' client reads.
local function clientCall(f, ...)
    local ok, first = clientCallAll(f, ...)
    if not ok then return nil end
    return first
end

BBB.ClientCall = clientCall
BBB.ClientCallAll = clientCallAll

--- The client's build as a whole number, or nil where it names none: what a refusal the client gave
--- is kept for, since the next build may answer otherwise.
function BBB.ClientBuild()
    local ok, _, build = clientCallAll(rawget(_G, "GetBuildInfo"))
    build = ok and tonumber((BBB.PlainValue(build))) or nil
    if build ~= nil and build >= 1 and build < 2 ^ 31 and build == math.floor(build) then return build end
    return nil
end

-- The player's name, normalized across the two Forever shapes: FrameXML reads
-- `name, surname = UnitName(unit)` and joins them, while a live beta SavedVariables
-- file shows slot one may already hold the joined name. On every other client slot two
-- is the realm and never enters the name.
local function foreverNameSeparator()
    local constants = rawget(_G, "Constants")
    local separators = type(constants) == "table"
        and rawget(constants, "CharacterNameSeparatorConsts") or nil
    local separator = type(separators) == "table"
        and rawget(separators, "CHARACTERNAME_SURNAME_SEPARATOR") or nil
    if type(separator) ~= "string" or separator == "" then return " " end
    return separator
end

local function readPlayerName(self)
    local ok, first, answered = clientCallAll(rawget(_G, "UnitName"), "player")
    if not ok then return nil end
    local surname
    first, surname = BBB.PlainValue(first), BBB.PlainValue(answered)
    if type(first) ~= "string" or first == "" then return nil end

    local version = clientCall(self.GetGameVersion, self)
    -- A surname the client hands as a secret is a name this session cannot read, not a
    -- missing one: the first name alone would be another character's record.
    if identityLadder and version == "forever" and answered ~= nil and surname == nil then
        return nil
    end
    if version ~= "forever" or type(surname) ~= "string" or surname == "" then
        -- Under the ladder a WoW Forever first name with no surname names no character
        -- where this file's witness or the roster knows a character of that first name with
        -- one: full names are unique in a region, first names are not.
        local separator = version == "forever" and identityLadder and foreverNameSeparator()
        if separator and not first:find(separator, 1, true)
            and ladderAnswer("surnameKnown", self, first, separator) == true then
            return nil
        end
        return first
    end

    local separator = foreverNameSeparator()
    local suffix = separator .. surname
    if #first >= #suffix and first:sub(-#suffix) == suffix then
        return first
    end

    local nameUtil = rawget(_G, "NameUtil")
    local formatter = type(nameUtil) == "table"
        and rawget(nameUtil, "GetFullNameWithoutRealm") or nil
    local joined = BBB.PlainValue(clientCall(formatter, first, surname))
    if type(joined) == "string" and joined ~= "" then return joined end
    return first .. separator .. surname
end

-- Under the ladder a character name must be one: at most 64 bytes, no control byte, not
-- digits, punctuation or spaces alone, and not the word the client gives a unit it cannot
-- name. Anything else is an unreadable name, which keys no record and rewrites no witness.
local CHARACTER_NAME_MAX_BYTES = 64

local function characterNamed(name)
    if #name > CHARACTER_NAME_MAX_BYTES or name:find("%c") or name:find("^[%d%p%s]+$") then
        return false
    end
    local unknown = rawget(_G, "UNKNOWNOBJECT")
    return name ~= "Unknown" and not (type(unknown) == "string" and name == unknown)
end

function BBB:GetPlayerName()
    local name = readPlayerName(self)
    if name and identityLadder and not characterNamed(name) then return nil end
    return name
end

-- What /bbb perf reads of the timers armed below: the due times of those not yet due,
-- pruned on every arm and read so the list holds only those, and the arms since load.
-- Due times rather than a wrapped callback, so a timer's own closure fires unchanged.
local timerSeam = { due = {}, armed = 0 }

local function clientNow()
    local now = BBB.PlainValue(clientCall(rawget(_G, "GetTime")))
    if type(now) == "number" and now == now then return now end
    return nil
end

local function pruneDue(now)
    local due, kept = timerSeam.due, 0
    local n = #due
    for i = 1, n do
        if due[i] >= now then
            kept = kept + 1
            due[kept] = due[i]
        end
    end
    for i = n, kept + 1, -1 do due[i] = nil end
    return kept
end

-- Arm `fn` `delay` seconds from now through C_Timer.After, and answer whether the
-- client took it: a caller that set a latch before arming must be able to unwind it.
-- C_Timer is an ordinary global (another addon or AppData.lua can replace it), so the
-- namespace is rawget'd and type-checked and the member read is pcall'd: a proxying
-- `__index` there is a working client, and a raise must not reach the event handler.
local function clientAfter(delay, fn)
    if type(fn) ~= "function" then return false end
    local n = tonumber(delay)
    -- NaN passes every comparison and +inf never fires; a numeric string is coerced
    -- as C_Timer.After would coerce it.
    if n == nil or n ~= n or n < 0 or n == math.huge then return false end
    local timer = rawget(_G, "C_Timer")
    if type(timer) ~= "table" then return false end
    local read, after = pcall(function() return timer.After end)
    if not read or type(after) ~= "function" then return false end
    -- Parenthesised: one return, pcall's boolean.
    local armed = (pcall(after, n, fn))
    if armed then
        timerSeam.armed = timerSeam.armed + 1
        local now = clientNow()
        if now then
            local due = timerSeam.due
            due[pruneDue(now) + 1] = now + n
        end
    end
    return armed
end

BBB.ClientAfter = clientAfter

--- How many timers armed through BBB.ClientAfter are not yet due, and how many it has
--- armed since load. The few C_Timer.After sites that arm directly are not counted.
function BBB.ClientAfterCounts()
    local now = clientNow()
    local waiting = now and pruneDue(now) or #timerSeam.due
    return waiting, timerSeam.armed
end

-- ── Files on disk newer than the manifest the client read ───────────────────
-- A /reload re-reads the TOC, so the compiled release and the manifest's `## Version:`
-- agree after one; they differ only where a client kept an older manifest, which
-- `/bbb status` states as a fact, never as an instruction. No reading (a raw checkout, no
-- metadata API) is no mismatch.
local filesNewer = type(manifestVersion) == "string" and manifestVersion ~= ""
    and manifestVersion ~= BBB.PACKAGE_VERSION and BBB.PACKAGE_VERSION or nil

-- The compiled version where it differs from the manifest's, or nil.
function BBB.FilesNewerThanManifest()
    return filesNewer
end

-- The `## Version:` the client read at this session's load, or nil where it has no reading.
function BBB.LoadedManifestVersion()
    if type(manifestVersion) == "string" and manifestVersion ~= "" then return manifestVersion end
    return nil
end

-- The faction as evidence: what UnitFactionGroup said, or nil (the upload half of the
-- display/upload pair the other identity axes have). "Neutral" is a real faction where
-- Pandaren exist, so a fallback here would upload as fact; Collectors.lua omits the
-- field on nil instead.
function BBB:GetUploadFaction()
    local faction = BBB.PlainValue(clientCall(_G.UnitFactionGroup, "player"))
    -- Under the ladder only a faction is one: Alliance or Horde, and Neutral on Retail
    -- alone, where a Pandaren is neutral until it picks a side.
    if identityLadder then
        if faction == "Alliance" or faction == "Horde" then return faction end
        if faction == "Neutral" and clientCall(self.GetGameVersion, self) == "retail" then
            return faction
        end
        return nil
    end
    if type(faction) == "string" then return faction end
    -- A number concatenates into a key as it always did; any other type would raise there.
    if type(faction) == "number" and not identityLadder then return faction end
    return nil
end

-- The faction as a key component. "Neutral" covers both a neutral Pandaren and an
-- unreadable faction: neither has a pool, and every consumer that must not act on the
-- ambiguity refuses anything but Alliance or Horde.
function BBB:GetFactionKey()
    return self:GetUploadFaction() or "Neutral"
end

-- Only nil and false are falsy in Lua, so an `or` chain cannot fall through an
-- empty string — and the realm APIs answer "" as readily as nil before the login
-- sequence settles. Every arm is checked for content, not just presence.
local function nonEmptyString(v)
    if type(v) == "string" and v ~= "" then return v end
    return nil
end

-- Blizzard's normalized realm name: the display name without spaces, `-` or `.`.
-- Apostrophes are KEPT ("Twilight'sHammer"); stripping them mints a spelling the
-- client never produces. Emptiness is tested after the strip.
local function normalizedRealmFrom(v)
    if type(v) ~= "string" then return nil end
    return nonEmptyString((v:gsub("[%s%-%.]", "")))
end

-- WoW Forever's realms by the realm id a player's GUID carries ("Player-<id>-<hex>"), per
-- region, each spelled as the client spelled it while it still did. A client build can
-- stop naming its realm for a whole session (GetRealmName and GetNormalizedRealmName
-- answer nothing, GetRealmID answers 0) while the GUID keeps the id: without these rows
-- such a client keys every lookup and every record under no realm at all. The ids are
-- the game's own realm ids, one id space across the regions.
local FOREVER_REALM_BY_GUID_ID = {
    US = {
        [6794] = "CAMWOW US1 Realm 1 PvE",
        [6796] = "CAMWOW US2 Realm 1 PvE",
        [6797] = "CAMWOW AU1 Realm 1 PvE",
        [6798] = "CAMWOW US1 Realm 2 PvP",
        [6800] = "CAMWOW US2 Realm 2 PvP",
        [6801] = "CAMWOW AU1 Realm 2 PvP",
        [6921] = "CAMWOW US1 Realm 3 PvE",
        [6922] = "CAMWOW US1 Realm 4 PvP",
        [6923] = "CAMWOW US1 Realm 5 PvE",
        [6924] = "CAMWOW US1 Realm 6 PvP",
        [6925] = "CAMWOW US1 Realm 7 PvE",
        [6926] = "CAMWOW US1 Realm 8 PvP",
        [6927] = "CAMWOW US1 Realm 9 RP PvP",
        [6928] = "CAMWOW US1 Realm 10 RP",
        [6929] = "CAMWOW US2 Realm 3 PvE",
        [6930] = "CAMWOW US2 Realm 4 PvP",
        [6931] = "CAMWOW US2 Realm 5 PvE",
        [6932] = "CAMWOW US2 Realm 6 PvP",
        [6933] = "CAMWOW US2 Realm 7 PvE",
        [6934] = "CAMWOW US2 Realm 8 PvP",
        [6935] = "CAMWOW US2 Realm 9 RP PvP",
        [6936] = "CAMWOW US2 Realm 10 RP PvP",
        [7055] = "CAMWOW US2 Realm 11 RP",
        [7056] = "CAMWOW AU1 Realm 3 RP",
        [7057] = "CAMWOW AU1 Realm 4 RP PvP",
    },
    EU = {
        [6841] = "CAMWOW EU4 Realm 1 PvE",
        [6842] = "CAMWOW EU4 Realm 2 PvP",
        [6855] = "CAMWOW EU5 Realm 1 PvE",
        [6856] = "CAMWOW EU5 Realm 2 PvP",
        [6937] = "CAMWOW EU4 Realm 3 PvE",
        [6938] = "CAMWOW EU4 Realm 4 PvP",
        [6939] = "CAMWOW EU4 Realm 5 PvE",
        [6940] = "CAMWOW EU4 Realm 6 PvP",
        [6941] = "CAMWOW EU4 Realm 7 PvE",
        [6942] = "CAMWOW EU4 Realm 8 PvP",
        [6943] = "CAMWOW EU4 Realm 9 RP PvP",
        [6944] = "CAMWOW EU4 Realm 10 RP",
        [6945] = "CAMWOW EU5 Realm 3 PvE",
        [6946] = "CAMWOW EU5 Realm 4 PvP",
        [6947] = "CAMWOW EU5 Realm 5 PvE",
        [6948] = "CAMWOW EU5 Realm 6 PvP",
        [6949] = "CAMWOW EU5 Realm 7 PvE",
        [6950] = "CAMWOW EU5 Realm 8 PvP",
        [6951] = "CAMWOW EU5 Realm 9 RP PvP",
        [6952] = "CAMWOW EU5 Realm 10 RP",
    },
    TW = {
        [6871] = "CAMWOW TW4 Realm 1 PvE",
        [6872] = "CAMWOW TW4 Realm 2 PvP",
    },
}

-- The realm id in the player's GUID, for foreverRegionAfterId. The id is held while the
-- client hides the GUID (one Lua session is one character): a readable player GUID replaces
-- it, an unrowed one too, and anything else (nil, "", a non-string, a secret, no player GUID,
-- an id of 2^53 or more) keeps it. A GUID string read last time is not matched again.
local heldRealmId, lastGuid

-- The realm id a GUID string names, or nil where it is no player GUID or no id below 2^53.
local function guidRealmId(guid)
    local digits = guid:match("^Player%-([1-9]%d*)%-%x+$")
    local id = digits and tonumber(digits)
    if id and id < 2 ^ 53 then return id end
    return nil
end

local function realmIdNow()
    local guid = BBB.PlainValue(clientCall(_G.UnitGUID, "player"))
    if type(guid) == "string" and guid ~= lastGuid then
        heldRealmId = guidRealmId(guid) or heldRealmId
        lastGuid = guid
    end
    return heldRealmId
end

-- The region whose shipped row names the held realm id, or nil (test_forever_region holds
-- every id to one region).
function foreverRowRegion()
    local id = realmIdNow()
    if id == nil then return nil end
    for region, rows in pairs(FOREVER_REALM_BY_GUID_ID) do
        if rows[id] ~= nil then return region end
    end
    return nil
end

-- The realm id the player's GUID names now, else the one foreverRegionAfterId holds, for
-- /bbb probe: parsed apart from the hold, which it never moves. Nil off WoW Forever, where
-- nothing is read.
function BBB:RegionRealmId()
    if self:GetGameVersion() ~= "forever" then return nil end
    local guid = BBB.PlainValue(clientCall(_G.UnitGUID, "player"))
    return type(guid) == "string" and guidRealmId(guid) or heldRealmId
end

-- The realm a WoW Forever client's own GUID names, as the client spelled it, or nil: on
-- every other client, for an id with no row, and where the row's region is not this
-- client's upload region. Held beside the GUID it was read from, since the data key is
-- asked for on every price read, and answered from that hold while the client hides the
-- GUID: one Lua session is one character. Only a name is held, never a miss, so a GUID
-- or a region that reads late still resolves.
local guidSeen, guidRealm
local function foreverRealmByGuid(self)
    if self:GetGameVersion() ~= "forever" then return nil end
    local guid = BBB.PlainValue(clientCall(_G.UnitGUID, "player"))
    if type(guid) ~= "string" or guid == guidSeen then return guidRealm end
    local id = tonumber(guid:match("^Player%-(%d+)%-"))
    if not id then return nil end
    for region, rows in pairs(FOREVER_REALM_BY_GUID_ID) do
        local name = rows[id]
        if name then
            local here = self:GetUploadRegionKey()
            if type(here) ~= "string" or here:match("%u%u$") ~= region then return nil end
            guidSeen, guidRealm = guid, name
            return name
        end
    end
    return nil
end

-- What a realm name must be to name a realm, in its normalized spelling, or nil: a plain
-- string of at most 64 bytes that, normalized and without punctuation, is not empty, not
-- digits only (a client has answered a realm id there) and not one of the words a client
-- answers for no realm.
local REALM_NAME_MAX_BYTES = 64
local NOT_REALM_NAMES = { unknownrealm = true, unknown = true, realm = true }

function BBB.PlausibleRealmName(v)
    v = BBB.PlainValue(v)
    if type(v) ~= "string" or #v > REALM_NAME_MAX_BYTES then return nil end
    -- Letters of any script, digits, spaces, apostrophes, hyphens, periods and parentheses:
    -- a control byte or a key delimiter ("/", "|", ":") names no realm.
    if v:find("[^%w '%-%.%(%)\128-\255]") then return nil end
    local name = normalizedRealmFrom(v)
    if not name then return nil end
    local bare = name:gsub("%p", "")
    if bare == "" or bare:find("^%d+$") or NOT_REALM_NAMES[bare:lower()] then return nil end
    return name
end

-- Identity.lua takes this at its own load and installs the ladder; no other manifest
-- lists that file, so there the accessors below keep their own rules.
BBB._identityShared = {
    rows = FOREVER_REALM_BY_GUID_ID,
    install = function(ladder) identityLadder = ladder end,
}

-- Fail-closed realm identity for every upload-bound record: nil means the client cannot
-- name its realm yet (the realm registry is append-only, so a placeholder would be
-- polled forever). Under the ladder, its upload realm. Elsewhere GetNormalizedRealmName
-- first; it is nil before PLAYER_LOGIN and between loading screens, so the fallback
-- NORMALIZES the display name rather than passing it through: a second spelling would
-- fork the character key. Last, on WoW Forever, the realm its GUID's id names
-- (foreverRealmByGuid), normalized the same way.
function BBB:GetUploadRealmName()
    if identityLadder then return ladderAnswer("upload", self) end
    return nonEmptyString(BBB.PlainValue(clientCall(_G.GetNormalizedRealmName)))
        or normalizedRealmFrom(BBB.PlainValue(clientCall(_G.GetRealmName)))
        or normalizedRealmFrom(foreverRealmByGuid(self))
end

-- The realm this character is known to be on, normalized, or nil: the upload realm, or
-- under the ladder also a realm it holds without keying uploads (a recalled witness, a
-- conflict's best reading). Local keys and price lookups only, never an upload.
function BBB:GetKnownRealmName()
    if identityLadder then return ladderAnswer("known", self) end
    return self:GetUploadRealmName()
end

-- Realm name without the faction suffix, normalized. DISPLAY and local lookup only: the
-- placeholder keeps /bbb status and the AppData bucket key renderable. Anything that
-- persists or uploads uses GetUploadRealmName and refuses the nil.
function BBB:GetRealmName()
    return self:GetKnownRealmName() or "UnknownRealm"
end

-- The realm as the client spells it, for a sentence, or nil. This addon's GetRealmName
-- answers the NORMALIZED spelling ("TwistingNether"); WoW's global the display one.
-- nil rather than a placeholder: whether to name a realm is the caller's identity
-- decision. `""` (answered before identity settles) is rejected. Type-checked and
-- pcall'd: Tooltip.lua calls it from OnTooltipSetItem after spending its once-per-
-- session latch, so a raise would cost the hover and the explanation.
function BBB:GetDisplayRealmName()
    if identityLadder then return ladderAnswer("display", self) end
    local name = BBB.PlainValue(clientCall(_G.GetRealmName))
    if type(name) == "string" and not name:match("^%s*$") then return name end
    return foreverRealmByGuid(self)
end

-- Which parts of this character's identity cannot key an upload, by name.
local IDENTITY_PARTS = {
    { part = "realm", accessor = "GetUploadRealmName" },
    { part = "region", accessor = "GetUploadRegionKey" },
    { part = "faction", accessor = "GetUploadFaction" },
    { part = "name", accessor = "GetPlayerName" },
}
-- A faction names one where it is Alliance or Horde, and Neutral where a Pandaren can be
-- neutral, Retail and Mists of Pandaria.
local NEUTRAL_FACTION_VERSIONS = { retail = true, mists = true }

local function factionNamed(self, value)
    if value == "Alliance" or value == "Horde" then return true end
    return value == "Neutral"
        and NEUTRAL_FACTION_VERSIONS[clientCall(self.GetGameVersion, self)] == true
end

--- How this session's identity stands, a fresh table each call:
---   realm       "first-hand", "recalled", "conflict" or "unresolved";
---   source      the reading the known realm came from: "client", "guid", "client+guid",
---               "witness" (the record) or "legacy" (the older stores), or nil where
---               nothing names one;
---   note        "moved", "mismatch", "uncorroborated" or "unnamed" where one applies;
---   confirmed   true where both origins have named the upload realm;
---   clientNamed true where the client's two name calls agreed in this session;
---   missing     which of "realm", "region", "faction" and "name" cannot key an upload.
--- Under the ladder it comes whole from Identity.lua, which holds it with a held miss;
--- `fresh` true resolves past that miss. Elsewhere the client's names are the only reading,
--- so a named realm is confirmed.
function BBB:IdentityState(fresh)
    local state
    if identityLadder then
        state = ladderAnswer("state", self, fresh == true)
    end
    if type(state) ~= "table" then
        local realm = clientCall(self.GetUploadRealmName, self)
        state = { realm = realm and "first-hand" or "unresolved",
            source = realm and "client" or nil, confirmed = realm ~= nil,
            clientNamed = realm ~= nil }
    end
    if type(state.missing) ~= "table" then
        local missing = {}
        for _, row in ipairs(IDENTITY_PARTS) do
            local value = clientCall(self[row.accessor], self)
            local named = type(value) == "string" and value ~= ""
            if row.part == "faction" then named = named and factionNamed(self, value) end
            if not named then missing[#missing + 1] = row.part end
        end
        state.missing = missing
    end
    return state
end

-- A clock answer fit to stamp a record with: positive and finite (`> 0` also rejects
-- NaN). Not held to integer-ness or 2^53: those are wire promises about a delivered
-- stamp (Bridge.lua windowIsOpen).
local function usableClock(v)
    if type(v) == "number" and v > 0 and v < math.huge then return v end
    return nil
end

-- Server epoch seconds, or nil when the client publishes no usable clock; callers omit
-- the field rather than store a 0, which the wire schema rejects. Normalized here, in
-- both arms, because `0` is truthy: a GetServerTime of 0 (no server clock yet, or a
-- dead RTC behind time()) slipped past every `if not now` guard and stamped records
-- with 0. Each global is type-checked and pcall'd, and a refused first arm falls
-- through to the second.
local function clockFrom(f)
    if type(f) ~= "function" then return nil end
    local ok, seconds = pcall(f)
    if not ok then return nil end
    return usableClock(BBB.PlainValue(seconds))
end

function BBB:ServerNow()
    return clockFrom(_G.GetServerTime) or clockFrom(_G.time)
end

-- Realm key used for both AppData lookup and scan export envelopes. Dispatches on
-- `self` so a scoped copy of the addon table can redirect it.
function BBB:GetRealmKey()
    local realm = self:GetRealmName()
    if self.IS_CLASSIC then
        return realm .. "-" .. self:GetFactionKey()
    end
    return realm
end

-- The MARKET key: `<Realm>-<Faction>` on every flavor, the identity the website scopes a
-- task by (economyScopeSet.ts builds realmFaction that way). GetRealmKey is the DATA key
-- and drops the faction off Classic, where the house is faction-blind; on Classic the
-- two are the same string.
function BBB:GetMarketKey()
    return self:GetRealmName() .. "-" .. self:GetFactionKey()
end

-- `<REGION>:<Name>-<Realm>-<Faction>`, the RegionCharacterKey carried by post/cancel
-- action blocks, built from upload identity so an unresolved character refuses rather
-- than matching a display placeholder. Era mode prefixes are dropped: the key carries
-- the base region, as the server's constructor emits.
local function baseCharacterRegion(region)
    if region == "US" or region == "EU" or region == "KR" or region == "TW" then
        return region
    end
    if type(region) ~= "string" then return nil end
    local prefix, base = region:match("^(%a+)%-(%u%u)$")
    if (prefix == "SoD" or prefix == "HC")
        and (base == "US" or base == "EU" or base == "KR" or base == "TW") then
        return base
    end
    return nil
end

-- The region half of that key: the base code of the upload region (`SoD-US` and
-- `HC-US` are `US`), or nil. For WorkflowPlan.lua's character-scope predicate.
function BBB:GetCharacterRegion()
    return baseCharacterRegion(clientCall(self.GetUploadRegionKey, self))
end

function BBB:GetPlayerRegionCharacterKey()
    local region = baseCharacterRegion(clientCall(self.GetUploadRegionKey, self))
    local name = clientCall(self.GetPlayerName, self)
    local realm = clientCall(self.GetUploadRealmName, self)
    local faction = clientCall(self.GetUploadFaction, self)
    if not region or type(name) ~= "string" or name == "" or name:find("-", 1, true)
        or type(realm) ~= "string" or realm == ""
        or (faction ~= "Alliance" and faction ~= "Horde" and faction ~= "Neutral") then
        return nil
    end
    return region .. ":" .. name .. "-" .. realm .. "-" .. faction
end

-- Full key the desktop helper writes AppData under, e.g. "US/Atiesh-Alliance".
function BBB:GetDataKey()
    return self:GetRegionKey() .. "/" .. self:GetRealmKey()
end

-- ── Upload capability matrix ───────────────────────────────────────────────
-- Keep local collection aligned with the helper/backend wire contracts. A TOC
-- can load shared scanner/collector plumbing for UI compatibility without that
-- game version or region being uploadable; unsupported clients must not retain
-- data that no endpoint can safely accept.
local function isBaseRegion(region)
    return region == "US" or region == "EU"
end

local function isCharacterRegion(region)
    return region == "US" or region == "EU" or region == "KR" or region == "TW"
end

-- WoW Forever's region rule for every lane it has: US and EU, the two `game_versions`
-- rows the backend registers for the version; a KR or TW upload could not resolve.
-- HasPricePool reads the same helper, so upload and download share one rule. The Black
-- Market is the one Forever lane shut (IsBmahUploadSupported).
local function isForeverUploadRegion(region)
    return isBaseRegion(region)
end

function BBB:IsScanUploadSupported(region)
    local version = self:GetGameVersion()
    region = region or self:GetUploadRegionKey()
    if not region then return false end
    if version == "tbc" or version == "mists" then
        return isBaseRegion(region)
    end
    -- Forever's scan is its only price source. `HC-` never satisfies isBaseRegion: WoW
    -- Forever ships its own Hardcore ruleset, a market of its own that the wire does not
    -- register yet (IsForeverHardcore names the state).
    if version == "forever" then
        return isForeverUploadRegion(region)
    end
    return version == "classic-era" and (region == "SoD-US" or region == "SoD-EU")
end

-- A WoW Forever character on the Hardcore ruleset (an `HC-` upload region). Every lane
-- is shut for it; status surfaces name the state. Re-read on every call.
function BBB:IsForeverHardcore()
    if clientCall(self.GetGameVersion, self) ~= "forever" then return false end
    local region = clientCall(self.GetUploadRegionKey, self)
    return type(region) == "string" and region:find("^HC%-") ~= nil
end

-- A WoW Forever client that cannot read its ruleset under FOREVER_RULESET_FAIL_CLOSED,
-- which closes every upload lane. Published so a status surface names that refusal
-- instead of blaming the region; false whenever the rule is off.
function BBB:ForeverRulesetUnreadable()
    if clientCall(self.GetGameVersion, self) ~= "forever" then return false end
    return foreverRulesetPrefix() == nil
end

-- Whether the live Forever ruleset reading says Hardcore, independent of the upload
-- region. Gates the re-key's retraction: a session's normal-market writes are withdrawn
-- only on a positive Hardcore reading, never an unreadable one.
function BBB:ForeverRulesetHardcore()
    if clientCall(self.GetGameVersion, self) ~= "forever" then return false end
    return foreverRulesetPrefix() == "HC-"
end

-- Whether `key` (a region token or a key led by one) agrees with the live WoW Forever
-- ruleset reading on the `HC-` prefix; a nil `key` asks only whether the reading can be
-- taken. The session keys itself once, so every persisted write asks this first
-- (through Bridge's ConfirmRulesetKey) and a mid-session Hardcore reading cannot file
-- writes under the normal market. Second return: the refusal is a CONTRADICTION (the
-- reading names the other ruleset), the only case that resets the session; an
-- unreadable reading under the strict rule refuses and changes nothing else. Off
-- Forever it always agrees.
function BBB:RulesetAgrees(key)
    if clientCall(self.GetGameVersion, self) ~= "forever" then return true, false end
    local prefix = foreverRulesetPrefix()
    if prefix == nil then return false, false end
    if type(key) ~= "string" then return true, false end
    local keyed = key:find("^HC%-") ~= nil
    if keyed == (prefix == "HC-") then return true, false end
    return false, true
end

function BBB:IsCharacterUploadSupported(region)
    local version = self:GetGameVersion()
    region = region or self:GetUploadRegionKey()
    if not region then return false end
    if version == "retail" or version == "tbc" or version == "mists" then
        return isCharacterRegion(region)
    end
    -- Forever: the same region rule as the scan lane (the same two game_versions rows).
    if version == "forever" then return isForeverUploadRegion(region) end
    local sodRegion = string.match(region, "^SoD%-(.+)$")
    return version == "classic-era" and sodRegion ~= nil and isCharacterRegion(sodRegion)
end

-- No Forever row: the Black Market arrived in Mists, so a 1.x world has no such
-- auctioneer (BlackMarket.lua is absent from the Forever TOC too).
function BBB:IsBmahUploadSupported(region)
    local version = self:GetGameVersion()
    region = region or self:GetUploadRegionKey()
    if not region then return false end
    if version == "retail" then return isCharacterRegion(region) end
    return version == "mists" and isBaseRegion(region)
end

-- Whether a canonical price pool exists for this client's (game version, region): the
-- download side of the contract the predicates above cover for uploads. Mirrors desktop
-- protocol.rs `wire_price_version`: retail in US/EU/KR/TW, tbc/mists/forever on US/EU,
-- classic-era only through a `SoD-` prefix. RecordRealm still records poolless realms:
-- the desktop reads the whole registry (savedvars `read_realms`, behind sync.rs
-- `carry_lane_for_install` and the price plan) and drops rows with no route itself.
function BBB:HasPricePool(region)
    local version = self:GetGameVersion()
    region = region or self:GetUploadRegionKey()
    if not region then return false end
    if version == "retail" then return isCharacterRegion(region) end
    if version == "tbc" or version == "mists" then return isBaseRegion(region) end
    -- Forever: the companion scan is the only Forever price anywhere, so this row opens
    -- both the scan-fresh source (ScanPrices.openScanPrices gates on this predicate or
    -- LocalSweepOnlyMarket) and the delivered continuous chunks. The beta's unmapped id reads `US` through
    -- FOREVER_TEST_REGION_BY_ID.
    if version == "forever" then return isForeverUploadRegion(region) end
    local sodRegion = string.match(region, "^SoD%-(.+)$")
    return version == "classic-era" and sodRegion ~= nil and isBaseRegion(sodRegion)
end

-- Can a price delivery arrive on this client at all? The one gate on the player-facing
-- price surfaces (the `/bbb tooltip` toggle, its help row, the `/bbb status` price
-- segment), so they open and close together. It asks the DOWNLOAD question: Retail is
-- always priced, its own scan never uploaded. It grants nothing: drawing still needs a delivered
-- chunk with an open `expiresAt` (Bridge.currentBucket) or an open scan-fresh window.
-- Fail-closed on identity through GetUploadRegionKey, which Bridge.dataKey shares, so a
-- client that cannot resolve its upload region renders no bucket either. Passing
-- `region` skips that identity check and still answers about the RUNNING client's game
-- version: never use it to ask about a realm-registry row.
function BBB:CanReceivePriceDelivery(region)
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then return false end
    return self:HasPricePool(region)
end

-- A market with no price pool and no scan lane where the player's own sweep still prices
-- their tooltips: plain Classic Era and Hardcore Era in US, EU, KR or TW, and WoW Forever
-- on its normal ruleset in KR or TW. The sweep goes only to the local store the helper
-- never reads (ScanStore.lua StoreExport), so nothing of it is exported, uploaded or
-- shared; HasPricePool and CanReceivePriceDelivery stay closed here. Fails closed on an
-- unresolved region, as every lane does, and on Era only a positive classic-era reading
-- counts: a client that names no build falls back to that slug.
function BBB:LocalSweepOnlyMarket(region)
    local version = self:GetGameVersion()
    region = region or self:GetUploadRegionKey()
    if type(region) ~= "string" then return false end
    if version == "forever" then return region == "KR" or region == "TW" end
    if version ~= "classic-era" or not currentInterface() then return false end
    return isCharacterRegion(region:match("^HC%-(%u%u)$") or region)
end

-- A Retail market whose own sweep prices the player's surfaces and stays on this
-- computer: the local store only (ScanStore.lua StoreExport), never an export, upload,
-- peer share or collector signal, beside a delivered pool that stays open
-- (unlike LocalSweepOnlyMarket, whose readers take it to mean nothing is delivered).
-- Only on a positive Retail reading, since a WoW Forever client whose build is unread
-- reads `retail` until it answers, and only in the regions Retail is priced in.
function BBB:RetailOwnScanMarket(region)
    if not currentInterface() or self:GetGameVersion() ~= "retail" then return false end
    region = region or self:GetUploadRegionKey()
    return type(region) == "string" and isCharacterRegion(region)
end

-- Whether no count of searches ends an auction-house visit on this client: Retail and WoW
-- Forever, read at the call (AHPost.lua's AHPostRetailOrForever asks the same). There the
-- client's own message gate and the coordinator's rolling window pace every search, and a
-- ceiling the player resets by closing the house protects nothing; every other client
-- keeps the visit budget (AHCoordinator.lua) and the per-visit page ledger (AHSearch.lua).
function BBB:AHVisitUncounted()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end

-- Whether a Retail visit scans on its own when the auction house opens, unless the
-- player's /bbb autoscan says otherwise (Bridge.lua AutoscanEnabled): off on every
-- Retail install, with or without the desktop app, so the player's press asks for the
-- account's one whole-market read. Only exactly true turns it on.
BBB.RETAIL_AUTOSCAN_DEFAULT = false

-- Whether an auction-house sweep can run on this market at all, for the upload or for
-- the local store alone. Capability, not consent: the player's switch over the
-- automatic sweep (/bbb autoscan, /bbb pace, the panel's check box) exists wherever
-- the sweep does, and what may sweep right now is Bridge.lua's ScanSweepAllowed.
function BBB:HasSweepLane(region)
    if self:IsScanUploadSupported(region) then return true end
    if type(self.LocalSweepOnlyMarket) == "function" then
        local ok, sweepsLocally = pcall(self.LocalSweepOnlyMarket, self, region)
        if ok and sweepsLocally == true then return true end
    end
    if type(self.RetailOwnScanMarket) ~= "function" then return false end
    local ok, ownScan = pcall(self.RetailOwnScanMarket, self, region)
    return ok and ownScan == true
end

-- The word a post row is skipped with when its price falls under the player's minimum
-- (AHPost.lua). A degrade switch as much as a constant: an install talking to a server
-- without `below_min` sets it to `price_moved`. Read at call time.
BBB.AH_SKIP_REASON_BELOW_MIN = BBB.AH_SKIP_REASON_BELOW_MIN or "below_min"

-- ── Blizzard's addon compartment entry point ────────────────────────────────
-- Printed when the embedded Ace3 libs are absent (Core.lua and the compartment
-- handler). Not a locale key: it explains a missing dependency, so it needs none.
BBB.LIBS_MISSING_MESSAGE = "|cffff5555BootyBayBroker:|r embedded libraries missing"
    .. " — run the packager or fetch Libs/ (see addon/Libs/README.md)."

-- `## AddonCompartmentFunc:` names this global in every TOC and the compartment calls
-- `_G[name]` on click, so it is published here: Core.lua returns early when the libs
-- are missing (the packager's `-nolib` zip), and this file needs none. Called as
-- (addonName, buttonName): the row registers every button, so the minimap button's
-- rule applies (UI/Window.lua launcherClick). A left click (or none named) toggles the
-- window (UI/Window.lua's BBB_ToggleWindow, resolved at call time), a right click shows
-- it on Settings, any other button does nothing; where no window showed, the status
-- block answers. pcall'd whole: it runs inside Blizzard's OnClick.
_G.BBB_OnAddonCompartmentClick = function(_, button)
    pcall(function()
        if button ~= nil and button ~= "LeftButton" and button ~= "RightButton" then return end
        if not BBB.OnSlashCommand then
            print(BBB.LIBS_MISSING_MESSAGE)
            return
        end
        if button == "RightButton" then
            local ok, shown = false, false
            if type(BBB.ShowUIWindow) == "function" then ok, shown = pcall(BBB.ShowUIWindow, BBB) end
            BBB:OnSlashCommand((ok and shown == true) and "settings" or "status")
            return
        end
        local toggle = rawget(_G, "BBB_ToggleWindow")
        if type(toggle) == "function" and toggle() then return end
        BBB:OnSlashCommand("status")
    end)
end

-- The compartment row's hover, named by `## AddonCompartmentFuncOnEnter/OnLeave` in every
-- TOC: the minimap button's own hover where UI/Window.lua loaded (UI.LauncherTooltip: its
-- inks, any gold on its way), else the addon's name and what each click does. Called as
-- (addonName, row); pcall'd like the click.
_G.BBB_OnAddonCompartmentEnter = function(_, row)
    pcall(function()
        local tip = rawget(_G, "GameTooltip")
        if type(tip) ~= "table" then return end
        tip:SetOwner(row or rawget(_G, "UIParent"), "ANCHOR_LEFT")
        local UI = BBB.UI
        if type(UI) == "table" and type(UI.LauncherTooltip) == "function" then
            pcall(UI.LauncherTooltip, tip)
        else
            tip:AddLine("BootyBayBroker")
            local label = BBB.LocaleLabel
            tip:AddLine(label and label("UI_LAUNCHER_HINT_OPEN", "Left-click: open or close the window")
                or "Left-click: open or close the window", 1, 1, 1)
            tip:AddLine(label and label("UI_LAUNCHER_HINT_MORE", "Right-click: open the settings")
                or "Right-click: open the settings", 1, 1, 1)
        end
        tip:Show()
    end)
end

_G.BBB_OnAddonCompartmentLeave = function()
    pcall(function()
        local tip = rawget(_G, "GameTooltip")
        if type(tip) == "table" then tip:Hide() end
    end)
end

-- ── Workflow constants ──────────────────────────────────────────────────────
-- Plan-family facts every flavor needs, kept in the one file every TOC loads first.

-- ── The professions lane's caps ─────────────────────────────────────────────
-- On BBB on every flavor: Collectors.lua's aggregate budget bills the professions store
-- from them. 2,500 recipes and 24 lines fit a maxed character's two professions across
-- every expansion child line plus cooking and fishing; truncating a real account makes
-- the site's craft queue oscillate across logins.
BBB.PROFESSIONS_MAX_RECIPES_PER_CHARACTER = 2500
BBB.PROFESSIONS_MAX_SKILL_LINES = 24
-- The per-line recipe string bound in bytes (eight per key plus comma), DERIVED as the
-- whole per-character budget: on Forever and every classic-style client ONE line holds
-- a whole profession, so a smaller per-line share truncated real professions while the
-- budget went unused. `addRecipe` spends one shared budget across lines, so the total
-- stays bounded by the per-character cap.
BBB.PROFESSIONS_MAX_RECIPE_CHARS = BBB.PROFESSIONS_MAX_RECIPES_PER_CHARACTER * 8

-- Cooldown rows one captured line may carry, the wire's own
-- PROFESSIONS_MAX_COOLDOWNS_PER_LINE. Here rather than in the collector so the budget
-- block can bill it whether or not the collector loaded.
BBB.PROFESSIONS_MAX_COOLDOWNS_PER_LINE = 8

-- The lane's kill switch. Off severs capture and storage; on grants nothing (consent
-- is the helper's to write).
if BBB.PROFESSIONS_UPLOAD_ENABLED == nil then BBB.PROFESSIONS_UPLOAD_ENABLED = true end

-- ── The two ANNOTATION strings a captured line carries beside its keys ──────
-- Per-craft result quantity and the unpinned-slot mark, as comma-joined ASCII strings
-- like the recipe string. Derived from the recipe bound: `slots` is a subset of the
-- recipe keys, and a `qty` entry is a key plus `:<n>`, so twice the bound holds it.
BBB.PROFESSIONS_MAX_SLOT_CHARS = BBB.PROFESSIONS_MAX_RECIPE_CHARS
BBB.PROFESSIONS_MAX_QTY_CHARS = BBB.PROFESSIONS_MAX_RECIPE_CHARS * 2

-- ── The sweep's pacing ──────────────────────────────────────────────────────
-- A profession row costs about thirty client calls (info, num made, reagents, links)
-- where a scan row costs one, so Scanner.lua's 500 rows / 2 ms is re-derived for it.
-- The millisecond budget binds; the row figure is a ceiling that stays in force when
-- the clock is unreadable.
BBB.PROFESSIONS_ROWS_PER_TICK = 10
BBB.PROFESSIONS_WORK_BUDGET_MS = 2

-- How often a list that moves under the walk (the player types in the search box,
-- ticks "have materials", collapses a header) may restart it. Past this the walked
-- rows are stored under an `unknown` view rather than re-read forever.
BBB.PROFESSIONS_MAX_SWEEP_RESTARTS = 3

-- ── The auction-duration fallback, keyed by GENERATION ──────────────────────
-- Rung 3 of Bridge.lua's durationCode ladder, after the client's own tables. Keyed by
-- BBB:AuctionGeneration(), never by client. Only `modern` has a row: 12/24/48 is
-- documented for C_AuctionHouse.PostItem everywhere. Legacy houses differ (Era 2/8/24,
-- Wrath onward 12/24/48), so a legacy client publishing no AUCTION_DURATION_* labels
-- gets no answer and the post refuses visibly rather than showing a wrong label.
BBB.AUCTION_DURATIONS = {
    modern = { short = 12, medium = 24, long = 48 },
}

-- ── The addon's own schema declaration ──────────────────────────────────────
-- The helper advertises intersect(helper_supported, addon_declared) per lane, so a
-- newer helper never sends this build a body it would reject. It reads
-- `db.global.workflowSupport` with its no-VM parser and treats an absent declaration
-- as {1}. Four independent sets: a schema version is a per-lane fact.
local WORKFLOW_SUPPORT_SETS = {
    planSchemaVersions = { 1, 2, 3 },
    receiptSchemaVersions = { 1, 2 },
    ledgerSchemaVersions = { 1 },
    professionsSchemaVersions = { 1 },
}

local function copyVersions(list)
    local out = {}
    for i, version in ipairs(list) do out[i] = version end
    return out
end

-- What this build can decode, as a fresh table per call (it is written into
-- SavedVariables, so the resident table must not be shared). The publisher writes the
-- stamp beside it.
function BBB:WorkflowSupportDeclaration()
    return {
        addonVersion = BBB.version,
        planSchemaVersions = copyVersions(WORKFLOW_SUPPORT_SETS.planSchemaVersions),
        receiptSchemaVersions = copyVersions(WORKFLOW_SUPPORT_SETS.receiptSchemaVersions),
        ledgerSchemaVersions = copyVersions(WORKFLOW_SUPPORT_SETS.ledgerSchemaVersions),
        professionsSchemaVersions =
            copyVersions(WORKFLOW_SUPPORT_SETS.professionsSchemaVersions),
    }
end

local function sameVersionList(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    if #a ~= #b then return false end
    for i = 1, #a do
        if a[i] ~= b[i] then return false end
    end
    return true
end

-- Write the declaration into `db.global.workflowSupport`; true when the file the helper
-- reads CHANGED (the helper sees it only after a /reload), nil when no database could
-- be reached.
function BBB:PublishWorkflowSupport()
    if type(self.GlobalTable) ~= "function" then return nil end
    local ok, store = pcall(self.GlobalTable, self, "workflowSupport")
    if not ok or type(store) ~= "table" then return nil end
    local declared = self:WorkflowSupportDeclaration()
    local changed = store.addonVersion ~= declared.addonVersion
    for key, list in pairs(WORKFLOW_SUPPORT_SETS) do
        if not sameVersionList(store[key], list) then changed = true end
    end
    if not changed then return false end
    for key in pairs(store) do store[key] = nil end
    for key, value in pairs(declared) do store[key] = value end
    -- Server clock or no stamp at all: the helper drops an out-of-contract stamp.
    local stamped = nil
    if type(self.ServerNow) == "function" then
        local answered, now = pcall(self.ServerNow, self)
        if answered and type(now) == "number" and now > 0 then stamped = now end
    end
    store.writtenAt = stamped
    return true
end

-- ── The enum label vocabularies ─────────────────────────────────────────────
-- The wire's closed sets that reach a player-facing frame, labelled once here and
-- consumed by id everywhere else. Resolved at call time (Locales\enUS.lua loads later).
local WORKFLOW_ENUM_LABELS = {
    duration = {
        short = function() return BBB.LocaleLabel("CMD_TASKS_DURATION_SHORT", "short") end,
        medium = function() return BBB.LocaleLabel("CMD_TASKS_DURATION_MEDIUM", "medium") end,
        long = function() return BBB.LocaleLabel("CMD_TASKS_DURATION_LONG", "long") end,
    },
    cancel_rule = {
        undercut = function()
            return BBB.LocaleLabel("CMD_TASKS_CANCEL_RULE_UNDERCUT", "undercut")
        end,
        below_min = function()
            return BBB.LocaleLabel("CMD_TASKS_CANCEL_RULE_BELOW_MIN", "below your min price")
        end,
        expiring = function()
            return BBB.LocaleLabel("CMD_TASKS_CANCEL_RULE_EXPIRING", "expiring soon")
        end,
        all = function() return BBB.LocaleLabel("CMD_TASKS_CANCEL_RULE_ALL", "all listings") end,
    },
    vendor_reason = {
        below_vendor = function()
            return BBB.LocaleLabel("CMD_TASKS_VENDOR_REASON_BELOW_VENDOR",
                "worth less than the vendor pays")
        end,
        destroy_uneconomic = function()
            return BBB.LocaleLabel("CMD_TASKS_VENDOR_REASON_DESTROY_UNECONOMIC",
                "not worth milling or prospecting")
        end,
        restock_excess = function()
            return BBB.LocaleLabel("CMD_TASKS_VENDOR_REASON_RESTOCK_EXCESS",
                "more than your restock level")
        end,
        junk = function() return BBB.LocaleLabel("CMD_TASKS_VENDOR_REASON_JUNK", "junk") end,
        restock_reagent = function()
            return BBB.LocaleLabel("CMD_TASKS_VENDOR_REASON_RESTOCK_REAGENT",
                "restocking a reagent")
        end,
        restock_consumable = function()
            return BBB.LocaleLabel("CMD_TASKS_VENDOR_REASON_RESTOCK_CONSUMABLE",
                "restocking a consumable")
        end,
        cheaper_than_ah = function()
            return BBB.LocaleLabel("CMD_TASKS_VENDOR_REASON_CHEAPER_THAN_AH",
                "cheaper here than at the auction house")
        end,
    },
    vendor_direction = {
        sell = function() return BBB.LocaleLabel("CMD_TASKS_VENDOR_DIRECTION_SELL", "sell") end,
        buy = function() return BBB.LocaleLabel("CMD_TASKS_VENDOR_DIRECTION_BUY", "buy") end,
    },
    destroy_method = {
        mill = function() return BBB.LocaleLabel("CMD_TASKS_DESTROY_METHOD_MILL", "mill") end,
        prospect = function()
            return BBB.LocaleLabel("CMD_TASKS_DESTROY_METHOD_PROSPECT", "prospect")
        end,
        disenchant = function()
            return BBB.LocaleLabel("CMD_TASKS_DESTROY_METHOD_DISENCHANT", "disenchant")
        end,
    },
    gather_via = {
        gather = function() return BBB.LocaleLabel("CMD_TASKS_GATHER_VIA_GATHER", "gather it") end,
        vendor = function()
            return BBB.LocaleLabel("CMD_TASKS_GATHER_VIA_VENDOR", "buy it from a vendor")
        end,
        craft = function() return BBB.LocaleLabel("CMD_TASKS_GATHER_VIA_CRAFT", "craft it") end,
        buy = function()
            return BBB.LocaleLabel("CMD_TASKS_GATHER_VIA_BUY", "buy it at the auction house")
        end,
    },
    invoice_type = {
        buyer = function()
            return BBB.LocaleLabel("CMD_TASKS_INVOICE_TYPE_BUYER", "you bought it")
        end,
        seller = function()
            return BBB.LocaleLabel("CMD_TASKS_INVOICE_TYPE_SELLER", "you sold it")
        end,
    },
    ledger_basis = {
        client_event = function()
            return BBB.LocaleLabel("CMD_TASKS_LEDGER_BASIS_CLIENT_EVENT",
                "the game confirmed it")
        end,
        confirm_time_unverified = function()
            return BBB.LocaleLabel("CMD_TASKS_LEDGER_BASIS_CONFIRM_TIME_UNVERIFIED",
                "recorded at your click, unconfirmed")
        end,
        mail_invoice = function()
            return BBB.LocaleLabel("CMD_TASKS_LEDGER_BASIS_MAIL_INVOICE",
                "from the auction house invoice")
        end,
        bag_diff = function()
            return BBB.LocaleLabel("CMD_TASKS_LEDGER_BASIS_BAG_DIFF",
                "from what your bags changed by")
        end,
    },
    coverage = {
        observed = function() return BBB.LocaleLabel("CMD_TASKS_COVERAGE_OBSERVED", "seen") end,
        partial = function()
            return BBB.LocaleLabel("CMD_TASKS_COVERAGE_PARTIAL", "partly seen")
        end,
        not_observed = function()
            return BBB.LocaleLabel("CMD_TASKS_COVERAGE_NOT_OBSERVED", "not seen yet")
        end,
        unsupported = function()
            return BBB.LocaleLabel("CMD_TASKS_COVERAGE_UNSUPPORTED",
                "the game does not offer it")
        end,
    },
}

-- The code sets as sorted arrays, derived from the label table.
BBB.WORKFLOW_ENUM_VOCABULARIES = {}
for vocabulary, labels in pairs(WORKFLOW_ENUM_LABELS) do
    local codes = {}
    for code in pairs(labels) do codes[#codes + 1] = code end
    table.sort(codes)
    BBB.WORKFLOW_ENUM_VOCABULARIES[vocabulary] = codes
end

-- The player-facing label for one closed-set code, or nil (never the raw code, so a
-- token cannot leak onto a frame).
function BBB.WorkflowEnumLabel(vocabulary, code)
    local labels = WORKFLOW_ENUM_LABELS[vocabulary]
    if type(labels) ~= "table" then return nil end
    local resolver = labels[code]
    if type(resolver) ~= "function" then return nil end
    local ok, label = pcall(resolver)
    if not ok or type(label) ~= "string" then return nil end
    return label
end

-- ── The undisplayable / blocked copy split ─────────────────────────────────
-- Two facts about rows `/bbb tasks` does not show. An unreadable row (malformed, or a
-- newer task kind) needs a newer addon. A blocked row is one whose `action` block this
-- build refused at accept time (applyWorkflowPlan's `blockedTasks`). Takes a
-- BBB:WorkflowPlanState() reading; answers zero to two sentences.
function BBB:WorkflowUndisplayableText(state)
    local lines = {}
    if type(state) ~= "table" then return lines end
    local blocked = tonumber(state.blockedTasks) or 0
    local hidden = tonumber(state.undisplayableTasks) or 0
    -- `undisplayableTasks` already includes the blocked rows.
    local unreadable = hidden - blocked
    if unreadable > 0 then
        lines[#lines + 1] = unreadable == 1
            and BBB.FormatLabel("CMD_TASKS_UNDISPLAYABLE_ONE",
                "%d row needs a newer addon version to display", unreadable)
            or BBB.FormatLabel("CMD_TASKS_UNDISPLAYABLE",
                "%d rows need a newer addon version to display", unreadable)
    end
    if blocked > 0 then
        lines[#lines + 1] = blocked == 1
            and BBB.FormatLabel("CMD_TASKS_BLOCKED_ONE",
                "%d task is not shown because this addon could not verify its action",
                blocked)
            or BBB.FormatLabel("CMD_TASKS_BLOCKED",
                "%d tasks are not shown because this addon could not verify their actions",
                blocked)
    end
    return lines
end

-- ── Crafting: the client reader's own bounds ────────────────────────────────
-- Read at call time by CraftSchematics.lua, so lowering one (the first is the give if
-- the constant table does not fit) is a value change.

-- The account-wide observed-schematic store's cap. Each row is one joined ASCII string,
-- so 2,000 rows cost about 4,000 of a PUC 5.1 chunk's 262,143 constants (a numeric form
-- would cost about 18,000). Sized by the surface: an established two-profession Classic
-- crafter knows more than a smaller cap would hold, and past it costs go unresolvable.
BBB.PROFESSIONS_MAX_OBSERVED_SCHEMATICS = 2000

-- Reagent slots per observed schematic. Eight is the widest legal recipe shape the
-- client surfaces; a ninth means the read misparsed, and a misparsed material list
-- prices a craft wrongly rather than visibly. Equal to the wire's own bound on the
-- material list, so a stored row can never be one the payload would refuse.
BBB.PROFESSIONS_MAX_SCHEMATIC_REAGENTS = 8

-- The walk bound, distinct from the stored-row cap: the modern enumeration includes
-- unlearnt recipes and ignores filters, and an unbounded walk freezes the client.
BBB.PROFESSIONS_MAX_IDS_SCANNED_PER_LINE = 4000

-- Enumerated ids the read-family verdict samples to decide whether this client can
-- answer the learnt flag; the capture itself settles it exhaustively on its way past.
BBB.PROFESSIONS_LEARNED_PROBE_ROWS = 16
-- ── Per-location capture caps (Locations.lua) ───────────────────────────────
-- Here rather than in Locations.lua because Collectors.lua's AGGREGATE BUDGET block
-- bills them on every flavor, including TOCs that carry no Locations.lua. Each is read
-- through BBB.StoredBound at call time.

-- Distinct item KEYS one character's nine blocks may bank, mirroring
-- INVENTORY_MAX_ITEMS. Past it the block in hand is `partial` + `truncated`, which
-- is the honest word: the count is a slice and the reader can see that it is.
BBB.LOCATIONS_MAX_KEYS_PER_CHARACTER = BBB.LOCATIONS_MAX_KEYS_PER_CHARACTER or 3000

-- Characters retained in db.global.locations; past it the oldest capture is pruned,
-- never the current character. Far below CHARACTERS_MAX: a location record is nine
-- blocks of rows.
BBB.LOCATIONS_MAX_CHARACTERS = BBB.LOCATIONS_MAX_CHARACTERS or 20

-- Distinct base keys one block may list as ambiguous (a variant the canonical item
-- key cannot represent). The server's ECONOMY_LOCATION_MAX_AMBIGUOUS_KEYS, mirrored
-- rather than discovered through a 422.
BBB.LOCATIONS_MAX_AMBIGUOUS_KEYS = BBB.LOCATIONS_MAX_AMBIGUOUS_KEYS or 64

-- The chunked-turn shape, mirroring Scanner.lua's SCAN_ROWS_PER_TICK /
-- SCAN_WORK_BUDGET_MS. A throttle bounds how OFTEN a sweep runs and says nothing
-- about what one costs, and one sweep is several times the shipped bags+bank walk.
BBB.LOCATIONS_ROWS_PER_TICK = BBB.LOCATIONS_ROWS_PER_TICK or 500
BBB.LOCATIONS_WORK_BUDGET_MS = BBB.LOCATIONS_WORK_BUDGET_MS or 2

-- ── The craft adapter's bounds (CraftAdapter.lua) ───────────────────────────
-- Here rather than in the adapter, so a per-flavor change is data rather than an edit
-- to the file that performs the call. Each is read at call time.

-- ── The cast ceiling, PER FLAVOR ────────────────────────────────────────────
-- Casts one confirmation may ask the client for. Whether `DoTradeSkill(index, casts)`
-- costs one player action or N is unverified on the Classic and Retail clients, so those
-- cells are one. A cell is data, not a gate: an absent, unreadable, non-integer or
-- non-positive cell resolves to one, never zero. WoW Forever asks for the whole batch
-- the queue row still wants and the bags cover, so its cell is the queue row's bound
-- (CRAFT_QUEUE_MAX_QTY); until an in-game check records the result, a client refusal
-- degrades the family to the guided row.
BBB.CRAFT_CASTS_PER_CONFIRM_UNRECORDED = 1
BBB.CRAFT_CASTS_PER_CONFIRM_BY_FLAVOR = BBB.CRAFT_CASTS_PER_CONFIRM_BY_FLAVOR or {
    Vanilla = 1,
    TBC = 1,
    Mists = 1,
    Mainline = 1,
    -- The whole batch per press.
    Forever = 1000,
}

-- The ceiling recorded for one flavor (`flavorKey` a TOC flavor key, or nil). An
-- unrecorded or invalid cell answers the unrecorded default.
function BBB:CraftCastCeilingFor(flavorKey)
    -- Through the receiver, so a scoped copy of the addon table can redirect it.
    local cells = self.CRAFT_CASTS_PER_CONFIRM_BY_FLAVOR
    local unrecorded = tonumber(self.CRAFT_CASTS_PER_CONFIRM_UNRECORDED) or 1
    if type(cells) ~= "table" or type(flavorKey) ~= "string" then return unrecorded end
    -- A finite positive integer NUMBER only: AppData.lua runs after this file and can
    -- reach the table, and the adapter hands this to the client as a batch size.
    local n = cells[flavorKey]
    if type(n) ~= "number" or n ~= n or n < 1 or n >= math.huge
        or n ~= math.floor(n) then
        return unrecorded
    end
    return n
end

--- Resolve this client's cell onto CRAFT_MAX_CASTS_PER_CONFIRM, which CraftAdapter.lua
--- reads at call time. Run from Core.lua's enable ladder because the version-to-flavor
--- map (ActionFlavorKey) lives in Actions.lua, which loads later.
function BBB:ApplyCraftCastCeiling()
    local flavorKey = nil
    if type(self.ActionFlavorKey) == "function" then
        local ok, value = pcall(self.ActionFlavorKey, self)
        if ok and type(value) == "string" then flavorKey = value end
    end
    local casts = self:CraftCastCeilingFor(flavorKey)
    -- Through the receiver, like the accessor.
    self.CRAFT_MAX_CASTS_PER_CONFIRM = casts
    return casts
end

-- The value the adapter reads until the ladder places the client, derived from the
-- table so no other cast ceiling is a literal.
BBB.CRAFT_MAX_CASTS_PER_CONFIRM = BBB:CraftCastCeilingFor(nil)

-- Rows either side of a cached legacy list index a click may re-read before it refuses:
-- DoTradeSkill addresses a list position the client renumbers on every filter, and a
-- recipe that moved further is a re-filtered list, a difference to show.
BBB.CRAFT_INDEX_RESCAN_WINDOW = BBB.CRAFT_INDEX_RESCAN_WINDOW or 25

-- How long the observation window stands, in seconds, ON TOP of the recipe's own
-- readable cast time. It is NOT a refusal timer: a craft that completes at t = 5.2 s
-- is slow, and reporting it as refused would mint economic evidence the server
-- reconciles a real craft against.
BBB.CRAFT_OBSERVE_TIMEOUT = BBB.CRAFT_OBSERVE_TIMEOUT or 15

-- Each cast past the first in a batch extends the window by the recipe's readable cast
-- time, or by this many seconds where the client answers none.
BBB.CRAFT_OBSERVE_PER_CAST = BBB.CRAFT_OBSERVE_PER_CAST or 5

-- ── The crafting menu's figures (CraftQueue.lua) ────────────────────────────
-- The auction cut a profit figure assumes, in basis points: 5% on a faction or modern
-- house, 15% on a neutral goblin house only where the open house positively reads
-- neutral (BBB:IsNeutralAuctionHouse). The row names the rate it used.
BBB.CRAFT_AH_CUT_BPS = 500
BBB.CRAFT_AH_CUT_NEUTRAL_BPS = 1500

-- ── The local-first stores ──────────────────────────────────────────────────
-- The in-game menus keep some of the player's own state in SavedVariables. Every store
-- is bounded here, billed in Collectors.lua's AGGREGATE BUDGET block, and never crosses
-- the wire (the helper reads no key it does not name). The class decides a cap:
--   * PLAYER-AUTHORED (lists, rules, queues, history, settings) is never evicted, by
--     its module or by SavedVarsBudget.lua's logout ladder; a write past a cap is
--     refused with a sentence naming the cap.
--   * RE-CREATABLE (roll-ups, remembered terms, vendor prices, the known-recipe index)
--     may be dropped and is rebuilt from what the game shows next.

-- Player-authored, account-wide: the shopping lists (`db.global.shopping.lists`,
-- ShoppingLists.lua). Fifty lists, a hundred and fifty lines each — the website's own
-- per-list default — and fifteen hundred lines in all.
BBB.SHOPPING_LOCAL_LISTS_MAX = 50
BBB.SHOPPING_LOCAL_LINES_PER_LIST_MAX = 150
BBB.SHOPPING_LOCAL_LINES_TOTAL_MAX = 1500
-- A line's quantity ("buy N") and a list name's length in BYTES (a UTF-8 name of
-- accented or Cyrillic letters spends two a letter).
BBB.SHOPPING_LOCAL_MAX_QTY = 99999
BBB.SHOPPING_LOCAL_NAME_MAX_BYTES = 48

-- The most copper a player may type into any local store. Equal to Bridge.lua's
-- WORKFLOW_MAX_TASK_MONEY_COPPER, the plan choke's ceiling BBB:LocalActionTask
-- validates under, so a figure a store accepts is one the action lane accepts.
BBB.LOCAL_MAX_MONEY_COPPER = 50000000000

-- Player-authored, account-wide: the warehouse rules (`db.profile.warehouse`,
-- Warehouse.lua).
BBB.WAREHOUSE_MAX_RULES = 100

-- Player-authored, account-wide: the items the player keeps off the bag space list
-- (`db.profile.bags.spaceKept`, BagSpace.lua, which loads on Retail and WoW Forever).
BBB.BAG_SPACE_MAX_KEPT = 200

-- Player-authored, per profile: the items the player hid from the Auctioning tab's bags
-- list (`db.profile.auctionHidden`, AHPost.lua; Retail and WoW Forever).
BBB.AUCTION_HIDDEN_MAX = 200

-- Player-authored, per character: the item lock (`BootyBayBrokerCharDB.itemLocks`,
-- ItemLock.lua; Retail and WoW Forever). The lock press is refused from ITEM_LOCK_MAX on,
-- while a lock reconciliation makes for a stack that took locked units is always
-- admitted; a link longer than its cap is stored as none.
BBB.ITEM_LOCK_MAX = 200
BBB.ITEM_LOCK_LINK_MAX_BYTES = 255
-- Whether the lock is on for a player who never set its switch (`bags.lockEnabled`, on
-- Settings' Locked items tab).
BBB.ITEM_LOCK_DEFAULT = false
-- The put-back after the game's sort (ItemLockSort.lua): how long a call of the sort keeps
-- its window open, the window's move budget (per lock, plus a fixed share), and the
-- breaker across windows: this many windows in a row that each moved something, each
-- armed within this many seconds of the put-back's own last move, and how long its
-- stand-down rests before the next sort may put stacks back again.
BBB.ITEM_LOCK_RETURN_SECONDS = 15
BBB.ITEM_LOCK_RETURN_MOVES_PER_LOCK = 2
BBB.ITEM_LOCK_RETURN_MOVES_EXTRA = 4
BBB.ITEM_LOCK_BREAKER_WINDOWS = 3
BBB.ITEM_LOCK_BREAKER_SECONDS = 2
BBB.ITEM_LOCK_BREAKER_REST_SECONDS = 60
-- After a loading screen's last signal, how long a look still counts as one the client
-- may be delivering the bags in (ItemLock.lua): a lock missing then is away, never ended.
BBB.ITEM_LOCK_WORLD_GRACE_SECONDS = 15
-- The lock's trace (ItemLockTrace.lua): what the client did, kept in the character's own
-- file; false records nothing.
BBB.ITEM_LOCK_TRACE_ENABLED = true

-- Re-creatable, account-wide: the last price, stack size, stack count and duration the
-- player posted an item at, per market (`db.global.auctioningTerms`, AHPost.lua).
-- Least recently used first, within a market and across markets.
BBB.AUCTIONING_TERMS_MAX_PER_MARKET = 300
BBB.AUCTIONING_TERMS_MAX_MARKETS = 10

-- Re-creatable, account-wide: the dashboard's per-character roll-up of gold and ledger
-- days (`db.global.dashboard.rollup`) and the local item snapshot the items value is
-- read from (`db.global.dashboard.items`), each ONE packed string per character,
-- rebuilt from that character's own stores at its next login (Dashboard.lua).
BBB.DASHBOARD_ROLLUP_MAX_CHARACTERS = 50
BBB.DASHBOARD_ROLLUP_MAX_CHARS = 8192
BBB.LOCAL_ITEMS_MAX_CHARACTERS = 50
BBB.LOCAL_ITEMS_MAX_CHARS = 65536

-- Player-authored, per character: the local craft queue
-- (`BootyBayBrokerCharDB.craftQueue`, CraftQueue.lua). A row's quantity is held to
-- the craft lane's own bound.
BBB.CRAFT_QUEUE_MAX_ROWS = 100
BBB.CRAFT_QUEUE_MAX_QTY = 1000

-- Re-creatable, per character: the known-recipe index, one comma-joined key string per
-- profession line (`BootyBayBrokerCharDB.craftKnown`, CraftQueue.lua) — the line and
-- character caps the professions store already ships.
BBB.CRAFT_KNOWN_MAX_LINES = BBB.PROFESSIONS_MAX_SKILL_LINES
BBB.CRAFT_KNOWN_MAX_CHARS = BBB.PROFESSIONS_MAX_RECIPE_CHARS

-- Re-creatable, account-wide, Retail and WoW Forever: each character's copy of that index
-- (`global.recipesKnown`, CraftQueue.lua), for the To learn view of the account's other
-- characters. At most this many characters, and a character's lines and key bytes at the
-- professions store's own per-character caps; CraftQueue.lua holds each to a ceiling of its own.
BBB.RECIPES_KNOWN_MAX_CHARACTERS = 20
BBB.RECIPES_KNOWN_MAX_LINES = BBB.PROFESSIONS_MAX_SKILL_LINES
BBB.RECIPES_KNOWN_MAX_CHARS = BBB.PROFESSIONS_MAX_RECIPE_CHARS

-- Re-creatable, per character: what a merchant charges for the reagents it sells,
-- recorded at MERCHANT_SHOW (`BootyBayBrokerCharDB.vendorPrices`, VendorHistory.lua).
BBB.VENDOR_PRICES_MAX = 300

-- Re-creatable, per character, WoW Forever: what the game's own windows showed the
-- leveling route (`BootyBayBrokerCharDB.leveling`, LevelingObserve.lua). The entries
-- each of its per-line tables keeps (profession lines; tally buckets), the recipes one
-- trainer list keeps, and the bytes of one held route. Past a cap the oldest goes.
BBB.LEVELING_MAX_LINES = 16
BBB.LEVELING_TRAINER_MAX = 400
BBB.LEVELING_HELD_MAX_BYTES = 900

-- Player history, per character: what the player sold to a merchant
-- (`BootyBayBrokerCharDB.vendorHistory`, VendorHistory.lua). History is never evicted:
-- at the cap a new sale is not recorded, and the view says so.
BBB.VENDOR_HISTORY_MAX = 1500
BBB.VENDOR_HISTORY_MAX_NAMES = 400
BBB.VENDOR_HISTORY_MAX_MERCHANTS = 64

-- WoW Forever: the oldest last sighting of a price variant that may still raise the vendor
-- warning for a piece with no price of its own (VendorHistory.lua); 0 switches that off.
BBB.VENDOR_SEEN_WARN_MAX_AGE_SECONDS = 14 * 86400

-- Standalone mode's two stores, bounded in their own modules and billed in the same
-- block: the standalone ledger (`BootyBayBrokerCharDB.localLedger`, Ledger.lua's
-- LEDGER_LOCAL_MAX under MAX_LEDGER_LOCAL_ROWS), player history refused at the cap and
-- never evicted; and the sweep summaries (`db.global.localScanPrices`, Scanner.lua),
-- re-creatable and the logout ladder's last rung.

-- ── Live slots (lane A) ─────────────────────────────────────────────────────
-- The most LoadOnDemand copies of AppData.lua this build can spell
-- (BootyBayBroker_Live01 .. _Live72), and the most a Classic client reads. The count in
-- force is the one the desktop app advertises in APP_INFO (Bridge.lua HelperLiveSlots); a
-- count past the most a client reads is no offer. LiveSlots.lua loads each slot once per
-- session.
BBB.LIVE_SLOT_COUNT = 72
BBB.LIVE_SLOT_COUNT_CLASSIC = 24

-- ── The Market browser's bounds (UI/Market.lua) ─────────────────────────────
-- The browse surface over every price the addon holds for this realm. Each is read
-- through BBB.StoredBound at call time; the owner's in-game reading tunes them.

-- One turn: the clock budget the build and the name warmer share, the budget the first
-- build may take while its working bar stands and the player is out of combat, the
-- quotes a turn reads where no clock answers, and how many rows the view sorts in one go
-- before the sort is sliced across turns (Scanner.lua's SCAN_ROWS_PER_TICK /
-- SCAN_WORK_BUDGET_MS shape).
BBB.MARKET_WORK_BUDGET_MS = BBB.MARKET_WORK_BUDGET_MS or 2
BBB.MARKET_FIRST_BUILD_BUDGET_MS = BBB.MARKET_FIRST_BUILD_BUDGET_MS or 4
BBB.MARKET_ROWS_PER_TURN = BBB.MARKET_ROWS_PER_TURN or 256
BBB.MARKET_SYNC_SORT_ROWS = BBB.MARKET_SYNC_SORT_ROWS or 4000

-- The item-name warmer: cached names read per turn, loads asked of the client per
-- turn, loads left unanswered at once, how long an unanswered load is waited for, and
-- how often arriving names may re-sort a view ordered by name. The client paces the
-- server; these bound the waiting set and the burst of answers.
BBB.MARKET_NAME_READS_PER_TURN = BBB.MARKET_NAME_READS_PER_TURN or 400
BBB.MARKET_NAME_REQUESTS_PER_TURN = BBB.MARKET_NAME_REQUESTS_PER_TURN or 40
BBB.MARKET_NAMES_IN_FLIGHT = BBB.MARKET_NAMES_IN_FLIGHT or 200
BBB.MARKET_NAME_TIMEOUT_SECONDS = BBB.MARKET_NAME_TIMEOUT_SECONDS or 10
BBB.MARKET_NAME_RESORT_SECONDS = BBB.MARKET_NAME_RESORT_SECONDS or 1

-- Seconds with no Market shown before a model of at least MARKET_RELEASE_MIN_ROWS rows
-- lets its arrays, views and session names go; the next open rebuilds them and reads
-- the names back from the client's own cache. A smaller model is kept for the session.
BBB.MARKET_IDLE_RELEASE_SECONDS = BBB.MARKET_IDLE_RELEASE_SECONDS or 300
BBB.MARKET_RELEASE_MIN_ROWS = BBB.MARKET_RELEASE_MIN_ROWS or 8000

-- The filters' fact reader, which runs only while a filter asks for a fact no column
-- holds: the item tooltips it reads a turn (usable, uncollected, upgrades), the item
-- records it reads a turn (required level, item level, expansion), and how many reads of
-- one item may come to nothing before it is given up for the session, as the name
-- warmer gives up an unanswered load on its second try.
BBB.MARKET_TOOLTIP_READS_PER_TURN = BBB.MARKET_TOOLTIP_READS_PER_TURN or 40
BBB.MARKET_ITEM_READS_PER_TURN = BBB.MARKET_ITEM_READS_PER_TURN or 400
BBB.MARKET_TOOLTIP_TRIES = BBB.MARKET_TOOLTIP_TRIES or 2
