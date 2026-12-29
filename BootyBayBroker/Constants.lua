-- What every other file may need: game edition, region and realm keys, shared formatters, limits
-- and switches. Loads first, so Core, the locales and the theme may only be read at call time.

local ADDON_NAME, BBB = ...

local GetAddOnMetadata = (C_AddOns and C_AddOns.GetAddOnMetadata) or _G.GetAddOnMetadata
-- As the client read it when this session loaded.
local manifestVersion = GetAddOnMetadata and GetAddOnMetadata(ADDON_NAME, "Version")
BBB.version = manifestVersion or "dev"

-- ci.yml, the packager and test_toc.lua read this line as text and hold it equal to every TOC's `##
-- Version:`.
BBB.PACKAGE_VERSION = "0.105.0"

-- What each file hands to Introspect.lua, which loads last and takes this table.
BBB._seams = {}

-- The same address as every TOC's `## X-Website:`.
BBB.WEBSITE_URL = "https://bootybaybroker.com"
BBB.WEBSITE_HOST = BBB.WEBSITE_URL:match("^%a+://([^/]+)") or BBB.WEBSITE_URL
BBB.FEEDBACK_URL = BBB.WEBSITE_URL .. "/feedback"
-- The page with the desktop app's download.
BBB.APP_URL = BBB.WEBSITE_URL .. "/companion"

-- ── Locale resolution ──
--   Locales\enUS.lua loads after most files, so read a label when it is drawn: one read at load is
--   nil for the whole session.

function BBB.LocaleLabel(key, fallback)
    local L = BBB.L
-- A broken locale file can leave any type here, and callers concatenate the answer.
    if type(L) ~= "table" then return fallback end
    local value = L[key]
    if type(value) ~= "string" then return fallback end
    return value
end

-- A translated template with the wrong conversions raises and would blank the whole frame, so fall
-- back to the English one.
function BBB.FormatLabel(key, fallback, ...)
    local L = BBB.L
-- `format` would silently turn a number into text.
    local translated = type(L) == "table" and L[key] or nil
    local template = type(translated) == "string" and translated or fallback
    local ok, text = pcall(string.format, template, ...)
    if ok then return text end
    ok, text = pcall(string.format, fallback, ...)
    if ok then return text end
    return fallback
end

-- What this language puts between two facts: the Russian client's font draws no middle dot.
function BBB.JoinSeparator()
    local joined = BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", "\1", "\2")
    local sep = type(joined) == "string" and joined:match("\1(.-)\2") or nil
    return (sep ~= nil and sep ~= "") and sep or " · "
end

-- ── Colours for text outside the addon's window ──
--   `kind` is "state" (ok, warn, danger, info, muted; follows the colour-vision palette) or "token"
--   (text.mid, accent). Returns "RRGGBB".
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

-- Colour is never the only sign of a state: the words say it too.
function BBB.PaletteText(kind, id, fallback, text)
    return "|cff" .. BBB.PaletteHex(kind, id, fallback) .. tostring(text) .. "|r"
end

-- As r, g, b from 0 to 1, for `GameTooltip:AddLine`.
function BBB.PaletteRGB(kind, id, r, g, b)
    local digits = BBB.PaletteHex(kind, id, nil)
    if not digits then return r, g, b end
    return tonumber(digits:sub(1, 2), 16) / 255, tonumber(digits:sub(3, 4), 16) / 255,
        tonumber(digits:sub(5, 6), 16) / 255
end

-- ── Numbers and durations as the client writes them ──
--   Another addon can overwrite any of these globals.

-- The global's misspelling is the client's own. An empty string is valid (esES, frFR and ruRU group
-- nothing); a digit in it would make `GroupDigits` loop forever.
function BBB.DigitGroupSeparator()
    local separator = rawget(_G, "LARGE_NUMBER_SEPERATOR")
    if type(separator) == "string" and #separator <= 4 and not separator:find("%d") then
        return separator
    end
    return ","
end

-- Groups only the leading digits: "1234567 x" becomes "1,234,567 x".
function BBB.GroupDigits(text)
    if type(text) ~= "string" then return text end
    local separator = BBB.DigitGroupSeparator()
    if separator == "" then return text end
    local replacement = "%1" .. separator:gsub("%%", "%%%%") .. "%2"
    local hits = 1
    while hits > 0 do
        text, hits = text:gsub("^(%-?%d+)(%d%d%d)", replacement)
    end
    return text
end

-- Each is a format string for one count: "%d h" on enUS, "%d ч." on ruRU.
local DURATION_UNIT_GLOBALS = {
    day = "DAY_ONELETTER_ABBR", hour = "HOUR_ONELETTER_ABBR",
    minute = "MINUTE_ONELETTER_ABBR", second = "SECOND_ONELETTER_ABBR",
}

-- For a client without those globals. Key and fallback stay literal, because the locale scanner
-- reads the pair.
local DURATION_UNIT_KEYS = {
    day = function(n) return BBB.FormatLabel("TIME_UNIT_DAYS", "%d d", n) end,
    hour = function(n) return BBB.FormatLabel("TIME_UNIT_HOURS", "%d h", n) end,
    minute = function(n) return BBB.FormatLabel("TIME_UNIT_MINUTES", "%d m", n) end,
    second = function(n) return BBB.FormatLabel("TIME_UNIT_SECONDS", "%d s", n) end,
}

-- Exactly one conversion, and that one "%d": a replaced global could raise or print the count
-- twice.
local function oneCountTemplate(template)
    if type(template) ~= "string" or #template > 32 then return false end
    local body = template:gsub("%%%%", "")
    local _, conversions = body:gsub("%%", "")
    return conversions == 1 and body:find("%%d") ~= nil
end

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

-- ── Ages ──
--   Every "how long ago" is built here.

-- "3 h" or "3 d 2 h"; nil under a minute.
-- - opts.units: 1 for the largest unit, 2 to add the next one down unless it is zero
-- - opts.ticking: two units, down to seconds, and zero seconds kept so the line does not jump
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

-- Nil when the stamp is unreadable or ahead of the clock.
function BBB:AgeSinceText(stamp, opts)
    stamp = tonumber(stamp)
    if not stamp or stamp ~= stamp or stamp <= 0 or stamp >= 2 ^ 53 then return nil end
    local now = type(self.ServerNow) == "function" and self:ServerNow() or nil
    if type(now) ~= "number" or now ~= now or stamp > now then return nil end
    return BBB.AgeAgoText(now - stamp, opts)
end

-- ── Names of price sources ──
--   Lower case, because they stand inside "<name> · <age>". Key and fallback stay literal for the
--   locale scanner.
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

-- A task list's source tokens. "literal" is a number typed into the rule and "manual" a price the
-- player set on the website. The "db" forms are what other price tools write.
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

-- A built-in's name and true, or the player's own source name as typed and false. Clean the typed
-- one before drawing it: it comes from a file.
function BBB.SourceDisplayName(name)
    if type(name) ~= "string" then return nil, false end
    local word = SOURCE_TOKENS[name:lower()]
    if word then return SOURCE_WORDS[word](), true end
    return name, false
end

-- The second result says whether the name was a built-in.
function BBB:SourceAttributionText(name, asOf)
    local display, builtIn = BBB.SourceDisplayName(name)
    if display == nil then return nil, false end
    local age = self:AgeSinceText(asOf)
        or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
    return BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s", display, age), builtIn
end

-- ── Stored numbers ──
--   AppData.lua or another addon can overwrite any limit on `BBB`, so every reader goes through one
--   of these two. Use `StoredBound` for a limit, wait or threshold: it falls back to the shipped
--   value, since 0 would remove the limit. Use `StoredBudget` for a count of attempts: it falls
--   back to 0.
local huge = math.huge

local function readableNumber(value)
    local v = tonumber(value)
    if not v or v ~= v or v >= huge or v <= -huge then return nil end
    return v
end

-- `shipped` must be the declared default. Two callers differ on purpose: SCAN_PACE_GOOD_FPS in
-- Scanner.lua and SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS in ScanStore.lua.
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

-- Makes outside text safe to print: `|` would start a colour, texture or link, and a control byte
-- could start a second chat line.
BBB.ECHO_MAX = 20

-- Never cuts inside a UTF-8 character.
function BBB.SafeEcho(token, limit)
    token = tostring(token or ""):gsub("|", "")
    token = token:gsub("[%z\1-\31\127]+", " ")
    limit = tonumber(limit) or BBB.StoredBound(BBB.ECHO_MAX, 20)
-- A negative end index in `sub` counts from the tail and would keep nearly everything.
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

-- In tenths of an average letter, so that sums stay whole. A Korean syllable is 0.85 of the font size
-- wide in the game's Korean face, a small Latin letter 0.48; Chinese characters are a little wider.
-- Both start with one of the bytes 227 to 237.
local LETTER, WIDE = 10, 18

-- How much of a line a text takes, in letters. Colour and link codes take nothing, an icon one letter.
function BBB.LettersWide(text)
    text = tostring(text):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    text = text:gsub("|T.-|t", "#"):gsub("|A.-|a", "#"):gsub("|H.-|h", ""):gsub("|h", "")
    text = text:gsub("||", "|")
    local _, all = text:gsub("[^\128-\191]", "")
    local _, wide = text:gsub("[\227-\237]", "")
    return ((all - wide) * LETTER + wide * WIDE) / LETTER
end

-- A plain text cut on a character's edge to `letters` letters, the ellipsis included.
function BBB.ClipLetters(text, letters)
    if BBB.LettersWide(text) <= letters then return text end
    local room, out = math.floor(letters * LETTER + 0.5) - LETTER, {}
    for char in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        room = room - (char:find("^[\227-\237]") and WIDE or LETTER)
        if room < 0 then break end
        out[#out + 1] = char
    end
    return table.concat(out) .. "…"
end

-- For comparing names without case. `lower()` alone leaves accented and Cyrillic capitals.
function BBB.FoldCase(text)
    local fold = type(BBB.UI) == "table" and BBB.UI.FoldText or nil
    if type(fold) == "function" then return fold(text) end
    return text:lower()
end

-- Nil where the client answered with a secret. `type` still names its real type, but comparing,
-- calculating with or testing one raises. If the check itself raises, treat the value as secret.
function BBB.PlainValue(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    return value
end

function BBB.ClientInCombat()
    local lockdown = rawget(_G, "InCombatLockdown")
    if type(lockdown) ~= "function" then return false end
    local ok, inCombat = pcall(lockdown)
    return ok and BBB.PlainValue(inCombat) == true
end

-- Reports through the client's error handler and returns the fault.
function BBB.ClientFault(fault)
    local get = rawget(_G, "geterrorhandler")
    if type(get) == "function" then
        local ok, handler = pcall(get)
        if ok and type(handler) == "function" then pcall(handler, fault) end
    end
    return fault
end

-- Whether the player can really see `frame`. A shown flag does not prove it: another addon may keep
-- a game window shown but scaled to nothing, transparent or off the screen. `unread` is the answer
-- when the shown state cannot be read. The alpha, scale and position checks run on Retail and WoW
-- Forever only.
BBB.ON_SCREEN_ALPHA_FLOOR = 0.05
BBB.ON_SCREEN_SCALE_FLOOR = 0.1

local SCREEN = {}

function SCREEN.index(object, key) return object[key] end

-- False where the call raised or any answer is secret.
function SCREEN.plain(ok, a, b, c, d)
    if not ok then return false end
    if (a ~= nil and BBB.PlainValue(a) == nil) or (b ~= nil and BBB.PlainValue(b) == nil)
        or (c ~= nil and BBB.PlainValue(c) == nil) or (d ~= nil and BBB.PlainValue(d) == nil) then
        return false
    end
    return true, a, b, c, d
end

-- Nil where there is no such method, false where it raised or answered a secret, else true and the
-- answers.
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

-- Nil where the shown state cannot be read.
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

-- False only on a clear reading. The larger of the screen's size and `UIParent`'s counts as the
-- screen, because an addon may shrink `UIParent`.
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

-- Under `pcall` because it runs as this file loads: a raise would stop the whole addon. The secret
-- check comes first, since `tonumber` of a secret raises.
local function buildInterface(f)
    local _, _, _, iface = f()
    iface = tonumber(BBB.PlainValue(iface))
    -- Any other number would file a WoW Forever client under another edition.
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

-- ── Edition detection ──
--   WoW Forever runs the modern engine and may answer MAINLINE, so a lower interface number
--   overrules that. A client that cannot be identified counts as Classic, where most features stay
--   off.
local function retailClient(iface)
    local projectId = _G.WOW_PROJECT_ID
    if projectId == nil or _G.WOW_PROJECT_MAINLINE == nil then return false end
    if projectId ~= _G.WOW_PROJECT_MAINLINE then return false end
    if iface and math.floor(iface / 10000) < 10 then return false end
    return true
end

BBB.IS_RETAIL  = retailClient(BBB.INTERFACE)
BBB.IS_CLASSIC = not BBB.IS_RETAIL

-- Asked again until the client answers; only an answer is kept. The first one calls
-- `OnIdentitySettled`, so Core.lua can repair what it set up without it. Store the answer before
-- that call, because everything it runs asks again.
local function currentInterface()
    local iface = BBB.INTERFACE
    if iface then return iface end
    iface = interfaceNumber()
    if iface then
        BBB.INTERFACE = iface
        -- Other files read these two as plain fields, so correct them first.
        BBB.IS_RETAIL = retailClient(iface)
        BBB.IS_CLASSIC = not BBB.IS_RETAIL
        local settled = BBB.OnIdentitySettled
        if settled then pcall(settled, BBB) end
    end
    return iface
end

-- ── Kill switch: in-game prices ──
--   False hides every price source at once and deletes nothing. True grants nothing: Bridge.lua
--   still checks each delivery's expiry.
BBB.IN_GAME_PRICE_DELIVERY_ENABLED = true

-- ── Kill switch: farm documents ──
--   False refuses the desktop app's farm documents, so the data files shipped with the addon are
--   used.
BBB.FARM_DOCUMENTS_DELIVERY_ENABLED = true

-- ── The furthest expiry a price delivery may carry ──
--   Seven days, plus an hour for clocks that differ: the most the desktop app writes. A later stamp
--   is refused, so an edited file cannot keep prices open for good. AppData.lua may lower this but
--   never raise it.
local PRICE_WINDOW_HARD_MAX = 7 * 24 * 60 * 60 + 60 * 60

BBB.PRICE_WINDOW_MAX_SECONDS = BBB.PRICE_WINDOW_MAX_SECONDS or PRICE_WINDOW_HARD_MAX

function BBB.PriceWindowMaxSeconds()
    local v = BBB.StoredBound(BBB.PRICE_WINDOW_MAX_SECONDS, PRICE_WINDOW_HARD_MAX)
    if type(v) ~= "number" or v ~= v then return PRICE_WINDOW_HARD_MAX end
    if v > PRICE_WINDOW_HARD_MAX then return PRICE_WINDOW_HARD_MAX end
    if v < 0 then return 0 end
    return v
end

-- How long another player's shared scan may be shown. PeerPrices.lua caps it at three hours.
BBB.PEER_PRICE_WINDOW_SECONDS = BBB.PEER_PRICE_WINDOW_SECONDS or 3 * 60 * 60

-- How old a held price may be and still judge a listing without a search: the longest delivery
-- interval, eight hours, plus two.
BBB.HELD_VERDICT_MAX_AGE_SECONDS = 10 * 3600

-- The same for a price from BootyBayBroker Data: a daily file arrives up to 25 hours later, plus 11
-- for its review and the player's update.
BBB.HELD_VERDICT_DATA_MAX_AGE_SECONDS = 36 * 3600

-- On WoW Forever, a buyout below this percentage of its source's own level does not value the item.
-- The level needs at least this many listings.
BBB.PRICE_LOW_OUTLIER_PERCENT = BBB.PRICE_LOW_OUTLIER_PERCENT or 20
BBB.PRICE_LOW_OUTLIER_MIN_LISTINGS = BBB.PRICE_LOW_OUTLIER_MIN_LISTINGS or 10

-- A bait listing: the price above must hold this many times the bait's units, counting listings up
-- to this percentage dearer, and the gap must be at least this many price steps.
BBB.BAIT_WALL_RATIO = 10
BBB.BAIT_WALL_BAND_PERCENT = 5
BBB.BAIT_MIN_STEP_GRAINS = 3
-- Where only the player's own stock stands above it, more cheap units than this are a market, not a
-- bait.
BBB.BAIT_SOLE_MAX_RUN_UNITS = 20

-- Kill switch for the window, the auction house dock and the minimap button; the slash commands
-- stay. Here so it can be read even when the interface failed to load.
BBB.UI_SHELL_ENABLED = true

-- Which auction house this realm runs: "modern", "legacy" or "unknown". Never decide it by edition,
-- and never by one function's presence: clients with the modern house still have the legacy
-- functions. "unknown" turns every auction house action off, because a post to the wrong one costs
-- money.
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

-- Schema stamps of the saved envelopes. The desktop app skips an envelope stamped higher than it
-- knows, so raise one only when an older app cannot read the shape.
-- - PACKED, VARIANTS: written only when the app says it reads them
-- - LARGE: scans above SCAN_WHOLE_READ_ROWS, which an older app would otherwise cut short
BBB.SV_SCHEMA = 2
BBB.SCAN_SV_SCHEMA_PACKED = 3
BBB.SCAN_SV_SCHEMA_VARIANTS = 4
BBB.SCAN_SV_SCHEMA_LARGE = 5
BBB.SCAN_WHOLE_READ_ROWS = 200000

-- Whether tooltips use the modern data API. Classic clients publish `TooltipDataProcessor` but
-- never call it; only `GameTooltip.ProcessInfo` tells them apart. Every member Tooltip.lua uses is
-- checked, because this runs as the file loads.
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

-- Names shared with the website; change them on both sides.
local MAJOR_TO_VERSION = {
    [1] = "classic-era",
    [2] = "tbc",
    [3] = "wrath",
    [4] = "cata",
    [5] = "mists",
}

-- Interface major 1 is both Classic Era (1.13 to 1.15) and WoW Forever (1.60 and up).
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

local placedInterface, placedVersion

function BBB:GetGameVersion()
    -- Interface number first: WoW Forever may answer MAINLINE.
    local iface = currentInterface()
    if iface then
        if iface == placedInterface then return placedVersion end
        local v = versionForInterface(iface)
        if v then
            placedInterface, placedVersion = iface, v
            return v
        end
    end
    if BBB.IS_RETAIL then return "retail" end
    return "classic-era"
end

-- The interface number of a Classic client `GetGameVersion` cannot place and calls classic-era, or
-- nil. Lets a diagnostic say so.
function BBB:UnmappedInterface()
    if self.IS_RETAIL then return nil end
    local iface = currentInterface()
    if not iface then return nil end
    local major = math.floor(iface / 10000)
    if MAJOR_TO_VERSION[major] then return nil end
    return iface
end

-- `plain` is for `/bbb probe`, whose output is compared across languages.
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

-- ── Region, realm and faction keys ──
--   Test, arena and unknown region ids stay out on purpose: region is all an upload carries, so a
--   test realm's prices would mix with live ones.
local REGION_BY_ID = {
    [1] = "US", [2] = "KR", [3] = "EU", [4] = "TW", [5] = "CN",
    [41] = "US", [42] = "KR", [43] = "EU", [44] = "TW", [45] = "CN",
    [81] = "US", [82] = "KR", [83] = "EU", [84] = "TW", [85] = "CN",
}

-- WoW Forever's own region ids. 91, labelled US, is left out: no client has been seen to answer it.
local FOREVER_FAMILY_REGION_BY_ID = { [92] = "KR", [93] = "EU", [94] = "TW", [95] = "CN" }

local FOREVER_PTR_REGION_ID = 70

-- Installed by Identity.lua, which only the Retail and WoW Forever TOC loads; nil elsewhere.
local identityLadder

-- Installed by ForeverRegion.lua, which only WoW Forever loads. The second says whether a row calls the
-- realm id a normal world's.
local judgeRegion, normalRow

local foreverRowRegion, isPublicTestClient

-- An error here means no answer.
local function ladderAnswer(read, self, ...)
    local ok, answer = pcall(identityLadder[read], self, ...)
    if ok then return answer end
    return nil
end

-- The region the desktop app read from the install, for when the client's own id is unknown. Looked
-- up at call time because Bridge.lua loads later.
local function helperClientRegion()
    local f = BBB.HelperClientRegion
    if type(f) ~= "function" then return nil end
    local ok, region = pcall(f, BBB)
    if ok and (region == "US" or region == "EU" or region == "KR" or region == "TW") then
        return region
    end
    return nil
end

-- Any doubt counts as loaded.
local function policyLoaded()
    local f = BBB.CollectionPolicyAbsent
    if type(f) ~= "function" then return true end
    local ok, absent = pcall(f, BBB)
    return not (ok and absent == true)
end

-- WoW Forever's region when the client's id is unknown, and what gave it. The desktop app's answer
-- wins. Without the app's policy nothing can be uploaded, so only then may it be guessed from the
-- realm id in the player's GUID or from a family id. If those two disagree there is no region.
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

-- Looked up at call time because Bridge.lua loads later.
local function foreverRegionOpen(region)
    local f = BBB.ForeverRegionOpen
    if type(f) ~= "function" then return false end
    local ok, open = pcall(f, BBB, region)
    return ok and open == true
end

-- Taiwan's client can call itself Korean, and no realm id names a Hardcore realm. So ForeverRegion.lua
-- judges a WoW Forever answer that names either of the two, and every one of a Hardcore character
-- (`prefix`). The third result is false while the region is only supposed, and nil where nothing was
-- judged.
local function judgedRegion(code, via, prefix)
    if judgeRegion == nil or code == nil or (prefix ~= "HC-" and code ~= "KR" and code ~= "TW")
        or BBB:GetGameVersion() ~= "forever" then
        return code, via
    end
    return judgeRegion(code, via, prefix == "HC-")
end

-- Reading the member can raise, so it is read under `pcall` too.
local function readHardcoreActive(rules)
    return rules.IsHardcoreActive
end

-- What WoW Forever's client answers to "is this Hardcore": true, false, or nil for anything else.
local function hardcoreActive()
    local rules = _G.C_GameRules
    if type(rules) ~= "table" then return nil end
    local read, f = pcall(readHardcoreActive, rules)
    if not read or type(f) ~= "function" then return nil end
    local ok, active = pcall(f)
    active = BBB.PlainValue(active)
    if ok and type(active) == "boolean" then return active end
    return nil
end

-- Whether a WoW Forever character is Hardcore: the one place that decides. That answer is heard
-- first, and a no ends it. The rules that name the ruleset (`ForeverRuleset`) have to fit a yes where
-- they answer. Where it is neither they decide alone, but a realm with a row counts as its row says.
-- Nil for a yes that they deny.
local function saysHardcore()
    local active = hardcoreActive()
    if active == false then return false end
    local ruleset = BBB.ClientCall(BBB.ForeverRuleset, BBB)
    if active == nil then return ruleset == "hardcore" and not normalRow() end
    if ruleset == nil or ruleset == "hardcore" then return true end
    return nil
end

-- "HC-" on Hardcore, else "". All that is not plainly Hardcore counts as the normal ruleset
-- (docs/game-versions.md): a realm with a row is a normal one, and one without a row names no market.
local function foreverRulesetPrefix()
    return saysHardcore() and "HC-" or ""
end

-- Special-mode prefix. Hardcore and Season of Discovery run on the Vanilla client with
-- their own economies, so they key distinct regions. An absent API yields the base
-- region: on Era a missed prefix closes the upload lanes rather than redirecting one
-- (Era's only upload lanes need an explicit `SoD-`) and keeps the sweep in the plain
-- key's local store (LocalSweepOnlyMarket); failing closed on a missing API would shut the
-- live TBC and MoP lanes for nothing. Forever takes foreverRulesetPrefix's reading.
local function specialModePrefix()
    if not BBB.IS_CLASSIC then return "" end
    if BBB:GetGameVersion() == "forever" then return foreverRulesetPrefix() end
    local cgr = _G.C_GameRules
    if type(cgr) == "table" and type(cgr.IsHardcoreActive) == "function" then
        local ok, active = pcall(cgr.IsHardcoreActive)
        if ok and BBB.PlainValue(active) then return "HC-" end
    end
    -- Only on a real classic-era reading: TBC and MoP have the same API, and their scans would land
    -- in Season of Discovery's prices.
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
    -- "US" is a fallback for display only; uploads use `GetUploadRegionKey`, which refuses instead.
    local f = _G.GetCurrentRegion
    local ok, id = false, nil
    if type(f) == "function" then ok, id = pcall(f) end
    id = ok and BBB.PlainValue(id) or nil
    local code = id and REGION_BY_ID[id] or nil
    -- Must resolve as `GetUploadRegionKey` does, or delivered prices are looked up under the wrong
    -- region.
    if not code and (ok or identityLadder) and BBB:GetGameVersion() == "forever" then
        code = foreverRegionAfterId(id, isPublicTestClient())
    end
    local prefix = specialModePrefix()
    return prefix .. (judgedRegion(code, nil, prefix) or "US")
end

-- The desktop app also installs into test and beta clients, whose region ids look live. A client
-- without this call counts as live.
function isPublicTestClient()
    local f = _G.IsPublicTestClient
    if type(f) ~= "function" then return false end
    local ok, isPtr = pcall(f)
    return ok and BBB.PlainValue(isPtr) == true
end

-- Lets `/bbb status` tell this refusal from an unknown region.
function BBB:IsPublicTestClient()
    return isPublicTestClient()
end

-- The upload region, what gave it and `judgedRegion`'s third answer. It came from "id", "app",
-- "realm", "family", "conflict" (the client's id and its realm disagree) or "none", and where it is
-- judged also from "battlenet" or "language".
local function resolveUploadRegion()
    -- A test client uploads nothing: its realms are copies beside the live game.
    if isPublicTestClient() then return nil, "none" end
    local forever = BBB:GetGameVersion() == "forever"
    -- Until its build is read, a WoW Forever client that answers MAINLINE would upload as Retail.
    if identityLadder and BBB.INTERFACE == nil then return nil, "none" end
    local f, ok, id = _G.GetCurrentRegion, false, nil
    if type(f) == "function" then ok, id = pcall(f) end
    if not ok and not (identityLadder and forever) then
        return nil, "none"
    end
    id = ok and BBB.PlainValue(id) or nil
    local code, via = id and REGION_BY_ID[id] or nil, "id"
    if not code and forever then
        code, via = foreverRegionAfterId(id)
    end
    if not code then return nil, via == "conflict" and via or "none" end
    local prefix = specialModePrefix()
    local settled
    code, via, settled = judgedRegion(code, via, prefix)
    return prefix .. code, via, settled
end

local function uploadRegionKey()
    return (resolveUploadRegion())
end

-- Nil whenever the region is in doubt. Everything uploaded must be keyed by this.
function BBB:GetUploadRegionKey()
    return uploadRegionKey()
end

function BBB:RegionVia()
    local _, via = resolveUploadRegion()
    return via
end

--- Whether the region is only supposed, or its market has no name yet, which only WoW Forever's
--- Korea, Taiwan and Hardcore know. What is known then prices this game, and nothing is kept for
--- upload.
function BBB:RegionUnsettled()
    local _, _, settled = resolveUploadRegion()
    return settled == false
end

--- The `regionCertain` that stands beside `region` in what is saved for upload
--- (docs/wire-contract-forever.md): true in WoW Forever's Korea and Taiwan, and on its Hardcore realms, once
--- the region is settled, nil everywhere else.
function BBB:RegionCertain()
    local _, _, settled = resolveUploadRegion()
    return settled == true or nil
end

-- Call a client function that may be missing, replaced by another addon or raise. Returns false
-- alone when it cannot answer. A callable table is refused: that is another addon's hook.
local function clientCallAll(f, ...)
    if type(f) ~= "function" then return false end
    return pcall(f, ...)
end

-- The first result only: `tonumber(UnitLevel(...))` would take a second one as the number base.
local function clientCall(f, ...)
    local ok, first = clientCallAll(f, ...)
    if not ok then return nil end
    return first
end

BBB.ClientCall = clientCall
BBB.ClientCallAll = clientCallAll

-- An absent amount can mean zero. An amount the client keeps secret cannot.
function BBB.MailFieldsReadable(...)
    for i = 1, select("#", ...) do
        local value = select(i, ...)
        if BBB.PlainValue(value) == nil and type(value) ~= "nil" then return false end
    end
    return true
end

local function headerAnswer(ok, ...)
    if not ok then return false, false end
    local icon, paper, sender, subject, money, cod, days, items, read, returned, written, reply, gm = ...
    if not BBB.MailFieldsReadable(sender, subject, money, cod, items, returned, reply, gm) then return false, false end
    local left = BBB.PlainValue(days)
    return true, select("#", ...) < 2, BBB.PlainValue(icon), BBB.PlainValue(paper), sender, subject, money, cod, left,
        items, BBB.PlainValue(read), returned, BBB.PlainValue(written), reply, gm, left == nil and type(days) ~= "nil"
end

-- The last flag distinguishes a concealed date from an ordinary missing date.
function BBB.InboxHeader(index)
    return headerAnswer(clientCallAll(_G.GetInboxHeaderInfo, index))
end

--- A refusal by the client is remembered per build, since the next build may allow it.
function BBB.ClientBuild()
    local ok, _, build = clientCallAll(rawget(_G, "GetBuildInfo"))
    build = ok and tonumber((BBB.PlainValue(build))) or nil
    if build ~= nil and build >= 1 and build < 2 ^ 31 and build == math.floor(build) then return build end
    return nil
end

-- On WoW Forever `UnitName` returns name and surname, and the first may already hold both. On every
-- other client the second is the realm.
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
    -- A secret surname is unreadable, not missing: the first name alone would be another
    -- character's record.
    if identityLadder and version == "forever" and answered ~= nil and surname == nil then
        return nil
    end
    if version ~= "forever" or type(surname) ~= "string" or surname == "" then
        -- Full names are unique in a region, first names are not. If a character with this first
        -- name is known to have a surname, this reading is incomplete.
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

-- Rejects what a client answers for a character it cannot name yet, so nothing is saved under it.
-- A first name and a surname in Korean or Chinese letters, of three bytes each, take over 64.
local CHARACTER_NAME_MAX_BYTES = 96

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

-- For `/bbb perf`: when each waiting timer is due, and how many were ever armed. Past times are
-- dropped at a read and once the list has grown to `room`.
local timerSeam = { due = {}, armed = 0, room = 16, at = false }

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
    timerSeam.room = kept < 8 and 16 or 2 * kept
    return kept
end

-- Arm a timer and say whether the client took it, so a caller can undo a flag it set first.
-- `C_Timer` may have been replaced by another addon.
local function clientAfter(delay, fn)
    if type(fn) ~= "function" then return false end
    local n = tonumber(delay)
    -- NaN passes every comparison, and an infinite delay never fires.
    if n == nil or n ~= n or n < 0 or n == math.huge then return false end
    local timer = rawget(_G, "C_Timer")
    if type(timer) ~= "table" then return false end
    local read, after = pcall(function() return timer.After end)
    if not read or type(after) ~= "function" then return false end
    -- The parentheses keep only pcall's first result.
    local armed = (pcall(after, n, fn))
    if armed then
        timerSeam.armed = timerSeam.armed + 1
        local now = clientNow()
        if now then
            local due = timerSeam.due
            if #due >= timerSeam.room then pruneDue(now) end
            due[#due + 1], timerSeam.at = now + n, now
        end
    end
    return armed
end

BBB.ClientAfter = clientAfter

--- Timers armed through `ClientAfter`: how many still wait, and how many in all.
function BBB.ClientAfterCounts()
    -- With no clock to read, count from when the last timer was armed.
    local now = clientNow() or timerSeam.at
    return now and pruneDue(now) or 0, timerSeam.armed
end

-- ── Files newer than the TOC the client read ──
--   A client may keep an older TOC in memory; `/bbb status` says so.
local filesNewer = type(manifestVersion) == "string" and manifestVersion ~= ""
    and manifestVersion ~= BBB.PACKAGE_VERSION and BBB.PACKAGE_VERSION or nil

function BBB.FilesNewerThanManifest()
    return filesNewer
end

function BBB.LoadedManifestVersion()
    if type(manifestVersion) == "string" and manifestVersion ~= "" then return manifestVersion end
    return nil
end

-- Nil where the client gives no faction. "Neutral" is a real answer for a young Pandaren, so it
-- must never stand in for a missing one.
function BBB:GetUploadFaction()
    local faction = BBB.PlainValue(clientCall(_G.UnitFactionGroup, "player"))
    -- "Neutral" is real only where Pandaren exist.
    if identityLadder then
        if faction == "Alliance" or faction == "Horde" then return faction end
        if faction == "Neutral" and clientCall(self.GetGameVersion, self) == "retail" then
            return faction
        end
        return nil
    end
    -- Any other type would raise when joined into a key.
    if type(faction) == "string" then return faction end
    return nil
end

-- "Neutral" here may also mean unreadable, so callers accept only Alliance or Horde.
function BBB:GetFactionKey()
    return self:GetUploadFaction() or "Neutral"
end

-- The realm calls answer "" as readily as nil before login settles.
local function nonEmptyString(v)
    if type(v) == "string" and v ~= "" then return v end
    return nil
end

-- The client's own normalized spelling drops spaces, hyphens and periods but keeps apostrophes
-- ("Twilight'sHammer").
local function normalizedRealmFrom(v)
    if type(v) ~= "string" then return nil end
    return nonEmptyString((v:gsub("[%s%-%.]", "")))
end

-- WoW Forever realms by the id in a player's GUID ("Player-<id>-<hex>"). Some client builds name no
-- realm for a whole session while the GUID still carries its id.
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
    KR = {
        [6785] = "CAMWOW KR1 Realm 2 PvP",
    },
    TW = {
        [6871] = "CAMWOW TW4 Realm 1 PvE",
        [6872] = "CAMWOW TW4 Realm 2 PvP",
    },
}

-- Kept while the client hides the GUID: one Lua session is one character.
local heldRealmId, lastGuid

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

-- The region of the shipped row that has this realm id.
function foreverRowRegion()
    local id = realmIdNow()
    if id == nil then return nil end
    for region, rows in pairs(FOREVER_REALM_BY_GUID_ID) do
        if rows[id] ~= nil then return region end
    end
    return nil
end

-- For `/bbb probe`; changes nothing it reads.
function BBB:RegionRealmId()
    if self:GetGameVersion() ~= "forever" then return nil end
    local guid = BBB.PlainValue(clientCall(_G.UnitGUID, "player"))
    return type(guid) == "string" and guidRealmId(guid) or heldRealmId
end

-- The normalized realm name, or nil for what is no name: digits only (a client has answered a realm
-- id) or a placeholder word.
local REALM_NAME_MAX_BYTES = 64
local NOT_REALM_NAMES = { unknownrealm = true, unknown = true, realm = true }

function BBB.PlausibleRealmName(v)
    v = BBB.PlainValue(v)
    if type(v) ~= "string" or #v > REALM_NAME_MAX_BYTES then return nil end
    -- A control byte or a key separator ("/", "|", ":") is in no realm name. Bytes above 127 are
    -- letters of other scripts.
    if v:find("[^%w '%-%.%(%)\128-\255]") then return nil end
    local name = normalizedRealmFrom(v)
    if not name then return nil end
    local bare = name:gsub("%p", "")
    if bare == "" or bare:find("^%d+$") or NOT_REALM_NAMES[bare:lower()] then return nil end
    return name
end

-- ForeverRegion.lua adds to this table, and Identity.lua takes it off `BBB` when it loads.
BBB._identityShared = {
    rows = FOREVER_REALM_BY_GUID_ID,
    realmId = realmIdNow,
    saysHardcore = saysHardcore,
    -- Battle.net's number for an account. 91 counts here, since the Americas are never taken from it
    -- alone: it only confirms what the client says.
    regionOf = function(id)
        return REGION_BY_ID[id] or FOREVER_FAMILY_REGION_BY_ID[id] or id == 91 and "US" or nil
    end,
    judge = function(judge, row) judgeRegion, normalRow = judge, row end,
    install = function(ladder) identityLadder = ladder end,
}

-- The realm to file uploads under, or nil until the client names it: a placeholder would stay in
-- the realm registry for good. `GetNormalizedRealmName` is nil before login and between loading
-- screens, so the display name is normalized to the same spelling.
function BBB:GetUploadRealmName()
    if identityLadder then return ladderAnswer("upload", self) end
    return nonEmptyString(BBB.PlainValue(clientCall(_G.GetNormalizedRealmName)))
        or normalizedRealmFrom(BBB.PlainValue(clientCall(_G.GetRealmName)))
end

-- May also be a realm remembered from before. For local keys and price lookups, never an upload.
function BBB:GetKnownRealmName()
    if identityLadder then return ladderAnswer("known", self) end
    return self:GetUploadRealmName()
end

-- For display and local lookups only. Anything saved or uploaded uses `GetUploadRealmName`.
function BBB:GetRealmName()
    return self:GetKnownRealmName() or "UnknownRealm"
end

-- The realm as players see it ("Twisting Nether"), or nil. The other accessors answer the
-- normalized "TwistingNether".
function BBB:GetDisplayRealmName()
    if identityLadder then return ladderAnswer("display", self) end
    local name = BBB.PlainValue(clientCall(_G.GetRealmName))
    if type(name) == "string" and not name:match("^%s*$") then return name end
    return nil
end

local IDENTITY_PARTS = {
    { part = "realm", accessor = "GetUploadRealmName" },
    { part = "region", accessor = "GetUploadRegionKey" },
    { part = "faction", accessor = "GetUploadFaction" },
    { part = "name", accessor = "GetPlayerName" },
}
-- Pandaren exist on Retail and Mists of Pandaria.
local NEUTRAL_FACTION_VERSIONS = { retail = true, mists = true }

local function factionNamed(self, value)
    if value == "Alliance" or value == "Horde" then return true end
    return value == "Neutral"
        and NEUTRAL_FACTION_VERSIONS[clientCall(self.GetGameVersion, self)] == true
end

--- How well this character's identity is known; `fresh` asks past a remembered miss.
--- - realm: "first-hand", "recalled", "conflict" or "unresolved"
--- - source: "client", "guid", "client+guid", "witness" (saved record), "legacy" (older stores) or
---   nil
--- - note: "moved", "mismatch", "uncorroborated", "unnamed", "region" (only supposed) or nil
--- - missing: which of realm, region, faction and name cannot key an upload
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

-- Server time in seconds, or nil. A client can answer 0, which is true in Lua and would pass every
-- `if not now` check.
local function clockFrom(f)
    if type(f) ~= "function" then return nil end
    local ok, seconds = pcall(f)
    if not ok then return nil end
    seconds = BBB.PlainValue(seconds)
    -- `> 0` also rejects NaN.
    if type(seconds) == "number" and seconds > 0 and seconds < huge then return seconds end
    return nil
end

function BBB:ServerNow()
    return clockFrom(_G.GetServerTime) or clockFrom(_G.time)
end

-- The server's clock and the PC's, which `ServerNow` falls back to, may be some seconds apart.
local CLOCKS_APART_SECONDS = 60

-- Whether a kept time can be one that has been. `ServerNow` may have read a wrong PC clock when it was
-- kept, and one ahead of the clock now would outrank everything that comes until then.
function BBB:HasPassed(at)
    if type(at) ~= "number" then return false end
    local now = self:ServerNow()
    return now == nil or at <= now + CLOCKS_APART_SECONDS
end

-- Uses `self` so a copy of the addon table can redirect it.
function BBB:GetRealmKey()
    local realm = self:GetRealmName()
    if self.IS_CLASSIC then
        return realm .. "-" .. self:GetFactionKey()
    end
    return realm
end

-- The key the website files tasks under: always with the faction. `GetRealmKey` drops it on Retail,
-- where both factions share one auction house.
function BBB:GetMarketKey()
    return self:GetRealmName() .. "-" .. self:GetFactionKey()
end

-- Tasks name a character by its base region, without the Hardcore or Season of Discovery prefix, as
-- the website does.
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

-- For example "US/Atiesh-Alliance"; the desktop app writes prices under the same key.
function BBB:GetDataKey()
    return self:GetRegionKey() .. "/" .. self:GetRealmKey()
end

-- ── What can be uploaded ──
--   Must match what the desktop app and the website accept. A client that is not supported must not
--   collect data nobody can take.
local function isBaseRegion(region)
    return region == "US" or region == "EU"
end

local function isCharacterRegion(region)
    return region == "US" or region == "EU" or region == "KR" or region == "TW"
end

-- WoW Forever's lanes: US and EU, KR and TW while the website has opened them, and Hardcore
-- (`HC-US`) while the desktop app says that it carries it.
local function isForeverUploadRegion(region)
    return isBaseRegion(region) or foreverRegionOpen(region)
end

-- The ordinary scan protocol. Retail uses its own record and notice gate.
function BBB:IsScanUploadSupported(region)
    local version = self:GetGameVersion()
    region = region or self:GetUploadRegionKey()
    if not region then return false end
    if version == "tbc" or version == "mists" then
        return isBaseRegion(region)
    end
    if version == "forever" then return isForeverUploadRegion(region) end
    return version == "classic-era" and (region == "SoD-US" or region == "SoD-EU")
end

--- Whether a WoW Forever realm is a Hardcore one. The desktop app and the website tell it the same
--- way: by the end of its name alone.
function BBB.IsHardcoreRealm(realm)
    return type(realm) == "string" and BBB.FoldCase(realm):find("hardcore$") ~= nil
end

--- The region that keys what is saved of a WoW Forever realm: `HC-US` for a Hardcore one, `US` for
--- any other. What goes to the website carries `US` for both.
function BBB.ForeverRegionKey(region, realm)
    if type(region) ~= "string" or region:find("^HC%-") or not BBB.IsHardcoreRealm(realm) then
        return region
    end
    return "HC-" .. region
end

-- A WoW Forever character on the Hardcore ruleset (an `HC-` upload region), a market of its own.
-- `ForeverRegionOpen` says whether anything of it may be shared. Re-read on every call.
function BBB:IsForeverHardcore()
    if clientCall(self.GetGameVersion, self) ~= "forever" then return false end
    local region = clientCall(self.GetUploadRegionKey, self)
    return type(region) == "string" and region:find("^HC%-") ~= nil
end

-- The same without a known region. A session's normal-market records are withdrawn only on this
-- clear answer.
function BBB:ForeverRulesetHardcore()
    if clientCall(self.GetGameVersion, self) ~= "forever" then return false end
    return foreverRulesetPrefix() == "HC-"
end

-- Whether the game plainly says that the character is not Hardcore. No answer says nothing, nor do two
-- that contradict each other.
function BBB:ForeverRulesetNormal()
    if clientCall(self.GetGameVersion, self) ~= "forever" then return false end
    local active, ruleset = hardcoreActive(), BBB.ClientCall(BBB.ForeverRuleset, BBB)
    return active ~= true and ruleset ~= "hardcore" and (active == false or ruleset ~= nil)
end

-- Whether `key` names the region that Korea and Taiwan are told apart by now. The one supposed when
-- the key was made may have been the other.
local function regionAgrees(key)
    if judgeRegion == nil or not (foreverRegionOpen("KR") or foreverRegionOpen("TW")) then
        return true
    end
    local keyed = key:match("^HC%-(%u%u)") or key:match("^(%u%u)")
    if keyed ~= "KR" and keyed ~= "TW" then return true end
    local here = baseCharacterRegion(uploadRegionKey())
    return here == keyed or (here ~= "KR" and here ~= "TW")
end

-- Whether `key` fits the ruleset and the region the client reports now. Ask before every saved
-- write: a character may turn out to be Hardcore, or Taiwanese, after the session was keyed.
function BBB:RulesetAgrees(key)
    if clientCall(self.GetGameVersion, self) ~= "forever" or type(key) ~= "string" then
        return true
    end
    local keyed = key:find("^HC%-") ~= nil
    return keyed == (foreverRulesetPrefix() == "HC-") and regionAgrees(key)
end

function BBB:IsCharacterUploadSupported(region)
    local version = self:GetGameVersion()
    region = region or self:GetUploadRegionKey()
    if not region then return false end
    if version == "retail" or version == "tbc" or version == "mists" then
        return isCharacterRegion(region)
    end
    if version == "forever" then return isForeverUploadRegion(region) end
    local sodRegion = string.match(region, "^SoD%-(.+)$")
    return version == "classic-era" and sodRegion ~= nil and isCharacterRegion(sodRegion)
end

-- WoW Forever's Black Market is not recorded: BlackMarket.lua does not load there.
function BBB:IsBmahUploadSupported(region)
    local version = self:GetGameVersion()
    region = region or self:GetUploadRegionKey()
    if not region then return false end
    if version == "retail" then return isCharacterRegion(region) end
    return version == "mists" and isBaseRegion(region)
end

-- Whether the website has prices for this edition and region. Must match `wire_price_version` in
-- the desktop app's protocol.rs.
function BBB:HasPricePool(region)
    local version = self:GetGameVersion()
    region = region or self:GetUploadRegionKey()
    if not region then return false end
    if version == "retail" then return isCharacterRegion(region) end
    if version == "tbc" or version == "mists" then return isBaseRegion(region) end
    -- Also gates prices from the player's own scan (ScanPrices.lua).
    if version == "forever" then return isForeverUploadRegion(region) end
    local sodRegion = string.match(region, "^SoD%-(.+)$")
    return version == "classic-era" and sodRegion ~= nil and isBaseRegion(sodRegion)
end

-- The one gate for showing price settings and status. It promises nothing: a price still needs an
-- open delivery or scan. `region` does not change which edition is asked about, so never pass a
-- saved realm's.
function BBB:CanReceivePriceDelivery(region)
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then return false end
    return self:HasPricePool(region)
end

-- Markets whose prices do not come from the website, where the player's own scan still prices
-- tooltips: plain and Hardcore Era, WoW Forever in KR and TW until the website opens them, and WoW
-- Forever's Hardcore until the desktop app carries it, while the switch here is on. Such a scan
-- never leaves this PC. Era needs an interface number too, because a client that names no build also
-- reads as Era.
if BBB.HARDCORE_OWN_SCAN_ENABLED == nil then BBB.HARDCORE_OWN_SCAN_ENABLED = true end
function BBB:LocalSweepOnlyMarket(region)
    local version = self:GetGameVersion()
    region = region or self:GetUploadRegionKey()
    if type(region) ~= "string" then return false end
    if version == "forever" then
        local hardcore = region:match("^HC%-(%u%u)$")
        if hardcore then
            return self.HARDCORE_OWN_SCAN_ENABLED == true and isCharacterRegion(hardcore)
                and not foreverRegionOpen(region)
        end
        return (region == "KR" or region == "TW") and not foreverRegionOpen(region)
    end
    if version ~= "classic-era" or not currentInterface() then return false end
    return isCharacterRegion(region:match("^HC%-(%u%u)$") or region)
end

-- On Retail the player's local summary stands beside the delivered prices. An interface
-- number is required because a WoW Forever client can look like Retail until it answers.
function BBB:RetailOwnScanMarket(region)
    if not currentInterface() or self:GetGameVersion() ~= "retail" then return false end
    region = region or self:GetUploadRegionKey()
    return type(region) == "string" and isCharacterRegion(region)
end

-- The modern client paces searches itself, so no count of them ends a visit there.
function BBB:AHVisitUncounted()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end

-- Off, so on Retail the player's own press asks for the account's one whole-market read.
BBB.RETAIL_AUTOSCAN_DEFAULT = false

-- Whether a scan can run here at all. What may run right now is `ScanSweepAllowed`.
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

-- Why a post under the min price is skipped, in the word the receipt carries to the website.
BBB.AH_SKIP_REASON_BELOW_MIN = "below_min"

-- Not translated: the locales may be missing too.
BBB.LIBS_MISSING_MESSAGE = "|cffff5555BootyBayBroker:|r embedded libraries missing"
    .. " — run the packager or fetch Libs/ (see addon/Libs/README.md)."

-- Every TOC's `## AddonCompartmentFunc:` names this global. It lives here because Core.lua stops
-- early when the libraries are missing. Under `pcall`, since it runs inside Blizzard's click
-- handler.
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
        if type(BBB.LootSessionShiftClick) == "function" and BBB.LootSessionShiftClick() then return end
        local toggle = rawget(_G, "BBB_ToggleWindow")
        if type(toggle) == "function" and toggle() then return end
        BBB:OnSlashCommand("status")
    end)
end

-- Named by `## AddonCompartmentFuncOnEnter:` and `OnLeave:` in every TOC.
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

-- ── Professions: limits ──
--   Large enough for a maxed character with every expansion. Cutting a real account short would
--   make the website's craft queue change from login to login. Change them only against the saved
--   file's budget (Collectors.lua).
BBB.PROFESSIONS_MAX_RECIPES_PER_CHARACTER = 2500
BBB.PROFESSIONS_MAX_SKILL_LINES = 24
-- Bytes: seven digits and a comma per recipe. On Classic clients and WoW Forever one line holds a
-- whole profession, so each line may use the whole budget.
BBB.PROFESSIONS_MAX_RECIPE_CHARS = BBB.PROFESSIONS_MAX_RECIPES_PER_CHARACTER * 8

-- The website's own limit.
BBB.PROFESSIONS_MAX_COOLDOWNS_PER_LINE = 8

-- Kill switch: false stops capture and storage. True gives no consent.
if BBB.PROFESSIONS_UPLOAD_ENABLED == nil then BBB.PROFESSIONS_UPLOAD_ENABLED = true end

-- A `qty` entry is a recipe key plus ":<n>", hence twice the size.
BBB.PROFESSIONS_MAX_SLOT_CHARS = BBB.PROFESSIONS_MAX_RECIPE_CHARS
BBB.PROFESSIONS_MAX_QTY_CHARS = BBB.PROFESSIONS_MAX_RECIPE_CHARS * 2

-- A profession row costs about thirty client calls, a scan row one, so fewer rows fit a turn. The
-- row limit covers a client without a readable clock.
BBB.PROFESSIONS_ROWS_PER_TICK = 10
BBB.PROFESSIONS_WORK_BUDGET_MS = 2

-- How often a list that changes while it is read (search box, filter, collapsed header) may start
-- over. After that the rows are kept under an `unknown` view.
BBB.PROFESSIONS_MAX_SWEEP_RESTARTS = 3

-- Hours, used by WorkflowPlan.lua when the client names no durations. Legacy houses differ (Era
-- 2/8/24, Wrath and later 12/24/48), so they have no row here and the post is refused instead of
-- showing a wrong time.
BBB.AUCTION_DURATIONS = {
    modern = { short = 12, medium = 24, long = 48 },
}

-- ── Which formats this build reads ──
--   Saved for the desktop app, so it never sends a newer body than this build knows. It reads a
--   missing list as {1}.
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

-- Fresh tables, since the caller saves them.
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

-- True when the saved declaration changed; the desktop app sees it after the next /reload. Nil
-- without a database.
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
    -- No stamp is better than a wrong one: the desktop app drops an invalid stamp.
    local stamped = nil
    if type(self.ServerNow) == "function" then
        local answered, now = pcall(self.ServerNow, self)
        if answered and type(now) == "number" and now > 0 then stamped = now end
    end
    store.writtenAt = stamped
    return true
end

-- ── Labels for the website's codes ──
local WORKFLOW_ENUM_LABELS = {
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
}

-- Nil for an unknown code, never the code itself.
function BBB.WorkflowEnumLabel(vocabulary, code)
    local labels = WORKFLOW_ENUM_LABELS[vocabulary]
    if type(labels) ~= "table" then return nil end
    local resolver = labels[code]
    if type(resolver) ~= "function" then return nil end
    local ok, label = pcall(resolver)
    if not ok or type(label) ~= "string" then return nil end
    return label
end

-- Up to two sentences on tasks that are not shown: some need a newer addon, others had an action
-- this build refused.
function BBB:WorkflowUndisplayableText(state)
    local lines = {}
    if type(state) ~= "table" then return lines end
    local blocked = tonumber(state.blockedTasks) or 0
    local hidden = tonumber(state.undisplayableTasks) or 0
    -- `undisplayableTasks` includes the blocked ones.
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

-- ── Crafting: limits for reading recipes ──

-- Recipes for the whole account. Each is saved as one string: as numbers they would use several
-- times more of the 262,143 constants Lua allows in the saved file.
BBB.PROFESSIONS_MAX_OBSERVED_SCHEMATICS = 2000

-- More than eight reagents means the recipe was misread, and a wrong list would price a craft
-- wrongly. The website has the same limit.
BBB.PROFESSIONS_MAX_SCHEMATIC_REAGENTS = 8

-- The modern list includes recipes not learnt and ignores filters, so an unbounded walk would
-- freeze the client.
BBB.PROFESSIONS_MAX_IDS_SCANNED_PER_LINE = 4000

-- Recipes sampled to see whether this client says which are learnt.
BBB.PROFESSIONS_LEARNED_PROBE_ROWS = 16
-- ── Item locations: limits ──
--   Change them only against the saved file's budget (Collectors.lua).

-- Items per character. Past it the location is marked partial and truncated.
BBB.LOCATIONS_MAX_KEYS_PER_CHARACTER = BBB.LOCATIONS_MAX_KEYS_PER_CHARACTER or 3000

-- Past it the oldest capture is dropped, never the current character's.
BBB.LOCATIONS_MAX_CHARACTERS = BBB.LOCATIONS_MAX_CHARACTERS or 20

-- The website's limit on items whose variant the item key cannot express.
BBB.LOCATIONS_MAX_AMBIGUOUS_KEYS = BBB.LOCATIONS_MAX_AMBIGUOUS_KEYS or 64

-- The same pacing as Scanner.lua's: one sweep costs several times a walk of bags and bank.
BBB.LOCATIONS_ROWS_PER_TICK = BBB.LOCATIONS_ROWS_PER_TICK or 500
BBB.LOCATIONS_WORK_BUDGET_MS = BBB.LOCATIONS_WORK_BUDGET_MS or 2

-- ── Crafting: limits for casting ──

-- Casts one press may ask for. Whether `DoTradeSkill(index, casts)` needs one press per cast is not
-- known on Classic and Retail, so they ask for one. WoW Forever asks for the whole batch, up to
-- CRAFT_QUEUE_MAX_QTY.
BBB.CRAFT_CASTS_PER_CONFIRM_UNRECORDED = 1
BBB.CRAFT_CASTS_PER_CONFIRM_BY_FLAVOR = BBB.CRAFT_CASTS_PER_CONFIRM_BY_FLAVOR or {
    Vanilla = 1,
    TBC = 1,
    Mists = 1,
    Mainline = 1,
    Forever = 1000,
}

function BBB:CraftCastCeilingFor(flavorKey)
    local cells = self.CRAFT_CASTS_PER_CONFIRM_BY_FLAVOR
    local unrecorded = tonumber(self.CRAFT_CASTS_PER_CONFIRM_UNRECORDED) or 1
    if type(cells) ~= "table" or type(flavorKey) ~= "string" then return unrecorded end
    -- AppData.lua can overwrite the table, and this number goes to the client as a batch size.
    local n = cells[flavorKey]
    if type(n) ~= "number" or n ~= n or n < 1 or n >= math.huge
        or n ~= math.floor(n) then
        return unrecorded
    end
    return n
end

--- Core.lua calls this once Actions.lua has loaded, which knows the edition's key.
function BBB:ApplyCraftCastCeiling()
    local flavorKey = nil
    if type(self.ActionFlavorKey) == "function" then
        local ok, value = pcall(self.ActionFlavorKey, self)
        if ok and type(value) == "string" then flavorKey = value end
    end
    local casts = self:CraftCastCeilingFor(flavorKey)
    self.CRAFT_MAX_CASTS_PER_CONFIRM = casts
    return casts
end

-- Until Core.lua has placed the client.
BBB.CRAFT_MAX_CASTS_PER_CONFIRM = BBB:CraftCastCeilingFor(nil)

-- Rows to look on either side of a remembered list position. The client renumbers the list on every
-- filter, and a recipe further away means the list changed, so the click refuses.
BBB.CRAFT_INDEX_RESCAN_WINDOW = BBB.CRAFT_INDEX_RESCAN_WINDOW or 25

-- Seconds to wait for a craft's result, on top of its cast time. Passing it does not mean the craft
-- was refused: a slow one must not be recorded as failed.
BBB.CRAFT_OBSERVE_TIMEOUT = BBB.CRAFT_OBSERVE_TIMEOUT or 15

-- Seconds added per further cast when the client gives no cast time.
BBB.CRAFT_OBSERVE_PER_CAST = BBB.CRAFT_OBSERVE_PER_CAST or 5

-- ── Crafting: profit ──
--   The auction cut in basis points: 5%, or 15% at a goblin house, used only where the open house
--   reads as neutral.
BBB.CRAFT_AH_CUT_BPS = 500
BBB.CRAFT_AH_CUT_NEUTRAL_BPS = 1500

-- ── Limits of the stores the player owns ──
--   Kept on this PC and never uploaded. Change them only against the saved file's budget
--   (Collectors.lua).
--   - what the player wrote (lists, rules, queues, history, settings) is never dropped: past the
--     limit a new entry is refused, with a message
--   - what the game can show again may be dropped

-- Shopping lists. The website has the same limit per list.
BBB.SHOPPING_LOCAL_LISTS_MAX = 50
BBB.SHOPPING_LOCAL_LINES_PER_LIST_MAX = 150
BBB.SHOPPING_LOCAL_LINES_TOTAL_MAX = 1500
-- The name counts bytes: an accented or Cyrillic letter takes two.
BBB.SHOPPING_LOCAL_MAX_QTY = 99999
BBB.SHOPPING_LOCAL_NAME_MAX_BYTES = 48

-- The most copper a player may type. Must equal WORKFLOW_MAX_TASK_MONEY_COPPER in WorkflowPlan.lua,
-- or a stored figure could be refused when used.
BBB.LOCAL_MAX_MONEY_COPPER = 50000000000

BBB.WAREHOUSE_MAX_RULES = 100

-- Items the player keeps off the bag space list.
BBB.BAG_SPACE_MAX_KEPT = 200

-- Items hidden from the Auctioning tab's bags list.
BBB.AUCTION_HIDDEN_MAX = 200

-- Past the limit a new lock is refused, but one that follows a stack which took locked units is
-- always kept. A longer link is not stored.
BBB.ITEM_LOCK_MAX = 200
BBB.ITEM_LOCK_LINK_MAX_BYTES = 255
-- For a player who never set the switch.
BBB.ITEM_LOCK_DEFAULT = false
-- Putting locked stacks back after the game's sort: how long after a sort it may act, how many
-- moves it may make, and when it gives up. After this many rounds in a row, each started within
-- BREAKER_SECONDS of its own last move, it rests for BREAKER_REST_SECONDS.
BBB.ITEM_LOCK_RETURN_SECONDS = 15
BBB.ITEM_LOCK_RETURN_MOVES_PER_LOCK = 2
BBB.ITEM_LOCK_RETURN_MOVES_EXTRA = 4
BBB.ITEM_LOCK_BREAKER_WINDOWS = 3
BBB.ITEM_LOCK_BREAKER_SECONDS = 2
BBB.ITEM_LOCK_BREAKER_REST_SECONDS = 60
-- After a loading screen the bags may arrive late, so a locked item missing this soon is not
-- treated as gone.
BBB.ITEM_LOCK_WORLD_GRACE_SECONDS = 15
-- Records in the character's saved file what the client did around locked items.
BBB.ITEM_LOCK_TRACE_ENABLED = true

-- The terms an item was last posted at, per market. The least recently used goes first.
BBB.AUCTIONING_TERMS_MAX_PER_MARKET = 300
BBB.AUCTIONING_TERMS_MAX_MARKETS = 10

-- One packed string per character, rebuilt from that character's own data at its next login. The
-- CHARS limits are bytes.
BBB.DASHBOARD_ROLLUP_MAX_CHARACTERS = 50
BBB.DASHBOARD_ROLLUP_MAX_CHARS = 8192
BBB.LOCAL_ITEMS_MAX_CHARACTERS = 50
BBB.LOCAL_ITEMS_MAX_CHARS = 65536

BBB.CRAFT_QUEUE_MAX_ROWS = 100
BBB.CRAFT_QUEUE_MAX_QTY = 1000

-- The recipes this character knows, one string per profession.
BBB.CRAFT_KNOWN_MAX_LINES = BBB.PROFESSIONS_MAX_SKILL_LINES
BBB.CRAFT_KNOWN_MAX_CHARS = BBB.PROFESSIONS_MAX_RECIPE_CHARS

-- The same for the account's other characters.
BBB.RECIPES_KNOWN_MAX_CHARACTERS = 20
BBB.RECIPES_KNOWN_MAX_LINES = BBB.PROFESSIONS_MAX_SKILL_LINES
BBB.RECIPES_KNOWN_MAX_CHARS = BBB.PROFESSIONS_MAX_RECIPE_CHARS

-- What merchants charge for reagents.
BBB.VENDOR_PRICES_MAX = 300

-- What the game's windows showed for the leveling route. The oldest goes first.
BBB.LEVELING_MAX_LINES = 16
BBB.LEVELING_TRAINER_MAX = 400
BBB.LEVELING_HELD_MAX_BYTES = 900

-- What the player sold to merchants. Never dropped: at the limit a new sale is not recorded and the
-- view says so.
BBB.VENDOR_HISTORY_MAX = 1500
BBB.VENDOR_HISTORY_MAX_NAMES = 400
BBB.VENDOR_HISTORY_MAX_MERCHANTS = 400

-- WoW Forever: how old the last sighting of an unpriced variant may be and still raise the vendor
-- warning; 0 turns that off.
BBB.VENDOR_SEEN_WARN_MAX_AGE_SECONDS = 14 * 86400

-- The two stores used without the desktop app have their limits in Ledger.lua and ScanStore.lua.

-- ── Live slots ──
--   The most copies of AppData.lua the addon can load during a session. The desktop app says how
--   many it keeps; more than this is refused.
BBB.LIVE_SLOT_COUNT = 72
BBB.LIVE_SLOT_COUNT_CLASSIC = 24

-- ── The Market browser's limits ──

-- Per turn: milliseconds, the larger budget of the first build (out of combat only), and rows where
-- the client has no clock. Longer views than SYNC_SORT_ROWS are sorted over several turns.
BBB.MARKET_WORK_BUDGET_MS = BBB.MARKET_WORK_BUDGET_MS or 2
BBB.MARKET_FIRST_BUILD_BUDGET_MS = BBB.MARKET_FIRST_BUILD_BUDGET_MS or 4
BBB.MARKET_ROWS_PER_TURN = BBB.MARKET_ROWS_PER_TURN or 256
BBB.MARKET_SYNC_SORT_ROWS = BBB.MARKET_SYNC_SORT_ROWS or 4000

-- Item names come from the server. These bound how many are asked for and awaited, and how often
-- arriving ones may sort the list again.
BBB.MARKET_NAME_READS_PER_TURN = BBB.MARKET_NAME_READS_PER_TURN or 400
BBB.MARKET_NAME_REQUESTS_PER_TURN = BBB.MARKET_NAME_REQUESTS_PER_TURN or 40
BBB.MARKET_NAMES_IN_FLIGHT = BBB.MARKET_NAMES_IN_FLIGHT or 200
BBB.MARKET_NAME_TIMEOUT_SECONDS = BBB.MARKET_NAME_TIMEOUT_SECONDS or 10
BBB.MARKET_NAME_RESORT_SECONDS = BBB.MARKET_NAME_RESORT_SECONDS or 1

-- Seconds with no Market shown before a model of at least MARKET_RELEASE_MIN_ROWS rows
-- lets its arrays, views and session names go; the next open rebuilds them and reads
-- the names back from the client's own cache. A smaller model is kept for the session. On
-- Retail and WoW Forever a model of up to MARKET_READY_MAX_ROWS is made ready behind the open
-- window and goes only once that window has closed.
BBB.MARKET_IDLE_RELEASE_SECONDS = BBB.MARKET_IDLE_RELEASE_SECONDS or 300
BBB.MARKET_RELEASE_MIN_ROWS = BBB.MARKET_RELEASE_MIN_ROWS or 8000
BBB.MARKET_READY_MAX_ROWS = BBB.MARKET_READY_MAX_ROWS or 20000

-- Only while a filter needs a fact no column holds. An item whose read fails this often is given up
-- for the session.
BBB.MARKET_TOOLTIP_READS_PER_TURN = BBB.MARKET_TOOLTIP_READS_PER_TURN or 40
BBB.MARKET_ITEM_READS_PER_TURN = BBB.MARKET_ITEM_READS_PER_TURN or 400
BBB.MARKET_TOOLTIP_TRIES = BBB.MARKET_TOOLTIP_TRIES or 2
