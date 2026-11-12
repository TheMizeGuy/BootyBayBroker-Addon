-- ScanSeal.lua — ends the scan files' load-time hand-off (ScanStore.lua `shared`). Listed
-- after every file that takes from it, on every manifest and game type that loads
-- ScanStore.lua, because which of them loads last differs by manifest and game type: no
-- addon holding BBB finds the export writers or the export-stored registry afterwards.

local _, BBB = ...

BBB._scanShared = nil
