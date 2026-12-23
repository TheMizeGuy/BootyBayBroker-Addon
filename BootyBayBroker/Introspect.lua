-- Introspect.lua: publishes, for diagnostics and tests, the readers each file left in `BBB._seams`.
-- It must load after every file that adds one. A reader reads no price, calls no client function,
-- makes no frame and changes no saved data.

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
