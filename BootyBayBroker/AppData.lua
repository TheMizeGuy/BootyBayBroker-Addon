-- AppData.lua: the BootyBayBroker desktop app overwrites this file; never edit it by hand. An addon
-- manager that updates the addon puts this empty copy back, and collection stops until the app's
-- next sync. APP_INFO names no key on purpose. An explicit `false` in it withdraws consent and
-- deletes local data, so a placeholder with falses would destroy every capture not yet synced; a
-- missing key only stops collection. docs/addon/storage-and-bridge.md has the rules.

local _, BBB = ...
if not BBB or not BBB.LoadData then return end

BBB:LoadData("APP_INFO", "Global", [[return {}]])
