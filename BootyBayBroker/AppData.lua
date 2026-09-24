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
-- APP_INFO — the collection/consent policy and generation — is always present.
-- The PRICES chunks the bridge also accepts belong to in-game price delivery, on
-- one of its three lanes: a Classic realm's window is EARNED by a scan the ingest
-- service accepted, Retail — which is never crowdsourced — is DELIVERED one hourly
-- under a TTL the server stamps, without earning anything, and WoW Forever is
-- delivered CONTINUOUSLY with no expiry at all. The app writes one chunk per realm it
-- has prices for. A Classic or Retail chunk is stamped with its window's expiry,
-- which the addon re-checks on every hover without telling those two lanes apart; a
-- Forever chunk carries `deliveryMode = "continuous"` and no `expiresAt`, and the
-- addon admits it only on a live Forever client:
--   BBB:LoadData("PRICES", "US/Atiesh-Alliance",
--       [[return {downloadTime=0, expiresAt=0, fields={"itemId","minBuyout","marketValue","numAuctions","historical"}, data={}}]])
--
-- This placeholder OMITS every policy key on purpose. Core:ApplyCollectionPolicy
-- reads an explicit `false` as a consent REVOCATION and deletes the matching local
-- tables, while a missing field only withholds new collection and preserves what is
-- already stored. Writing explicit falses here would make the packaged file
-- byte-indistinguishable from the helper's revocation message — so an addon manager
-- that clobbers AppData.lua (the hazard named above) would silently destroy every
-- unsynced scan, BMAH snapshot and character record on the next login. Collection
-- still fails closed without them: every consent predicate in Bridge.lua requires an
-- explicit `true` AND a positive collectionGeneration. This packaged placeholder
-- also omits `policySequence`: only the desktop helper may advance the persistent
-- rollback floor.
--
-- And it names NO `appVersion` or `lastSync`. On an install the helper has never
-- written, this unsequenced table IS the addon's APP_INFO, so a version here was
-- rendered by the Dashboard and the auction panel as "desktop app v0.1.0" — the app
-- talking to this install — while every consent surface said it had not written
-- yet. The helper tells its own file from this one by policy keys, not by version.

local _, BBB = ...
if not BBB or not BBB.LoadData then return end

BBB:LoadData("APP_INFO", "Global", [[return {}]])
