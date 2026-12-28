-- A house key narrows the search. Only a listing's own link can prove its quality and breed.
local _, BBB = ...
local S = {}
BBB.RetailShopping = S

local plain = BBB.PlainValue
local function whole(value)
    value = plain(value)
    if type(value) == "number" and value >= 0 and value < 2 ^ 53 and value == math.floor(value) then
        return value
    end
end

function S.valid(id, key)
    return type(BBB.RetailVariantItemId) == "function" and BBB:GetGameVersion() == "retail"
        and id ~= nil and BBB.RetailVariantItemId(key) == id
end

local cells = { "itemID", "itemLevel", "itemSuffix", "battlePetSpeciesID",
    "craftedSecondaryStat1", "craftedSecondaryStat2" }

function S.matches(key, sent)
    key = plain(key)
    if type(key) ~= "table" or type(sent) ~= "table" then return false end
    for _, name in ipairs(cells) do
        local value = type(key[name]) == "nil" and 0 or whole(key[name])
        if value ~= (sent[name] or 0) then return false end
    end
    return true
end

function S.key(id, retailKey)
    if not S.valid(id, retailKey) then return nil end
    local level, first, second = retailKey:match("^g:%d+:(%d+):%d:(%d+):(%d+)$")
    local species = tonumber(retailKey:match("^p:(%d+):")) or 0
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return nil end
    local ok, made = pcall(ns.MakeItemKey, id, tonumber(level) or 0, 0, species)
    made = ok and plain(made) or nil
    if type(made) ~= "table" then return nil end
    local key = { itemID = id, itemLevel = tonumber(level) or 0, itemSuffix = 0, battlePetSpeciesID = species }
    -- A cage can have a client item level of its own, separate from the level in the pet link.
    if species > 0 and type(made.itemLevel) ~= "nil" then key.itemLevel = whole(made.itemLevel) end
    if not S.matches(made, key) then return nil end
    -- Earlier clients group these stats under one house key. The link must still prove both.
    if (tonumber(BBB.INTERFACE) or 0) >= 120200 then
        key.craftedSecondaryStat1, key.craftedSecondaryStat2 = tonumber(first) or 0, tonumber(second) or 0
    end
    return key
end

function S.listable(key)
    local ns = _G.C_AuctionHouse
    if not key or type(ns) ~= "table" then return false end
    local ok, info = pcall(ns.GetItemKeyInfo, key)
    info = ok and plain(info) or nil
    if type(info) ~= "table" or plain(info.isCommodity) ~= false then return false end
    if type(info.itemID) ~= "nil" and whole(info.itemID) ~= key.itemID then return false end
    if type(info.battlePetSpeciesID) ~= "nil"
        and whole(info.battlePetSpeciesID) ~= key.battlePetSpeciesID then return false end
    if key.battlePetSpeciesID ~= 0 then
        return type(info.isEquipment) == "nil" or plain(info.isEquipment) == false
    end
    return type(info.battlePetLink) == "nil" and (type(info.isPet) == "nil" or plain(info.isPet) == false)
end

-- Only individual auctions with an unambiguous owner and amount can be bought by id.
function S.row(info, seen)
    info = plain(info)
    if type(info) ~= "table" then return nil end
    local id, amount, quantity = whole(info.auctionID), whole(info.buyoutAmount), whole(info.quantity)
    if seen and id and id > 0 then
        if seen[id] then seen.conflict = true end
        seen[id] = true
    end
    local owners = plain(info.owners)
    if not id or id == 0 or not quantity or quantity == 0 or type(owners) ~= "table"
        or (type(info.buyoutAmount) ~= "nil" and not amount)
        or type(plain(info.containsOwnerItem)) ~= "boolean"
        or type(plain(info.containsAccountItem)) ~= "boolean" then return nil end
    if #owners == 0 then return nil end
    for _, owner in ipairs(owners) do
        if type(plain(owner)) ~= "string" or plain(owner) == "" or plain(owner) == "player" then return nil end
    end
    return { auctionID = id, quantity = quantity, buyoutAmount = amount, bidAmount = whole(info.bidAmount),
        minBid = whole(info.minBid), itemKey = plain(info.itemKey), itemLink = plain(info.itemLink),
        containsOwnerItem = plain(info.containsOwnerItem) or plain(info.containsAccountItem),
        containsAccountItem = plain(info.containsAccountItem), owners = owners,
        totalNumberOfOwners = whole(info.totalNumberOfOwners) }
end

function S.proven(info, sent, id, retailKey)
    if type(info) ~= "table" then return false, true end
    if not S.valid(id, retailKey) or not S.matches(info.itemKey, sent) then
        return false, type(info.itemKey) ~= "table"
    end
    local key = BBB.RetailVariantKey(info.itemLink, info.itemKey)
    return key == retailKey, key == nil
end

local function clock()
    local ok, value = pcall(_G.GetTime)
    value = ok and plain(value) or nil
    if type(value) == "number" and value >= 0 then return value end
end

-- Reranking a list makes shallow copies of the rows. Keep the original facts outside those copies.
local latest = setmetatable({}, { __mode = "v" })
local proofs = setmetatable({}, { __mode = "k" })

function S.forget(id)
    latest[id] = nil
end

function S.hasReading()
    return next(latest) ~= nil
end

-- A missing or secret cell cannot establish that a different book changed.
function S.resultsChanged(payload)
    payload = plain(payload)
    local id
    if type(payload) == "table" then id = whole(payload.itemID) else id = whole(payload) end
    if not id or id == 0 then
        for item in pairs(latest) do latest[item] = nil end
        return
    end
    local proof = proofs[latest[id]]
    if not proof then return end
    if type(payload) == "table" then
        for _, name in ipairs(cells) do
            local value = whole(payload[name])
            if value and value ~= proof.house[name] then return end
        end
    end
    S.forget(id)
end

function S.remember(search, request)
    local token, offers, house = {}, {}, {}
    for _, name in ipairs(cells) do house[name] = search.itemKey[name] or 0 end
    latest[search.itemId] = token
    proofs[token] = { epoch = request.epoch, at = clock(), uid = search.taskUid,
        key = search.retailKey, house = house, offers = offers }
    for _, row in ipairs(search.rows) do
        local id = row.auctionId
        row.retailRead = token
        offers[id] = { link = row.itemLink, each = row.perAuctionCopper, count = row.count,
            total = row.buyoutCopper, index = row.indexOnPage, own = row.own }
    end
end

function S.current(row, uid, id, key)
    if not S.valid(id, key) or row.retailKey ~= key or row.retailRead ~= latest[id] then return false end
    local proof = proofs[row.retailRead]
    if not proof or proof.uid ~= uid or proof.key ~= key then return false end
    local offer = proof.offers[row.auctionId]
    if not offer or offer.own or not offer.each or row.commodity ~= false or row.itemLink ~= offer.link
        or row.perAuctionCopper ~= offer.each or row.count ~= offer.count
        or row.buyoutCopper ~= offer.total or row.indexOnPage ~= offer.index then return false end
    local state, now = BBB:AHCoordinatorState(), clock()
    local window = BBB:AHPostRevalidateMaxAge()
    return state.auctionHouseOpen == true and proof.epoch == state.epoch and proof.at ~= nil
        and now ~= nil and now >= proof.at and type(window) == "number" and now - proof.at <= window
end
