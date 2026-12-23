-- SettingsFind.lua — the search box beside the Settings title, on Retail and WoW Forever (no
-- other manifest lists this file). While it holds a word the page is one sheet of every tab's
-- rows that say it, each under its heading and working in place: a registry row by its name,
-- its sentence, its hover, its choices and its command, and a group whose controls are the
-- page's own as a whole. It reads the words the page itself shows, so it answers in the
-- player's language, whatever their capitals and accents (UI.SearchFold). UI/Window.lua owns
-- the page and runs the one function this file leaves.
local _, BBB = ...

function BBB._settingsFind(page)
    local UI, grid, TEXT, COMMANDS, call = BBB.UI, page.grid, page.text, page.commands, page.call
    local find = {}
    grid.find = find

    -- The words a group of the page's own controls draws, past its heading and what the
    -- registry says of its settings.
    local DRAWN = {
        window = { "reset" }, display = { "access" }, house = { "dockReset" },
        auctioning = { "auctioningNote", "auctioningRules", "hidden", "hiddenShow" },
        highlight = { "highlightProfile", "highlightNew", "highlightDelete", "highlightName",
            "highlightPrice", "highlightPriceNote", "highlightGain", "highlightGainNote" },
        deals = { "dealNote" }, vendor = { "vendorNote" },
        locks = { "lockNone", "lockRelease", "lockReleaseAll" },
        help = { "keybindingLabel", "binding", "bindingSet", "report", "feedbackAddress" },
    }

    local function add(words, resolver)
        if type(resolver) ~= "function" then return end
        local ok, text = pcall(resolver)
        if ok and type(text) == "string" then words[#words + 1] = text end
    end

    local function addEntry(words, def)
        add(words, def.label)
        add(words, def.text)
        add(words, def.caption)
        add(words, def.hint)
        if type(def.command) == "string" then words[#words + 1] = def.command end
        local ok, choices = pcall(def.choices, BBB)
        for _, choice in ipairs(ok and type(choices) == "table" and choices or {}) do
            if type(choice) == "table" and type(choice.text) == "string" then
                words[#words + 1] = choice.text
            end
        end
    end

    -- What was typed as folded words, nil for none.
    local function wordsOf(query)
        local out = {}
        for word in UI.SearchFold(tostring(query or "")):gmatch("%S+") do out[#out + 1] = word end
        return out[1] ~= nil and out or nil
    end

    local function says(words, typed)
        local text = UI.SearchFold(table.concat(words, "\n"))
        for i = 1, #typed do
            if not text:find(typed[i], 1, true) then return false end
        end
        return true
    end

    -- Whether one thing in a group of the page's own controls says every word typed, with the
    -- group's heading.
    local function groupSays(name, panel, typed)
        local function one(fill)
            local words = {}
            add(words, panel._heading)
            fill(words)
            return says(words, typed)
        end
        for _, id in ipairs(grid.prefs.ask("PreferenceIds") or {}) do
            local def = grid.prefs.ask("PreferenceInfo", id)
            if def.group == name and grid.prefs.ask("PreferenceOffered", id) == true
                and one(function(words) addEntry(words, def) end) then
                return true
            end
        end
        for _, key in ipairs(DRAWN[name] or {}) do
            if one(function(words) add(words, TEXT[key]) end) then return true end
        end
        -- A gated command turns one setting, whose own row says it.
        for key, command in pairs(name == "help" and COMMANDS or {}) do
            if key ~= "gate" and COMMANDS.gate[key] == nil and one(function(words)
                add(words, command)
                add(words, TEXT[key])
            end) then
                return true
            end
        end
        return one(function() end)
    end

    -- A row's regions as the search leaves them; one with no search is as it is offered.
    local function show(row)
        local on = row.shown == true and row.found ~= false
        for _, region in ipairs({ row.label or false, row.check or false, row.hint or false,
            row.status or false, row.choice and row.choice.group or false }) do
            if region then call(region, on and "Show" or "Hide") end
        end
    end

    local function scanRows(section, panel, typed)
        for _, row in ipairs(panel.prefRows) do
            local words = {}
            if row.shown == true then
                add(words, panel._heading)
                addEntry(words, row.def)
            end
            row.found = row.shown == true and (row.found == true or says(words, typed))
        end
        local any = false
        for _, row in ipairs(panel.prefRows) do
            -- A switch under another is usable only beside it, so it brings that one along.
            local above = row.found and section.prefById[row.def.needs or false] or nil
            while above ~= nil and above.shown == true and above.found == false do
                above.found = true
                above = section.prefById[above.def.needs or false]
            end
            any = any or row.found
        end
        for _, row in ipairs(panel.prefRows) do show(row) end
        return any
    end

    -- The rows and groups that say every word typed, marked for the page's own layout. The page
    -- runs it again as a setting moves: what the same words have found stays while it is
    -- offered, so no switch goes from under the pointer that pressed it.
    function find.scan(section)
        for _, tab in ipairs(grid.SETTINGS_TABS) do
            for _, name in ipairs(tab.groups) do
                local panel = section[name]
                if panel ~= nil and grid.PREF_GROUPS[name] ~= nil then
                    panel._found = scanRows(section, panel, section.finding)
                elseif panel ~= nil then
                    panel._found = name ~= "news"
                        and (panel._found == true or groupSays(name, panel, section.finding))
                end
            end
        end
        if section.tabs ~= nil then section.tabs:SetLit(false) end
    end

    local function lay(section)
        grid.prefs.showGroups(section)
        grid.prefs.paintRestore(section)
        grid.prefs.layTabs(section)
        section:Reflow()
        section:ScrollTo(0)
    end

    local function forget(section)
        for _, tab in ipairs(grid.SETTINGS_TABS) do
            for _, name in ipairs(tab.groups) do
                if section[name] ~= nil then section[name]._found = nil end
            end
        end
        for _, row in ipairs(section.prefRows) do row.found = nil end
    end

    -- The search over, its box emptied; the page is laid by whoever ended it.
    function find.stop(section)
        if section.finding == nil then return false end
        section.finding = nil
        forget(section)
        for _, row in ipairs(section.prefRows) do show(row) end
        if section.tabs ~= nil then section.tabs:SetLit(true) end
        section.header.search:SetQuery("", true)
        return true
    end

    -- The page back on the shown tab.
    function find.leave(section)
        if find.stop(section) then lay(section) end
    end

    function find.set(section, query)
        local typed = wordsOf(query)
        if typed == nil then return find.leave(section) end
        forget(section)
        section.finding = typed
        find.scan(section)
        lay(section)
    end

    -- The box for the title row (UI.SectionHeader's `search`), over the page `sectionOf`
    -- answers once it is built.
    function find.box(sectionOf)
        return { placeholderKey = "UI_SEARCH_PLACEHOLDER_SHORT", placeholderFallback = "Search",
            onChange = function(query)
                local section = sectionOf()
                if type(section) == "table" then find.set(section, query) end
            end }
    end

    -- The line that stands for no match. And a press on any tab ends the search, also on the
    -- one the page already stands on, which its bar does not report.
    function find.build(section, canvas)
        local none = UI.TextBlock(canvas, { maxLines = 2, font = "body", color = "text.mid" })
        if none ~= nil then
            none:SetResolver(function()
                return BBB.LocaleLabel("UI_LIST_NO_MATCH_TITLE", "No matches")
            end)
            call(none, "Hide")
            section.foundNone = none
            section:Add(none, { measure = true })
        end
        for _, press in pairs(section.tabs and section.tabs.tabs or {}) do
            call(press, type(press.HookScript) == "function" and "HookScript" or "SetScript",
                "OnClick", function()
                    find.leave(section)
                    call(section.header.search, "ClearFocus")
                end)
        end
    end
end
