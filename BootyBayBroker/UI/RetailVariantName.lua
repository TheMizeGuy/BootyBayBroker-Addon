-- Market, alerts and Shopping name the same exact item without inventing a link.
local _, BBB = ...

local statTags = { [32] = "ITEM_MOD_CRIT_RATING_SHORT", [36] = "ITEM_MOD_HASTE_RATING_SHORT",
    [40] = "ITEM_MOD_VERSATILITY_SHORT", [49] = "ITEM_MOD_MASTERY_RATING_SHORT" }

local function text(value)
    value = BBB.PlainValue(value)
    if type(value) == "string" and value ~= "" and not value:find("|", 1, true) then return value end
    return nil
end

local function speciesName(id)
    local journal = _G.C_PetJournal
    local read = type(journal) == "table" and journal.GetPetInfoTableBySpeciesID or nil
    if type(read) ~= "function" then return nil end
    local ok, info = pcall(read, id)
    info = ok and BBB.PlainValue(info) or nil
    return type(info) == "table" and text(info.name) or nil
end

local function quality(rank)
    return BBB.FormatLabel("MARKET_RETAIL_QUALITY", "Quality %d", tonumber(rank))
end

function BBB.RetailVariantName(key, baseName, brief)
    local id = type(BBB.RetailVariantItemId) == "function" and BBB.RetailVariantItemId(key) or nil
    if id == nil then return nil end
    local sep = BBB.JoinSeparator()
    local name, tail, compact
    if id == 82800 then
        local species, level, rarity, breed = key:match("^p:(%d+):(%d+):(%d+):(%d+)$")
        if species == nil then return nil end
        name = speciesName(tonumber(species)) or "#" .. species
        local words = text(rawget(_G, "ITEM_QUALITY" .. rarity .. "_DESC")) or quality(rarity)
        compact = BBB.FormatLabel("MARKET_RETAIL_PET_SHORT", "L%d · Q%d · B%d", tonumber(level),
            tonumber(rarity), tonumber(breed))
        tail = BBB.FormatLabel("MARKET_RETAIL_PET", "Level %d · %s · breed %d", tonumber(level), words,
            tonumber(breed))
    else
        local level, rank, first, second = key:match("^g:%d+:(%d+):(%d+):(%d+):(%d+)$")
        if level == nil then return nil end
        name = text(baseName) or text(BBB.UI.ItemName(id)) or "#" .. id
        tail = BBB.FormatLabel("MARKET_RETAIL_LEVEL", "ilvl %d", tonumber(level))
        compact = tail
        if rank ~= "0" then
            tail = tail .. sep .. quality(rank)
            compact = level .. " " .. BBB.FormatLabel("MARKET_RETAIL_RANK_SHORT", "Q%d", tonumber(rank))
        end
        if first ~= "0" or second ~= "0" then compact = compact .. " (" .. first .. "/" .. second .. ")" end
        for _, stat in ipairs({ first, second }) do
            if stat ~= "0" then
                local tag = statTags[tonumber(stat)]
                tail = tail .. sep .. (tag and text(rawget(_G, tag)) or "#" .. stat)
            end
        end
    end
    tail = sep .. (brief and compact or tail)
    return name .. tail, tail, compact
end
