-- Introspect.lua — the diagnostic and test surface, BBB._introspect: one table of readers
-- over state the owning files keep file-local. Each file hands its readers on
-- BBB._seams (made by Constants.lua) at load; this file, the last of the addon's own
-- sources, takes that table off BBB and publishes every reader under its own name.
-- Invariant: a reader calls no price accessor, commit, client function or BBB:GlobalTable,
-- makes no frame and leaves SavedVariables as it found them (test_introspect calls each).

local _, BBB = ...

local seams = BBB._seams
BBB._seams = nil

local introspect = {}
if type(seams) == "table" then
    for name, reader in pairs(seams) do
        if type(name) == "string" and type(reader) == "function" then introspect[name] = reader end
    end
end
BBB._introspect = introspect
