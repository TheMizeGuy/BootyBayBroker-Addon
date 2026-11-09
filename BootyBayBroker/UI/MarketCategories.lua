-- UI/MarketCategories.lua — the running client's own auction-house category tree for the
-- Market, built once a session from the data file this client's manifest loads
-- (UI/MarketCategories_<client>.lua) by the client's own builder rules: an AddFilter
-- reaches every ancestor, a node the client gives its parent's filter table shares that
-- table, children the client generates come from its own subclass list, and every name is
-- the client's own words. A node whose name the client cannot give is left out, never named
-- here. It reads no price: a node is a set of { class, subclass, slot } tuples, nil a
-- wildcard, and the Market's model counts and filters by them.
--
--   UI.MarketCategoryTree(observed)  the tree, or nil where no data file describes this
--     client, or one of the client's name readers or a whole level of the tree answers no
--     name. The answer is the level-1 nodes in the client's order, with tree.nodeAt(key)
--     and tree.typeName(). A node is { key, level, name, filters, hidden, children,
--     parent }: key is the client's own index path ("2.1.3"; a node left out keeps its
--     siblings' indices), hidden marks the token and a node only an implicit filter
--     narrows. `observed(classID)` lists the subclasses the Market holds for a class:
--     where the client's own list for a category it generates answers nothing and its
--     own gate does not decide, that category takes the whole class and, under it, the
--     subclasses held. Without `observed` the tree is the client's own build.
--   UI.MarketCategoryTreeFill(observed)  under each such category that took no children
--     at the build, the subclasses `observed` now holds, keyed after every child the build
--     made there and listed where the client's own list would stand; the count of nodes
--     added, 0 with no tree.
--   BBB:MarketCategoriesDiff()  beside a house whose own table is loaded, the first place
--     the client's AuctionCategories and this tree part, or nil and why not.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local R = {}   -- every function of the file
local EMPTY = {}

-- The data file describing this client: by the house the client reports running, then
-- its game version.
local TYPE_FOR = {
    modern = { forever = "camelot", retail = "mainline", mists = "classic_modern" },
    legacy = { ["classic-era"] = "classic_legacy_era", tbc = "classic_legacy_tbc" },
}

-- The client's flag on the token row; no price source holds the token.
local TOKEN_FLAG = "WOW_TOKEN_FLAG"

-- The house addons that publish AuctionCategories.
local HOUSE_ADDONS = { "Blizzard_AuctionHouseUI", "Blizzard_AuctionUI" }

-- ── Reading the client ──────────────────────────────────────────────────────

-- Under pcall: `_G` can carry another addon's metatable.
local function readGlobal(name)
    return _G[name]
end

function R.global(name)
    if type(name) ~= "string" then return nil end
    local ok, value = pcall(readGlobal, name)
    if ok then return value end
    return nil
end

local function named(value)
    if type(value) == "string" and value ~= "" then return value end
    return nil
end

-- An item-API reader: the namespace's, else the global the classic clients keep beside it.
function R.itemReader(name)
    local ns = R.global("C_Item")
    local read = type(ns) == "table" and ns[name] or nil
    if type(read) ~= "function" then read = R.global(name) end
    if type(read) ~= "function" then return nil end
    return read
end

function R.itemName(api, a, b)
    local read = R.itemReader(api)
    if not read then return nil end
    local ok, name = pcall(read, a, b)
    if ok then return named(name) end
    return nil
end

local function filterString(strings, value)
    return strings[value]
end

-- A node's name from its source, as AuctionCategoryMixin:CreateSubCategory and the data
-- file's global keys read it, or nil.
function R.nameOf(kind, a, b)
    if kind == "g" then return named(R.global(a)) end
    if kind == "s" then return R.itemName("GetItemSubClassInfo", a, b) end
    if kind == "i" then return R.itemName("GetItemInventorySlotInfo", a) end
    if kind == "c" then return R.itemName("GetItemClassInfo", a) end
    if kind == "f" then
        -- AUCTION_HOUSE_FILTER_STRINGS exists only while the house's own addon is loaded;
        -- the global it reads for the value always does.
        local strings = R.global("AUCTION_HOUSE_FILTER_STRINGS")
        if type(strings) == "table" then
            local ok, name = pcall(filterString, strings, a)
            if ok and named(name) then return name end
        end
        return named(R.global(b))
    end
    return nil
end

function R.sourceName(source)
    if type(source) ~= "table" then return nil end
    return R.nameOf(source[1], source[2], source[3])
end

-- A filter's class: a number, or the name of the client global that holds it.
function R.classOf(class)
    if type(class) == "number" then return class end
    local value = R.global(class)
    if type(value) == "number" then return value end
    return nil
end

local function pack(...)
    return { n = select("#", ...), ... }
end

-- C_AuctionHouse.GetAuctionItemSubClasses: a table the modern builder walks 1..#list.
function R.modernList(classID)
    local ns = R.global("C_AuctionHouse")
    local read = type(ns) == "table" and ns.GetAuctionItemSubClasses or nil
    if type(read) ~= "function" then return nil end
    local ok, answer = pcall(read, classID)
    if not ok or type(answer) ~= "table" then return nil end
    local list = {}
    for i = 1, #answer do
        if type(answer[i]) == "number" then list[#list + 1] = answer[i] end
    end
    if list[1] == nil then return nil end
    return list
end

-- The legacy global answers varargs, and HasValidSubClasses is its first value.
function R.legacyList(classID)
    local read = R.global("GetAuctionItemSubClasses")
    if type(read) ~= "function" then return nil end
    local answer = pack(pcall(read, classID))
    if not answer[1] or answer[2] == nil then return nil end
    local list = {}
    for i = 2, answer.n do
        if type(answer[i]) == "number" then list[#list + 1] = answer[i] end
    end
    if list[1] == nil then return nil end
    return list
end

-- The subclasses the Market holds for a class, in id order.
function R.observedList(b, classID)
    if type(b.observed) ~= "function" then return EMPTY end
    local ok, answer = pcall(b.observed, classID)
    if not ok or type(answer) ~= "table" then return EMPTY end
    local list, seen = {}, {}
    for _, id in ipairs(answer) do
        if type(id) == "number" and not seen[id] then
            seen[id] = true
            list[#list + 1] = id
        end
    end
    table.sort(list)
    return list
end

-- The client's own list, through the call its own builder makes, then the other spelling.
function R.clientList(b, classID)
    if b.legacy then return R.legacyList(classID) or R.modernList(classID) end
    return R.modernList(classID) or R.legacyList(classID)
end

-- The legacy data file holds one expansion's tree: the client's own builder branches on
-- the level, so a client at another level is not described by it.
function R.expansionHolds(expansion)
    if type(expansion) ~= "table" then return true end
    local want = R.global(expansion[1])
    if type(want) ~= "number" then want = expansion[2] end
    local level = R.global("GetClassicExpansionLevel")
    if type(level) == "function" then
        local ok, answer = pcall(level)
        if ok and type(answer) == "number" then return answer == want end
    end
    local atLeast = R.global("ClassicExpansionAtLeast")
    if type(atLeast) == "function" then
        local okHere, here = pcall(atLeast, want)
        local okNext, beyond = pcall(atLeast, want + 1)
        if okHere and okNext and type(here) == "boolean" and type(beyond) == "boolean" then
            return here and not beyond
        end
    end
    return true
end

-- ── The builder ─────────────────────────────────────────────────────────────

-- AuctionCategoryMixin:AddFilter: one tuple appended to the node and every ancestor; the
-- modern builder also clears each one's implicit filter. A tuple with no class is never
-- kept: only a class the client's global did not answer leaves one, and it would match
-- every item.
function R.addFilter(b, node, class, sub, slot)
    if class == nil then return end
    local tuple = { classID = class, subClassID = sub or nil, inventoryType = slot or nil }
    local at = node
    while at do
        local list = at.filters
        if not list then
            list = {}
            at.filters = list
        end
        list[#list + 1] = tuple
        if not b.legacy then at.implicitFilter = nil end
        at = at.parent
    end
end

-- The node, named now as the client names it at creation; the source kind it was asked of
-- is kept beside the build for the check in R.resolve.
function R.create(b, parent, siblings, kind, a, c)
    local node = { name = R.nameOf(kind, a, c), parent = parent }
    siblings[#siblings + 1] = node
    node.sortIndex = #siblings
    b.kindOf[node] = kind
    return node
end

function R.childList(node)
    local list = node.children
    if not list then
        list = {}
        node.children = list
    end
    return list
end

function R.addOwn(b, node, f)
    R.addFilter(b, node, R.classOf(f[1]), f[2] or nil, f[3] or nil)
end

local function bySortIndex(a, z)
    return a.sortIndex < z.sortIndex
end

-- The whole class on the node, unless the node already filters on it.
function R.wholeClass(b, node, classID)
    for _, f in ipairs(node.filters or EMPTY) do
        if f.classID == classID and f.subClassID == nil and f.inventoryType == nil then return end
    end
    R.addFilter(b, node, classID)
end

-- GenerateSubCategoriesAndFiltersFromSubClass over `list` into `siblings`, with the data
-- file's exclusions and the node it builds after a subclass.
function R.spawn(b, node, g, list, siblings)
    local classID = g[1]
    local skip, after = {}, {}
    for _, id in ipairs(g.exclude or EMPTY) do skip[id] = true end
    for _, pair in ipairs(g.insertAfter or EMPTY) do after[pair[1]] = pair[2] end
    for _, id in ipairs(list) do
        if not skip[id] then
            local child = R.create(b, node, siblings, "s", classID, id)
            R.addFilter(b, child, classID, id, nil)
        end
        if after[id] then R.build(b, after[id], node, siblings) end
    end
end

-- The client's own list decides first: a gated list that answers nothing gives the parent
-- the whenEmpty filter (the legacy HasValidSubClasses branch). Only where it answers
-- nothing and no gate decides does the Market's build take the whole class and the
-- subclasses it holds; a category left with none waits for the fill.
function R.generate(b, node, g)
    local classID = g[1]
    local list = R.clientList(b, classID)
    if list == nil and g.gate then
        if g.whenEmpty then R.addOwn(b, node, g.whenEmpty) end
        return
    end
    if list == nil and type(b.observed) == "function" then
        R.wholeClass(b, node, classID)
        list = R.observedList(b, classID)
        if list[1] == nil then list = nil end
    end
    if list == nil then
        b.waiting[#b.waiting + 1] = { node = node, g = g, at = node.children and #node.children or 0 }
        return
    end
    R.spawn(b, node, g, list, R.childList(node))
end

-- FindSubCategoryByName (the first child of that name), SetSortIndex, SortSubCategories.
function R.sortLast(list, sortLast)
    if not sortLast or not list then return end
    local want = R.sourceName(sortLast[1])
    if want then
        for _, child in ipairs(list) do
            if child.name == want then
                child.sortIndex = sortLast[2]
                break
            end
        end
    end
    table.sort(list, bySortIndex)
end

function R.build(b, spec, parent, siblings)
    local n = spec.n
    local node = R.create(b, parent, siblings, n[1], n[2], n[3])
    if spec.flags then
        node.flags = {}
        for _, flag in ipairs(spec.flags) do node.flags[flag] = true end
    end
    if spec.share and parent then
        parent.filters = parent.filters or {}
        node.filters = parent.filters
        node.implicitFilter = spec.implicit
    end
    for _, f in ipairs(spec.f or EMPTY) do R.addOwn(b, node, f) end
    local sortLast
    for _, child in ipairs(spec.k or EMPTY) do
        if child.generate then
            R.generate(b, node, child.generate)
            sortLast = sortLast or child.generate.sortLast
        else
            R.build(b, child, node, R.childList(node))
        end
    end
    R.sortLast(node.children, sortLast)
    return node
end

local function isHidden(node)
    return node.implicitFilter ~= nil or (node.flags ~= nil and node.flags[TOKEN_FLAG] == true)
end

-- Over every node the data built, shown ones only: each name source asked, and the ones
-- that answered. A source that answered none means the client lacks that reader.
function R.tally(b, list, asked, answered)
    for _, node in ipairs(list) do
        if not isHidden(node) then
            local kind = b.kindOf[node]
            asked[kind] = true
            if node.name then answered[kind] = true end
        end
        if node.children then R.tally(b, node.children, asked, answered) end
    end
end

-- Keys from the client's own positions (after `skip` earlier siblings), then the nodes no
-- name reached left out, counting per level the shown nodes kept against the levels the
-- data populates, and every node kept.
function R.settle(list, prefix, level, byKey, levels, skip)
    local kept = {}
    levels.populated[level] = true
    for i = 1, #list do
        local node = list[i]
        node.key = prefix .. (i + (skip or 0))
        node.level = level
        node.sortIndex = nil
        if node.name then
            node.filters = node.filters or {}
            if isHidden(node) then
                node.hidden = true
            else
                levels.shown[level] = true
            end
            byKey[node.key] = node
            kept[#kept + 1] = node
            levels.kept = levels.kept + 1
            if node.children then
                node.children = R.settle(node.children, node.key .. ".", level + 1, byKey, levels)
            end
        end
    end
    if kept[1] == nil then return nil end
    return kept
end

local function newLevels()
    return { populated = {}, shown = {}, kept = 0 }
end

function R.resolve(observed)
    local generation = type(BBB.AuctionGeneration) == "function" and BBB:AuctionGeneration() or nil
    local version = type(BBB.GetGameVersion) == "function" and BBB:GetGameVersion() or nil
    local row = generation and TYPE_FOR[generation] or nil
    local typeName = row and version and row[version] or nil
    local store = BBB._marketCategoryData
    BBB._marketCategoryData = nil
    if not typeName or type(store) ~= "table" then return nil end
    local data = store[typeName]
    if type(data) ~= "table" or type(data.nodes) ~= "table" then return nil end
    if data.legacy and not R.expansionHolds(data.expansion) then return nil end

    local b = { legacy = data.legacy == true, observed = observed, kindOf = {}, waiting = {} }
    local roots = {}
    for _, spec in ipairs(data.nodes) do R.build(b, spec, nil, roots) end

    -- A tree a reader or a whole level is missing from is not the client's tree: the
    -- Market keeps its own list rather than show a part of one.
    local asked, answered = {}, {}
    R.tally(b, roots, asked, answered)
    for kind in pairs(asked) do
        if not answered[kind] then return nil end
    end
    -- A fill keys its children after every sibling the build made, named or not, and places
    -- them after the named siblings built before its entry.
    for _, wait in ipairs(b.waiting) do
        local list = wait.node.children or EMPTY
        wait.made = #list
        local before = 0
        for i = 1, wait.at do
            if list[i].name then before = before + 1 end
        end
        wait.at = before
    end
    local byKey, levels = {}, newLevels()
    local kept = R.settle(roots, "", 1, byKey, levels)
    for level in pairs(levels.populated) do
        if not levels.shown[level] then return nil end
    end
    if not kept then return nil end

    local answer = {}
    for i, node in ipairs(kept) do answer[i] = node end
    function answer.nodeAt(key)
        return byKey[key]
    end
    function answer.typeName()
        return typeName
    end
    return answer, { legacy = b.legacy, waiting = b.waiting, byKey = byKey }
end

-- Each waiting category whose held subclasses now answer takes them as the build would
-- have, where the build would have put them; the whole class goes with them. A category
-- that took them waits no more, so the same reader adds nothing twice.
function R.fill(state, observed)
    local b = { legacy = state.legacy, observed = observed, kindOf = {} }
    local levels = newLevels()
    for _, wait in ipairs(state.waiting) do
        local node = wait.node
        if not wait.done and node.key and state.byKey[node.key] == node then
            local list = R.observedList(b, wait.g[1])
            if list[1] ~= nil then
                wait.done = true
                R.wholeClass(b, node, wait.g[1])
                local made = {}
                R.spawn(b, node, wait.g, list, made)
                R.sortLast(made, wait.g.sortLast)
                local kept = R.settle(made, node.key .. ".", node.level + 1, state.byKey, levels,
                    wait.made)
                if kept then
                    local children = R.childList(node)
                    for i, child in ipairs(kept) do table.insert(children, wait.at + i, child) end
                end
            end
        end
    end
    return levels.kept
end

-- Built once a session: a node's key is its identity across the Market's mounts, so the
-- tree never changes under them and a fill only adds. A build that raises answers nil
-- like one that resolves nothing, and the Market keeps its own class list.
local built, memo, waiting = false, nil, nil

function UI.MarketCategoryTree(observed)
    if built then return memo end
    built = true
    local ok, tree, state = pcall(R.resolve, observed)
    if ok then memo, waiting = tree, state end
    return memo
end

function UI.MarketCategoryTreeFill(observed)
    if not memo or not waiting or type(observed) ~= "function" then return 0 end
    local ok, added = pcall(R.fill, waiting, observed)
    if ok then return added end
    return 0
end

-- ── The diagnostic ──────────────────────────────────────────────────────────

function R.houseLoaded()
    local addons = R.global("C_AddOns")
    local loaded = type(addons) == "table" and addons.IsAddOnLoaded or nil
    if type(loaded) ~= "function" then loaded = R.global("IsAddOnLoaded") end
    if type(loaded) ~= "function" then return false end
    for _, name in ipairs(HOUSE_ADDONS) do
        local ok, answer = pcall(loaded, name)
        if ok and answer then return true end
    end
    return false
end

local function slotText(v)
    if v == nil then return "-" end
    return tostring(v)
end

function R.filterText(filters)
    local parts = {}
    if type(filters) == "table" then
        for _, f in ipairs(filters) do
            parts[#parts + 1] = slotText(f.classID) .. "," .. slotText(f.subClassID) .. ","
                .. slotText(f.inventoryType)
        end
    end
    table.sort(parts)
    return table.concat(parts, " ")
end

function R.say(key, field, ours, theirs)
    local echo = BBB.SafeEcho
    local function clean(v)
        if type(echo) == "function" then return echo(slotText(v), 120) end
        return slotText(v)
    end
    return ("%s %s: %s / %s"):format(key, field, clean(ours), clean(theirs))
end

-- The client's nodes at one level beside ours, depth first; the first difference as a
-- sentence, and the count of the client's nodes walked.
function R.compare(tree, theirs, ours, prefix, walked)
    local n = type(theirs) == "table" and #theirs or 0
    for i = 1, n do
        local them = theirs[i]
        local key = prefix .. i
        local us = tree.nodeAt(key)
        walked.count = walked.count + 1
        if type(them) ~= "table" then return R.say(key, "node", us and us.name, nil) end
        if not us then return R.say(key, "node", nil, them.name) end
        if us.name ~= them.name then return R.say(key, "name", us.name, them.name) end
        -- The legacy AddFilter keeps the token's tuple with no class where R.addFilter
        -- keeps none; the token is never listed, so its name is what is compared.
        local token = us.flags ~= nil and us.flags[TOKEN_FLAG] == true
        local a, z = R.filterText(us.filters), R.filterText(them.filters)
        if a ~= z and not token then return R.say(key, "filters", a, z) end
        if us.implicitFilter ~= them.implicitFilter then
            return R.say(key, "implicit", us.implicitFilter, them.implicitFilter)
        end
        local deeper = R.compare(tree, them.subCategories, us.children, key .. ".", walked)
        if deeper then return deeper end
    end
    for _, node in ipairs(ours or EMPTY) do
        local index = tonumber(node.key:match("(%d+)$"))
        if index and index > n then return R.say(node.key, "node", node.name, nil) end
    end
    return nil
end

-- Before the Market builds the session's tree the comparison resolves one of its own and
-- keeps nothing, the data left in place for the Market's build.
function BBB:MarketCategoriesDiff()
    local tree = memo
    if not built then
        local store = BBB._marketCategoryData
        local ok, fresh = pcall(R.resolve, nil)
        BBB._marketCategoryData = store
        tree = ok and fresh or nil
    end
    if not tree then return nil, "untyped" end
    local theirs = R.global("AuctionCategories")
    if not R.houseLoaded() or type(theirs) ~= "table" then return nil, "unloaded" end
    local walked = { count = 0 }
    local ok, difference = pcall(R.compare, tree, theirs, tree, "", walked)
    if not ok then return nil, "unreadable" end
    if difference then return difference end
    return nil, "match", walked.count
end
