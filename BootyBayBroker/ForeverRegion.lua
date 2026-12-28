-- WoW Forever in Korea and Taiwan, and on Hardcore in every region: which region a character is in,
-- and what its market is called. BootyBayBroker Data can ask before the website opens a region. A
-- Taiwanese client can call itself Korean, no realm id names a Hardcore realm, and one scan filed
-- under the wrong region would set that region's prices for everyone. So nothing is kept for upload
-- until the realm id in the player's GUID or Battle.net settles the region, and on Hardcore until
-- Battle.net says what the client says.
local _, BBB = ...

local shared = rawget(BBB, "_identityShared")
if type(shared) ~= "table" or type(shared.judge) ~= "function" then return end

local clientCall = BBB.ClientCall

local function open(region)
    return clientCall(BBB.ForeverRegionOpen, BBB, region) == true
end

-- ── The evidence ────────────────────────────────────────────────────────────

-- The region whose rows name the realm id, "both" where the carried rows of the two name it, nil
-- for an id nobody knows. The website can switch realm ids off.
local function rowRegion()
    if clientCall(BBB.HelperRealmRowsOff, BBB) == true then return nil end
    local id = shared.realmId()
    if id == nil then return nil end
    for region, rows in pairs(shared.rows) do
        if rows[id] ~= nil then return region end
    end
    local korean = clientCall(BBB.HelperRealmRow, BBB, "KR", id) ~= nil
    local taiwanese = clientCall(BBB.HelperRealmRow, BBB, "TW", id) ~= nil
    if korean and taiwanese then return "both" end
    return korean and "KR" or taiwanese and "TW" or nil
end

-- Whether a row calls the realm id a normal world's, in any region, also while the website has switched
-- realm ids off.
local function normalRow()
    local id = shared.realmId()
    for _, region in ipairs(id ~= nil and { "US", "EU", "KR", "TW" } or {}) do
        local shipped = shared.rows[region]
        local name = clientCall(BBB.HelperRealmRow, BBB, region, id) or shipped and shipped[id]
        if name ~= nil and not BBB.IsHardcoreRealm(name) then return true end
    end
    return false
end

local function normalWorld()
    return clientCall(BBB.HelperRealmRowsOff, BBB) ~= true and normalRow()
end

-- Battle.net can say nothing for some seconds after a login. Each wait is one more try, on a timer;
-- past the last, a read of the region asks again, no sooner than that wait.
local WAITS = { 1, 2, 4, 8, 15, 30, 60 }
local battleNet = { region = nil, tries = 0, due = nil, armed = false }

local function askBattleNet()
    local guid = BBB.PlainValue(clientCall(rawget(_G, "UnitGUID"), "player"))
    if type(guid) ~= "string" then return nil end
    local ok, region = pcall(function()
        local account = _G.C_BattleNet.GetGameAccountInfoByGUID(guid)
        return shared.regionOf(BBB.PlainValue(BBB.PlainValue(account).regionID))
    end)
    return ok and region or nil
end

-- Reading the realm asks Battle.net again, and lets Identity.lua tell of a realm named by now.
local function lookAgain()
    battleNet.armed, battleNet.due = false, nil
    clientCall(BBB.GetUploadRealmName, BBB)
    if battleNet.prices then clientCall(battleNet.prices, BBB) end
end

local function battleNetRegion()
    if battleNet.region ~= nil then return battleNet.region end
    if battleNet.armed then return nil end
    local now = BBB.PlainValue(clientCall(rawget(_G, "GetTime"))) or 0
    if battleNet.due ~= nil and now < battleNet.due then return nil end
    battleNet.region = askBattleNet()
    if battleNet.region ~= nil then return battleNet.region end
    local wait = WAITS[battleNet.tries + 1]
    if wait ~= nil then
        battleNet.tries = battleNet.tries + 1
        battleNet.armed = BBB.ClientAfter(wait, lookAgain)
    end
    battleNet.due = now + (wait or WAITS[#WAITS])
    return nil
end

-- ── The decision ────────────────────────────────────────────────────────────

local PAIR = { KR = true, TW = true }
-- Whose prices a character sees while nothing settles its region.
local BY_LANGUAGE = { koKR = "KR", zhTW = "TW", zhCN = "TW" }

-- `answer` is the region the client gave, `row` the realm id's, `account` Battle.net's. Answers the
-- region, what gave it (nil for the client's own answer) and whether it is settled.
local function decide(answer, row, account, language)
    if row == nil then
        if PAIR[account] then return account, "battlenet", true end
    elseif PAIR[row] and (account == nil or account == row) then
        return row, "realm", true
    end
    local supposed = BY_LANGUAGE[language or ""]
    return supposed or answer, supposed and "language" or nil, false
end

local function judged(answer)
    local row, account = rowRegion(), battleNetRegion()
    local region, by, settled = decide(answer, row, account,
        BBB.PlainValue(clientCall(rawget(_G, "GetLocale"))))
    return region, by, settled, row, account
end

-- What the last read made of it. `waiting` is set while `follow` is due.
local last = { region = nil, settled = nil, contradicted = false, waiting = false }

-- Battle.net contradicts the realm id, so nothing that was marked before it spoke is certain.
local function unmark()
    local function clear(record)
        if type(record) == "table" then record.regionCertain = nil end
    end
    local function each(holder, name)
        local store = type(holder) == "table" and holder[name] or nil
        return pairs(type(store) == "table" and store or {})
    end
    local ok, global = pcall(function() return BBB.db.global end)
    global = ok and global or nil
    for _, name in ipairs({ "exports", "characters" }) do
        for _, record in each(global, name) do clear(record) end
    end
    for _, record in each(global, "locations") do
        clear(type(record) == "table" and record.identity)
    end
    local file = clientCall(BBB.CharacterDb)
    for name, part in pairs({ ledger = "market", itemFlow = "market", professions = "identity" }) do
        local store = type(file) == "table" and file[name] or nil
        clear(type(store) == "table" and store[part])
    end
end

-- A frame after the read that found the region moved: what the session keyed by it is keyed anew.
local function follow()
    last.waiting = false
    if last.contradicted then unmark() end
    clientCall(BBB.MoveTaiwanKeys, BBB)
    clientCall(BBB.ResetRulesetIdentity, BBB)
end

local function note(region, settled, contradicted)
    local moved = last.region ~= nil
        and (last.region ~= region or (last.settled == true and settled ~= true))
    moved = moved or (contradicted and not last.contradicted)
    last.region, last.settled, last.contradicted = region, settled, contradicted
    if not moved or last.waiting then return end
    last.waiting = true
    if not BBB.ClientAfter(0, follow) then follow() end
end

-- On Hardcore the client's own answer and Battle.net's have to be the same, in every region. Where
-- the realm id is a normal world's, one of the game's answers is wrong, so nothing is certain either.
-- `decide` then says whose prices a character of Korea or Taiwan sees.
local function judgeHardcore(answer, via)
    local either = PAIR[answer] and (open("HC-KR") or open("HC-TW"))
    if not (either or open("HC-" .. answer)) then
        note(answer, nil, false)
        return answer, via
    end
    local account = battleNetRegion()
    local settled = account == answer and not normalWorld()
    local region, by = answer, settled and "battlenet" or nil
    if either and not settled then
        region, by = decide(answer, nil, account, BBB.PlainValue(clientCall(rawget(_G, "GetLocale"))))
    end
    -- What is still shut shares nothing anyway, and the own scan alone prices it.
    if not open("HC-" .. region) then settled = nil end
    note(region, settled, false)
    return region, by or via, settled
end

shared.judge(function(answer, via, hardcore)
    if hardcore then return judgeHardcore(answer, via) end
    if not (open("KR") or open("TW")) then
        note(answer, nil, false)
        return answer, via
    end
    local region, by, settled, row, account = judged(answer)
    -- Where neither a row nor the ruleset names the market, nothing can be filed either.
    if settled and row == nil and shared.marketName(region) == nil then settled = false end
    -- In a region still shut nothing is uploaded anyway.
    if not open(region) then settled = nil end
    note(region, settled, row ~= nil and account ~= nil and row ~= account)
    return region, by or via, settled
end, normalRow)

-- ── The market's name ───────────────────────────────────────────────────────

-- One of the game's rules, by its name in `Enum.GameRule`: true, false, or nil for any other answer.
-- What these rules answer in the live game is not proven, so this function and the next are the one
-- place that reads them.
local function ruleActive(name)
    local ok, active = pcall(function()
        local rule = _G.Enum.GameRule[name]
        if type(rule) ~= "number" then return nil end
        return BBB.PlainValue(_G.C_GameRules.IsGameRuleActive(rule))
    end)
    if ok and type(active) == "boolean" then return active end
    return nil
end

--- The ruleset the game reports, in the website's words (`SCAN_RULESETS` in packages/protocol), or
--- nil unless each of the three rules answers a plain yes or no.
function BBB:ForeverRuleset()
    local hardcore, pvp = ruleActive("HardcoreRuleset"), ruleActive("PvPRuleset")
    local rp = ruleActive("RPRuleset")
    if hardcore == nil or pvp == nil or rp == nil then return nil end
    if hardcore then return "hardcore" end
    if pvp then return rp and "rppvp" or "pvp" end
    return rp and "rp" or "normal"
end

-- Prices are filed and found under these names, so they have the website's spelling
-- (`FOREVER_SWITCHED_MARKETS` and `FOREVER_HARDCORE_MARKETS` in packages/protocol). Taiwan's normal
-- ones are Blizzard's. The rest are ours, since no list we can read names those realms; a market
-- belongs to a region and a ruleset, so nothing more is needed.
shared.markets = {
    KR = { normal = "CAMWOW KR1 Realm 1 PvE", pvp = "CAMWOW KR1 Realm 2 PvP" },
    TW = { normal = "CAMWOW TW4 Realm 1 PvE", pvp = "CAMWOW TW4 Realm 2 PvP" },
    ["HC-US"] = { hardcore = "CAMWOW US1 Realm 1 Hardcore" },
    ["HC-EU"] = { hardcore = "CAMWOW EU4 Realm 1 Hardcore" },
    ["HC-KR"] = { hardcore = "CAMWOW KR1 Realm 1 Hardcore" },
    ["HC-TW"] = { hardcore = "CAMWOW TW4 Realm 1 Hardcore" },
}

--- The market of `region` that fits the ruleset the game reports, or nil. The key of a Hardcore
--- region (`HC-US`) says that already. Where the game's two answers contradict each other, no market
--- fits, nor on the realm that was Hardcore when the character last left: there the yes is only late.
function shared.marketName(region)
    local names = shared.markets[region]
    if names == nil then return nil end
    if names.hardcore then return names.hardcore end
    if shared.saysHardcore() ~= false or clientCall(BBB.WasHardcoreHere, BBB) == true then return nil end
    return names[clientCall(BBB.ForeverRuleset, BBB) or ""]
end

-- The price file may use a supposed region. Also return the other ruleset's key in case of a
-- correction, and the next time a read may ask Battle.net after the timed retries end.
function BBB:ForeverSnapshotKey(answer, recheck)
    if not PAIR[answer] then return nil end
    local faction = self:GetUploadFaction()
    if faction ~= "Alliance" and faction ~= "Horde" then return nil end
    battleNet.prices = recheck
    local region, _, _, row = judged(answer)
    local name, names = shared.marketName(region), shared.markets[region]
    if name == nil then return nil end
    if row == region or row == "both" then
        local id = shared.realmId()
        name = self:HelperRealmRow(region, id) or (shared.rows[region] and shared.rows[region][id])
        if name ~= names.normal and name ~= names.pvp then return nil end
    end
    local function key(realm) return region .. "/" .. (realm:gsub(" ", "")) .. "-" .. faction end
    local retry = battleNet.region == nil and not battleNet.armed and battleNet.due or nil
    return key(name), key(name == names.normal and names.pvp or names.normal), retry
end
