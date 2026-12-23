-- ScanSeal.lua: ends the hand-off between the scan files, so no other addon can reach the export
-- writers through BBB. List it after every file that reads `BBB._scanShared`, on every manifest
-- that loads ScanStore.lua.

local _, BBB = ...

BBB._scanShared = nil
