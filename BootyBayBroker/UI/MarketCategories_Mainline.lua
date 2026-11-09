-- UI/MarketCategories_Mainline.lua — Retail's auction-house categories, as data for
-- UI/MarketCategories.lua: the tree built through AuctionFrame_CreateCategory by the
-- client's Blizzard_AuctionHouseUI files Shared and Mainline Blizzard_AuctionData.lua, call
-- for call and in order. Generated from
-- addon/tests/fixtures/ah_categories/spec/mainline.lua by
-- addon/tests/tools/market_categories_compact.lua, and test_market_categories.lua holds
-- this file to a fresh run: change the spec and regenerate, never this file.
--
-- A node: n is its name source ("g" a global string, "c" GetItemClassInfo, "s"
-- GetItemSubClassInfo, "i" GetItemInventorySlotInfo, "f" AUCTION_HOUSE_FILTER_STRINGS then
-- the global named third); f its own AddFilter calls as { class, subclass, slot }, false
-- for none; share is SetFilters(parent.filters); implicit its implicit filter; flags its
-- SetFlag calls; k its children in order. A generate entry stands for the children
-- GenerateSubCategoriesAndFiltersFromSubClass makes from the client's subclass list:
-- exclude skips a subclass, insertAfter builds a node after one, sortLast is
-- FindSubCategoryByName then SetSortIndex then SortSubCategories, and gate lets the list's
-- first value decide between those children and the whenEmpty filter.

local _, BBB = ...

local data = BBB._marketCategoryData or {}
BBB._marketCategoryData = data

data.mainline = {
    nodes = {
        { n = { "g", "AUCTION_CATEGORY_WEAPONS" }, k = {
            { n = { "g", "AUCTION_SUBCATEGORY_ONE_HANDED" }, k = {
                { n = { "s", 2, 0 }, f = { { 2, 0, false } } },
                { n = { "s", 2, 4 }, f = { { 2, 4, false } } },
                { n = { "s", 2, 7 }, f = { { 2, 7, false } } },
                { n = { "s", 2, 9 }, f = { { 2, 9, false } } },
                { n = { "s", 2, 15 }, f = { { 2, 15, false } } },
                { n = { "s", 2, 13 }, f = { { 2, 13, false } } },
                { n = { "s", 2, 19 }, f = { { 2, 19, false } } },
            } },
            { n = { "g", "AUCTION_SUBCATEGORY_TWO_HANDED" }, k = {
                { n = { "s", 2, 1 }, f = { { 2, 1, false } } },
                { n = { "s", 2, 5 }, f = { { 2, 5, false } } },
                { n = { "s", 2, 8 }, f = { { 2, 8, false } } },
                { n = { "s", 2, 6 }, f = { { 2, 6, false } } },
                { n = { "s", 2, 10 }, f = { { 2, 10, false } } },
            } },
            { n = { "g", "AUCTION_SUBCATEGORY_RANGED" }, k = {
                { n = { "s", 2, 2 }, f = { { 2, 2, false } } },
                { n = { "s", 2, 18 }, f = { { 2, 18, false } } },
                { n = { "s", 2, 3 }, f = { { 2, 3, false } } },
                { n = { "s", 2, 16 }, f = { { 2, 16, false } } },
            } },
            { n = { "g", "AUCTION_SUBCATEGORY_MISCELLANEOUS" }, k = {
                { n = { "s", 2, 20 }, f = { { 2, 20, false } } },
                { n = { "g", "AUCTION_SUBCATEGORY_OTHER" }, f = { { 2, 14, false } } },
            } },
        } },
        { n = { "g", "AUCTION_CATEGORY_ARMOR" }, k = {
            { n = { "s", 4, 4 }, f = { { 4, 4, false } }, k = {
                { n = { "f", 13, "AUCTION_HOUSE_FILTER_RUNECARVING" }, share = true, implicit = 13 },
                { n = { "i", 1 }, f = { { 4, 4, 1 } } },
                { n = { "i", 3 }, f = { { 4, 4, 3 } } },
                { n = { "i", 5 }, f = { { 4, 4, 5 }, { 4, 4, 20 } } },
                { n = { "i", 6 }, f = { { 4, 4, 6 } } },
                { n = { "i", 7 }, f = { { 4, 4, 7 } } },
                { n = { "i", 8 }, f = { { 4, 4, 8 } } },
                { n = { "i", 9 }, f = { { 4, 4, 9 } } },
                { n = { "i", 10 }, f = { { 4, 4, 10 } } },
            } },
            { n = { "s", 4, 3 }, f = { { 4, 3, false } }, k = {
                { n = { "f", 13, "AUCTION_HOUSE_FILTER_RUNECARVING" }, share = true, implicit = 13 },
                { n = { "i", 1 }, f = { { 4, 3, 1 } } },
                { n = { "i", 3 }, f = { { 4, 3, 3 } } },
                { n = { "i", 5 }, f = { { 4, 3, 5 }, { 4, 3, 20 } } },
                { n = { "i", 6 }, f = { { 4, 3, 6 } } },
                { n = { "i", 7 }, f = { { 4, 3, 7 } } },
                { n = { "i", 8 }, f = { { 4, 3, 8 } } },
                { n = { "i", 9 }, f = { { 4, 3, 9 } } },
                { n = { "i", 10 }, f = { { 4, 3, 10 } } },
            } },
            { n = { "s", 4, 2 }, f = { { 4, 2, false } }, k = {
                { n = { "f", 13, "AUCTION_HOUSE_FILTER_RUNECARVING" }, share = true, implicit = 13 },
                { n = { "i", 1 }, f = { { 4, 2, 1 } } },
                { n = { "i", 3 }, f = { { 4, 2, 3 } } },
                { n = { "i", 5 }, f = { { 4, 2, 5 }, { 4, 2, 20 } } },
                { n = { "i", 6 }, f = { { 4, 2, 6 } } },
                { n = { "i", 7 }, f = { { 4, 2, 7 } } },
                { n = { "i", 8 }, f = { { 4, 2, 8 } } },
                { n = { "i", 9 }, f = { { 4, 2, 9 } } },
                { n = { "i", 10 }, f = { { 4, 2, 10 } } },
            } },
            { n = { "s", 4, 1 }, f = { { 4, 1, false } }, k = {
                { n = { "f", 13, "AUCTION_HOUSE_FILTER_RUNECARVING" }, share = true, implicit = 13 },
                { n = { "i", 1 }, f = { { 4, 1, 1 } } },
                { n = { "i", 3 }, f = { { 4, 1, 3 } } },
                { n = { "i", 5 }, f = { { 4, 1, 5 }, { 4, 1, 20 } } },
                { n = { "i", 6 }, f = { { 4, 1, 6 } } },
                { n = { "i", 7 }, f = { { 4, 1, 7 } } },
                { n = { "i", 8 }, f = { { 4, 1, 8 } } },
                { n = { "i", 9 }, f = { { 4, 1, 9 } } },
                { n = { "i", 10 }, f = { { 4, 1, 10 } } },
            } },
            { n = { "s", 4, 0 }, k = {
                { n = { "f", 13, "AUCTION_HOUSE_FILTER_RUNECARVING" }, share = true, implicit = 13 },
                { n = { "i", 2 }, f = { { 4, 0, 2 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_CLOAK" }, f = { { 4, 1, 16 } } },
                { n = { "i", 11 }, f = { { 4, 0, 11 } } },
                { n = { "i", 12 }, f = { { 4, 0, 12 } } },
                { n = { "i", 23 }, f = { { 4, 0, 23 } } },
                { n = { "s", 4, 6 }, f = { { 4, 6, false } } },
                { n = { "i", 4 }, f = { { 4, 0, 4 } } },
                { n = { "i", 1 }, f = { { 4, 0, 1 } } },
            } },
            { n = { "s", 4, 5 }, f = { { 4, 5, false } } },
        } },
        { n = { "g", "AUCTION_CATEGORY_CONTAINERS" }, k = {
            { generate = { 1 } },
        } },
        { n = { "g", "AUCTION_CATEGORY_GEMS" }, k = {
            { generate = { 3 } },
        } },
        { n = { "g", "AUCTION_CATEGORY_ITEM_ENHANCEMENT" }, k = {
            { generate = { 8 } },
        } },
        { n = { "g", "AUCTION_CATEGORY_CONSUMABLES" }, k = {
            { generate = { 0 } },
        } },
        { n = { "g", "AUCTION_CATEGORY_GLYPHS" }, k = {
            { generate = { 16 } },
        } },
        { n = { "g", "AUCTION_CATEGORY_TRADE_GOODS" }, k = {
            { generate = { 7 } },
        } },
        { n = { "g", "AUCTION_CATEGORY_RECIPES" }, k = {
            { generate = { 9, sortLast = { { "s", 9, 0 }, 100 } } },
        } },
        { n = { "g", "AUCTION_CATEGORY_PROFESSION_EQUIPMENT" }, k = {
            { n = { "s", 19, 12 }, f = { { 19, 12, false } }, k = {
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_TOOLS" }, f = { { 19, 12, 29 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_ACCESSORIES" }, f = { { 19, 12, 30 } } },
            } },
            { n = { "s", 19, 6 }, f = { { 19, 6, false } }, k = {
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_TOOLS" }, f = { { 19, 6, 29 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_ACCESSORIES" }, f = { { 19, 6, 30 } } },
            } },
            { n = { "s", 19, 1 }, f = { { 19, 1, false } }, k = {
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_TOOLS" }, f = { { 19, 1, 29 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_ACCESSORIES" }, f = { { 19, 1, 30 } } },
            } },
            { n = { "s", 19, 11 }, f = { { 19, 11, false } }, k = {
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_TOOLS" }, f = { { 19, 11, 29 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_ACCESSORIES" }, f = { { 19, 11, 30 } } },
            } },
            { n = { "s", 19, 2 }, f = { { 19, 2, false } }, k = {
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_TOOLS" }, f = { { 19, 2, 29 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_ACCESSORIES" }, f = { { 19, 2, 30 } } },
            } },
            { n = { "s", 19, 0 }, f = { { 19, 0, false } }, k = {
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_TOOLS" }, f = { { 19, 0, 29 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_ACCESSORIES" }, f = { { 19, 0, 30 } } },
            } },
            { n = { "s", 19, 7 }, f = { { 19, 7, false } }, k = {
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_TOOLS" }, f = { { 19, 7, 29 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_ACCESSORIES" }, f = { { 19, 7, 30 } } },
            } },
            { n = { "s", 19, 8 }, f = { { 19, 8, false } }, k = {
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_TOOLS" }, f = { { 19, 8, 29 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_ACCESSORIES" }, f = { { 19, 8, 30 } } },
            } },
            { n = { "s", 19, 5 }, f = { { 19, 5, false } }, k = {
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_TOOLS" }, f = { { 19, 5, 29 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_ACCESSORIES" }, f = { { 19, 5, 30 } } },
            } },
            { n = { "s", 19, 3 }, f = { { 19, 3, false } }, k = {
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_TOOLS" }, f = { { 19, 3, 29 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_ACCESSORIES" }, f = { { 19, 3, 30 } } },
            } },
            { n = { "s", 19, 10 }, f = { { 19, 10, false } }, k = {
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_TOOLS" }, f = { { 19, 10, 29 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_ACCESSORIES" }, f = { { 19, 10, 30 } } },
            } },
            { n = { "s", 19, 4 }, f = { { 19, 4, false } }, k = {
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_TOOLS" }, f = { { 19, 4, 29 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_ACCESSORIES" }, f = { { 19, 4, 30 } } },
            } },
            { n = { "s", 19, 9 }, f = { { 19, 9, false } }, k = {
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_TOOLS" }, f = { { 19, 9, 29 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_PROFESSION_ACCESSORIES" }, f = { { 19, 9, 30 } } },
            } },
        } },
        { n = { "g", "AUCTION_CATEGORY_HOUSING" }, k = {
            { n = { "s", 20, 0 }, f = { { 20, 0, false } } },
            { n = { "s", 20, 1 }, f = { { 20, 1, false } } },
        } },
        { n = { "g", "AUCTION_CATEGORY_BATTLE_PETS" }, k = {
            { generate = { 17 } },
            { n = { "s", 15, 2 }, f = { { 15, 2, false } } },
        } },
        { n = { "g", "AUCTION_CATEGORY_QUEST_ITEMS" }, f = { { 12, false, false } } },
        { n = { "g", "AUCTION_CATEGORY_MISCELLANEOUS" }, k = {
            { n = { "s", 15, 0 }, f = { { 15, 0, false } } },
            { n = { "s", 15, 1 }, f = { { 15, 1, false } } },
            { n = { "s", 15, 3 }, f = { { 15, 3, false } } },
            { n = { "s", 15, 4 }, f = { { 15, 4, false } } },
            { n = { "s", 15, 5 }, f = { { 15, 5, false } } },
            { n = { "s", 15, 6 }, f = { { 15, 6, false } } },
        } },
        { n = { "g", "TOKEN_FILTER_LABEL" }, f = { { "ITEM_CLASS_WOW_TOKEN", false, false } }, flags = { "WOW_TOKEN_FLAG" } },
    },
}
