-- AppData.lua — OVERWRITTEN by the BootyBayBroker desktop app.
--
-- DO NOT edit by hand. DO NOT let third-party addon managers (CurseForge/WowUp)
-- auto-update this addon, or they will replace this file with an empty copy and
-- disarm collection until the next sync. BootyBayBroker manages install/updates.
--
-- The app writes calls like:
--   local _, BBB = ...
--   BBB:LoadData("APP_INFO", "Global", [[return {appVersion="0.1.0", lastSync=0,
--       marketCollectionEnabled=false, characterCollectionEnabled=false,
--       localGoldCaptureEnabled=false, collectionGeneration=nil,
--       policySequence=1001}]])
--
-- APP_INFO, the collection/consent policy and generation, is always present. PRICES
-- chunks, one per realm with prices, are in-game price delivery: a Classic window is
-- EARNED by an accepted scan, Retail is delivered hourly under a server-stamped TTL,
-- and both carry an `expiresAt` the addon re-checks on every hover; a WoW Forever chunk
-- carries `deliveryMode = "continuous"` and no `expiresAt`, admitted only on a live
-- Forever client:
--   BBB:LoadData("PRICES", "US/Atiesh-Alliance",
--       [[return {downloadTime=0, expiresAt=0, fields={"itemId","minBuyout","marketValue","numAuctions","historical"}, data={}}]])
--
-- This placeholder OMITS every policy key on purpose: Core:ApplyCollectionPolicy reads
-- an explicit `false` as a REVOCATION and deletes local tables, so a packaged file with
-- falses would make an addon manager's clobber destroy every unsynced capture. A missing
-- key only withholds collection (every consent predicate needs an explicit `true` and
-- a positive collectionGeneration). It also omits `policySequence` (only the helper
-- advances the rollback floor) and `appVersion`/`lastSync` (on an unwritten install
-- this table IS APP_INFO, and a version here read as "desktop app v0.1.0").
--
-- The signed ZIP the website offers ships this exact file. On an install no helper has
-- ever written to (no policy here AND no `appDataPolicySequenceFloor`), the addon runs
-- STANDALONE (Bridge.lua IsStandalone). Extracting the ZIP over a helper-managed folder
-- is NOT standalone: the persisted floor refuses this placeholder as unsequenced, and
-- every upload lane stays shut until the app's next sync and a /reload. On WoW Forever the
-- player's own scan still runs there, kept on this computer (Bridge.lua SweepKeptHere).

local _, BBB = ...
if not BBB or not BBB.LoadData then return end

BBB:LoadData("APP_INFO", "Global", [[return {}]])
