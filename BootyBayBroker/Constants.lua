-- Constants.lua — flavor detection, capability flags, keying helpers.
-- Loaded first (before Core). No external libs used here so it is always safe.

local ADDON_NAME, BBB = ...

BBB.ADDON_NAME = ADDON_NAME

local GetAddOnMetadata = (C_AddOns and C_AddOns.GetAddOnMetadata) or _G.GetAddOnMetadata
BBB.version = (GetAddOnMetadata and GetAddOnMetadata(ADDON_NAME, "Version")) or "dev"

-- The addon's home page: every TOC's `## X-Website:` names the same address
-- (test_toc.lua holds them equal), and the window's footer and `/bbb website` hand it
-- to the player. The host is the same address as it reads on screen.
BBB.WEBSITE_URL = "https://bootybaybroker.com"
BBB.WEBSITE_HOST = BBB.WEBSITE_URL:match("^%a+://([^/]+)") or BBB.WEBSITE_URL

-- ── Locale resolution ───────────────────────────────────────────────────────
-- Published from THIS file because it is the first entry in every TOC, and the two
-- helpers below are the only ones a file loading before Locales\enUS.lua may use.
--
-- Tooltip.lua and AuctionTab.lua had each written the four-line lookup for
-- themselves, identically; a third localized file would have made a third copy, and
-- Core.lua's promoted formatters — which two surfaces render, so they cannot live in
-- either file's copy — needed one that exists before any of them. One implementation
-- here, captured by reference wherever it is wanted.
--
-- DOT functions, not colon methods, and that is the point: a consumer may capture
-- the FUNCTION at its own module load (`local label = BBB.LocaleLabel`) and still
-- resolve the STRING at call time. Capturing a resolved string instead is the bug
-- this shape exists to make impossible: Locales\enUS.lua is loaded after Constants,
-- Core, Bridge, Collectors and Tooltip in every TOC, so a label read at module load
-- is nil for the life of the session — not merely English, nil — and a translated
-- locale could never be seen at all.

-- The locale string for `key`, or `fallback` when no table carries it. `BBB.L` is
-- read on EVERY call, never cached: it does not exist yet when this file loads, and
-- a translation may be installed after it does.
function BBB.LocaleLabel(key, fallback)
    local L = BBB.L
    -- `type` rather than truthiness: a partially loaded or hand-edited locale file
    -- can leave a scalar here, and indexing that raises out of whatever unwrapped
    -- handler asked for the string.
    if type(L) ~= "table" then return fallback end
    -- AND THE VALUE, at its own depth. The reasoning above stops one level short:
    -- the same partially loaded or hand-edited file can leave a TABLE or a number
    -- under a key, and this function's callers concatenate what it returns
    -- (Core.lua's verdict, the panel's, the roster's) — so a `L["K"] = { "…" }`
    -- becomes "attempt to concatenate a table value" out of the slash handler
    -- AceConsole does not wrap. A value that is not a string is not a label.
    local value = L[key]
    if type(value) ~= "string" then return fallback end
    return value
end

-- The same lookup, plus the format the caller wants applied — under pcall, which is
-- the whole reason this exists beside LocaleLabel.
--
-- `string.format` RAISES on a missing argument ("bad argument #2 to 'format' (no
-- value)") and on a conversion the argument does not fit, and eight of the panel's
-- lines take their format string from the locale table, i.e. from a translator. Every
-- render path in this addon already sits under a pcall for unrelated reasons — the
-- refresh ticker's closure, the tab-click hook, the slash handler AceConsole does not
-- wrap — so such a raise is SWALLOWED before the first SetText and the player gets a
-- completely blank frame, with no error and no chat line. A translator who writes
-- "%s · Version" where the English had two conversions ships exactly that.
--
-- THREE ARMS, in falling order of fidelity: the translation, then the shipped English
-- with the same arguments, then the shipped English unformatted. The last is a wrong
-- sentence rather than a missing one, and that is the deliberate trade — the
-- alternative is the blank frame, and a caller that passes the wrong arity for its
-- OWN fallback is a bug in this repo that a visible artefact will get reported.
function BBB.FormatLabel(key, fallback, ...)
    local L = BBB.L
    -- The value is type-guarded exactly as LocaleLabel's is, and here the failure is
    -- QUIETER rather than louder: `string.format` coerces a number, so an
    -- `L["K"] = 5` renders the string "5" — the whole sentence gone, no raise, no
    -- fallback, nothing for either pcall below to catch. A table would raise and be
    -- caught; the number is the one that disappears silently.
    local translated = type(L) == "table" and L[key] or nil
    local template = type(translated) == "string" and translated or fallback
    local ok, text = pcall(string.format, template, ...)
    if ok then return text end
    ok, text = pcall(string.format, fallback, ...)
    if ok then return text end
    return fallback
end

-- ── Colours for text this addon writes outside its own window ──────────────
--
-- Chat, the bag line and the tooltip rows take their colours from the window's
-- palette (UI/Theme.lua) rather than from literals of their own, so the green a
-- status verdict prints in chat is the green a state badge carries in the window,
-- and a player who picked a colour-vision palette there gets it here too. READ AT
-- CALL TIME, and fail-soft: Theme.lua loads after this file, and a build where it
-- did not load, or answers something that is not a colour, gets the literal the
-- caller passes, which is what that caller printed before the palette existed.
--
-- `kind` is "state" for the state register (ok, warn, danger, info, muted: the
-- colour-vision palette applies) or "token" for a palette token (text.mid, accent).
-- Answers "RRGGBB", or the fallback.
-- The lookup itself, raising freely: its one caller pcalls it. A named function rather
-- than a closure per call, because the tooltip asks on every hover.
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

-- `text` wrapped whole in a palette colour's escape: "|cffRRGGBB" .. text .. "|r".
-- The escape wraps the whole string and nothing else, so every substring of `text`
-- stays byte-identical inside it. State is never carried by this colour alone: the
-- words say it, and the colour only makes the line findable.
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

-- ── Numbers and durations in the client's own spelling (#164) ───────────────
--
-- THE CLIENT'S FIRST, the rule Bridge.lua's FormatMoney already applies to its unit
-- letters: Blizzard's localized global strings carry the digit-group separator and the
-- one-letter time units for every locale, so a translated client already writes
-- "1.234" (deDE) or "1234" (frFR) and "3 j" (frFR) or "3 д." (ruRU) everywhere else in
-- the game, and a second spelling here could only disagree with the one the player
-- reads there. READ AT CALL TIME, like the locale table, and feature-detected: a
-- client or this suite's harness may publish none, and a co-resident addon can
-- overwrite a global with anything.

-- The client's digit-group separator: its LARGE_NUMBER_SEPERATOR (Blizzard's own
-- spelling of the name), else ",". An EMPTY string is an answer and is kept — three
-- of the translated clients group nothing (esES, frFR, ruRU), and Blizzard's own
-- BreakUpLargeNumbers writes their numbers ungrouped. A value carrying a digit is
-- refused: grouping inserts it between digits, so the digit run it lengthens is never
-- used up and the loop below would not end.
function BBB.DigitGroupSeparator()
    local separator = rawget(_G, "LARGE_NUMBER_SEPERATOR")
    if type(separator) == "string" and #separator <= 4 and not separator:find("%d") then
        return separator
    end
    return ","
end

-- `text` with its LEADING run of digits (after an optional minus sign) grouped in
-- threes by the client's separator: "1234567" -> "1,234,567", and a money string's
-- gold digits the same way. Anything after the run is kept as it was. ONE
-- implementation for the three surfaces that group — AuctionTab's listing counts,
-- Core's outcome sentences, the widget catalog's gold column — so a separator read
-- one way in one of them cannot disagree with the others.
function BBB.GroupDigits(text)
    if type(text) ~= "string" then return text end
    local separator = BBB.DigitGroupSeparator()
    if separator == "" then return text end
    local replacement = "%1" .. separator:gsub("%%", "%%%%") .. "%2"
    -- Each pass moves at most one group; gsub reports how many it made, so the loop
    -- ends as soon as no group boundary is left to insert.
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

-- The locale table's spelling of the same four, for a client that publishes none. A
-- function per unit rather than a table of keys, so each key sits beside its fallback
-- where test_locales reads the pair. The enUS values are the enUS client's own, so an
-- English client's output is byte-identical on either path.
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

-- ── One age, written one way (the in-game overhaul, 2026-10-12) ─────────────
--
-- Every "how long ago" a player reads is built here, from the client's own unit
-- letters (DurationUnitText above): the tooltip, the menus' source-and-age chips,
-- `/bbb status` and the auction tab's band. Five spellings had grown up for one idea
-- ("0 s ago", "16 m 0 s ago", "30m ago", "15 min ago", "3 d 0 h ago"), and a player
-- comparing two figures on one screen could not tell whether "3h" and "3 h" meant the
-- same thing. Two rules hold every form:
--
--   * UNDER A MINUTE IS "just now". A count of seconds since a reading that young is
--     noise, and "0 s ago" read as a broken clock.
--   * NO TRAILING ZERO UNIT on a still age: "3 d", never "3 d 0 h". The one exception
--     is the TICKING form's seconds (WoW Forever's continuous prices, owner
--     2026-09-19): that counter moves every second while it is on screen, and
--     dropping its zero would make the line jump a width once a minute.

-- The span alone, "3 h" or "3 d 2 h", or nil: for a count that is not a finite
-- non-negative number, and for anything under a minute (the caller says "just now").
--
-- opts.units  1 (the default): the largest whole unit only, floored, which is the
--             ladder `/bbb status` always used ("3 h" for 3 h 59 m).
--             2: that unit and the next one down, the lower one dropped when zero.
-- opts.ticking  the continuous form: two units, and under an hour minutes AND
--             seconds, the seconds kept at zero (see above).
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
--
-- A task list names where each of its figures came from by a legend entry's `name`
-- (docs/specs/economy-suite/02-wire-contracts.md section 5.4): "literal" for a figure
-- the player typed into the rule itself, a built-in source's token ("market",
-- "minbuyout", ...) or the player's own custom source name. The tokens are the
-- site's grammar, not words, so the built-ins are shown in the player's words here
-- and nowhere else; a custom name is the player's own and passes through as typed.
-- The TSM-style "db" spellings are accepted for the same sources, since a player
-- coming from that addon writes them and they read the same to a player.
--
-- One function per word, each holding its literal key beside its fallback where the
-- locale scanner reads the pair. Lower case on purpose: every reader splices the
-- name into "<name> · <age>", a fragment rather than a sentence.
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

-- "<source> · <age>" for a legend entry, the attribution every task figure carries:
-- the source in the player's words and its age in the one form above. nil when the
-- name is not a string; an unreadable age reads "unknown" rather than vanishing,
-- because the age is half of the figure's attribution and is never dropped. The
-- second return says whether the name was a built-in (see SourceDisplayName).
function BBB:SourceAttributionText(name, asOf)
    local display, builtIn = BBB.SourceDisplayName(name)
    if display == nil then return nil, false end
    local age = self:AgeSinceText(asOf)
        or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
    return BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s", display, age), builtIn
end

-- ── Stored numbers: one rule for a tunable nobody can read ──────────────────
--
-- Every cap, window, debounce and budget in this addon is a plain field on the
-- namespace with a load-time `X = X or default` behind it. AppData.lua —
-- desktop-written, executed as ordinary addon Lua — is LAST in every TOC that
-- carries it, and the addon registers with AceAddon, so any co-resident addon can
-- reach this table by name. A later assignment outlives that load-time default, so
-- the READER is the only place that can decide what an unreadable value means.
--
-- `tonumber(x) or default` is not that decision. tonumber hands a NaN or an infinity
-- straight back — both are numbers, both truthy — so `or` never fires, and each then
-- fails in its own direction: a NaN ceiling is never reached, a NaN window makes
-- `stamp > now - window` false forever, an infinite window protects an incumbent
-- forever, and on PUC-Rio — what the client runs, unlike this suite's LuaJIT host —
-- `math.max`/`math.min` keep their running operand against a NaN, so a bounded
-- printer emits every row instead of ten. All of them are the unreadable case wearing
-- a number's clothes, and each takes the fallback the string case already takes.
--
-- TWO readers rather than one with a fallback argument, because the fallback IS a
-- classification and the classification is the half that kept being got wrong —
-- twelve sites of it in one sweep. Classify by the COMPARISON the value feeds, never
-- by its name:
--
--   StoredBound  — a window, floor, ceiling or threshold. Falls back to the SHIPPED
--                  default, because zero INVERTS such a value: zero seconds of
--                  politeness is not a shorter courtesy but none at all, and a
--                  ceiling of zero does not cap a long wait, it deletes the wait.
--   StoredBudget — a count of a consumable. Falls back to 0: spending none of a
--                  budget nobody can read is the cautious answer. It takes NO
--                  fallback argument, and that is the point — several of these ship
--                  a non-zero default that is deliberately NOT their unreadable
--                  fallback (SCAN_MAX_RESUMES ships 5 and falls back to 0), and a
--                  parameter is precisely where that gets quietly "corrected".
--
-- An explicit finite value — 0 included — is returned as written by both, so a test
-- or an escape hatch asking for "none" still gets none; only the unreadable case
-- moves. A caller needing a RANGE as well (a divisor that may not reach 0, a stretch
-- that may not fall below 1) keeps its own clamp around the call: this rule answers
-- "readable?", never "sensible?".
local function readableNumber(value)
    local v = tonumber(value)
    if not v or v ~= v or v >= math.huge or v <= -math.huge then return nil end
    return v
end

-- `shipped` is returned VERBATIM and is deliberately not itself checked, because two
-- callers need something other than a literal default. THIS LIST IS CLOSED, and it is
-- what makes a mismatched second argument readable as a bug on sight:
--
--   Scanner.lua SCAN_PACE_GOOD_FPS      -> math.huge (declares 50). An unreadable
--                                          step-back-up threshold must never be
--                                          reached, so the governor stays where it is.
--   Scanner.lua SCAN_TAKEN_FRAME_       -> the `keepBetter` read one line above it
--     KEEP_BETTER_SECONDS                  (declares 30 min). Unreadable falls through
--                                          to the general 6 h window, i.e. holds the
--                                          incumbent longer, never shorter.
--
-- Closure is established by JOINING every declaration against every
-- `StoredBound(BBB.X, f)` call and diffing the declared default against f — not by
-- inspection. Run that join before adding a third entry or before believing this
-- list; an audit that enumerated only the READS once asserted a uniqueness this file
-- could not support, and missed SCAN_ROWS_PER_TICK falling back to 1 against a
-- declared 500.
--
-- THE JOIN'S LEFT SIDE HAS TWO BLIND SPOTS, and both hide an entry this list names.
-- A pattern keyed on `BBB.X = BBB.X or d` over single lines misses:
--   * UNCONDITIONAL declarations — `BBB.ECHO_MAX = 20` (this file) and
--     `BBB.SCAN_SHARE_MAX_COUNT = 1e9` (Core.lua) have no `or` guard at all;
--   * LINE-WRAPPED ones — SCAN_TAKEN_FRAME_KEEP_BETTER_SECONDS puts its `or 30 * 60`
--     on the following physical line, so a line-based match sees no default.
-- Flatten continuations and admit the unconditional form, or the join reports the
-- two exceptions above as "no declaration" and quietly excuses them from the diff.
-- StoredBudget takes no such argument, so its five sites cannot appear here at all.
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

-- A string from OUTSIDE this addon, made safe to render on one of our surfaces.
--
-- Two independent rules, and both are about a value the addon did not author: the
-- token a player typed at `/bbb`, and the fields the desktop wrote into AppData.lua
-- (Core.lua calls that file "arbitrary Lua executed in the addon sandbox").
--
--   * `|` is WoW's escape introducer. A value carrying `|c…`, `|T…` or a `|H…|h`
--     hyperlink renders as coloured text, an inline texture or a clickable link
--     inside our own frame. Stripping every pipe is the whole rule — there is no
--     partial escape left once the introducer is gone.
--   * LENGTH, because these values are unbounded. A 400-character paste pushes the
--     help block off the screen it is explaining, and an unbounded version string
--     does the same to the panel row it sits in.
--
-- Published here rather than kept as Core.lua's file-local, because it now has two
-- callers in two files and this is the one that loads first and needs no libs. The
-- default cap is the chat echo's, which the auction panel's version cell also uses:
-- a desktop version is semver, and anything longer than that is a value to truncate
-- rather than to trust.
BBB.ECHO_MAX = 20

-- The cut backs off UTF-8 continuation bytes. `#` and `sub` are BYTE rulers while
-- every cap here — ECHO_MAX, Bridge.lua's FAULT_TEXT_MAX — is discussed as a
-- character count, the same distinction Locales/enUS.lua already draws for its own
-- measurement ("the em dash is three bytes and one glyph, so `#` is the wrong
-- ruler here"). A deDE/ruRU/koKR player typing a non-ASCII `/bbb` token, or a
-- desktop-written field reaching CMD_FAULT_APPDATA, otherwise rendered a trailing
-- replacement box where the cut landed mid-codepoint. Cosmetic only: every `|` is
-- already gone before the cut, so no escape can be reconstructed from a split
-- continuation byte.
--
-- Bytes 0x80..0xBF are continuations, never a sequence's first byte, so dropping
-- back over them lands on the codepoint boundary and discards the partial glyph.
-- The cut only ever SHRINKS, which keeps the cap an upper bound in bytes as well
-- as glyphs, and a zero `limit` reaches `sub` as the empty result it reads as.
function BBB.SafeEcho(token, limit)
    token = tostring(token or ""):gsub("|", "")
    -- The CEILING goes through StoredBound; `limit` is a caller's argument rather
    -- than a stored tunable and keeps the reading it always had. AppData.lua loads
    -- after this file and can assign over ECHO_MAX, and a string there raised
    -- "attempt to compare number with string" one line below — inside the helper the
    -- `/bbb` handler and the auction panel's version cell both route every foreign
    -- string through.
    limit = tonumber(limit) or BBB.StoredBound(BBB.ECHO_MAX, 20)
    -- CLAMPED AT ZERO, because `sub`'s second index is RELATIVE TO THE END when it is
    -- negative: `sub(s, 1, -1)` is the whole string and `sub(s, 1, -3)` merely drops
    -- two bytes off the tail. A negative bound therefore did not cap this value at all,
    -- it INVERTED the cap into "keep nearly everything" — and the guard below cannot
    -- catch that, since `#token > -1` is true for every token, so the length test fires
    -- and then widens. StoredBound hands back an explicit finite value verbatim,
    -- negatives included, so a negative arrives by exactly the route the string above
    -- did.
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

-- The interface (TOC) number is the most patch-robust source of the game's major
-- version. GetBuildInfo()'s 4th return is the interface number (e.g. 11507, 50504,
-- 120000). major = floor(iface / 10000): 1 Vanilla, 2 TBC, 3 Wrath, 4 Cata,
-- 5 Mists, >=10 Retail.
--
-- pcall'd like the other three client probes in this file (GetCurrentRegion,
-- C_GameRules.IsHardcoreActive, C_Seasons.GetActiveSeason), and the blast radius is
-- why it cannot be the one exception: those run from an accessor, so a raise costs
-- ONE lane, while this runs at FILE SCOPE in the first of the addon's OWN files in
-- every TOC (the Libs block precedes it, which is why Core.lua still passes its
-- LibStub guard in this state). A raise here stops the file — every accessor,
-- capability flag, locale resolver and the addon-compartment global below it are
-- never created, and Core.lua then boots against a namespace missing the helpers it
-- prints its own failures with. step() protects the bootstrap, not the load, so
-- nothing downstream can contain it.
--
-- Answering nil is already a supported state: GetGameVersion falls to classic-era,
-- the lowest-risk Classic key, which opens no upload lane and no price pool.
local function interfaceNumber()
    local f = _G.GetBuildInfo
    if type(f) ~= "function" then return nil end
    -- pcall's own success flag shifts the tuple by one, so GetBuildInfo's FOURTH
    -- return (version, build, date, interface) lands fifth here.
    local ok, _, _, _, iface = pcall(f)
    if not ok then return nil end
    return tonumber(iface)
end
BBB.INTERFACE = interfaceNumber()

-- ── Flavor detection ────────────────────────────────────────────────────────
-- WOW_PROJECT_ID is a global the client sets. MAINLINE == Retail; anything else
-- is a Classic client. Scanner.lua loads only on Vanilla, TBC, Mists and WoW
-- Forever, but we also gate at runtime as defence in depth.
--
-- BOTH sides of the comparison are reads of _G, so a client publishing neither
-- compared nil to nil and answered RETAIL — the single worst default. Retail is
-- the permissive branch here: it drops the faction suffix Classic realm keys need
-- (GetRealmKey), opens the Retail-only character/BMAH rows of the upload matrix,
-- and turns off the runtime scanner gate. An unidentifiable client must fall to
-- CLASSIC, where GetGameVersion's own fallback (classic-era) and the upload matrix
-- close every lane that has no Era pool. Presence is therefore checked explicitly
-- rather than inferred from equality.
--
-- THE PROJECT ID IS NO LONGER SUFFICIENT ON ITS OWN, and WoW Forever is why. That
-- client runs the MODERN engine over Classic content — a retail-named beta binary,
-- `Camelot` variants of modern-only UI systems, and the modern auction house as the
-- only auction house — so it may well answer MAINLINE, the value that is a Retail
-- claim on every other client in existence. Keying it `retail` is the worst of the
-- available mistakes: it drops the faction suffix its split auction house needs,
-- opens the Retail character and Black Market rows, and shuts the scan lane that is
-- the ONLY source of Forever prices anywhere (Blizzard's Game Data API publishes
-- nothing for the product and TSM carries no region for it).
--
-- So the interface number gets a VETO, and only a veto: a reading below the Retail
-- range contradicts a MAINLINE id, and nothing else about the pair is inferred. The
-- range test is `>= 10`, the same boundary GetGameVersion's own arm uses, so the two
-- cannot come to disagree about what a Retail major is.
--
-- AN ABSENT READING IS NOT A CONTRADICTION, and that asymmetry is deliberate rather
-- than an omission. This is a load-time FIELD, not an accessor — the one thing the
-- memo below exists to keep the version slug from becoming — so a rule that let
-- `nil` overrule the project id would key every momentarily-silent Retail client as
-- Classic for the whole session, which is the exact bug the live re-read repairs one
-- field over. The client named MAINLINE; that is a positive claim, and only a
-- positive reading may overturn it. The re-read below repairs the flag the moment a
-- contradicting reading arrives.
local function retailClient(iface)
    local projectId = _G.WOW_PROJECT_ID
    if projectId == nil or _G.WOW_PROJECT_MAINLINE == nil then return false end
    if projectId ~= _G.WOW_PROJECT_MAINLINE then return false end
    if iface and math.floor(iface / 10000) < 10 then return false end
    return true
end

BBB.IS_RETAIL  = retailClient(BBB.INTERFACE)
BBB.IS_CLASSIC = not BBB.IS_RETAIL

-- The same reading, ASKED AGAIN when the load did not get one.
--
-- The line above is a load-time capture, and a capture of a REFUSAL outlives the
-- refusal. `nil` is a supported answer, but it is supported as "this client is not
-- naming its build", and the file-scope read turned that into "this client will
-- never name its build": every accessor below derives from BBB.INTERFACE, so one
-- unreadable instant at load keyed a TBC or MoP client as classic-era for the whole
-- session — all three upload lanes shut, both price sources shut, the price toggle
-- and its help row gone, and `/bbb status` naming the wrong game version
-- confidently rather than saying it could not tell. Recovery needed a /reload.
--
-- Probe.lua already holds the stance this restores, in the comment above its own
-- buildInfo(): "a probe reports what the client answers now". A memo is not a
-- disagreement with that as long as it is a memo of an ANSWER — so the read is
-- retried on every ask until one arrives, and kept the moment one does.
--
-- The refusal is deliberately NOT memoized, and the success deliberately IS. Both
-- halves are Bridge.lua's primeDataKey rule (an unsettled input falls through to a
-- live computation, so the memo is an optimization and never a source of truth),
-- and each closes what the other would cost: caching the failure is the bug above
-- wearing a smaller hat, while re-asking a client that has already answered would
-- put a pcall'd client call under every bag stack and every tooltip refresh. A
-- healthy client pays exactly one call — the one at load — and a degraded one pays
-- one per ask for as long as it stays degraded, which is the only window where the
-- answer can still change.
--
-- It stays a plain field rather than becoming an accessor's private upvalue because
-- the harness derives it from the flavor's own TOC and cases set it directly to
-- model another client; a field a test can clear is also how "the client stopped
-- answering mid-session" is expressible at all.
--
-- THE TRANSITION IS ANNOUNCED, and that is the half a re-asking accessor cannot
-- supply by itself. Un-freezing this reading repairs every consumer that asks per
-- call and reaches none that asked ONCE — and the once-askers are the wiring gates
-- in Core:OnEnable, i.e. the consumers with the persistent side effects. So the
-- nil-to-answer edge calls a hook, and Core owns the repair (see BBB:OnIdentitySettled
-- there); this file states the edge and nothing about what hangs off it.
--
-- Late-bound through the field rather than a required upvalue: Constants.lua is the
-- FIRST entry in every TOC and depends on nothing, which is the property that
-- keeps a raise here from costing the namespace. A file set that never loaded
-- Core.lua simply has no hook, and the call is pcall'd because the announcement
-- must never be able to cost the reading it is announcing.
--
-- THE MEMO IS WRITTEN FIRST, deliberately: everything the hook runs asks for the
-- version, and an announcement made before the answer was banked would re-enter
-- this function with BBB.INTERFACE still nil and announce the same edge again.
local function currentInterface()
    local iface = BBB.INTERFACE
    if iface then return iface end
    iface = interfaceNumber()
    -- Guarded rather than assigned unconditionally: a nil write is the memo of a
    -- refusal, and writing one every ask is the same instruction spelled twice.
    if iface then
        BBB.INTERFACE = iface
        -- THE FLAG MOVES WITH THE READING, for the reason the block above states in
        -- the other direction: `IS_RETAIL` is a load-time capture, and on a Forever
        -- client that could not name its build at load the project id's own answer is
        -- `retail`. Repairing it only where the reading ARRIVES keeps the asymmetry
        -- intact — a positive reading may overturn the id, an absent one may not —
        -- and it happens here rather than in each consumer because the flag is read
        -- as a plain field by four other files, none of which has an edge to hang a
        -- repair off. Written BEFORE the announcement below, exactly as the memo is:
        -- everything the hook runs asks about this client's identity.
        BBB.IS_RETAIL = retailClient(iface)
        BBB.IS_CLASSIC = not BBB.IS_RETAIL
        local settled = BBB.OnIdentitySettled
        if settled then pcall(settled, BBB) end
    end
    return iface
end

-- ── KILL SWITCH: in-game price delivery ────────────────────────────────────
-- A bounded in-game price window reaches a device one of two ways. On CLASSIC a
-- valid auction-house scan EARNS one for the realm it scanned; on RETAIL — which
-- is never crowdsourced, so no scan could earn anything — the window is simply
-- DELIVERED, hourly, under a TTL the server stamps on a public tokenless price
-- route that has no grant and no scan-accept path to mint one in. Three parties
-- have to agree before a tooltip draws, and this flag is the smallest of the three:
--
--   1. the SERVER decides how long a window lasts — on Classic it grants one in
--      the scan-accept path and enforces it on the price route; on Retail it
--      stamps a TTL onto the public route's own response, entitling nobody,
--   2. the DESKTOP decides what is delivered — it writes a Classic realm's PRICES
--      chunk only while it holds an unexpired grant for that realm and strips the
--      lines back out when the grant lapses, while a retail realm's chunk rides
--      this kill switch alone (there is no grant to hold),
--   3. this flag decides only whether the addon RENDERS what arrived.
--
-- SO IT GRANTS NOTHING. It lives in a file any player can edit, which is exactly
-- why the entitlement decision is not taken here and why an edited copy buys
-- nothing: with no delivered chunk there is nothing to draw, and a delivered
-- chunk carries its own `expiresAt` that Bridge.lua re-checks at CALL time
-- against BBB:ServerNow(). A stale AppData.lua therefore cannot outlive its
-- window even on a client that never talks to the desktop again.
--
-- Setting it false is a KILL SWITCH, not a revocation: it severs the render path
-- for every realm at once, whatever the file says. `Bridge.LoadData("PRICES",
-- ...)`, the price index and every accessor below it keep working — the desktop
-- half of that path carries security work that is expensive and dangerous to
-- re-derive (the in-house no-VM SavedVariables value parser, since a Lua VM on
-- that file is an RCE vector; the dedicated addon signature; the exact redirect
-- policy; the bounded structural renderer; the atomic installer), so the switch
-- stops the DISPLAY and never deletes the lane.
--
-- Read at CALL time, never captured at load, so a client that throws the switch
-- mid-session stops drawing on its next hover rather than at its next /reload.
BBB.IN_GAME_PRICE_DELIVERY_ENABLED = true

-- ── Screen export (lane D) ──────────────────────────────────────────────────
-- The kill switch over ScreenExport.lua's strip (docs/superpowers/specs/
-- 2026-10-14-live-lanes.md § 5): false draws nothing, whatever the player's own
-- `/bbb screen` toggle says. Read at call time; the helper carries its own switch.
BBB.SCREEN_EXPORT_ENABLED = true

-- ── The widest HORIZON either price lane will honour ────────────────────────
--
-- The paragraph above claims "a stale AppData.lua cannot outlive its window", and
-- until this constant existed that was true only of a chunk whose stamp had passed.
-- `windowIsOpen` asked `now < expiresAt` and `validExpiry` bounded the stamp at
-- 2^53 — about 286 million years — so ONE hand edit of `expiresAt` in a chunk a
-- player legitimately received converted a three-hour entitlement into a permanent
-- one, and the surface silently stopped being time-boxed. The DISTANCE is the thing
-- to bound, never `expiresAt` as an absolute: a stamp is only meaningful against the
-- clock it is read at.
--
-- Seven days PLUS the producer's one-hour clock-skew allowance, because the horizon
-- must admit exactly what a conforming desktop can write and nothing more. The
-- desktop refuses a payload stamped further than `RETAIL_DELIVERY_MAX_TTL_SECS`
-- (7 d) + `RETAIL_DELIVERY_CLOCK_SLACK_SECS` (1 h) past its host clock — the same
-- `CLASSIC_GRANT_MAX_LEAD_SECS` envelope on the Classic lane — so a Retail chunk at
-- the maximum TTL from a server whose clock leads the game's by up to an hour is a
-- legitimate write. A bare seven-day horizon here refused exactly that chunk for its
-- first hour after every refresh (review of PR #441). Published HERE so both
-- addon-side lanes read one number: Scanner.lua's scan-fresh mirror derives from this
-- call under its own seven-day ceiling, so lowering this lowers both and they cannot
-- drift into two accounts of one rule.
--
-- REFUSED, never clamped. A stamp past the horizon is evidence the file was not
-- written by a conforming desktop, and this lane's posture is fail-closed on every
-- unknown; clamping would serve a chunk whose provenance is in doubt.
--
-- The hard maximum is file-local and the published value is read through
-- `StoredBound` at CALL time, which is the shape `Scanner.lua` already uses for its
-- own window: `AppData.lua` is desktop-written, executed as ordinary addon Lua and
-- LAST in every TOC that carries it, so a replaced one can assign this name. It may
-- LOWER the horizon — every direction below seven days is fail-closed, and 0 refuses
-- every delivered chunk outright — and it can never lift it.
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
--
-- How long a guildmate's or groupmate's scan may price this client's surfaces after
-- the instant it was taken (PeerPrices.lua), on EVERY edition: a stranger's reading is
-- one instant, never WoW Forever's continuous feed. Read through StoredBound under a
-- three-hour ceiling in that file, so AppData.lua may lower it (0 closes the source)
-- and never lift it.
BBB.PEER_PRICE_WINDOW_SECONDS = BBB.PEER_PRICE_WINDOW_SECONDS or 3 * 60 * 60

-- The in-game SHELL kill switch, beside the price one for the reason this file is
-- first in every TOC and uses no external libs: a switch that has to be readable on
-- a build where the thing it severs failed to load cannot live in that thing.
--
-- False severs the window, the auction-house dock and the minimap launcher. It
-- GRANTS NOTHING — the slash commands, the existing auction panel, `/bbb tasks` and
-- `/bbb probe` all stand, and `_G.BBB_ToggleWindow` is still published at file
-- scope and simply answers false — so an edited copy buys a player no surface they
-- did not already have. Read at CALL time through BBB.UI.ShellEnabled(), never
-- captured at load, so a client that throws it mid-session stops building on its
-- next open rather than at its next /reload.
BBB.UI_SHELL_ENABLED = true

-- Which auction house is this realm actually running? THE SOLE generation
-- discriminator every UI consumer inherits, published from here because it has to
-- be reachable from every TOC and from files that load before the scanner.
--
-- Three rungs, each type-checked then pcall'd, and NOT ONE OF THEM ASKS WHICH
-- FLAVOR THIS IS. There is no flavor->generation table anywhere in this addon and a
-- source guard in addon/tests/test_ui_theme.lua keeps it that way: the legacy
-- globals stay EXPORTED on a client running the modern house, so symbol presence
-- answers "does this build export it" and never "is this system live here" — the
-- mistake that once left the scanner querying into a void, draining its budgets in
-- silence while the client answered every visit with a modal the player dismissed
-- by hand.
--
--   1. The scanner's AUCTION_HOUSE_SCRIPT_DEPRECATED latch where that file ships
--      (Vanilla/TBC/Mists, and WoW Forever through the Mainline TOC) — a realm the
--      client has already told us runs no legacy auction script is modern however
--      the raw discriminator answers. Rung 1 reads the LATCH and nothing else, and
--      DECLINES when it is unset. It used to read
--      BBB:IsAuctionHouseScannable instead, and that predicate is TOTAL: its own
--      fallbacks answer `legacy` for an absent or raising discriminator, so it never
--      declined, and rungs 2 and 3 below were unreachable prose on exactly the three
--      flavors whose TOC ships the scanner. Delegation runs THIS way and not the
--      other: Constants.lua loads first and the scanner's local calls nothing here,
--      so there is no cycle and no third copy of the ladder.
--   2. Blizzard's own discriminator, which their UIParent uses to decide whether to
--      load Blizzard_AuctionUI or Blizzard_AuctionHouseUI, so it answers the actual
--      question wherever the client publishes it.
--   3. Feature detection over the two namespaces, per the program's ruling: exactly
--      one present is an answer, and BOTH or NEITHER is "unknown". Unknown disarms
--      every auction-house adapter VISIBLY rather than guessing — a wrong guess
--      sends a buy or cancel surface at an API that was removed in 8.3.0, and a
--      client exporting both halves is one nobody here has seen.
--
-- The two questions this addon asks about a discriminator that RAISES therefore get
-- two different answers on purpose. The scanner's crawl predicate still reads it as
-- `legacy` (Scanner.lua's legacyAuctionClient, unchanged) because a crawl that stops
-- at a deprecation modal costs a visit; the adapters read `unknown` here and disarm,
-- because a post or a cancel sent at the wrong namespace costs money. A hooked
-- global nobody can vet is not the client answering, and the cheaper of the two
-- wrong moves wins each side.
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

-- On-disk shape version for the envelopes this addon writes into SavedVariables
-- (exports / characters / bmah). The positional tuples inside those envelopes are
-- read with an exact-length parser on the desktop side, so a future arity change
-- drops every row without erroring and the reader cannot tell "an older addon
-- omitted this" from "a newer addon changed it" — the scan lane degrades to
-- "skipped forever" and the character lane to "uploads an empty inventory".
-- Envelope writers stamp it as a NAMED field (`svSchema = BBB.SV_SCHEMA`), never as
-- a tuple cell, so a helper that predates the field simply ignores it. Bump ONLY
-- when the on-disk shape changes in a way an older desktop build cannot read.
--
-- The name deliberately appears at TWO levels and they mean different things:
-- `db.global.svSchema` (Core:StampSchema) records the DB-ROOT shape this build
-- wrote, while the per-envelope `svSchema` above records that envelope's tuple
-- arity. Same version number, different scope, and only ONE of them is read back.
-- The PER-ENVELOPE stamp is (#163, closed): every desktop lane parser compares it
-- against `MAX_SUPPORTED_SV_SCHEMA` (savedvars.rs) and skips an envelope stamped
-- plausibly ABOVE what that build understands, while an absent or out-of-contract
-- value reads as 1. The DB-ROOT stamp is still written for a future reader and is
-- read by nothing.
--
-- BUMPED 1 -> 2 for the scan export's on-disk row CONTAINER change: `StoreExport`
-- now writes rows as `auctionsFlat`, a flat numeric array of N*5 cells, instead of
-- `auctions`, an array of N five-cell row-tables. The tuple arity is unchanged (still
-- five positional cells per listing) but the shape a reader must walk is not, which is
-- exactly the "an older desktop build cannot read" condition this field is bumped for.
-- (The flat form is a quarter fewer compiled instructions and one table rather than
-- one per row — Scanner.lua's row-budget header states what was measured and that it
-- is not a load fix; an older desktop build that reads only `auctions` would otherwise
-- accept a schema-1 envelope and upload ZERO rows.) The desktop parser answers
-- this bump with `MAX_SUPPORTED_SV_SCHEMA = 2` and an `auctionsFlat` arm beside the
-- retained `auctions` one (savedvars.rs); the character/BMAH envelopes ride the same
-- number with UNCHANGED shapes, which a schema-2-aware desktop still reads.
--
-- THE NUMBER IS PER ENVELOPE KIND SINCE SCHEMA 3, and only the scan kind moved. The
-- scan export's rows can be written PACKED — `auctionsPacked`, chunk strings of
-- decimal rows, beside `priceSummaryPacked`, `rowCount` and `packRows` (Scanner.lua's
-- row-store header) — and a packed envelope is stamped SCAN_SV_SCHEMA_PACKED below.
-- The addon writes that shape ONLY when the helper has advertised a parser that reads
-- it (`BBB:HelperMaxSvSchema()`, Bridge.lua), and otherwise writes the flat schema-2
-- envelope exactly as before. Character and BMAH envelopes, and the DB-root stamp,
-- keep this number: their shapes did not change, and a helper that reads only 2 must
-- keep reading them whichever scan shape sits beside them.
BBB.SV_SCHEMA = 2
BBB.SCAN_SV_SCHEMA_PACKED = 3

-- The modern tooltip data API is the MODERN ENGINE's: Retail and WoW Forever. The
-- matrix, read from Blizzard's own shipped files rather than inferred:
-- Blizzard_SharedXMLGame.toc is byte-identical on live, classic,
-- classic_anniversary and classic_era and loads `Tooltip\TooltipUtil.lua`
-- [AllowLoadGameType mainline] and `Tooltip\TooltipDataHandler.lua`
-- [ExcludeLoadGameType vanilla]. `mainline` is the FAMILY token holding both Retail
-- (`standard`) and Forever (`camelot`). So:
--   * Era publishes none of it.
--   * TBC/Wrath/Cata/Mists publish TooltipDataProcessor and it is INERT — no
--     Classic frame carries TooltipDataHandlerMixin (Classic's
--     GameTooltipTemplate uses GameTooltipMixin and still wires
--     <OnTooltipSetItem>), so a registered post-call is never dispatched.
--   * Retail's GameTooltip and Forever's (forever
--     `Blizzard_GameTooltip/Mainline/GameTooltip.xml`) carry GameTooltipDataMixin,
--     which includes TooltipDataHandlerMixin at frame creation.
-- The first conjunct is therefore the real discriminator, and it is POSITIVE: it
-- asserts the client will actually CALL what we register, rather than inferring
-- "not modern" from the absence of a namespace. Everything the modern handler
-- dereferences is checked at MEMBER level too — Tooltip.lua reads
-- Enum.TooltipDataType.Item at registration and TooltipUtil.GetDisplayedItem on
-- hover — because a namespace without its member registers nothing (Blizzard's
-- InternalAddCall early-returns on a nil keyType, silently) while InitTooltip
-- believes it wired a hook. `~= nil` and not truthiness: Item is 0.
--
-- EVERY NAMESPACE THROUGH ITS TYPE, at every depth, because this runs at FILE SCOPE
-- in the first file of every TOC. `_G.Enum ~= nil and Enum.TooltipDataType`
-- short-circuits on nil and false ALONE, so any other value another addon left in
-- that ordinary global reached the index — and the raise does not cost a capability
-- flag, it stops Constants.lua, so every accessor, flag, locale resolver and the
-- addon compartment below this line is never created. The same blast radius the
-- GetBuildInfo read above is protected against, reached from the other direction.
-- A table `Enum` does not make `Enum.TooltipDataType` one, which is why the test is
-- repeated per level rather than taken once at the top.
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

-- Protocol game-version enum (mirror packages/protocol GameVersion). Derived from
-- the interface major so it is correct regardless of which Classic progression
-- season "wow_classic" currently points at. Retail collapses every mainline patch
-- to "retail" (Blizzard's API is the source there; we never key Retail by season).
local MAJOR_TO_VERSION = {
    [1] = "classic-era",
    [2] = "tbc",
    [3] = "wrath",
    [4] = "cata",
    [5] = "mists",
}

-- THE ONE MAJOR THAT IS NOT ONE ECONOMY. Major 1 carried a single product for this
-- addon's whole life — Classic Era, plus the Hardcore and Season of Discovery modes
-- that run on the same client and are told apart by a region PREFIX rather than by a
-- slug. WoW Forever broke that: it is a separate product on the same major, with its
-- own auction house, its own rulesets and its own economy, so it needs a slug of its
-- own and the MINOR version is the only thing in the reading that separates the two.
--
-- 1.13 through 1.15 is Era (the Classic Era train has been on 1.1x since 2019) and
-- 1.60 is the first Forever build, so the split is stated as a half-open band rather
-- than as a `>= 60` test: a reading in 1.16 through 1.59 belongs to neither product
-- and must not be silently adopted by Forever, and one at 2.x is TBC's whatever this
-- table says. The upper bound is the next major, so the band is exactly "major 1,
-- minor >= 60".
--
-- Community consensus (McTalian's wow-build-tools, RPGLootFeed) settles the same
-- split the same way, which matters because it decides which TOC a client picks: an
-- addon that reads 1.60 as Era ships Era's file list to a client running the modern
-- auction house.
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
    -- THE READING IS CONSULTED FIRST, and on Forever's account. The project-id
    -- shortcut used to open this function, which was correct while MAINLINE and
    -- "Retail" were the same statement; Forever runs the modern engine over Classic
    -- content and may answer MAINLINE, so a shortcut taken ahead of the reading would
    -- key it `retail` and shut the only price source the version has. The flag above
    -- already refuses to be true on a client whose reading places it below the Retail
    -- range, so this ordering and that veto are two halves of one rule — but the
    -- order is stated here as well, because a reader of this function should not have
    -- to know the flag's derivation to see that 16001 cannot come out as `retail`.
    --
    -- LIVE, behind the memo above, rather than the load-time capture: the fallback
    -- below is the right answer only while the client is still refusing to name its
    -- build, and reading the capture made it the answer for the session.
    local iface = currentInterface()
    if iface then
        local v = versionForInterface(iface)
        if v then return v end
    end
    if BBB.IS_RETAIL then return "retail" end
    -- Unknown Classic client: fall back to era (the lowest-risk Classic key).
    return "classic-era"
end

-- The reading GetGameVersion could not place, or nil when there was nothing to
-- place or the map placed it.
--
-- MAJOR_TO_VERSION covers 1-5 and the `>= 10` arm covers Retail, which leaves majors
-- 6 through 9 with no row — and Classic progression is walking toward them. On the
-- day a 6.x Classic client ships, GetGameVersion answers classic-era for it: every
-- upload lane shut, both price sources shut, and nothing anywhere saying why. The
-- desktop has the SAME hole with the opposite answer (version_to_game_version
-- returns None, which becomes its neutral "classic"), so the two halves disagree
-- about one client while each looks correct from its own side.
--
-- THE FALLBACK DELIBERATELY DOES NOT MOVE for a major nobody has seen. Guessing a
-- slug for an expansion that does not exist is the mistake the desktop made once and
-- reverted — a "mists" default that mislabelled Wrath and Cata — and what was missing
-- is not a better guess but the ability to TELL: an unmapped client and a genuine Era
-- client are otherwise the same sentence, and Era is a real flavor with real players,
-- so the wrong one looks ordinary rather than broken.
--
-- THE SIXTH POOL SLUG EXISTS NOW, and this paragraph used to say it never would. It
-- argued that minting one is a cross-repo wire change for a client that does not
-- exist — true of majors 6 through 9, which is what the argument was about, and false
-- the moment a client SHIPPED that the map genuinely could not place. WoW Forever is
-- that client: `forever` is a real slug on the wire, in the backend's `game_versions`
-- rows and in its own TimescaleDB pool, and a 1.60+ reading is a PLACED one here, not
-- a report. The rule the paragraph was defending is intact and is the narrower one it
-- always should have been: mint a slug when a client exists to carry it, never to
-- pre-empt one.
--
-- Forever needs no arm of its own here BECAUSE it shares Era's major: `versionForInterface`
-- splits 1.13-1.15 from 1.60+ on the minor, and both halves land on the same
-- MAJOR_TO_VERSION[1] row this function tests. That is a coincidence worth stating
-- rather than relying on silently — a future product on a major with NO row would be
-- reported here, which is the correct answer for one.
--
-- RETAIL IS EXCLUDED ON THE PROJECT ID AND ON NOTHING ELSE, and the `>= 10` arm it
-- used to carry as well was the wrong half of the pair. GetGameVersion answers
-- `retail` for any major >= 10 so that a mainline patch bump needs no map row —
-- correct there, because on a Retail client it is a restatement of the project id.
-- Excluding the same range HERE excluded it on CLASSIC clients too, and that is the
-- worse of the two unmapped directions: a 6..9 major keys as classic-era (no lane,
-- no pool, nothing happens), while a 10+ major under a Classic project id keys as
-- RETAIL — a key HasPricePool grants a pool for and which shuts every scan lane the
-- client actually has — with no token and no diagnostic anywhere. Only a hooked or
-- garbage GetBuildInfo produces that reading, which is exactly the premise the live
-- re-read above exists for. The slug still does not move; what moves is whether the
-- client can say so.
--
-- An ABSENT reading is not an unmapped one. classic-era already means "this client
-- did not name its build"; printing "interface nil" beside it is the same fact twice.
-- Returns the interface number this client answered, and only when its major has no
-- MAJOR_TO_VERSION row and this is not a Retail client. Nil on every other client.
--
-- The retail flag is read off the RECEIVER, the rule Core.lua states for
-- GetDataKey: these methods live on their own receiver precisely so a scoped copy of
-- the addon table can redirect them. currentInterface() stays module-scoped because it
-- owns the shared memo, which is not a per-copy fact.
function BBB:UnmappedInterface()
    if self.IS_RETAIL then return nil end
    local iface = currentInterface()
    if not iface then return nil end
    local major = math.floor(iface / 10000)
    if MAJOR_TO_VERSION[major] then return nil end
    return iface
end

-- The game version as the three IDENTITY surfaces spell it: `/bbb status`'s identity
-- line, the auction panel's, and `/bbb probe`'s header. The slug alone on every client
-- the map places, and the slug plus the reading behind it on the one it cannot.
--
-- ONE composer for all three, for the reason /bbb status and the panel already share
-- GetGameVersion itself: two surfaces answering the same question in two spellings
-- is how a pasted report comes to contradict a screenshot. The probe prints the raw
-- interface in a field of its own as well, and that is not this — a reader would have
-- to know MAJOR_TO_VERSION by heart to notice that `interface 60100` and
-- `classic-era` disagree, which is precisely the knowledge a diagnostic exists to
-- spare them.
--
-- The qualifier is absent on an ordinary client on purpose: one that appeared on
-- every line is one nobody reads, and this has to stand out on the day it shows up.
--
-- `plain` IS THE PROBE'S, and it is not a style preference. `/bbb probe` states its
-- own contract at `token()`: nothing it prints is translated, because the owner
-- pastes a run into an evidence file and a later reader DIFFS two runs — `true`,
-- `absent`, `18` and `nan` have to mean one thing in every locale. Composing this
-- field through the locale table broke that on the one client the field exists for
-- (a translated word inside a token, and MAX_TOKEN_BYTES clipping a longer
-- wording). `/bbb status` and the auction panel are sentences a player READS, so
-- they keep the translation; the probe asks for the shipped English.
--
-- Still ONE composer, which is the whole reason this function exists: the slug and
-- the decision to qualify are taken once, and the flag chooses only which of two
-- identical wordings comes out.
--
-- THE WORDING ITSELF IS SPELLED TWICE and cannot be hoisted to a shared local, which
-- is worth stating rather than leaving as an eyesore for someone to tidy into a bug.
-- `test_locales.lua`'s inline-fallback guard scans the shipped sources for a string
-- LITERAL at each resolver call and compares it against enUS.lua's value; replacing
-- the FormatLabel argument with a name would make this key invisible to that scan and
-- silently drop the tree's reference count. So the literal stays, and the two are
-- pinned equal by a test instead
-- (test_constants :: the_two_spellings_of_the_unmapped_qualifier_cannot_drift).
-- `plain` composes from the shipped English rather than the locale table, for a surface
-- whose output is transcribed rather than read. Returns the pool slug, qualified only
-- where nothing could place the client's own reading.
--
-- ONE SLUG IS NOT A WORD PLAYERS SAY, and it gets a display name on the two surfaces
-- a player READS. `retail`, `tbc`, `mists`, `wrath`, `cata` and `classic-era` are all
-- recognisable as the thing they name; `forever` is an adverb, and "v0.27.1 · forever
-- · key US/Thunderstrike-Alliance" reads as a corrupted field rather than as a game
-- version. So the slug is substituted for the product's own name, through the locale
-- table like every other sentence these two surfaces carry.
--
-- IT IS A SUBSTITUTION AND NOT A TABLE, deliberately: one row, added because one slug
-- needs it. A name map over all six would invite a translator to rename `tbc` and
-- would put a resolver call under every identity line for no gain.
--
-- `plain` DOES NOT GET IT, which is the same split this function already makes for
-- the unmapped qualifier and for the same reason: `/bbb probe` transcribes its output
-- into an evidence file that a later reader diffs across runs and across locales, so
-- every field it prints has to mean one thing everywhere. The probe wants the WIRE
-- slug — the string that appears in `Scan.gameVersion`, in `game_versions.slug` and
-- in the pool name — and a display name there would be a third spelling of one fact.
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

-- ── Region / realm / faction keying (mirror TSM convention) ─────────────────
-- region: uppercase code, optionally prefixed for special modes (HC-/SoD-).
-- realm (Classic): "<Realm>-<Faction>" because Classic AHs are faction-split.
--
-- Live clients — Retail AND every Classic flavor — answer the BASE ids 1..5.
-- That is not an assumption: AceDB-3.0 up to r27 ran `regionTable[GetCurrentRegion()]`
-- at file scope and concatenated the result on the next line, so any id outside
-- 1..5 would have hard-failed every Ace3 addon on Classic from 2019 until June
-- 2023, and committed live-Classic SavedVariables dumps record `regionID = 3`.
--
-- The 41-45 and 81-85 rows are FORWARD INSURANCE, not a fix for observed
-- breakage: Cfg_Regions (identical in every product's DB2) carries rows Blizzard
-- itself tags US/KR/EU/TW/CN at 1089-1093 and 1174-1178, and if the live Classic
-- realm lists were ever moved onto them an unmapped id would close every lane
-- silently. Adding a row Blizzard already labels costs a hypothetical mislabel;
-- omitting one costs total silent data loss.
--
-- DELIBERATELY LEFT UNMAPPED, and this is a policy rather than an oversight:
-- 40/50/57/60/65/70/80 (PTR/test), 21-26 and 35-39 (arena), 71-76 (MDI) and the
-- unlabelled 5-tuples 91-95 / 161-165 / 191-195. Region is the ONLY discriminator
-- an upload-bound record carries to the ingest service, which has no value meaning
-- "test realm", so mapping one would land copied-and-wiped PTR or tournament
-- economies in an append-only market table byte-indistinguishable from live data
-- and unpurgeable afterwards. Mapping any of them is a product decision that needs
-- an ingest-side quarantine key FIRST.
local REGION_BY_ID = {
    [1] = "US", [2] = "KR", [3] = "EU", [4] = "TW", [5] = "CN",
    [41] = "US", [42] = "KR", [43] = "EU", [44] = "TW", [45] = "CN",
    [81] = "US", [82] = "KR", [83] = "EU", [84] = "TW", [85] = "CN",
}

-- WOW FOREVER'S BETA IS THE ONE EXCEPTION to the paragraph above, and the
-- ingest-side quarantine key it asks for is what Forever has — structurally, rather
-- than as a column value somebody has to remember to read. The product's rows live
-- in their own TimescaleDB under their own `game_versions` rows (13 US / 14 EU) that
-- no other client can write, so a beta capture is separated from every live market
-- by the storage it lands in. There is also nothing for it to be confused WITH:
-- Forever does not launch until 2026-11-04, the beta population is the entire
-- population, and the launch reset purges those rows wholesale. The prices a beta
-- player reads are the prices of the only Forever market there is, so refusing them
-- refuses the version whole rather than protecting anything.
--
-- THE ID IS OBSERVED, NOT INFERRED. On build 1.60.1.69893 (owner, in game
-- 2026-09-17 23:43-23:50 EDT) the beta client answers `GetCurrentRegion()` = 90 with
-- an EMPTY `GetCurrentRegionName()`, while its `.build.info` row carries
-- `acct-USA geoip-US` and its `WTF\Config.wtf` carries `SET portal "test"`.
-- Blizzard's Cfg_Regions has no label for 90 — the unlabelled 5-tuples this file
-- names above begin at 91 — so the id itself says nothing and the client's own
-- evidence is the whole basis for the code. `US` is right for the EU players too
-- rather than being a guess about any one of them: the beta runs on the US test
-- portal and its auction house is a single megaserver house that every beta player
-- scans, so the population keys to one region by construction.
--
-- ONE ROW, AND THE REST OF THE POLICY IS UNTOUCHED. 91-95 sit beside 90 with no
-- label either and have never been observed on a Forever client, so they stay
-- unmapped along with every other test, arena and MDI id — on Forever as anywhere
-- else. The Classic Era PTR is the case to keep in view while reading this: same 1.x
-- train, same client family, still refused, because Era HAS a live population an
-- unmapped-id copy would contaminate. A second row here needs a second observation
-- on a real client, and `test_constants` pins the count so that adding one cannot
-- happen as a reading habit.
local FOREVER_TEST_REGION_BY_ID = { [90] = "US" }

-- THE CARVE-OUT ENDS AT THE FOREVER LAUNCH: 2026-11-04T23:00:00Z, the 15:00 PST global
-- launch. Its premise is dated — the beta population is the whole Forever population
-- only until the product ships. From that instant a Forever beta or PTR client (still
-- `portal "test"`, still OnlyBetaAndPTR) is a copy beside a live population whose
-- companion scans ARE the canonical feed, and its rows would land in that pool
-- byte-indistinguishable from live ones — the exact premise the public-test refusal
-- rests on everywhere else. Both halves of the carve-out close together: the
-- public-test exemption and the region-90 row. A client whose clock cannot answer is
-- refused too, because an unknown time is not inside a window.
local FOREVER_BETA_UPLOAD_UNTIL = 1793833200

local function foreverBetaWindowOpen()
    local now = BBB:ServerNow()
    return type(now) == "number" and now < FOREVER_BETA_UPLOAD_UNTIL
end

-- The region the HELPER read from this install's `.build.info` Branch row
-- (`APP_INFO.clientRegion`, Bridge's `HelperClientRegion`), consulted on Forever ONLY
-- and only after the client's own id has mapped nothing. The launch client's region id
-- is unknown — the beta answers 90, which only the beta row above maps — and an
-- unmapped id closes every Forever lane at once, while the helper already knows which
-- region the install is. It is install metadata, not authorization (Bridge keeps it
-- out of the APP_INFO semantic tuple), and it never reaches a public-test client after
-- launch: that refusal comes first. Resolved at call time, since Bridge.lua loads
-- after this file.
local function helperClientRegion()
    local f = BBB.HelperClientRegion
    if type(f) ~= "function" then return nil end
    local ok, region = pcall(f, BBB)
    if ok and (region == "US" or region == "EU") then return region end
    return nil
end

-- WHETHER A WOW FOREVER RULESET READING THE CLIENT CANNOT GIVE CLOSES EVERY LANE.
--
-- OFF UNTIL THE HARDCORE RELEASE, by owner decision 2026-09-24 (still off in 0.34.0): an
-- absent `C_GameRules` or `IsHardcoreActive`, a raising call and a non-boolean answer all
-- read as a normal ruleset, exactly as they did before this rule existed, so no live
-- Forever lane closes on an imperfect reading. WoW Forever launches on 2026-11-04 and
-- Hardcore does not open until after December, so the danger the strict rule guards
-- against (a Hardcore character keyed as normal) cannot arise before then, while a
-- refusal on a reading that is merely imperfect would close live lanes. A POSITIVE `true`
-- still keys `HC-` and re-keys the session, withdrawals included, with this switch off.
--
-- ON (the strict rule) is the plan for the Hardcore release, which opens Hardcore as a
-- market of its own: flip it with full Hardcore support, once the in-game check FOR-L05
-- has recorded a clean boolean from a live client (`/bbb probe`'s `hardcore` cell).
-- Everything it governs stays in the tree and under test — `foreverRulesetPrefix`'s nil,
-- the unreadable status rows and the heal edge — rather than being deleted and rewritten.
-- Read at CALL time, so a test (or a later build) can switch it without a reload.
BBB.FOREVER_RULESET_FAIL_CLOSED = false

-- WoW Forever's ruleset reading: "HC-" on the Hardcore ruleset, "" on a normal one,
-- and — under the strict rule above — nil when this client cannot say: `C_GameRules`
-- or its `IsHardcoreActive` absent or not callable, the call raising, or an answer
-- that is not a boolean. With the rule off, such a reading is "", a normal ruleset.
--
-- ON FOREVER THE MISSED PREFIX IS THE DANGEROUS DIRECTION, which is the reverse of
-- Era's (the rule `specialModePrefix` below states). Forever's companion scans ARE its
-- canonical price feed, so a Hardcore character keyed as normal Forever writes its
-- scans, its roster and its ledger into the normal market, and nothing downstream can
-- take them back. So under the strict rule every state that is not a readable answer
-- is nil here, and `uploadRegionKey` turns nil into no upload region at all: every
-- lane closes.
--
-- ABSENCE COUNTS AS UNREADABLE under that rule, and that is decided on evidence rather
-- than assumed. The Forever client publishes the call: Blizzard's generated
-- `GameRulesDocumentation.lua` in the Forever export (1.60.1, builds 69913 and 69977)
-- documents `C_GameRules.IsHardcoreActive` returning a non-nilable boolean, the
-- capability matrix records it for the Forever column (§E.4, "Game rules, realms,
-- region"), and the client's own `Blizzard_Game/Camelot/EventImplementation.lua`,
-- loaded under `[AllowLoadGameType camelot]`, calls it unguarded on every death and
-- corpse. A Forever client without it is therefore an anomaly — another addon
-- replacing the namespace is the realistic one. The evidence is documentary, which is
-- why the rule waits for FOR-L05's live answer.
--
-- A value other than a boolean is unreadable too: the documented return is a
-- non-nilable boolean, so `nil`, a number or a string is not the client answering.
-- The namespace is type-checked before its member is read, and the member read is
-- pcall'd with the call, because a hostile `__index` raises on the read alone.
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
    if active == true then return "HC-" end
    if active == false then return "" end
    return nil
end

-- Whether a reading this session came back unreadable and none has answered since.
local rulesetUnreadableSeen = false

-- WITH THE STRICT RULE OFF, an unreadable reading is a normal ruleset, and nothing
-- else here runs for it: no lane closes, so there is nothing to repair.
--
-- THE READING THAT ANSWERS AGAIN IS ANNOUNCED under the strict rule, for the reason
-- `currentInterface` announces its own: failing closed makes the one-shot steps refuse
-- — the realm registry, the price settle and the collector wiring all ask for an
-- upload region at login — and a reading that raised then and answers now would
-- otherwise leave every Forever lane shut until a /reload. So the unreadable-to-
-- readable edge calls a hook, and Core owns the repair (`OnRulesetReadable` there).
-- The flag is cleared BEFORE the call, so the repair's own reads cannot announce the
-- same edge again.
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

-- Special-mode prefix for the Classic Era client. Hardcore and Season of Discovery
-- run on the Vanilla client but have separate, isolated economies, so they need
-- distinct region keys. Both APIs are feature-detected and pcall-guarded.
--
-- An absent API therefore yields the BASE region, which is a positive claim of
-- base-pool membership and not a refusal — the earlier wording here read as if it
-- were one. That is safe because Era's only upload lanes require an explicit `SoD-`
-- token (IsScanUploadSupported / IsCharacterUploadSupported below): a missed prefix
-- CLOSES a lane rather than redirecting one into a foreign pool. Do NOT "harden" this
-- into a fail-closed refusal on a missing API — on TBC/MoP, where neither mode exists,
-- that would close the only live Classic upload lanes to defend against nothing.
--
-- HARDCORE IS NOT ERA-ONLY: WoW Forever ships its own Hardcore ruleset, so a Forever
-- hardcore character keys `HC-<REGION>` too. No Forever hardcore market exists on the
-- wire, so every lane refuses it (`IsForeverHardcore` names the state).
--
-- AND FOREVER TAKES ITS OWN ARM: there a normal key opens the live lanes of a market
-- whose scans are its canonical feed, so the reading is `foreverRulesetPrefix`'s. Until
-- the Hardcore release an unreadable reading still yields the base region there, as above
-- (owner, 2026-09-24); under the strict rule (`FOREVER_RULESET_FAIL_CLOSED`) it answers
-- nil, `GetRegionKey` shows the base spelling for it and `uploadRegionKey` refuses. Every
-- other Classic client keeps the rule above, byte for byte.
local function specialModePrefix()
    if not BBB.IS_CLASSIC then return "" end
    if BBB:GetGameVersion() == "forever" then return foreverRulesetPrefix() end
    -- Hardcore: C_GameRules.IsHardcoreActive() on modern Classic clients.
    -- The namespace's TYPE before its first index (the rule stated at the SoD block
    -- below, applied to the mode decided first): a truthy non-table here raised on
    -- the member read, ahead of the pcall that only ever covered the call.
    local cgr = _G.C_GameRules
    if type(cgr) == "table" and type(cgr.IsHardcoreActive) == "function" then
        local ok, active = pcall(cgr.IsHardcoreActive)
        if ok and active then return "HC-" end
    end
    -- Season of Discovery: an active C_Seasons season of the Discovery type. The
    -- client's member is SeasonOfDiscovery (Enum.SeasonID = NoSeason 0,
    -- SeasonOfMastery 1, SeasonOfDiscovery 2, Hardcore 3, Fresh 11, FreshHardcore 12);
    -- reading a name the client does not publish compares against nil and classifies
    -- every SoD realm as plain Era, closing the whole lane with no in-game signal.
    -- The explicit `sod ~= nil` check keeps a future rename loud rather than
    -- degrading back into that same silent comparison.
    --
    -- Version-gated to classic-era, DELIBERATELY ASYMMETRIC with the Hardcore
    -- branch above. The TBC (Anniversary) and MoP clients both publish C_Seasons
    -- and Enum.SeasonID.SeasonOfDiscovery, so only the realm's season value stood
    -- between a TBC login and a `SoD-US` key — which is not merely a mislabel:
    -- IsScanUploadSupported/IsCharacterUploadSupported reject a prefixed region on
    -- tbc/mists, so it silently closes the ONLY live TBC upload lane, and both the
    -- append-only realm registry and every alt's character key would keep the bogus
    -- token for the life of the install. Hardcore stays ungated because its failure
    -- direction is the safe one — an `HC-` token closes a lane that has no pool
    -- anywhere.
    --
    -- IT ASKS FOR THE READING, not for the fallback, and that second condition is the
    -- whole gate rather than a belt for it. `classic-era` is TWO different statements:
    -- "this client named an Era build" and "this client named nothing at all", and
    -- only the first is evidence that a season probe is being run on an Era client.
    -- Reading them as one left the probe eligible on exactly the client whose flavor
    -- is unknown — and `SoD-` over a silent TBC or MoP client is the ONE degraded
    -- combination the desktop's wire mapper does not drop: ("classic-era", "SoD-US")
    -- maps to `sod-classic`, so TBC rows would upload as Season of Discovery data
    -- rather than being refused client-side.
    --
    -- IT DOES BLOCK A REAL SoD CLIENT THAT IS ANSWERING NOTHING, and that cost is
    -- taken deliberately rather than overlooked. An answering SoD client is
    -- unaffected: SoD runs wow_classic_era, so it reports 1xxxx and passes. A SILENT
    -- one loses the prefix, which CLOSES its lane for the outage (this file's own
    -- rule, stated above `specialModePrefix`: a missed prefix closes a lane, it never
    -- redirects one into a foreign pool). The realm registry leaves no base-region row
    -- behind: Bridge.lua's `RecordRealm` writes nothing until the build is read.
    --
    -- That closed lane is the price, and it is the cheap side of the trade: the key
    -- this gate prevents — `SoD-US` over a TBC sweep — maps to `sod-classic` and puts
    -- TBC data in the Season of Discovery pool, which nothing client-side can take back.
    --
    -- The TYPE at every depth, the same rule HAS_MODERN_TOOLTIP states above and for
    -- the same reason one level closer to the player: GetRegionKey is the FIRST
    -- expression of the `/bbb status` line and the first statement of RecordRealm, so
    -- a raise out of here costs the diagnostic on exactly the client that needs it
    -- and stops the realm registry with no in-game signal. A truthy non-table in
    -- `Enum` or `C_Seasons` used to reach the index; it now fails closed to the base
    -- region, which is this function's own documented safe direction.
    local cs = _G.C_Seasons
    local enum = _G.Enum
    local seasonId = type(enum) == "table" and enum.SeasonID or nil
    if BBB:GetGameVersion() == "classic-era" and currentInterface()
        and type(cs) == "table" and type(cs.GetActiveSeason) == "function"
        and type(seasonId) == "table" then
        local sod = seasonId.SeasonOfDiscovery
        local ok, season = pcall(cs.GetActiveSeason)
        if ok and sod ~= nil and season ~= nil and season == sod then
            return "SoD-"
        end
    end
    return ""
end

function BBB:GetRegionKey()
    -- pcall'd for the same reason uploadRegionKey below pcalls the same call — a throwing
    -- region API is one of the three cases named there — and the cost of a raise here is
    -- worse than the nil that one returns. GetDataKey is GetRegionKey .. GetRealmKey, and
    -- it is the FIRST expression of the `/bbb status` line (built inside an unwrapped
    -- AceConsole handler, so the whole diagnostic prints nothing on exactly the client
    -- that needs diagnosing) as well as the first statement of RecordRealm (inside a
    -- safecalled PLAYER_LOGIN handler, so the realm registry silently stops being written
    -- while the desktop keeps reporting a healthy sync). The documented US display
    -- fallback this accessor deliberately keeps is the right answer for an unresolvable
    -- id, so an exception takes it too; upload identity stays fail-closed in
    -- GetUploadRegionKey, which is a separate function for precisely this reason.
    local f = _G.GetCurrentRegion
    local ok, id = false, nil
    if type(f) == "function" then ok, id = pcall(f) end
    local code = ok and id and REGION_BY_ID[id] or nil
    -- On Forever an id the map leaves unmapped resolves exactly as GetUploadRegionKey
    -- resolves it, before the display fallback: the beta's own row inside the
    -- pre-launch window, then the helper's region. This key is the price-bucket half of
    -- GetDataKey, and a spelling that differed from the upload key's would look every
    -- delivered chunk up under the other region's bucket.
    if not code and ok and BBB:GetGameVersion() == "forever" then
        if foreverBetaWindowOpen() then code = FOREVER_TEST_REGION_BY_ID[id] end
        code = code or helperClientRegion()
    end
    -- Under the strict rule (`FOREVER_RULESET_FAIL_CLOSED`), a Forever ruleset this
    -- client cannot read keeps the base spelling here, the display fallback this accessor
    -- exists for; the upload accessor below refuses it, and the price path resolves
    -- through that one (Bridge's `dataKey`). With the rule off, the default until the
    -- Hardcore release, such a reading is the base spelling on both accessors.
    return (specialModePrefix() or "") .. (code or "US")
end

-- Upload authorization must never inherit GetRegionKey's display/local US
-- fallback. Missing, throwing, or unknown region APIs are an unresolved
-- identity boundary and therefore disable every collection lane.
-- A public-test or beta client cannot be told apart from live by region id: before
-- patch 10.1.5 every test realm answered 1 (US), the documented change since is
-- only that they "may no longer CONSISTENTLY" do so, and whether the Classic PTR
-- products report 40/80 today is unverified. Meanwhile the desktop helper installs
-- the addon into `_ptr_` / `_xptr_` / `_beta_` / `_classic_ptr_` / `_classic_era_ptr_`
-- directories like any other flavor and maps them onto live game-version slugs, so
-- PTR captures — copied characters, wiped auction houses, free vendor gold — would
-- key and upload as live market data with no server-side value able to quarantine
-- them afterwards.
--
-- IsPublicTestClient reflects the OnlyBetaAndPTR TOC directive and is published on
-- Retail and all three Classic flavors, but it is feature-detected and pcall'd
-- anyway: a client that lacks it must not throw at the identity boundary. It fails
-- OPEN (absent API => live), which is the OPPOSITE of the region rule above and
-- deliberate — a missing build API is not an identity ambiguity, and closing on it
-- would disable collection on every client that ever drops the function.
local function isPublicTestClient()
    local f = _G.IsPublicTestClient
    if type(f) ~= "function" then return false end
    local ok, isPtr = pcall(f)
    return ok and isPtr == true
end

-- Exposed so /bbb status can name this refusal DISTINCTLY from an unresolved
-- region. Both close every lane through the same nil, but they are different
-- causes with different answers, and a false positive here would be the silent
-- total data loss this campaign is guarding against — so it has to be visible in
-- game rather than reading like a region bug.
function BBB:IsPublicTestClient()
    return isPublicTestClient()
end

local function uploadRegionKey()
    -- Refused HERE rather than in the three Is*UploadSupported predicates: this is
    -- the single identity boundary every upload-bound record crosses, and it also
    -- stops the local-gold tier persisting a record the desktop may drain later
    -- once character-sync consent is granted. The DISPLAY accessor GetRegionKey is
    -- untouched, so /bbb status still renders a key on a PTR client.
    --
    -- WOW FOREVER IS THE ONE CARVE-OUT, and it is a carve-out from the premise rather
    -- than from the rule. The refusal is built on a PTR being a copy of a live realm —
    -- copied characters, a wiped auction house, free vendor gold — whose rows would
    -- land in an append-only market table byte-indistinguishable from the live ones
    -- that realm also produces. Forever has no live realm to be confused with: the
    -- product does not launch until 2026-11-04, its beta is the entire population, and
    -- its `game_versions` rows exist for no other client. The prices a beta player
    -- reads are the prices of the only Forever market there is, and refusing them
    -- refuses the version whole.
    --
    -- The BETA is what `IsPublicTestClient` sees here: it reflects the OnlyBetaAndPTR
    -- TOC directive, and the client's own `WTF\Config.wtf` carries `SET portal "test"`
    -- — a real public-test client by every signal, which is exactly why this needed a
    -- named exception rather than passing unnoticed.
    --
    -- NARROWED TO THE VERSION AND THE PRE-LAUNCH WINDOW, AND NOTHING ELSE. Every other
    -- client keeps the refusal byte for byte, the Classic Era PTR included — same 1.x
    -- train, same client family, still refused — because Era HAS a live population
    -- whose data a PTR copy would contaminate. Forever gets one from its launch
    -- instant on, so the carve-out closes there (FOREVER_BETA_UPLOAD_UNTIL above):
    -- a live client never needed it, and a post-launch beta or PTR must not have it.
    local foreverBeta = BBB:GetGameVersion() == "forever" and foreverBetaWindowOpen()
    if isPublicTestClient() and not foreverBeta then return nil end
    if type(_G.GetCurrentRegion) ~= "function" then return nil end
    local ok, id = pcall(_G.GetCurrentRegion)
    if not ok then return nil end
    local code = REGION_BY_ID[id]
    -- The Forever beta's own id, consulted ONLY after the base map has declined and
    -- only inside the pre-launch window. A live Forever client answers 1 or 3 and
    -- never reaches this line; the gate is the VERSION, so the same id on a Retail,
    -- MoP or Era PTR client stays the unmapped test id it has always been. Evidence
    -- and policy: the comment above FOREVER_TEST_REGION_BY_ID.
    if not code and foreverBeta then
        code = FOREVER_TEST_REGION_BY_ID[id]
    end
    if not code and BBB:GetGameVersion() == "forever" then
        code = helperClientRegion()
    end
    if not code then return nil end
    -- Under the strict rule (`FOREVER_RULESET_FAIL_CLOSED`, off until the Hardcore
    -- release) a Forever ruleset this client cannot read is an unresolved identity, the
    -- same as an unmapped region id: no upload region, so no lane
    -- (`foreverRulesetPrefix`). With the rule off that reading is a normal ruleset, and
    -- this nil never comes.
    local prefix = specialModePrefix()
    if prefix == nil then return nil end
    return prefix .. code
end

-- Direct, fail-closed region identity for every collection payload. DISPLAY may
-- retain GetRegionKey's local US fallback — price lookup no longer does, since
-- Bridge.dataKey refuses its final arm without this accessor — but an upload-bound
-- record must carry the exact region value that authorized its capture.
function BBB:GetUploadRegionKey()
    return uploadRegionKey()
end

-- One shape for reading a client global whose absence, wrong type and raise must
-- all read as "cannot answer": feature-detect the TYPE, then pcall, exactly as
-- GetDisplayRealmName and clockFrom below already do. `_G.X and X()` probes on
-- truthiness alone, and a truthy non-function — another addon assigning a table
-- over a Blizzard API, the accident the clock accessors guard against — raised out
-- of whichever surface asked.
--
-- TWO FORMS, one implementation, and this is the TUPLE one: for the single class of
-- client global whose answer is not its first return. An absent or non-callable
-- global reads exactly as a raise does — `false`, and nothing after it — so a caller
-- destructures the returns it wants at their real positions instead of counting past
-- a success flag it would otherwise have to re-derive.
--
-- The type gate REFUSES A CALLABLE TABLE — `setmetatable({}, {__call = …})`, which
-- the truthiness probes it replaces would have invoked — and that narrowing is
-- deliberate. It is also the ONLY input class where the gate and the pcall behind it
-- disagree: pcall already refuses a plain table and a string with the same shape the
-- gate produces, so a callable one is the single shape that can observe the gate at
-- all, and the tests carry it for that reason. Refusing it is the right answer twice
-- over — that shape is how an addon hooks a global ON PURPOSE rather than by
-- accident, and a hook this addon cannot vet is not the client answering.
local function clientCallAll(f, ...)
    if type(f) ~= "function" then return false end
    return pcall(f, ...)
end

-- The single-value form, and what every caller but one wants: the first return, or
-- nil when the client cannot answer. The three identity accessors below come through
-- it and feed GetRealmKey, so the surface a raise used to reach was every unwrapped
-- /bbb handler and the tooltip hover at once.
--
-- It TRUNCATES deliberately, and the reason is a MEASURED wrong number rather than a
-- raise. `tonumber(UnitLevel(…))` puts the global's call in tonumber's final argument
-- position, so every return it makes enters the argument list and a second one lands
-- in the BASE parameter. On the 5.1-family VMs this project runs that does not throw,
-- it COERCES: measured on LuaJIT, `tonumber(60, 8)` is 48, and driven end to end
-- through EnsureCharacterEntry a client answering `60, 8` stored a level-60 character
-- as level 48 and uploaded it as fact. (The "string expected, got number" raise is
-- 5.3-and-later behaviour — measured on PUC 5.5 for contrast — and nothing here runs
-- one.) A silent wrong number is the quieter failure and the better argument for
-- truncating: 48 is a perfectly good level, so no guard downstream can see it.
--
-- PUBLISHED, both forms, because seven probes in four other files ran the `_G.X and
-- X()` shape this replaces — Gold's GetMoney, Collectors' UnitName/UnitLevel/
-- UnitClass, OwnedAuctions' two auction-row reads and Scanner's link fallback — and
-- the rule Collectors states over GetRealmDisplayName is that two accessors with one
-- job and different hardening is how the unguarded one regenerates. DOT functions
-- off the module table, read bare by their callers exactly as LocaleLabel,
-- FormatLabel and SafeEcho are: Constants.lua is the first addon file in every
-- TOC, so a caller that could not see these could not see those either. Nothing
-- outside this addon can reach them — BBB is the private namespace WoW hands each
-- file, never a global — so publishing adds no surface for the very accident the
-- shape exists to survive.
local function clientCall(f, ...)
    local ok, first = clientCallAll(f, ...)
    if not ok then return nil end
    return first
end

BBB.ClientCall = clientCall
BBB.ClientCallAll = clientCallAll

-- The player's display identity, normalized across the two Forever shapes Blizzard
-- ships. Forever's FrameXML reads `name, surname = UnitName(unit)` and joins them
-- through NameUtil, while a live beta SavedVariables file proves slot one may already
-- contain the joined name. On every other client slot two is the realm, so it must
-- never enter the character name there.
local function foreverNameSeparator()
    local constants = rawget(_G, "Constants")
    local separators = type(constants) == "table"
        and rawget(constants, "CharacterNameSeparatorConsts") or nil
    local separator = type(separators) == "table"
        and rawget(separators, "CHARACTERNAME_SURNAME_SEPARATOR") or nil
    if type(separator) ~= "string" or separator == "" then return " " end
    return separator
end

function BBB:GetPlayerName()
    local ok, first, surname = clientCallAll(rawget(_G, "UnitName"), "player")
    if not ok or type(first) ~= "string" or first == "" then return nil end

    local version = clientCall(self.GetGameVersion, self)
    if version ~= "forever" or type(surname) ~= "string" or surname == "" then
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
    local joined = clientCall(formatter, first, surname)
    if type(joined) == "string" and joined ~= "" then return joined end
    return first .. separator .. surname
end

-- The same rule as the two readers above, applied to the one client WRITE every
-- deferred lane in this addon makes: arm `fn` `delay` seconds from now, and answer
-- whether the client took it.
--
-- ONE implementation, because there were two. `Bags.lua`'s bag-line retraction
-- already resolved the namespace at call time, tested both types and pcall'd the
-- arm; the five collector debounces (Gold, Inventory ×2, Mail, OwnedAuctions) wrote
-- `C_Timer.After(delay, …)` bare. `C_Timer` is an ordinary global — a co-resident
-- addon may have wrapped it, and AppData.lua is desktop-written and executes as
-- ordinary addon Lua — so a non-table there raised on the INDEX, one expression
-- before any pcall the caller had. That raise reached the event handler, and every
-- one of those five sites sets its latch BEFORE arming, so the handler's own early
-- return then swallowed the rest of the lane for the session.
--
-- rawget rather than `_G.C_Timer`, matching Professions.lua's namespaceMember and
-- CraftAdapter.lua's cooldown ladder: an `__index` metamethod on the globals table
-- is a third party's code running inside our read. The MEMBER read is contained the
-- same way and for the same reason — rawget bypasses the globals table's metamethod
-- and nothing else, so `timer.After` still runs whatever metatable the C_Timer table
-- itself carries, and a raise there would escape into the calling event handler: the
-- exact failure this helper exists to prevent, one level down. Contained rather than
-- rawget'd on the member, because a wrapper addon that PROXIES C_Timer through
-- `__index` is a client that can still arm, and refusing it would fail closed on a
-- working client.
--
-- THE ANSWER IS THE POINT. A caller that cannot tell an armed timer from an
-- unarmed one has no way to unwind the latch it set, which is why this returns a
-- boolean rather than swallowing the failure — the arithmetic of "who clears the
-- flag" belongs to the lane, not here.
local function clientAfter(delay, fn)
    if type(fn) ~= "function" then return false end
    local n = tonumber(delay)
    -- `n ~= n` is NaN, which passes every comparison below on its own, and +inf is a
    -- timer that never fires — the same thing as no timer at all for a lane whose
    -- latch it would leave standing. -inf and every negative are caught by `n < 0`.
    -- C_Timer.After coerces a numeric string; the coerced number is passed on, so a
    -- string delay behaves as it always did while the bounds still apply to it.
    if n == nil or n ~= n or n < 0 or n == math.huge then return false end
    local timer = rawget(_G, "C_Timer")
    if type(timer) ~= "table" then return false end
    local read, after = pcall(function() return timer.After end)
    if not read or type(after) ~= "function" then return false end
    -- Parenthesised so the tuple truncates to pcall's boolean: the contract is one
    -- return, and `armed and true or false` would only normalize a boolean to itself.
    return (pcall(after, n, fn))
end

BBB.ClientAfter = clientAfter

-- The character's faction as EVIDENCE: what UnitFactionGroup actually said, or nil
-- when the client could not say. The upload-side half of the display/upload accessor
-- PAIR this file already applies to the other two identity axes — GetRegionKey
-- carries a display "US" fallback while GetUploadRegionKey fails closed to nil, and
-- GetRealmName renders "UnknownRealm" while GetUploadRealmName answers nil — and
-- faction was the one axis that had only the display half.
--
-- That mattered because "Neutral" is a REAL faction on the clients that have
-- Pandaren, so the fallback below is not a recognisable placeholder the way
-- "UnknownRealm" is: a character record stamped from it uploads as fact (the wire
-- enum is {Alliance, Horde, Neutral}, so the server accepts it), and on a pre-MoP
-- Classic client it asserts a faction that cannot exist. Collectors.lua stamps THIS
-- one and omits the field when it answers nil, which leaves whatever the last
-- readable capture recorded rather than overwriting it with an invention.
function BBB:GetUploadFaction()
    return clientCall(_G.UnitFactionGroup, "player")
end

-- The faction as a KEY COMPONENT, which needs a string: it names a Classic realm's
-- faction-split price pool, and callers concatenate it. "Neutral" is the honest
-- answer for BOTH of the states that reach the fallback — a genuine neutral Pandaren
-- and a client that cannot name a faction — because neither has a pool, and every
-- consumer that must not act on the ambiguity already refuses anything that is not
-- exactly Alliance or Horde (Bridge's realm registry and price memo, Scanner's
-- resume identity and export key, the panel's identity line). Composes over the
-- accessor above rather than probing the global a second time, the rule
-- GetRealmDisplayName states: two accessors with one job and different hardening is
-- how the unguarded one regenerates.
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

-- Blizzard's documented normalization rule: the normalized name is the display
-- name "without spaces, `-` hyphens, or `.` periods". APOSTROPHES ARE KEPT —
-- "Twilight's Hammer" normalizes to "Twilight'sHammer" and "Ahn'Qiraj" is
-- unchanged — so do not add `'` to this class: stripping it mints a THIRD spelling
-- of those realms that the client's own API never produces. Non-ASCII names are
-- untouched beyond the same three characters ("憤怒使者", "Aggra (Português)" ->
-- "Aggra(Português)", "Вечная Песня" -> "ВечнаяПесня"). Corroborated by two
-- community implementations of the same fallback (LibRealmInfo's getNameForAPI,
-- tdBag2).
--
-- Emptiness is tested AFTER the strip, not before: a display name of only spaces
-- or punctuation normalizes to "", which is truthy in Lua and would reintroduce
-- exactly the empty-realm keys nonEmptyString exists to prevent.
local function normalizedRealmFrom(v)
    if type(v) ~= "string" then return nil end
    return nonEmptyString((v:gsub("[%s%-%.]", "")))
end

-- Fail-closed realm identity for every upload-bound record, mirroring
-- GetUploadRegionKey: nil means the client cannot name its realm yet. A record
-- keyed by a fabricated realm is worse than no record — the realm registry is
-- append-only, so one login through the placeholder makes the desktop helper poll
-- a realm that does not exist for the life of the install, and any envelope
-- captured in that window uploads under a realm the ingest service cannot map.
--
-- The second arm NORMALIZES rather than passing the display name through.
-- GetNormalizedRealmName is nil before PLAYER_LOGIN and may be nil again between
-- LOADING_SCREEN_ENABLED and LOADING_SCREEN_DISABLED, so on any realm whose name
-- carries a space, hyphen or period the raw fallback emitted a SECOND spelling of
-- the same realm — which forks the character key (the server upserts on the
-- verbatim normalized_realm), splits that character's gold/inventory history, and
-- spends a CHARACTERS_MAX slot. Removing the arm instead would DROP captures taken
-- inside that window; normalizing in place keeps them and keeps the helper
-- single-valued for every input.
function BBB:GetUploadRealmName()
    return nonEmptyString(clientCall(_G.GetNormalizedRealmName))
        or normalizedRealmFrom(clientCall(_G.GetRealmName))
end

-- Realm name without the faction suffix (matches the realm the desktop helper
-- sends to the price API). Normalized form strips spaces/punctuation. DISPLAY and
-- local-lookup only: the placeholder keeps /bbb status and the AppData bucket key
-- renderable on a client that cannot resolve its realm. Anything that persists or
-- uploads must use GetUploadRealmName and refuse the nil.
function BBB:GetRealmName()
    return self:GetUploadRealmName() or "UnknownRealm"
end

-- The realm as the CLIENT SPELLS IT, or nil when it cannot be read.
--
-- The one realm accessor here that does not normalize, and the trap it exists to
-- close is the name collision directly above: THIS addon's `GetRealmName` answers
-- the NORMALIZED spelling (GetUploadRealmName's first arm is
-- GetNormalizedRealmName, and its fallback strips spaces, hyphens and periods),
-- while WoW's own global `GetRealmName` answers the display one. So a surface
-- writing a SENTENCE about the realm somebody is standing on cannot reach for the
-- obvious name, and both surfaces that tried got the wrong spelling: `/bbb status`
-- rendered "TwistingNether" until Core.lua grew its own resolver, and Tooltip.lua's
-- closed-window cue rendered it until this one existed. Published from here for the
-- reason LocaleLabel and SafeEcho are — two files want it, and a hardened resolver
-- that gets copied is how two surfaces come to disagree about one realm.
--
-- Answers nil rather than a placeholder, deliberately. A caller has already decided
-- WHETHER to name a realm — that is an identity question, and GetUploadRealmName is
-- where it is answered — so this decides only HOW to spell it, and the fallback
-- belongs to the caller that already holds a resolved name. Inventing a second
-- "UnknownRealm" here would let a sentence name a realm this client never resolved.
--
-- The emptiness test is not decoration: the client answers `""` for a realm name
-- before identity settles, and `""` is TRUTHY in Lua, so a presence test would let
-- an empty spelling through. (What GetUploadRealmName's own comment records forty
-- lines up is the complementary half — GetNormalizedRealmName is the API that is
-- absent before PLAYER_LOGIN and again between loading screens, which is why the
-- fallback arm that reads THIS global exists at all. Do not restate that property of
-- the wrong API here; the two are different clocks.)
--
-- `type(f) == "function"` + pcall, the same shape the four other client probes in
-- this file use, and it is not belt-and-braces: this accessor's one caller is
-- Tooltip.lua's closed-window cue, which runs from inside `OnTooltipSetItem` under
-- the client's default of hidden Lua errors — and it runs PAST the point where that
-- cue has already consumed its once-per-session latch. A raise here therefore cost
-- the hover AND the explanation, permanently, which is strictly worse than the nil
-- this now answers. A shared accessor's hardening bar is its strictest caller's.
function BBB:GetDisplayRealmName()
    local f = _G.GetRealmName
    if type(f) ~= "function" then return nil end
    local ok, name = pcall(f)
    if not ok or type(name) ~= "string" or name:match("^%s*$") then return nil end
    return name
end

-- A clock answer this addon is willing to stamp a record with. Positive and
-- finite, nothing more: `> 0` also rejects NaN (every comparison against a NaN is
-- false) and the huge test rejects an infinity, which is positive and would
-- otherwise pass. Deliberately NOT held to integer-ness or the 2^53 bound —
-- Bridge.lua's windowIsOpen argues at length why those are promises the WIRE made
-- about a delivered stamp and a client clock is not that value.
local function usableClock(v)
    if type(v) == "number" and v > 0 and v < math.huge then return v end
    return nil
end

-- Server epoch (seconds), or nil when the client publishes no usable clock.
-- Callers OMIT the field rather than storing a 0: every timestamp in the wire
-- contract is a positive integer, so a 0 fails the schema and — unlike an absent
-- key — occupies a capture slot with a record no reader will ever accept.
--
-- THE CONTRACT IS THIS ACCESSOR'S, NOT THE CALL SITES'. An `or` chain guards
-- against a MISSING api, never a misbehaving one: `0` is truthy in Lua, so a
-- GetServerTime answering 0 — a server clock not yet delivered, or the time()
-- fallback on a machine booting with a dead or unset RTC, the case
-- test_entitlement.lua's window matrix already cites — short-circuited the
-- fallback and was returned verbatim. Every `if not now` guard in the addon then
-- accepted it, and each one wrote the exact value its own comment says it exists
-- to prevent: scannedAt = 0 (StoreExport destroys the realm's previous, uploadable
-- export and replaces it with an envelope the ingest contract's positiveInteger
-- rejects — 422 forever, good export already gone), lastSeen = 0 (1970 falls
-- outside the retail no-scan fetch set's 60-day bound, so that realm silently
-- stops receiving retail tooltip prices), capturedAt = 0 (sorts a just-captured
-- character oldest in PruneCharacters). Normalizing HERE makes all of them correct
-- at once, which is why the fix is not a `> 0` at each call site.
--
-- Both arms are normalized, not just the first: a dead RTC is exactly the state in
-- which time() is the one answering 0, and falling back to an unchecked value
-- would rebuild the hole one call deeper. Bridge.lua's windowIsOpen keeps its own
-- `now <= 0` as belt-and-braces — a price window is the one gate that must never
-- widen, so it does not delegate its refusal to anyone.
--
-- THE SAME REASONING ONE STEP EARLIER: each global is reached through `type(f) ==
-- "function"` and a pcall, not through truthiness. `_G.GetServerTime and
-- GetServerTime()` calls whatever is under the name, so a non-callable value raised
-- "attempt to call global" and a throwing one raised its own error — out of five
-- call sites this accessor was built to make total: the unwrapped `/bbb status`
-- handler, a tooltip hook on every hover, the scan and character envelope writers,
-- and `windowIsOpen`, the one gate standing between a file on disk and an in-game
-- price. A raise there is not "no clock" (which every caller already handles) but a
-- dead surface, and it is why the fix belongs at the accessor rather than at each
-- caller: a call site that forgets the wrap is the failure mode, and there are five.
--
-- Refusing the FIRST arm must fall through to the second, not answer nil, which is
-- what makes this two named calls instead of one inline chain.
local function clockFrom(f)
    if type(f) ~= "function" then return nil end
    local ok, seconds = pcall(f)
    if not ok then return nil end
    return usableClock(seconds)
end

function BBB:ServerNow()
    return clockFrom(_G.GetServerTime) or clockFrom(_G.time)
end

-- Realm key used for both AppData lookup and scan export envelopes.
--
-- Dispatches on `self`, not on the `BBB` upvalue, as every other method on this
-- table does. These two were the only colon-methods in the file that ignored their
-- own receiver: harmless while exactly one addon object exists, but it made them
-- the two functions a scoped copy of the addon table could not redirect — they
-- would read the real client state through the module-level upvalue and answer a
-- key the caller never asked for. The price lane's tests lean on scoped copies
-- more heavily than anything else here, so that is the wrong pair to make
-- un-stubbable.
function BBB:GetRealmKey()
    local realm = self:GetRealmName()
    if self.IS_CLASSIC then
        return realm .. "-" .. self:GetFactionKey()
    end
    return realm
end

-- The MARKET key: `<Realm>-<Faction>` on EVERY flavor, and the identity the website
-- scopes a task by.
--
-- It is a second key rather than a change to the one above because the two answer
-- different questions and only one of them is free to move. `GetRealmKey` is the
-- DATA key — the AppData path the helper writes prices under, the scan and
-- character envelopes' realm field, the per-realm buckets already on disk — and it
-- drops the faction suffix on a non-Classic client because Retail's auction house
-- is faction-blind and connected-realm-merged, so one pool serves both sides.
--
-- The MARKET the site compiled a task for is not that pool. `economyScopeSet.ts`
-- builds `realmFaction` as `<realm>-<faction>` from the character row on every
-- flavor, so a Retail `post` or `cancel_scan` task arrives carrying a faction the
-- data key cannot express, and comparing the two refused every such task before any
-- lane saw it. On Classic the two keys are the same string, which is what makes
-- accepting both readings a widening of nothing there.
--
-- Same receiver discipline as `GetRealmKey` above, and for the same reason: a
-- scoped copy of the addon table has to be able to redirect it.
function BBB:GetMarketKey()
    return self:GetRealmName() .. "-" .. self:GetFactionKey()
end

-- `<REGION>:<Name>-<Realm>-<Faction>`, the exact RegionCharacterKey carried by
-- post/cancel action blocks. Build it from upload identity rather than display
-- fallbacks: a task for an unresolved character must refuse, never match a key made
-- from "UnknownRealm" or "Neutral" invented by a display accessor. Era mode prefixes
-- identify a product on the addon wire; the account registry key carries its base
-- geographic region, which is what the server's constructor emits.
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

-- The region half of that key on its own: the BASE code of this client's upload
-- region (`SoD-US` and `HC-US` are both `US`), or nil when the upload region is
-- unresolved or has no member in the key's closed set. Published for Bridge's
-- character-scope predicate, which compares a server-built key's region half against
-- exactly what this constructor would have written.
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

-- WoW Forever's REGION rule, and since decision D58 it is the rule for every lane the
-- product has rather than for the auction scan alone.
--
-- REGION: `isBaseRegion`, i.e. US and EU. The backend registers exactly two
-- `game_versions` rows for the version — (`forever`, `us`) and (`forever`, `eu`),
-- the two regions Blizzard ships the product in — so a KR or TW upload would carry a
-- (version, region) pair no row can resolve, and would be refused at the far end
-- after the client had already spent a scan on it. The DOWNLOAD side asks the same
-- region question of the same two rows, which is why `HasPricePool` reads this helper
-- rather than spelling `isBaseRegion` again: one Forever region rule, every caller.
--
-- LANES: all of them but the Black Market. The first Forever wave opened the auction
-- scan and nothing else, and the hold was real while it lasted: character sync,
-- inventory, gold, professions, locations, the ledger and task sync each carry a
-- version enum of their own end to end — the wire schema, the helper's
-- `TRACKABLE_VERSIONS`, the server's own tables — and answering true before those
-- widened would not have opened a lane but a LOOP, the collector capturing while the
-- helper queued an upload the server answers 400 for and the queue retried a payload
-- no version of the server would ever accept.
--
-- D58 SPENDS THAT ARGUMENT by widening all three sides in ONE wave: the server's
-- `TrackableVersionSlugSchema`, `CharacterGameVersionSchema` and `WORKFLOW_FLAVORS`,
-- the helper's `TRACKABLE_VERSIONS`, `wire_trackable_version` and
-- `wire_install_flavor`, and this file. What held the lanes shut was the wire, and the
-- wire now carries `forever` — the same token the scan lane and the `game_versions`
-- slug already use — so a captured roster lands instead of looping. The owner is the
-- one who found the cost of the hold, in game on the beta: the Dashboard's gold block
-- read "this game version uploads nothing" on the very client whose scan was
-- uploading.
--
-- The Black Market is the exception and it is a fact about the GAME rather than a
-- wire nobody widened: see `IsBmahUploadSupported` below.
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
    -- Forever's scan lane is not one source among several the way TBC's and MoP's
    -- are: Blizzard's Game Data API publishes nothing for the product and TSM carries
    -- no region for it, so a companion scan is the ONLY way any Forever price reaches
    -- the site. That is why THIS predicate is the one the version was wired into
    -- first, a wave ahead of the rest of them — and the rest of them arrived with
    -- decision D58, so the arm below is no longer the only Forever row in this file.
    --
    -- An `HC-` or `SoD-` region never satisfies it, and `isBaseRegion` is why. `SoD-`
    -- cannot occur here (the prefix is version-gated to classic-era). `HC-` CAN: WoW
    -- Forever ships its OWN Hardcore ruleset — its client carries
    -- C_GameRules.IsHardcoreActive and a Hardcore Character Transfer — so it is not only
    -- an Era mode token. The owner ruled on 2026-09-23 that it is a market of its own
    -- (#480 O-3), and the wire registers none yet, so the refusal holds until the
    -- website ships one; `IsForeverHardcore` below lets a surface say so instead of
    -- blaming the region.
    if version == "forever" then
        return isForeverUploadRegion(region)
    end
    return version == "classic-era" and (region == "SoD-US" or region == "SoD-EU")
end

-- A WoW Forever character on the Hardcore ruleset: the version is forever and the
-- upload region carries the `HC-` prefix `specialModePrefix` adds. Every lane is shut
-- for it (see above), and this is how a status surface names that state honestly.
-- LIVE on every call: the prefix is re-read each time, so this answers the ruleset the
-- client reports now, never the one the session was keyed under.
function BBB:IsForeverHardcore()
    if clientCall(self.GetGameVersion, self) ~= "forever" then return false end
    local region = clientCall(self.GetUploadRegionKey, self)
    return type(region) == "string" and region:find("^HC%-") ~= nil
end

-- A WoW Forever client that cannot read its own ruleset under the strict rule
-- (`FOREVER_RULESET_FAIL_CLOSED`): `foreverRulesetPrefix` answers nil, which closes every
-- upload lane through the nil `uploadRegionKey` answers for it. Published so a status
-- surface names that refusal instead of blaming the region, the reason
-- `IsPublicTestClient` is published. With the rule off, the default until the Hardcore
-- release, an unreadable reading is a normal ruleset, so this answers false and every
-- surface that asks stays silent, because nothing is closed.
function BBB:ForeverRulesetUnreadable()
    if clientCall(self.GetGameVersion, self) ~= "forever" then return false end
    return foreverRulesetPrefix() == nil
end

-- A WoW Forever client whose live ruleset reading says Hardcore — the reading alone,
-- not the region accessor `IsForeverHardcore` reads through, so a client whose upload
-- region is closed for another reason (a public-test refusal, an unmapped id) still
-- answers what its ruleset is. The gate on the re-key's retraction: what a session
-- wrote under the normal market before the client reported Hardcore is withdrawn only
-- when the client positively reports Hardcore, never on an unreadable reading.
function BBB:ForeverRulesetHardcore()
    if clientCall(self.GetGameVersion, self) ~= "forever" then return false end
    return foreverRulesetPrefix() == "HC-"
end

-- Whether `key` agrees with the live WoW Forever ruleset reading on the `HC-` prefix.
-- `key` is a region token or a key led by one (`US`, `HC-US/<Realm>-<Faction>`); nil
-- asks only whether the reading can be taken at all.
--
-- The write-time half of the Hardcore guard (spec A1, R1). The session keys itself once
-- — Bridge's data key, Scanner's scan key, a replicate visit's region, the ledger's
-- market — and a ruleset reading that changes after that point would otherwise file a
-- Hardcore character's writes under the normal market for the rest of the session.
-- Every write that persists a key asks this first (through Bridge's
-- `ConfirmRulesetKey`, which also checks the session's own key).
--
-- TWO RETURNS: whether the key agrees, and whether a refusal is a CONTRADICTION — the
-- live reading names the other ruleset — rather than a reading this client cannot take.
-- Only a contradiction is evidence the session was keyed wrong, so only it resets the
-- session; under the strict rule (`FOREVER_RULESET_FAIL_CLOSED`) an unreadable reading
-- refuses the write and changes nothing else. With the rule off, the default until the
-- Hardcore release, that reading is a normal ruleset and is compared like one.
--
-- OFF FOREVER IT ALWAYS AGREES. Era's Hardcore and Season of Discovery prefixes keep the
-- rule `specialModePrefix` states: a missed prefix there closes a lane, so no write
-- needs this second look.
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
    -- FOREVER'S ROW, opened by decision D58 and stated BEFORE the classic-era arm
    -- below because a Forever region is never a `SoD-` one: the two arms cannot both
    -- answer, and the version check is the cheaper discriminator.
    --
    -- It reads the same `isForeverUploadRegion` the scan lane does, which is the
    -- point of that helper: the character lane's two `game_versions` rows are the
    -- scan lane's two rows, so a region that can upload a scan can upload a roster
    -- and a second region rule here would be a second answer to one question.
    --
    -- WHAT MADE IT SAFE was the rest of the path widening in the same wave. While the
    -- wire schema, the helper's `TRACKABLE_VERSIONS` and the server's character tables
    -- had no `forever` member, a true here bought a LOOP rather than a lane — the
    -- collector captures, the helper queues, the server answers 400, the retry never
    -- succeeds. D58 widens all three sides at once, so the roster has somewhere to
    -- land. What the hold cost until then was visible in game: this predicate is what
    -- the Dashboard's gold block, `/bbb characters`' capability qualifier and
    -- `Logistics.lua`'s section gate all read, so a Forever player was told their game
    -- version uploaded nothing while their auction scan was uploading.
    if version == "forever" then return isForeverUploadRegion(region) end
    local sodRegion = string.match(region, "^SoD%-(.+)$")
    return version == "classic-era" and sodRegion ~= nil and isCharacterRegion(sodRegion)
end

-- FOREVER HAS NO ROW HERE, and after decision D58 this is the ONLY Forever lane still
-- shut — because it is a fact about the GAME rather than a wire nobody widened. The
-- Black Market auctioneer arrived in Mists of Pandaria (5.0.4), so a 1.x world has no
-- such auctioneer to observe, which is the same reason `BlackMarket.lua` is absent
-- from the Forever TOC rather than runtime-gated in it. A row here would describe a
-- capability the client could never exercise, so no widening of the wire ever earns
-- one.
function BBB:IsBmahUploadSupported(region)
    local version = self:GetGameVersion()
    region = region or self:GetUploadRegionKey()
    if not region then return false end
    if version == "retail" then return isCharacterRegion(region) end
    return version == "mists" and isBaseRegion(region)
end

-- Whether a canonical price pool exists for this client's (game version, region).
-- The DOWNLOAD side of the same contract the three predicates above cover for
-- uploads, and it is a separate axis: TBC, MoP and Forever can upload scans AND be
-- priced, Retail can never be scanned but is always priced, and Wrath/Cata/plain-Era/
-- Hardcore can do neither.
--
-- Mirrors desktop protocol.rs `wire_price_version`, which is what actually decides
-- whether a realm-registry entry turns into a request: retail in US/EU/KR/TW,
-- tbc/mists/forever on a plain US/EU, and classic-era only through a `SoD-` prefix it
-- strips to a base region. Anything else has no price route — but RecordRealm
-- still RECORDS such realms, deliberately: the desktop's `read_addon_realms` lane
-- is un-gated by design, and the poolless-poll question is a desktop-side issue
-- rather than a reason to gate here.
function BBB:HasPricePool(region)
    local version = self:GetGameVersion()
    region = region or self:GetUploadRegionKey()
    if not region then return false end
    if version == "retail" then return isCharacterRegion(region) end
    if version == "tbc" or version == "mists" then return isBaseRegion(region) end
    -- FOREVER'S ROW, and it is the row that separates this predicate from the three
    -- above it. `isForeverUploadRegion` names the UPLOAD side's region rule; this arm
    -- asks the same question of the DOWNLOAD side and gets the same answer, because
    -- both are the two `game_versions` rows the backend registers for the version —
    -- (`forever`, `us`) and (`forever`, `eu`). It mirrors the desktop's
    -- `wire_price_version` (`protocol.rs`, `forever + US/EU`) exactly as the rows above
    -- mirror their own arms of it. The beta client reports an id the base map leaves
    -- unmapped, so the region here comes from the Forever test-region row above
    -- (`FOREVER_TEST_REGION_BY_ID`, D39a) and reads `US`.
    --
    -- WHAT IT OPENS IS FOUR THINGS, not one, and the fourth is why it could not keep
    -- waiting. Three are the player-facing surfaces `CanReceivePriceDelivery` gates
    -- below — the `/bbb tooltip` toggle, its help row and the `/bbb status` price
    -- segment. The fourth is the LOCAL scan-fresh source: `Scanner.openScanPrices`
    -- gates on this predicate, so while it answered false a Forever player's own
    -- banked sweep priced nothing of theirs. That is the state the owner met in game
    -- on the beta, holding a 10,185-row export the addon would not read back to them
    -- (decision D51, superseding D48's addon half).
    --
    -- FOREVER IS THE ONE POOL THIS COMPANION FILLS. Every other row here describes a
    -- feed somebody else produces — Blizzard's API for Retail, TSM for TBC, MoP and
    -- Season of Discovery — and the addon is a consumer of it. Blizzard publishes
    -- nothing for Forever and TSM carries no region for it, so a companion scan is the
    -- only Forever price that exists anywhere, which makes the scan-fresh source the
    -- FIRST price a Forever player ever sees rather than a head start on a delivery
    -- already on its way.
    --
    -- THE DELIVERED HALF ARRIVES BEHIND IT, and this row is what lets it render when
    -- it does. The server mints Forever delivery grants and publishes the stream
    -- (D19/D20) and the helper's mapper has had its Forever arm since A1, so the two
    -- outer halves were already open and a delivered chunk was landing on an addon
    -- that would not draw it — wasted work rather than a leak, but wasted. The chunks
    -- themselves have arrived since the server's Forever ingest deployed (PR #3107)
    -- and helper 1.17.0 shipped, and since 1.18.0 as continuous chunks the helper
    -- refreshes every ten minutes for addon 0.31.0 and later — so this arm opens the
    -- delivered chunk and the scan-fresh source both.
    if version == "forever" then return isForeverUploadRegion(region) end
    local sodRegion = string.match(region, "^SoD%-(.+)$")
    return version == "classic-era" and sodRegion ~= nil and isBaseRegion(sodRegion)
end

-- Can a price delivery ARRIVE on this client at all? The gate on all three of the
-- addon's player-facing price surfaces — the `/bbb tooltip` toggle, its help row,
-- and the `/bbb status` price segment — and the reason it exists as one predicate
-- rather than three conjunctions is that those surfaces must open and close
-- together or the addon offers a preference it cannot honour.
--
-- IT ASKS THE DOWNLOAD QUESTION. The three surfaces asked the UPLOAD one
-- (IsScanUploadSupported) for as long as a Classic scan was the only way a window
-- was ever earned, and the two answers were the same for every client that
-- mattered. Retail is where they part: it can never be scanned — Blizzard's own
-- API is the source there — and it is always priced, so the hourly no-scan
-- delivery lane arrives on precisely the flavor the old gate closed hardest.
--
-- IT GRANTS NOTHING, and neither half of it can. The kill switch is read at CALL
-- time (see its own comment above) and lives in a file any player can edit; the
-- pool half only says a route EXISTS for this (game version, region). What is
-- actually drawn still needs the desktop to have delivered a chunk and that
-- chunk's own `expiresAt` to be open, which `Bridge.currentBucket` re-checks on
-- every read — or, on a client with a scan-fresh snapshot, `openScanPrices`'s own
-- window over a sweep this device took. A player who edits either half buys
-- themselves the command and no prices.
--
-- Fail-closed on identity, inherited from HasPricePool's `GetUploadRegionKey`
-- default: a public-test client, a missing or throwing GetCurrentRegion and an
-- unmapped region id all answer false, on Retail as anywhere else. That costs a real
-- Retail player a surface on a client that cannot name its own region — the right
-- trade, since the alternative is describing a delivery keyed to a region this
-- install could not spell.
--
-- THE FOREVER BETA IS THE ONE CLIENT THAT ANSWERS TRUE THROUGH BOTH OF THOSE, and it
-- does so by inheritance rather than by an exception written here: `uploadRegionKey`
-- admits a public-test Forever client (D8 — there is no live Forever client to
-- protect from a copy), and the Forever test-region row above places its otherwise
-- unmapped id. So the surfaces open on the beta exactly as they would on a launched
-- Forever client, which is the point: the beta economy IS the Forever economy until
-- 2026-11-04, and a player reading it is reading the real market.
--
-- THE RENDER CLOSES ON THE SAME IDENTITY, and keeping the two halves on one predicate
-- is the property to preserve here. `Bridge.dataKey`'s last-resort arm refuses when
-- `GetUploadRegionKey` answers nil, so a client that cannot resolve its upload region
-- resolves no price bucket at all. It used to resolve one: `GetDataKey`'s region half
-- is `GetRegionKey` with its documented "US" display fallback, so such a client still
-- DREW a chunk delivered under "US/<Realm>" while this predicate closed the toggle,
-- the help row and the status segment for it — a price line the player had no control
-- left to hide. The display fallback itself is untouched and remains the right answer
-- for `/bbb status`'s key dump; what must not come back is a resolution path that
-- reaches a bucket through it.
--
-- THE REGION ARGUMENT IS A LIMITATION, NOT AN INVITATION. Supplying it skips
-- `GetUploadRegionKey` entirely — the public-test, missing, throwing and unmapped
-- refusals with it — so a caller can obtain `true` on a client this predicate would
-- otherwise close. And it would still answer the wrong question for a realm-registry
-- row: the game version always comes from `GetGameVersion()`, i.e. the RUNNING
-- client, so `CanReceivePriceDelivery("US")` on a Classic Era client answers about
-- Era however retail the row being asked about. It is kept for signature parity with
-- the three upload predicates and pinned so the bypass cannot change unnoticed; do not
-- use it to ask about a row. A row-based caller needs a `(gameVersion, region)`
-- signature, which is a widening nothing has asked for.
function BBB:CanReceivePriceDelivery(region)
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then return false end
    return self:HasPricePool(region)
end

-- The word a post row is SKIPPED with when the price it would post at falls under
-- the minimum the player configured (`AHPost.lua`'s AUC-D4 floor). Published here
-- rather than written into the lane because it is a DEGRADE SWITCH as much as a
-- constant: `below_min` is the receipt vocabulary's own member for this fact, and
-- an install talking to a server that predates it flips this to `price_moved` —
-- true, but useless to the site, which then cannot learn the task is unexecutable
-- at the configured floor and re-ships it. Read at CALL time, so a flip takes
-- effect without a reload.
BBB.AH_SKIP_REASON_BELOW_MIN = BBB.AH_SKIP_REASON_BELOW_MIN or "below_min"

-- ── Blizzard's addon compartment entry point ────────────────────────────────
--
-- The message Core.lua prints when the embedded Ace3 libs are absent, shared with
-- the compartment handler below so the two cannot drift into two accounts of one
-- state. Deliberately NOT a locale key: this is what the addon says when its very
-- first library lookup failed, and a string it has to resolve through a table is a
-- second thing that can be missing at the moment it is explaining that something
-- is missing.
BBB.LIBS_MISSING_MESSAGE = "|cffff5555BootyBayBroker:|r embedded libraries missing"
    .. " — run the packager or fetch Libs/ (see addon/Libs/README.md)."

-- PUBLISHED FROM HERE, not from Core.lua, and the difference is a shipped
-- configuration rather than a hypothetical. `## AddonCompartmentFunc:` takes the
-- NAME of a global function and the compartment calls `_G[name]` on click, so a
-- declared name whose global does not exist errors in the player's face — every
-- TOC declares this one.
--
-- Core.lua published it, and Core.lua does not always REACH its own publication:
-- its first statements are `LibStub("AceAddon-3.0", true)` and a fail-loud early
-- return. `.pkgmeta` sets `enable-nolib-creation: yes`, so the packager emits a
-- `-nolib` zip with the Libs/ externals absent — a player on that variant without a
-- standalone Ace3 gets a TOC advertising an entry point that was never created.
-- Retail is where the compartment definitely exists AND where the nolib variant is
-- most likely to be installed.
--
-- Constants.lua is FIRST in every TOC and uses no external libs at all (this file's
-- own header says so), so it is the one place a global can be published that cannot
-- be skipped by a missing dependency.
--
-- The body resolves BBB.OnSlashCommand at CALL time and answers the libs message
-- when there is none. In that state the addon is already fully non-functional and
-- has said so at load; what this adds is that the compartment button explains
-- itself rather than doing nothing (or raising) when a player reaches for the one
-- affordance the TOC advertised.
--
-- THE CLICK TOGGLES THE WINDOW, as the minimap launcher's left click and the key
-- binding do: the compartment is one of the ways into the window UI/Window.lua
-- names, and a click that printed the status block to chat was a door that opened
-- onto the wrong room. `BBB_ToggleWindow` (UI/Window.lua, published at that file's
-- scope) is resolved at call time, and it answers false when no window showed or
-- hid — the shell's kill switch, a client that refused CreateFrame — which falls
-- back to the status block this click always printed. `/bbb status` still prints it.
--
-- pcall'd whole: this runs from Blizzard's own UI code rather than from a slash
-- handler, and a raise inside somebody else's OnClick is theirs to explain.
_G.BBB_OnAddonCompartmentClick = function()
    pcall(function()
        if not BBB.OnSlashCommand then
            print(BBB.LIBS_MISSING_MESSAGE)
            return
        end
        local toggle = rawget(_G, "BBB_ToggleWindow")
        if type(toggle) == "function" and toggle() then return end
        BBB:OnSlashCommand("status")
    end)
end

-- ── Workflow constants and the four `/bbb tasks` read-outs (ES-WIRE-24) ─────
--
-- WHY THIS BLOCK IS HERE AND NOT IN THE SUBSYSTEM THAT OWNS EACH FACT. Everything
-- below has to answer on EVERY flavor: the plan family delivers everywhere
-- (docs/workflow-plans-design.md section 5), so its diagnostics do too. This file
-- is the only one in every TOC that is nobody else's single-owner file, and it
-- already holds the cross-cutting readers every flavor needs and no subsystem owns
-- (BBB:AuctionGeneration, BBB:GameVersionToken, BBB:HasPricePool). The read-outs are
-- thin: each reads accessors OTHER files publish, feature-detects every one of them,
-- and reports the absence rather than a fabricated zero.

-- ── The professions lane's caps ─────────────────────────────────────────────
--
-- All three on BBB and on every flavor, because Collectors.lua's aggregate budget
-- bills the professions store from them and that file is in every TOC.
--
-- 2 500 rather than 1 000: a maxed character carries two professions across a dozen
-- expansion child skill lines plus cooking and fishing, and truncating a real
-- account makes the site's craft queue oscillate across logins. 24 lines rather than
-- 6, for the same expansion-child-line reason.
BBB.PROFESSIONS_MAX_RECIPES_PER_CHARACTER = 2500
BBB.PROFESSIONS_MAX_SKILL_LINES = 24
-- DERIVED, never chosen: the per-CHARACTER id cap in bytes, at the eight a key
-- plus its joining comma costs.
--
-- IT IS NOT A DIVISION OF THAT CAP. The earlier derivation was
-- ceil(2 500 / 24) x 8 = 840, which reads the per-character budget as something a
-- line takes a twenty-fourth of — true only where a profession's recipes arrive
-- split across expansion child skill lines, which is Retail's shape and nobody
-- else's. On WoW Forever, and on every classic-style client, ONE line holds the
-- whole profession: a 160-recipe Blacksmith stored 105 keys and dropped 55 while
-- 2,395 of the same character's 2,500 ids sat unspent. The loss was flagged
-- `truncated`, which makes the site read a maxed profession as a partial one; the
-- recipes are gone either way.
--
-- THE PER-CHARACTER CAP IS WHAT BOUNDS THE TOTAL. `addRecipe` spends one shared
-- `budget.remaining` across every line of a capture, so the total cannot exceed
-- 2,500 ids however this bound is set. What this bound must not be is SMALLER
-- than that, or a flat single-line profession is cut while the budget it is being
-- cut for goes unused. Equal is the value that makes the two constants agree
-- about one budget instead of disagreeing about two.
BBB.PROFESSIONS_MAX_RECIPE_CHARS = BBB.PROFESSIONS_MAX_RECIPES_PER_CHARACTER * 8

-- Cooldown rows one captured line may carry, the wire's own
-- PROFESSIONS_MAX_COOLDOWNS_PER_LINE. Generous by construction: a profession has
-- a handful of daily transmutes, not a table of them. It lives beside the caps
-- above rather than in the collector for the reason they do — read at CALL time,
-- so an `AppData.lua` override is a value change, and published on every flavor
-- so the budget block can bill it whether or not the collector loaded.
BBB.PROFESSIONS_MAX_COOLDOWNS_PER_LINE = 8

-- The lane's kill switch (D-H). Off severs capture, storage and — because there is
-- nothing left to read — everything downstream. It GRANTS nothing when on, in the
-- IN_GAME_PRICE_DELIVERY_ENABLED tradition: consent is still the helper's to write.
if BBB.PROFESSIONS_UPLOAD_ENABLED == nil then BBB.PROFESSIONS_UPLOAD_ENABLED = true end

-- ── The two ANNOTATION strings a captured line carries beside its keys ──────
--
-- Per-craft result quantity and the unpinned-slot mark travel as their own
-- comma-joined ASCII strings, in the recipe string's own form and split by the
-- same helper: one string constant per line each rather than one per recipe,
-- which is the whole reason the recipe ids are joined in the first place.
--
-- BOTH ARE DERIVED FROM THE RECIPE BOUND, never chosen beside it. `slots` holds a
-- SUBSET of the keys `recipes` holds, so the recipe bound already fits it; a `qty`
-- entry is one of those keys plus `:<n>`, so twice the recipe bound holds every
-- pair a full line can produce. Two independently picked numbers here would be two
-- constants disagreeing about one budget — the mistake the recipe bound's own
-- derivation records.
BBB.PROFESSIONS_MAX_SLOT_CHARS = BBB.PROFESSIONS_MAX_RECIPE_CHARS
BBB.PROFESSIONS_MAX_QTY_CHARS = BBB.PROFESSIONS_MAX_RECIPE_CHARS * 2

-- ── The sweep's pacing (ES-CRAFT-14) ────────────────────────────────────────
--
-- A profession row costs far more than an auction row: one legacy row is
-- GetTradeSkillInfo + GetTradeSkillNumMade + GetTradeSkillNumReagents + up to
-- twelve reagent reads + two link reads, so importing sixty of them in a turn
-- would put well over a thousand client calls into the frame the player just
-- opened their profession window on. Scanner.lua's norms are 500 rows at 2 ms
-- because a scan row is about one call; these are the same budget re-derived for
-- a row that is roughly thirty.
--
-- The ROW figure is a ceiling and the millisecond figure is the binding control:
-- an unreadable clock leaves the row ceiling alone rather than unbounding
-- anything, which is the direction that keeps a client with no profiler slow
-- instead of frozen.
BBB.PROFESSIONS_ROWS_PER_TICK = 10
BBB.PROFESSIONS_WORK_BUDGET_MS = 2

-- How often a list that moves under the walk may make it start again. The
-- enumerable legacy space is the window the player is looking at, and it moves
-- when they type in the search box, tick "have materials" or collapse a header —
-- so the honest answer to a mid-sweep list update is to walk it again. Past this
-- many restarts the walked rows are stored under an `unknown` view instead: a
-- fourth restart is a list that is not settling, and re-reading it forever is a
-- client this addon has taken over rather than observed.
BBB.PROFESSIONS_MAX_SWEEP_RESTARTS = 3

-- ── The auction-duration fallback, keyed by GENERATION ──────────────────────
--
-- Rung 3 of Bridge.lua's durationCode ladder, and the reason it exists is a recorded
-- SOURCE CONFLICT rather than a capability: one documented posting call states
-- 2/8/24 hours and the other two state 12/24/48, with the client badges overlapping.
-- The client's own table is read first (rungs 1 and 2); this is what stops every
-- post task being unexecutable everywhere when a client publishes neither.
--
-- KEYED BY THE RUNTIME GENERATION VERDICT, never by which client this is — the
-- discriminator is BBB:AuctionGeneration() and a client-to-generation table is
-- banned outright and source-guarded. An UNDECIDED generation deliberately gets no
-- row: the ladder then answers nothing and the choke refuses visibly, which is the
-- fail-closed direction.
--
-- AND NEITHER DOES `legacy`, since 2026-09-08. The row read 2/8/24 — the ORIGINAL
-- WoW auction durations, which patch 3.3.3 replaced with 12/24/48 — so every legacy
-- house from Wrath forward (Wrath 3.4.x, Cataclysm 4.4.x, MoP 5.5.x; the addon ships
-- to MoP alone of the three now) ran 12/24/48 while this fallback answered the 2005 set. That is not a
-- diagnostic: `AHPost.lua` stores it as `durationHours`, the confirm bar renders it,
-- and `UI/Auctioning.lua` matches it back to an ordinal to read the deposit — so the
-- player confirmed a post against a label from the wrong expansion. Classic Era is
-- the only 2/8/24 client and it is a SCAN flavor with no live post evidence either
-- way, so there was no correct single legacy row to write; the honest answer is the
-- one this ladder's own comment already names. A legacy client publishing no
-- `AUCTION_DURATION_*` labels (the ladder's first rung) now answers nothing here and
-- the post refuses `client_refused` — visible and specific, because the family IS
-- supported and one lookup is what is missing.
--
-- `modern` stays: 12/24/48 is documented for `C_AuctionHouse.PostItem` and is
-- identical across every client that has a modern house, so it is a fact rather than
-- a guess about which client this is.
BBB.AUCTION_DURATIONS = {
    modern = { short = 12, medium = 24, long = 48 },
}

-- ── The addon's own schema declaration (spec 02 section 5.10) ──────────────
--
-- The advertised schema set is bounded by the ADDON, not only by the helper: the
-- capabilities POST sends intersect(helper_supported, addon_declared) per lane, so a
-- helper updated while this addon has not never receives a body the resident build
-- would reject whole. The channel is the existing SavedVariables read — the helper
-- parses BootyBayBrokerDB.global.workflowSupport with its no-VM reader and treats an
-- absent or unparseable declaration as {1}, fail-closed.
--
-- FOUR INDEPENDENT SETS, because a schema version is a per-LANE fact: a device that
-- agrees plan 1 can still upload ledger 1, and coupling them would cross-gate the
-- lanes by another route.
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

-- What THIS BUILD can decode, as a fresh table per call: the declaration
-- `{ addonVersion, planSchemaVersions, ... }`, carrying no stamp — the stamp is the
-- publisher's, and it is written beside the declaration rather than into it.
--
-- Fresh rather than shared: the declaration is written into SavedVariables, and a
-- caller holding the resident table could edit what the helper reads next login.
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

-- Write the declaration into `db.global.workflowSupport`, and say whether the file
-- the helper reads has CHANGED — nil where no database could be reached at all.
--
-- The answer is the /reload consequence rather than bookkeeping: SavedVariables
-- flush only on reload, logout or quit, so a declaration this call had to change is
-- one the helper is still advertising the OLD version of until the player reloads.
-- That is precisely the state the site renders as "reload pending" and
-- `/bbb tasks support` prints as stale.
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
    -- The stamp is the SERVER clock the rest of this wire is keyed to; a client that
    -- publishes none writes the declaration without one rather than inventing a
    -- time, because the helper drops an out-of-contract stamp and keeps the sets.
    local stamped = nil
    if type(self.ServerNow) == "function" then
        local answered, now = pcall(self.ServerNow, self)
        if answered and type(now) == "number" and now > 0 then stamped = now end
    end
    store.writtenAt = stamped
    return true
end

-- ── The enum label vocabularies (spec 02 section 9.2) ──────────────────────
--
-- NINE closed sets this wire introduces that reach a player-facing frame with no key
-- of their own. They are declared ONCE, here, and consumed by id everywhere else —
-- the rule UI/Widgets.lua's shared column headers already follow, and the reason
-- twelve surfaces cannot mint twelve parallel keys for one word.
--
-- Every label resolves at CALL time through BBB.LocaleLabel, because Locales\enUS.lua
-- loads after this file in every TOC: a label captured here at module load would be
-- nil for the whole session.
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

-- The code sets, published as ARRAYS so a surface can iterate one. Derived from the
-- label table rather than restated beside it: two lists agree until the day one of
-- them matters.
BBB.WORKFLOW_ENUM_VOCABULARIES = {}
for vocabulary, labels in pairs(WORKFLOW_ENUM_LABELS) do
    local codes = {}
    for code in pairs(labels) do codes[#codes + 1] = code end
    table.sort(codes)
    BBB.WORKFLOW_ENUM_VOCABULARIES[vocabulary] = codes
end

-- The player-facing label for one closed-set code, or nil. `vocabulary` is one of
-- `BBB.WORKFLOW_ENUM_VOCABULARIES`' keys and `code` a member of that vocabulary.
--
-- nil rather than the code itself, because a token leaking onto a frame is the
-- failure this table exists to prevent: a caller that gets nil has to decide what
-- to render, and a caller handed `below_vendor` would just print it.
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
--
-- TWO facts about the rows `/bbb tasks` does not show, and they are different facts.
-- An UNREADABLE row (malformed, or a task kind newer than this build) needs a newer
-- addon version to display. A BLOCKED row is what `applyWorkflowPlan` counts in
-- `blockedTasks`: an action task whose `action` block this build refused at ACCEPT
-- time — missing, disagreeing with its task, carrying fields this version does not
-- know, an unattributable figure, over a per-kind ceiling — or a note kind carrying
-- one. It is not the action choke's runtime refusal (those rows ARE shown, and
-- `/bbb tasks adapters` explains them), so it says only what is true: the action
-- could not be verified and the row is not shown.
--
-- Reads a `BBB:WorkflowPlanState()` reading and answers zero, one or two chat
-- sentences, in that order. `/bbb tasks` (Bridge.lua) prints them.
function BBB:WorkflowUndisplayableText(state)
    local lines = {}
    if type(state) ~= "table" then return lines end
    local blocked = tonumber(state.blockedTasks) or 0
    local hidden = tonumber(state.undisplayableTasks) or 0
    -- `undisplayableTasks` already counts the blocked rows, so the version sentence
    -- speaks for what is left once they are taken out. Reporting the raw total
    -- beside a blocked count would say one row twice.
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
                "%d task carries an action this addon version could not verify, so it"
                    .. " is not shown", blocked)
            or BBB.FormatLabel("CMD_TASKS_BLOCKED",
                "%d tasks carry an action this addon version could not verify, so they"
                    .. " are not shown", blocked)
    end
    return lines
end

-- ── The four `/bbb tasks` read-outs ────────────────────────────────────────
--
-- Every one of them reads accessors OTHER files publish and feature-detects each,
-- because the files differ per flavor and a diagnostic that raises inside the one
-- slash handler AceConsole does not wrap costs the whole `/bbb` surface. An
-- unreadable subject is REPORTED; it never becomes a zero.

--- Ask a published accessor for a table, or nil where it is absent or raised.
local function guardedTable(self, method)
    local fn = self[method]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, self)
    if not ok or type(value) ~= "table" then return nil end
    return value
end

--- PEEK at a db.global sub-table without creating it.
---
--- Deliberately NOT BBB:GlobalTable, which creates and heals: this is a diagnostic,
--- and observing a queue must not mint bookkeeping in SavedVariables for an install
--- that has recorded nothing. A corrupt section reads as absent, which is what a
--- read-only surface can honestly say about it.
local function peekGlobal(self, name)
    local db = self.db
    if type(db) ~= "table" then return nil end
    local ok, section = pcall(function() return db.global[name] end)
    if not ok or type(section) ~= "table" then return nil end
    return section
end

--- `/bbb tasks adapters` — every declared action family and the state it is in.
function BBB:PrintWorkflowAdapters()
    if not self.Print then return end
    local families = BBB.ACTION_FAMILIES
    if type(families) ~= "table" then
        self:Print(BBB.LocaleLabel("CMD_TASKS_ADAPTERS_NONE",
            "No action family is loaded at all."))
        return
    end
    self:Print(BBB.LocaleLabel("CMD_TASKS_ADAPTER_HEADER",
        "Action families here:"))
    local names = {}
    for family in pairs(families) do names[#names + 1] = family end
    table.sort(names)
    local enabled = BBB.ACTION_FAMILY_ENABLED
    local master = BBB.ACTION_ADAPTERS_ENABLED ~= false
    for _, family in ipairs(names) do
        local registered = type(BBB.ACTION_ADAPTERS) == "table"
            and BBB.ACTION_ADAPTERS[family] ~= nil
        local on = master and not (type(enabled) == "table" and enabled[family] == false)
        local state
        if not registered then
            state = BBB.LocaleLabel("CMD_TASKS_ADAPTER_UNSUPPORTED", "not offered here")
        elseif on then
            state = BBB.LocaleLabel("CMD_TASKS_ADAPTER_ON", "on")
        else
            state = BBB.LocaleLabel("CMD_TASKS_ADAPTER_OFF", "switched off")
        end
        self:Print("  " .. BBB.FormatLabel("CMD_TASKS_ADAPTER_STATE", "%s: %s",
            family, state))
    end
end

--- `/bbb tasks receipts` — both evidence queues, their caps and their overflow.
---
--- ON AN INSTALL RUNNING WITHOUT THE DESKTOP APP (Bridge.lua `IsStandalone`) nothing
--- waits for an app, so the header that says so is not printed and no line is indented
--- under it; and the ledger's rows live in the local store nothing uploads
--- (Ledger.lua "Standalone mode"), so its line is the Ledger section footer's own count
--- and refusal sentences rather than a queue's.
function BBB:PrintWorkflowQueues()
    if not self.Print then return end
    local standalone = false
    if type(self.IsStandalone) == "function" then
        local ok, answer = pcall(self.IsStandalone, self)
        standalone = ok and answer == true
    end
    local indent = standalone and "" or "  "
    if not standalone then
        self:Print(BBB.LocaleLabel("CMD_TASKS_QUEUES_HEADER",
            "Evidence waiting for the desktop app:"))
    end

    -- The receipt queue. BBB.MAX_WORKFLOW_RECEIPT_ROWS is a READ-ONLY mirror of the
    -- collector's own structural ceiling: a tunable may lower the effective cap and
    -- nothing may lift it past this. A build whose collector never loaded publishes
    -- no mirror at all, and that is the state the second arm reports.
    local ceiling = tonumber(BBB.MAX_WORKFLOW_RECEIPT_ROWS)
    if ceiling then
        local receipts = peekGlobal(self, "workflowReceipts")
        local rows = 0
        if receipts and type(receipts.rows) == "table" then rows = #receipts.rows end
        -- THE DENOMINATOR IS THE CAP THE ARMING GATE ENFORCES, never the
        -- structural ceiling. `BBB:WorkflowReceiptCapacity()` answers `full` at
        -- the plan's declared `receiptQueueMax` (else the shipped default), and
        -- every money-row surface refuses to arm there — so a player at a
        -- closed 500-row queue used to read "500 of 2000" and be told 1,500
        -- slots were free (BBB-430-101). The sibling ledger line four lines
        -- below has always printed its own `queueCap`.
        --
        -- Read through the collector's PURE cap accessor rather than the
        -- capacity reading, whose walk creates and heals the store: the peek
        -- above states why observing a queue must not mint bookkeeping for an
        -- install that has recorded nothing. Both come from one derivation, so
        -- the two surfaces cannot disagree. A build whose collector published
        -- no accessor has only the read-only ceiling mirror to name.
        local cap = ceiling
        if type(self.WorkflowReceiptQueueCap) == "function" then
            local okCap, published = pcall(self.WorkflowReceiptQueueCap, self)
            published = okCap and tonumber(published) or nil
            if published and published > 0 then cap = published end
        end
        self:Print(indent .. BBB.FormatLabel("CMD_TASKS_RECEIPT_QUEUE",
            "task receipts: %d of %d", rows, cap))
        -- The ceiling is still SAID, on its own line and only where it is a
        -- different number: it is the bound a PROTECTED row — the player's own
        -- answer, a refusal, an observed outcome — is admitted past the cap up
        -- to, and dropping it from the surface would hide the one reason the
        -- queue can hold more than its denominator.
        if cap < ceiling then
            self:Print(indent .. BBB.FormatLabel("CMD_TASKS_RECEIPT_CEILING",
                "receipts this addon must not drop are kept past that, up to %d",
                ceiling))
        end
        local dropped = receipts and tonumber(receipts.overflow) or 0
        if dropped > 0 then
            self:Print(indent .. (dropped == 1
                and BBB.FormatLabel("CMD_TASKS_RECEIPT_OVERFLOW_ONE",
                    "%d task receipt was dropped because the queue was full", dropped)
                or BBB.FormatLabel("CMD_TASKS_RECEIPT_OVERFLOW",
                    "%d task receipts were dropped because the queue was full", dropped)))
        end
    else
        self:Print(indent .. BBB.LocaleLabel("CMD_TASKS_RECEIPT_UNREADABLE",
            "task receipts: that queue cannot be read"))
    end

    local ledger = guardedTable(self, "LedgerState")
    if ledger and ledger.standalone == true then
        -- The local store, in the footer's own words: its count against its own cap and
        -- the days a row is kept, and the rows a full store could not keep.
        local rows = tonumber(ledger.rows) or 0
        local capacity = tonumber(ledger.localCapacity) or tonumber(ledger.capacity) or 0
        local days = tonumber(ledger.retainDays) or 0
        self:Print(rows == 1
            and BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_KEPT_ONE",
                "%d row of %d kept on this computer; a row is dropped after %d days, never"
                .. " to make room.", rows, capacity, days)
            or BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_KEPT_MANY",
                "%d rows of %d kept on this computer; a row is dropped after %d days, never"
                .. " to make room.", rows, capacity, days))
        local refused = tonumber(ledger.localRefused) or 0
        if refused > 0 then
            self:Print(refused == 1
                and BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_ONE",
                    "%d more row could not be recorded because the ledger on this computer"
                    .. " is full.", refused)
                or BBB.FormatLabel("UI_LEDGER_FOOTER_LOCAL_FULL_MANY",
                    "%d more rows could not be recorded because the ledger on this computer"
                    .. " is full.", refused))
        end
        local unkeyable = tonumber(ledger.unkeyable) or 0
        if unkeyable > 0 then
            self:Print(unkeyable == 1
                and BBB.FormatLabel("CMD_TASKS_LEDGER_UNKEYABLE_ONE",
                    "%d invoice was seen but not recorded:"
                    .. " the game gives no server time", unkeyable)
                or BBB.FormatLabel("CMD_TASKS_LEDGER_UNKEYABLE",
                    "%d invoices were seen but not recorded:"
                    .. " the game gives no server time", unkeyable))
        end
    elseif ledger then
        self:Print(indent .. BBB.FormatLabel("CMD_TASKS_LEDGER_QUEUE",
            "your own transaction evidence: %d of %d", tonumber(ledger.rows) or 0,
            tonumber(ledger.capacity) or 0))
        local lost = tonumber(ledger.overflowLost) or 0
        if lost > 0 then
            self:Print(indent .. (lost == 1
                and BBB.FormatLabel("CMD_TASKS_LEDGER_OVERFLOW_ONE",
                    "%d row was dropped because the queue was full", lost)
                or BBB.FormatLabel("CMD_TASKS_LEDGER_OVERFLOW",
                    "%d rows were dropped because the queue was full", lost)))
        end
        local unkeyable = tonumber(ledger.unkeyable) or 0
        if unkeyable > 0 then
            self:Print(indent .. (unkeyable == 1
                and BBB.FormatLabel("CMD_TASKS_LEDGER_UNKEYABLE_ONE",
                    "%d invoice was seen but not recorded:"
                    .. " the game gives no server time", unkeyable)
                or BBB.FormatLabel("CMD_TASKS_LEDGER_UNKEYABLE",
                    "%d invoices were seen but not recorded:"
                    .. " the game gives no server time", unkeyable)))
        end
    else
        self:Print(indent .. BBB.LocaleLabel("CMD_TASKS_LEDGER_UNREADABLE",
            "your own transaction evidence: that queue cannot be read"))
    end
end

--- `/bbb tasks support` — the schema declaration this build writes for the helper.
function BBB:PrintWorkflowSupport()
    if not self.Print then return end
    local declared = self:WorkflowSupportDeclaration()
    self:Print(BBB.FormatLabel("CMD_TASKS_SUPPORT_LINE",
        "addon %s reads task lists %s, receipts %s, ledger %s, professions %s",
        tostring(declared.addonVersion),
        table.concat(declared.planSchemaVersions, ","),
        table.concat(declared.receiptSchemaVersions, ","),
        table.concat(declared.ledgerSchemaVersions, ","),
        table.concat(declared.professionsSchemaVersions, ",")))
    -- PublishWorkflowSupport answers TRUE when it had to change the file, which is
    -- exactly "the helper is still reading the older declaration". SavedVariables
    -- flush only on reload, logout or quit, so the instruction is the whole point.
    local changed = self:PublishWorkflowSupport()
    if changed == nil then
        self:Print("  " .. BBB.LocaleLabel("CMD_TASKS_SUPPORT_UNWRITTEN",
            "The declaration for the desktop app could not be stored."))
    elseif changed then
        self:Print("  " .. BBB.LocaleLabel("CMD_TASKS_SUPPORT_STALE",
            "The desktop app is still reading an older"
            .. " declaration. /reload or log out to publish this one."))
    end
end

--- `/bbb tasks search` — the visit's targeted-search budget and who holds the slot.
function BBB:PrintWorkflowSearchBudget()
    if not self.Print then return end
    local budget = self.WorkflowSearchBudget
    if type(budget) ~= "function" then
        self:Print(BBB.LocaleLabel("CMD_TASKS_SEARCH_UNREADABLE",
            "The auction house search budget cannot be read."))
        return
    end
    local ok, spent, ceiling, remaining = pcall(budget, self)
    if not ok or type(spent) ~= "number" or type(ceiling) ~= "number" then
        self:Print(BBB.LocaleLabel("CMD_TASKS_SEARCH_UNREADABLE",
            "The auction house search budget cannot be read."))
        return
    end
    remaining = tonumber(remaining) or math.max(0, ceiling - spent)
    if remaining <= 0 then
        self:Print(BBB.FormatLabel("CMD_TASKS_SEARCH_BUDGET_SPENT",
            "This visit's auction house searches are spent (%d of %d)."
            .. " Close and reopen the auction house to continue.", spent, ceiling))
    else
        self:Print(BBB.FormatLabel("CMD_TASKS_SEARCH_REMAINING",
            "auction house searches this visit: %d of %d used", spent, ceiling))
    end
    -- The client has ONE query slot and one listing frame; who holds it decides
    -- whether a task can search at all. Feature-detected: the coordinator ships in
    -- every TOC, so an absent accessor is a build whose file failed to load.
    local coordinator = guardedTable(self, "AHCoordinatorState")
    if not coordinator then
        self:Print("  " .. BBB.LocaleLabel("CMD_TASKS_SEARCH_SLOT_UNREADABLE",
            "and who holds the auction house query slot cannot be read"))
        return
    end
    -- WHO holds the one query slot, as the coordinator itself reports it. The item
    -- key is a task's own subject rather than a market figure — it names what is
    -- being looked up, never what anything costs.
    --
    -- Three readings rather than two, because `and`/`or` is not a two-way choice:
    -- a table whose `band` is absent took the `or` arm, and `tostring(nil)` there
    -- printed the literal string "nil" at the player. This block's own rule is
    -- that an unreadable subject is REPORTED — and the free sentence below is
    -- reachable only while nothing holds the slot, so a held-but-unreadable slot
    -- needs a word of its own.
    local active = coordinator.active
    local holder = nil
    if type(active) == "table" then
        local subject = active.itemKey or active.id
        if active.band ~= nil then
            holder = tostring(active.band) .. " " .. tostring(subject or "?")
        elseif subject ~= nil then
            holder = tostring(subject)
        else
            holder = BBB.LocaleLabel("CMD_TASKS_SEARCH_SLOT_HELD", "held, unreadable")
        end
    end
    self:Print("  " .. BBB.FormatLabel("CMD_TASKS_SEARCH_SLOT",
        "auction house query slot: %s", holder
            and BBB.SafeEcho(holder, BBB.ECHO_MAX)
            or BBB.LocaleLabel("CMD_TASKS_SEARCH_SLOT_FREE", "free")))
end
-- ── Crafting: the client reader's own bounds (ES-CRAFT-23) ──────────────────
--
-- Read at CALL time by addon/CraftSchematics.lua, never latched at load, because
-- the first of them is the designated give if the constant-table re-measurement
-- says the observed-schematic store does not fit: lowering it must be a value
-- change rather than a code change.

-- The account-wide observed-schematic store's cap. Two thousand distinct
-- schematics, each one joined ASCII string, costs one key constant plus one string
-- constant per row — four thousand slots against the 262 143 a PUC 5.1 chunk
-- allows, where a numeric form at the same cap would cost roughly eighteen
-- thousand. Six hundred was the first pass's number and it was sized by the
-- constant table rather than by the surface that depends on it: a single
-- established two-profession Classic crafter knows more than that, and past the cap
-- the compile answers "cost unresolvable" for a different subset after every alt
-- login.
BBB.PROFESSIONS_MAX_OBSERVED_SCHEMATICS = 2000

-- Reagent slots per observed schematic. Eight is the widest legal recipe shape the
-- client surfaces; a ninth means the read misparsed, and a misparsed material list
-- prices a craft wrongly rather than visibly. Equal to the wire's own bound on the
-- material list, so a stored row can never be one the payload would refuse.
BBB.PROFESSIONS_MAX_SCHEMATIC_REAGENTS = 8

-- The walk bound, distinct from the stored-row cap. The modern enumeration
-- includes unlearnt recipes and ignores all filtering, so a large unlearnt id space
-- costs TURNS rather than stored rows — and an unbounded walk over a count the
-- client answered is a frozen client rather than a slow one.
BBB.PROFESSIONS_MAX_IDS_SCANNED_PER_LINE = 4000

-- How many enumerated ids the read-family verdict samples before deciding whether
-- this client can answer the learnt flag at all. A sample rather than the whole
-- space because the verdict is asked on every capture and on every status read;
-- the capture itself settles the same question exhaustively on its way past and
-- falls back identically if the sample was optimistic.
BBB.PROFESSIONS_LEARNED_PROBE_ROWS = 16
-- ── Per-location capture caps (Locations.lua, ES-LOG-13) ────────────────────
--
-- Declared HERE rather than in Locations.lua because they are budget terms: the
-- AGGREGATE BUDGET block in Collectors.lua bills the location store against the
-- account-wide file's three all-or-nothing ceilings, and its tripwire in
-- test_collectors.lua re-derives that bill from the LIVE caps on every flavor —
-- including the two whose TOCs carry no Locations.lua at all. A cap that lived in
-- the collector would be nil there and the budget would silently bill zero.
--
-- Every one of them is read through BBB.StoredBound at call time, so a hand-edited
-- SavedVariables cannot hand a `for` bound a NaN.

-- Distinct item KEYS one character's nine blocks may bank, mirroring
-- INVENTORY_MAX_ITEMS. Past it the block in hand is `partial` + `truncated`, which
-- is the honest word: the count is a slice and the reader can see that it is.
BBB.LOCATIONS_MAX_KEYS_PER_CHARACTER = BBB.LOCATIONS_MAX_KEYS_PER_CHARACTER or 3000

-- Characters retained in db.global.locations. The characters-upload batch size and
-- a realistic roster; past it the oldest capture is pruned, never the current
-- character. Deliberately far below CHARACTERS_MAX: a location record is nine
-- blocks of rows where a character record is one.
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

-- ── The craft adapter's four bounds (CraftAdapter.lua, ES-CRAFT-19) ─────────
--
-- Declared HERE rather than in the adapter for the reason spec 05 §9.5 gives: a
-- per-flavor table may LOWER the cast ceiling once the owner's in-client checklist
-- answers what a batch actually costs (ES-CRAFT-25), and a value that lived in the
-- adapter would make that a change to the file that performs the call. Every one is
-- read at CALL time.

-- ── The cast ceiling, PER FLAVOR (ES-CRAFT-25) ──────────────────────────────
--
-- Casts one confirmation may ask the client for, one cell per TOC flavor. Every
-- cell is ONE today, because the capability matrix calls the click cost of a batch
-- "the single biggest crafting unknown": `DoTradeSkill(index, casts)` performs N
-- crafts, and whether that costs one player action or N is unverified on every
-- client we can run. So the shipped answer is the one that cannot be wrong.
--
-- WHY A TABLE AND NOT A CONSTANT. The answer is a fact about ONE client, and the
-- checklist that produces it runs per client: cell C9 of `docs/research/ecw-b1/
-- crafting-checklist.md`, which each flavor's evidence file spells as its own row.
-- A raise is therefore DATA — one number in the row the evidence names — rather
-- than a code change in the file that performs the call, and raising Mists says
-- nothing about Retail. `CraftAdapter.lua` reads the resolved value at CALL time
-- for exactly that reason.
--
-- A CELL IS DATA, NOT A GATE (ruling B.10). An absent, unreadable, non-integer or
-- non-positive cell resolves to ONE and never to zero: a family switched off by a
-- typo would be the kill switch that already exists doing its job by accident,
-- with nothing on screen to say which switch it was.
--
-- WOW FOREVER IS THE ONE RAISED CELL (owner 2026-09-25, the in-game local-first
-- overhaul: "On Forever, whole batch per press after the owner's one-minute in-game
-- check (IC24); one per press elsewhere"). One press there asks for the whole batch
-- the queue row still wants and the bags cover — the crafting section hands the
-- press that smaller number as its cast limit, and the press states it before it is
-- pressed — so the cell is the queue row's own bound, CRAFT_QUEUE_MAX_QTY below, and
-- never the number actually cast. The evidence it still owes is FOREVER-IC24 (one
-- press, five casts, what interrupted it); `Actions.lua`'s evidence cell stays
-- unverified until that is recorded, and a client refusal before then degrades the
-- family to the guided row (ADDON_ACTION_BLOCKED → latch → guided).
BBB.CRAFT_CASTS_PER_CONFIRM_UNRECORDED = 1
BBB.CRAFT_CASTS_PER_CONFIRM_BY_FLAVOR = BBB.CRAFT_CASTS_PER_CONFIRM_BY_FLAVOR or {
    -- Era/SoD/HC — raised by ERA-IC24, in-client, on a live client.
    Vanilla = 1,
    -- TBC Anniversary — raised by TBC-IC24, in-client, on a live client.
    TBC = 1,
    -- MoP Classic — raised by MOP-IC24, in-client, on a live client.
    Mists = 1,
    -- Retail — raised by RET-IC24, in-client, on a live client.
    Mainline = 1,
    -- WoW Forever — the whole batch per press; FOREVER-IC24 is the check it owes.
    Forever = 1000,
}

-- The ceiling recorded for one flavor, asked as a question about a client this
-- session need not be running on: `flavorKey` is a TOC flavor key, or nil for a
-- build with no place. An unrecorded cell answers the unrecorded default rather
-- than nil, so no caller has to re-state ruling B.10's rule.
function BBB:CraftCastCeilingFor(flavorKey)
    -- Through the RECEIVER, the rule this file states for itself above
    -- `GetRealmKey`: a scoped copy of the addon table has to be able to redirect
    -- the accessor, and this one resolves the single number `CraftAdapter.lua`
    -- hands the client as a batch size.
    local cells = self.CRAFT_CASTS_PER_CONFIRM_BY_FLAVOR
    local unrecorded = tonumber(self.CRAFT_CASTS_PER_CONFIRM_UNRECORDED) or 1
    if type(cells) ~= "table" or type(flavorKey) ~= "string" then return unrecorded end
    -- A NUMBER, not something `tonumber` would coerce into one. The check is
    -- `type` rather than `tonumber` because AppData.lua is desktop-written and
    -- executes as ordinary addon code AFTER this file, so the table is reachable
    -- from outside the repository: "5" is not a count a shipped cell was authored
    -- with, and 1/0 is truthy. What survives is a finite positive integer, because
    -- the adapter turns it into a batch size and hands it to the client.
    local n = cells[flavorKey]
    if type(n) ~= "number" or n ~= n or n < 1 or n >= math.huge
        or n ~= math.floor(n) then
        return unrecorded
    end
    return n
end

--- Resolve THIS client's cell onto the value `CraftAdapter.lua` reads at call time,
--- and answer it. Idempotent: it writes one number and reads nothing else.
---
--- Armed from Core.lua's enable ladder rather than run at file load, because the
--- one version -> flavor map is `Actions.lua`'s and that file loads after this one.
--- A second copy of it here is how the two would come to disagree about a client,
--- which is the whole reason `ActionFlavorKey` exists as a single accessor. Before
--- the ladder runs, an unplaced client's answer stands — the unrecorded default,
--- never zero.
function BBB:ApplyCraftCastCeiling()
    local flavorKey = nil
    if type(self.ActionFlavorKey) == "function" then
        local ok, value = pcall(self.ActionFlavorKey, self)
        if ok and type(value) == "string" then flavorKey = value end
    end
    local casts = self:CraftCastCeilingFor(flavorKey)
    -- Written through the receiver for the reason the accessor reads through it.
    -- The load-time seed below is `BBB:CraftCastCeilingFor(nil)`, which is the
    -- module table by construction, so the shipped value is unchanged.
    self.CRAFT_MAX_CASTS_PER_CONFIRM = casts
    return casts
end

-- The value the adapter reads until the ladder places the client. Derived from the
-- table's own unrecorded rule rather than written as a literal, so there is exactly
-- one place in this addon where a cast ceiling is a number.
BBB.CRAFT_MAX_CASTS_PER_CONFIRM = BBB:CraftCastCeilingFor(nil)

-- Rows either side of a cached legacy list index that a click-time re-resolution may
-- read before it REFUSES. `DoTradeSkill` addresses a list position and the client
-- renumbers its own list whenever the player filters or collapses a header, so the
-- index has to be re-checked — but a four-hundred-row scan inside a click is a frame
-- the player watches the client stall for, and a recipe that moved further than this
-- is a list they have re-filtered, which is a difference to show.
BBB.CRAFT_INDEX_RESCAN_WINDOW = BBB.CRAFT_INDEX_RESCAN_WINDOW or 25

-- The whole click path's budget, in milliseconds. Fourteen conditions, one container
-- walk shared between three of them, and a bounded index re-resolution: the number
-- is what `test_craft_adapter.lua` measures sixty sequential clicks against.
BBB.CRAFT_REVALIDATE_BUDGET_MS = BBB.CRAFT_REVALIDATE_BUDGET_MS or 8

-- How long the observation window stands, in seconds, ON TOP of the recipe's own
-- readable cast time. It is NOT a refusal timer: a craft that completes at t = 5.2 s
-- is slow, and reporting it as refused would mint economic evidence the server
-- reconciles a real craft against.
BBB.CRAFT_OBSERVE_TIMEOUT = BBB.CRAFT_OBSERVE_TIMEOUT or 15

-- A BATCH keeps its window open for every cast it asked for: each cast past the first
-- adds the recipe's own readable cast time, or this many seconds where the client
-- answers none. Without it a five-cast batch on WoW Forever settled at fifteen seconds
-- with the last casts still running, and the next press met the craft in flight.
BBB.CRAFT_OBSERVE_PER_CAST = BBB.CRAFT_OBSERVE_PER_CAST or 5

-- ── The crafting menu's figures (CraftQueue.lua) ────────────────────────────
--
-- The auction house's cut a profit figure assumes, in basis points: 5% on a faction
-- or modern house, 15% on a neutral goblin house, which the row only assumes where
-- the house open in front of the player positively reads as neutral
-- (`BBB:IsNeutralAuctionHouse`). The row names the rate it used.
BBB.CRAFT_AH_CUT_BPS = 500
BBB.CRAFT_AH_CUT_NEUTRAL_BPS = 1500

-- ── The local-first stores (owner 2026-09-25) ───────────────────────────────
--
-- The in-game menus work on their own (docs/superpowers/specs/2026-09-25-ingame-
-- local-first-overhaul.md), so each keeps a little of the player's own state in the
-- SavedVariables files. Every store below is BOUNDED here, billed in Collectors.lua's
-- AGGREGATE BUDGET block (THE LOCAL-FIRST STORES) and gated by
-- test_savedvars_budget.lua, and none of them crosses the wire: the helper reads no
-- key it does not name (desktop/src-tauri/src/savedvars.rs).
--
-- TWO CLASSES, and the class decides what happens at a cap:
--   * PLAYER-AUTHORED (lists, rules, queues, history, the player's own settings) is
--     never evicted — not by its module and not by SavedVarsBudget.lua's logout
--     ladder. A write past a cap is REFUSED with a sentence that says which cap.
--   * RE-CREATABLE (roll-ups, remembered terms, recorded vendor prices, the known-
--     recipe index) may be dropped: the module rebuilds it from what the game shows
--     it next, and the account-wide ones are rungs on SavedVarsBudget.lua's ladder.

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

-- The most copper a player may type into any local store — a cap, a floor, a fixed
-- post price. It is the plan choke's own money ceiling (Bridge.lua's
-- WORKFLOW_MAX_TASK_MONEY_COPPER, which gate 6 of BBB:LocalActionTask validates a
-- local block under), so a figure a store accepts is one the action lane accepts too;
-- test_shopping_lists.lua reads both declarations and holds them equal.
BBB.LOCAL_MAX_MONEY_COPPER = 50000000000

-- Player-authored, account-wide: the warehouse rules (`db.profile.warehouse`,
-- Warehouse.lua).
BBB.WAREHOUSE_MAX_RULES = 100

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

-- Re-creatable, per character: what a merchant charges for the reagents it sells,
-- recorded at MERCHANT_SHOW (`BootyBayBrokerCharDB.vendorPrices`, VendorHistory.lua).
BBB.VENDOR_PRICES_MAX = 300

-- Player history, per character: what the player sold to a merchant
-- (`BootyBayBrokerCharDB.vendorHistory`, VendorHistory.lua). History is never evicted:
-- at the cap a new sale is not recorded, and the view says so.
BBB.VENDOR_HISTORY_MAX = 1500
BBB.VENDOR_HISTORY_MAX_NAMES = 400
BBB.VENDOR_HISTORY_MAX_MERCHANTS = 64

-- STANDALONE MODE's two stores (owner 2026-09-29: an install no desktop app has ever
-- written works on its own), bounded where their modules declare them and billed in the
-- same block:
--   * Player history, per character: the standalone ledger
--     (`BootyBayBrokerCharDB.localLedger`, Ledger.lua). `BBB.LEDGER_LOCAL_MAX` (1,000
--     rows) is declared in Ledger.lua beside the generation store's caps, under the
--     structural ceiling MAX_LEDGER_LOCAL_ROWS it cannot lift. Never evicted by the
--     budget: at the cap a new row is refused and counted, and the Ledger section's
--     footer says so and offers the player's own clear. Rows leave only by the ledger's
--     own two rules, the BBB.LEDGER_RETAIN_DAYS window and that clear.
--   * Re-creatable, account-wide: the player's own sweep summaries
--     (`db.global.localScanPrices`, Scanner.lua's LOCAL_SCAN_STORE), LOCAL_SCAN_KEEP
--     markets, oldest dropped first by StoreExport, and the logout ladder's last rung.

-- ── Live slots (lane A, docs/superpowers/specs/2026-10-14-live-lanes.md § 2) ──
--
-- The desktop app keeps LIVE_SLOT_COUNT LoadOnDemand copies of AppData.lua beside the
-- addon (BootyBayBroker_Live01 .. _Live24) and, on every write, refreshes the copy for
-- the current LIVE_SLOT_WINDOW_SECONDS window and the next one; LiveSlots.lua loads the
-- current window's copy, once per session per slot. The two numbers are the desktop
-- app's own as well, which it advertises in APP_INFO (Bridge.lua `HelperLiveSlots`):
-- the count here is also the most slot names this build can spell.
BBB.LIVE_SLOT_COUNT = 24
BBB.LIVE_SLOT_WINDOW_SECONDS = 600
