-- UI/MarketCategories_Camelot.lua — WoW Forever's auction-house categories, as data for
-- UI/MarketCategories.lua: the tree built through AuctionFrame_CreateCategory by the
-- client's Blizzard_AuctionHouseUI files Shared and Camelot Blizzard_AuctionData.lua, call
-- for call and in order. Generated from addon/tests/fixtures/ah_categories/spec/camelot.lua
-- by addon/tests/tools/market_categories_compact.lua, and test_market_categories.lua holds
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

data.camelot = {
    nodes = {
        { n = { "g", "AUCTION_CATEGORY_WEAPONS" }, k = {
            { n = { "g", "AUCTION_SUBCATEGORY_ONE_HANDED" }, k = {
                { n = { "s", 2, 0 }, f = { { 2, 0, false } } },
                { n = { "s", 2, 4 }, f = { { 2, 4, false } } },
                { n = { "s", 2, 7 }, f = { { 2, 7, false } } },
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
                { n = { "i", 1 }, f = { { 4, 4, 1 } } },
                { n = { "i", 3 }, f = { { 4, 4, 3 } } },
                { n = { "i", 5 }, f = { { 4, 4, 5 }, { 4, 4, 20 } } },
                { n = { "i", 6 }, f = { { 4, 4, 6 } } },
                { n = { "i", 7 }, f = { { 4, 4, 7 } } },
                { n = { "i", 8 }, f = { { 4, 4, 8 } } },
                { n = { "i", 9 }, f = { { 4, 4, 9 } } },
                { n = { "i", 10 }, f = { { 4, 4, 10 } } },
                { n = { "i", 28 }, f = { { 4, 4, 28 } } },
            } },
            { n = { "s", 4, 3 }, f = { { 4, 3, false } }, k = {
                { n = { "i", 1 }, f = { { 4, 3, 1 } } },
                { n = { "i", 3 }, f = { { 4, 3, 3 } } },
                { n = { "i", 5 }, f = { { 4, 3, 5 }, { 4, 3, 20 } } },
                { n = { "i", 6 }, f = { { 4, 3, 6 } } },
                { n = { "i", 7 }, f = { { 4, 3, 7 } } },
                { n = { "i", 8 }, f = { { 4, 3, 8 } } },
                { n = { "i", 9 }, f = { { 4, 3, 9 } } },
                { n = { "i", 10 }, f = { { 4, 3, 10 } } },
                { n = { "i", 28 }, f = { { 4, 3, 28 } } },
            } },
            { n = { "s", 4, 2 }, f = { { 4, 2, false } }, k = {
                { n = { "i", 1 }, f = { { 4, 2, 1 } } },
                { n = { "i", 3 }, f = { { 4, 2, 3 } } },
                { n = { "i", 5 }, f = { { 4, 2, 5 }, { 4, 2, 20 } } },
                { n = { "i", 6 }, f = { { 4, 2, 6 } } },
                { n = { "i", 7 }, f = { { 4, 2, 7 } } },
                { n = { "i", 8 }, f = { { 4, 2, 8 } } },
                { n = { "i", 9 }, f = { { 4, 2, 9 } } },
                { n = { "i", 10 }, f = { { 4, 2, 10 } } },
                { n = { "i", 28 }, f = { { 4, 2, 28 } } },
            } },
            { n = { "s", 4, 1 }, f = { { 4, 1, false } }, k = {
                { n = { "i", 1 }, f = { { 4, 1, 1 } } },
                { n = { "i", 3 }, f = { { 4, 1, 3 } } },
                { n = { "i", 5 }, f = { { 4, 1, 5 }, { 4, 1, 20 } } },
                { n = { "i", 6 }, f = { { 4, 1, 6 } } },
                { n = { "i", 7 }, f = { { 4, 1, 7 } } },
                { n = { "i", 8 }, f = { { 4, 1, 8 } } },
                { n = { "i", 9 }, f = { { 4, 1, 9 } } },
                { n = { "i", 10 }, f = { { 4, 1, 10 } } },
                { n = { "i", 28 }, f = { { 4, 1, 28 } } },
            } },
            { n = { "g", "AUCTION_SUBCATEGORY_RELIC" }, k = {
                { n = { "s", 4, 8 }, f = { { 4, 8, false } } },
                { n = { "s", 4, 7 }, f = { { 4, 7, false } } },
                { n = { "s", 4, 9 }, f = { { 4, 9, false } } },
            } },
            { n = { "s", 4, 0 }, k = {
                { n = { "i", 2 }, f = { { 4, 0, 2 } } },
                { n = { "g", "AUCTION_SUBCATEGORY_CLOAK" }, f = { { 4, 1, 16 } } },
                { n = { "i", 11 }, f = { { 4, 0, 11 } } },
                { n = { "i", 12 }, f = { { 4, 0, 12 } } },
                { n = { "i", 23 }, f = { { 4, 0, 23 } } },
                { n = { "s", 4, 6 }, f = { { 4, 6, false } } },
                { n = { "i", 4 }, f = { { 4, 0, 4 } } },
            } },
        } },
        { n = { "g", "AUCTION_CATEGORY_CONTAINERS" }, k = {
            { n = { "g", "AUCTION_SUBCATEGORY_STANDARD_CONTAINER" }, k = {
                { n = { "s", 1, 0 }, f = { { 1, 0, false } } },
                { n = { "s", 1, 1 }, f = { { 1, 1, false } } },
            } },
            { n = { "g", "AUCTION_SUBCATEGORY_AMMO_CONTAINER" }, k = {
                { n = { "s", 11, 2 }, f = { { 11, 2, false } } },
                { n = { "s", 11, 3 }, f = { { 11, 3, false } } },
            } },
            { n = { "g", "AUCTION_SUBCATEGORY_REAGENT_CONTAINER" }, k = {
                { n = { "s", 1, 2 }, f = { { 1, 2, false } } },
                { n = { "s", 1, 3 }, f = { { 1, 3, false } } },
                { n = { "s", 1, 4 }, f = { { 1, 4, false } } },
                { n = { "s", 1, 6 }, f = { { 1, 6, false } } },
                { n = { "s", 1, 7 }, f = { { 1, 7, false } } },
                { n = { "s", 1, 9 }, f = { { 1, 9, false } } },
                { n = { "s", 1, 10 }, f = { { 1, 10, false } } },
                { n = { "s", 1, 11 }, f = { { 1, 11, false } } },
            } },
        } },
        { n = { "g", "AUCTION_CATEGORY_CONSUMABLES" }, k = {
            { generate = { 0, exclude = { 6, 15 }, insertAfter = {
                    { 7,
                        { n = { "g", "AUCTION_SUBCATEGORY_ITEM_ENHANCEMENT" }, k = {
                            { n = { "s", 0, 6 }, f = { { 0, 6, false } } },
                            { n = { "s", 0, 15 }, f = { { 0, 15, false } } },
                        } } },
                } } },
        } },
        { n = { "g", "AUCTION_CATEGORY_TRADE_GOODS" }, k = {
            { generate = { 7 } },
        } },
        { n = { "g", "AUCTION_CATEGORY_PROJECTILE" }, k = {
            { generate = { 6 } },
        } },
        { n = { "g", "AUCTION_CATEGORY_RECIPES" }, k = {
            { generate = { 9, sortLast = { { "s", 9, 0 }, 100 } } },
        } },
        { n = { "g", "AUCTION_CATEGORY_QUEST_ITEMS" }, f = { { 12, false, false } } },
        { n = { "g", "AUCTION_CATEGORY_MISCELLANEOUS" }, f = { { 15, false, false } }, k = {
            { generate = { 15 } },
        } },
        { n = { "g", "TOKEN_FILTER_LABEL" }, f = { { "ITEM_CLASS_WOW_TOKEN", false, false } }, flags = { "WOW_TOKEN_FLAG" } },
    },
}
