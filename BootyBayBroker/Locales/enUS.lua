-- enUS.lua — default locale strings, and the table every translation is held to.
--
-- SEVEN TRANSLATED LOCALES load after this file in every TOC (owner decision
-- 2026-09-23, #164): Locales/<code>.lua for deDE, esES, esMX, frFR, itIT, ptBR and
-- ruRU. Each is inert on every client but its own, and there it overwrites the
-- values it translates; a key it does not assign keeps the English value below. The
-- owner chose FULL locales, so every shipped translation carries every key here, and
-- addon/tests/test_locale_translations.lua fails one that does not. A key added here
-- is a key added to all seven in the same change, and the comment above it is written
-- for a translator as much as for a reader: it is the only context a translator gets.
--
-- NO BAKED INDENT IN ANY VALUE, anywhere in this file. A hanging indent is LAYOUT
-- and belongs at the call site: a translator's tooling strips leading spaces from a
-- string as a matter of routine, and the flush-left result is something no test and
-- no reviewer would have caught — the row simply loses its indent in one language.
-- Nine values carried a two-space indent and now do not; their callers prepend it,
-- which is what Tooltip.lua's secondary price row and the character roster's own
-- rows already did. Five more had grown back by the time the translations shipped,
-- which is why test_locales.lua now enforces the rule rather than this paragraph.
--
-- A single leading space is a different thing and several values keep one: they are
-- FRAGMENTS a caller appends (" — please report it…", " (+bank)", " and %s"), where
-- the space is the join rather than a margin. A translation keeps it:
-- test_locale_translations.lua holds each value's leading and trailing whitespace to
-- the English one, so a language that one day needs another separator changes the
-- caller, not the rule.

local ADDON_NAME, BBB = ...

BBB.L = BBB.L or {}
local L = BBB.L

-- The item-tooltip price rows. Each figure NAMES ITS METRIC and the brand is
-- carried once: the primary label used to be the brand alone, so a player saw two
-- money figures with only the second one identified — and the unidentified first
-- is the min buyout, the figure a listing decision is actually made on.
--
-- The brand is the addon's FULL name, never "BootyBay" alone: Booty Bay is the neutral
-- goblin auction house, so "BootyBay · min buyout" on an item read as that house's
-- price (CRAFT_OVERLAY_TITLE argues the same for the profession window). Do not
-- translate or shorten it.
--
-- The secondary row's indent is layout and lives in Tooltip.lua, under the
-- no-leading-whitespace rule at the head of this file — which these two rows were
-- the first values to be held to.
--
-- "each": every figure on these rows is the price of ONE of the item (owner
-- 2026-09-25), and says so, because a stack's total can now be drawn beside them
-- (TOOLTIP_STACK_TOTAL below). Translate it as the plain per-unit word a price tag
-- uses ("je Stück", "por unidad", "à l'unité"), not as "per stack".
L["TOOLTIP_LABEL"] = "BootyBayBroker · min buyout each"
L["TOOLTIP_MARKET_LABEL"] = "market value each"
-- Drawn INSTEAD of the two rows above when the delivered chunk carries no usable
-- min buyout: the secondary row alone is indented under a parent that does not
-- exist, muted, and unbranded, so the addon's only output on that tooltip read as
-- another addon's line or a broken one.
L["TOOLTIP_MARKET_ONLY_LABEL"] = "BootyBayBroker · market value each"
-- The same three rows over a VARIANT link (a random suffix, or bonus ids). Every
-- source keys by the base item id, so the figure is the lowest listing of ANY
-- variant of the item and the label says so rather than claiming it is this one's.
L["TOOLTIP_LABEL_ANY_VARIANT"] = "BootyBayBroker · min buyout each, any variant"
L["TOOLTIP_MARKET_LABEL_ANY_VARIANT"] = "market value each, any variant"
L["TOOLTIP_MARKET_ONLY_LABEL_ANY_VARIANT"] = "BootyBayBroker · market value each, any variant"
-- The muted, indented row drawn directly under the first price row when the tooltip
-- shows a stack of more than one from the player's bags or bank (owner 2026-09-25):
-- its figure is that row's price for one, times the stack. %d is how many are in the
-- stack (20 reads "stack of 20"); keep the one conversion. It labels a money figure
-- to its right, so keep it short. The indent is layout and lives in Tooltip.lua.
L["TOOLTIP_STACK_TOTAL"] = "stack of %d"
-- The metadata row under the figures, and ONE row at most, on EVERY priced hover:
-- the countdown forms are drawn through the last half hour of the delivered window,
-- all the way to the wire, and the aged form stands on its own the rest of the
-- time, whenever an age can be stated at all. %s in the countdown forms is how long
-- the window has left ("12m"); the age forms' %s is how old the figures are
-- ("2h ago" — and every rung down to "just now").
--
-- "updated", never "priced", and a translation must keep that distinction. The age
-- is taken from the chunk's observation instant when it carries a usable one — when
-- the MARKET was last read, the newest instant across the whole delivery — and from
-- the delivery stamp otherwise. Neither says any particular item TRADED then: a
-- market snapshot is a statement about what was listed, so "priced" would claim
-- more than either stamp can carry, on the surface a player reads while deciding
-- what to list at.
L["TOOLTIP_WINDOW_SOON"] = "prices end in %s"
L["TOOLTIP_WINDOW_SOON_AGED"] = "prices end in %s · updated %s"
L["TOOLTIP_DELIVERY_AGED"] = "updated %s"
-- The same row when the figure above it came from the player's OWN auction-house
-- sweep rather than from a delivery (owner directive 2026-09-01). %s is how old that
-- sweep is, on the same ladder as the delivered forms ("2h ago" — and every rung down
-- to "just now").
--
-- IT NAMES THE SOURCE because the other forms describe a DELIVERY, and none of what
-- they say is true of a reading the player took themselves — there is no window the
-- desktop was granted and no payload to be the age of. "your scan", second person:
-- the player performed this reading, and the row is telling them which of the two
-- things they are looking at. Keep "updated" rather than "priced" here too, for the
-- reason the delivered rows keep it: a sweep records what was LISTED at that instant,
-- never that anything traded.
L["TOOLTIP_SCAN_AGED"] = "from your scan · updated %s"
-- A helper-supplied Forever row carries a separate observation instant for each
-- item. The tooltip updates this exact elapsed age once per second while the item
-- stays open; its own continuous scan uses the same ticker with scan provenance.
-- Absent, malformed, or future stamps must name uncertainty plainly.
L["TOOLTIP_FOREVER_ITEM_AGE"] = "last scanned %s ago"
L["TOOLTIP_FOREVER_ITEM_AGE_UNKNOWN"] = "last scanned unknown"
-- The same row under a minute old: a count of seconds since a reading that young is
-- noise, and "0 s ago" read as a broken clock. The row keeps ticking and turns into
-- "1 m 0 s" on the second it should.
L["TOOLTIP_FOREVER_ITEM_AGE_JUST_NOW"] = "last scanned just now"
L["TOOLTIP_FOREVER_SCAN_ITEM_AGE"] = "your scan · %s ago"
L["TOOLTIP_FOREVER_SCAN_ITEM_AGE_UNKNOWN"] = "your scan · age unknown"
L["TOOLTIP_FOREVER_SCAN_ITEM_AGE_JUST_NOW"] = "your scan · just now"
-- A second age row, drawn only when the min buyout came from the player's own sweep
-- and a DELIVERED market value is drawn beneath it: the row above names the sweep, and
-- the market value (which a sweep cannot produce) is as old as its delivery. %s is
-- that figure's own age sentence, one of TOOLTIP_DELIVERY_AGED, TOOLTIP_FOREVER_ITEM_AGE
-- or TOOLTIP_FOREVER_ITEM_AGE_UNKNOWN ("updated 2 d ago", "last scanned 3 d 2 h ago").
L["TOOLTIP_MARKET_AGED"] = "market value · %s"
-- The four units the age above is written in, two at a time ("3 d 2 h", "2 m 14 s").
-- READ ONLY ON A CLIENT THAT PUBLISHES NONE: the game's own DAY_ONELETTER_ABBR,
-- HOUR_ONELETTER_ABBR, MINUTE_ONELETTER_ABBR and SECOND_ONELETTER_ABBR win wherever
-- they exist (Constants.lua's BBB.DurationUnitText), so each value here is that
-- locale's client string, character for character, and the two paths agree. %d is the
-- count; keep the one conversion and nothing else.
L["TIME_UNIT_DAYS"] = "%d d"
L["TIME_UNIT_HOURS"] = "%d h"
L["TIME_UNIT_MINUTES"] = "%d m"
L["TIME_UNIT_SECONDS"] = "%d s"
-- THE ONE AGE FORM (Constants.lua's BBB.AgeAgoText): "just now" under a minute, else
-- the span in the units above followed by this. %s is the span ("3 h", "3 d 2 h"):
-- put it where your language puts a time-ago ("vor %s", "il y a %s", "%s назад").
L["UI_AGE_AGO"] = "%s ago"
-- A figure's attribution: its source (one of the UI_SOURCE_* words below, or the
-- player's own custom source name) and then its age in the form above.
L["UI_SOURCE_AGE"] = "%s · %s"
-- WHERE A TASK LIST'S FIGURE CAME FROM, in the player's words (BBB.SourceDisplayName).
-- The task list names each source by the site's own token ("literal", "minbuyout");
-- these are what a player reads instead. Lower case: each is spliced into
-- UI_SOURCE_AGE above, never shown alone. "your price" is a figure the player set.
L["UI_SOURCE_YOUR_PRICE"] = "your price"
L["UI_SOURCE_MARKET"] = "market value"
L["UI_SOURCE_MIN_BUYOUT"] = "min buyout"
L["UI_SOURCE_HISTORICAL"] = "historical price"
L["UI_SOURCE_REGION_MARKET"] = "region market value"
L["UI_SOURCE_REGION_HISTORICAL"] = "region historical price"
L["UI_SOURCE_REGION_SALE_AVG"] = "region sale average"
L["UI_SOURCE_VENDOR_SELL"] = "vendor sell price"
L["UI_SOURCE_VENDOR_BUY"] = "vendor price"
L["UI_SOURCE_CRAFTING"] = "crafting cost"
-- Chat, once per session, and only for a player who was seeing prices: %s is the
-- realm the closed window covered.
--
-- TWO FORMS, and the difference is whether the player can do anything about it. A
-- Classic window is EARNED by scanning that realm's auction house, so the renewable
-- form names the action that opens another one. A Retail window is DELIVERED hourly
-- under a server TTL, on a client that ships no scanner at all, so the bare form
-- keeps the fact and drops an instruction that flavor could never follow. Tooltip.lua
-- picks between them at call time; a translation must keep the renewable clause OUT
-- of the bare form. Neither implies that prices are purchasable or that a window is
-- permanent.
L["TOOLTIP_WINDOW_CLOSED"] = "Your in-game prices for %s have ended."
L["TOOLTIP_WINDOW_CLOSED_RENEWABLE"] = "Your in-game prices for %s have ended. Scan its auction house again to bring them back."

-- The bag window's total (Bags.lua), the addon's second in-game price surface. %s is
-- the money figure rendered with texture escapes the addon builds itself, so a
-- translation must keep the conversion and must not spell a currency of its own —
-- or, when an open source prices nothing the player carries, BAG_NONE_PRICED's words
-- below, so the label has to read naturally in front of either.
--
-- "bag value", not "bag worth" and not "total": the figure covers the CARRIED
-- containers only (never the bank), it is the sum of each item's current cheapest min
-- buyout with the delivered market value as the fallback for an item nothing lists
-- (owner 2026-09-25), and every item no open source prices contributes nothing — so it
-- is an estimate of what the bags would fetch at the prices this realm was last read
-- at, which is what "value" claims and "worth" overstates. The brand
-- is carried exactly as the tooltip rows carry it (the addon's full name), because a
-- bare money figure under a bag window would read as the client's own.
--
-- KEEP THE " · " AFTER THE BRAND. The row inside the separate backpack is narrow, and
-- where the whole label is wider than it Bags.lua breaks the label at that separator:
-- the brand on one line, the label's own words on the next. A label without it wraps
-- wherever the client's word wrap puts the break.
L["BAG_TOTAL_LABEL"] = "BootyBayBroker · bag value: %s"
-- Appended only when a price source is open for this realm and the positive figure
-- leaves one or more carried items out (owner decision 2026-09-23, issue #360 item 2).
-- %d counts DISTINCT ITEMS, never bag slots and never units: a price belongs to an
-- item, so six stacks of one unlisted item are one missing price, and a stack of 200
-- is one lookup. Keep the leading space and the parentheses — the suffix joins the
-- one-line label above — and keep "unpriced" rather than "worthless": absence from a
-- price set says nothing about what the missing item is worth. Items no auction house
-- lists — soulbound, quest-bound, account-bound, conjured — are not counted (owner
-- 2026-09-25).
L["BAG_UNPRICED_ONE"] = " (%d item unpriced)"
L["BAG_UNPRICED_MANY"] = " (%d items unpriced)"
-- The same count on the figure's own line, in the backpack's two-line form (label
-- above, "48g 20s 0c · 3 unpriced" below). One key for every count: it is a figure
-- and a word, not a sentence. Keep the leading " · ", which joins it to the figure.
L["BAG_UNPRICED_SHORT"] = " · %d unpriced"
-- The label's %s when a source is open and prices NONE of the carried items, so the
-- player learns why no figure is drawn instead of seeing no line at all. %d is the
-- number of distinct items carried that an auction house could list; bound and
-- conjured items are left out, and a bag of nothing else draws no line. BOTH forms
-- carry the number and neither says "this" or "these": the count can be one item in a
-- bag of many, so a pointing word would point at nothing. The singular is drawn only
-- for a count of 1.
-- With NO source open the line stays silent and `/bbb status` explains it.
L["BAG_NONE_PRICED_ONE"] = "no price for %d item"
L["BAG_NONE_PRICED_MANY"] = "no prices for %d items"

-- Auction-house tab (AuctionTab.lua, Classic legacy AH only). AH_TAB_LABEL is the
-- tab caption itself and is sized to fit beside Blizzard's three, so keep any
-- translation short.
L["AH_TAB_LABEL"] = "BootyBayBroker"
L["AH_TAB_TITLE"] = "BootyBayBroker"
L["AH_TAB_SYNC"] = "Sync now"
-- The second button's caption on an install running without the desktop app, where
-- nothing syncs and the reload is what keeps the sweep (and its hint, AH_TAB_SAVE_HINT).
L["AH_TAB_SAVE"] = "Save now"
L["AH_TAB_SCAN"] = "Scan now"
-- No line here says where prices are viewed or where a scan goes (owner 2026-09-25:
-- a player learns that when they sign up, and the panel does not repeat it). The
-- panel's closing block is the diagnostic identity and the desktop version alone.

-- ── The panel body ──────────────────────────────────────────────────────────
-- THE ONE RULE THIS FILE FOLLOWS, and every section below is an instance of it:
--
--   A line ONE surface renders is a key in this table, resolved at call time by its
--   own call site. A line TWO surfaces render is a shared BBB: method — Core.lua's
--   ScanAgeText, CollectionStatusText, ScanSharePercent, ScanOutcomeText and their
--   siblings — and that method resolves its string through a key in this table too.
--
-- What must never happen is a sentence with two copies: the panel spelling it and
-- /bbb status spelling it again is how one state comes to be described two ways, and
-- deleting that is what the promotions are for. A METHOD is what prevents it. Being
-- untranslated never was — the method is the single source of truth whether its
-- string comes from a key or from a literal, so the keys the promoted formatters
-- read sit here beside the panel's own, in the section that names them.

-- The positive counterpart to Core:CollectionStatusText's five closed-axis
-- sentences, and the panel's verdict line. The panel wraps it in a colour escape
-- from the OUTSIDE, so these bytes stay pinnable verbatim.
L["AH_TAB_STATE_OK"] = "Collection is on for this realm"
-- The two column headings of the Status view: small labels over what the addon is
-- doing at this auction house (left) and what it holds for the player (right).
L["AH_TAB_HEAD_HOUSE"] = "This auction house"
L["AH_TAB_HEAD_ACCOUNT"] = "Your account"
-- The verdict at a neutral (goblin) auction house, in place of the green line: the lane
-- is open but this house is a market of its own that no export key holds, so nothing is
-- scanned here, and the band under it stays down. A fact, so the badge is muted.
L["AH_TAB_NEUTRAL"] = "Neutral auction house: its market is its own, so it is not scanned."
    .. " Scan at your faction's auction house."

-- SAVED, not merely last, and this is where that word is argued for — the two keys
-- that carry it (this one and CMD_STATUS_LAST_SCAN) and the two call sites that
-- render them all point here. GetLastScanAt reads a STORED export, so a sweep that
-- ran and banked nothing legitimately leaves this "never"; unqualified, that sat
-- directly above a line claiming a scan was running, and one of the two had to be
-- lying. Naming the stored quantity as stored makes both true at once and costs
-- neither of them a word. A translation must keep the qualifier for the same reason.
L["AH_TAB_LAST_SCAN"] = "Last saved scan: %s"

-- Two whole sentences rather than a "%s" the caller fills with "on"/"off": a
-- translator needs the whole clause, and this panel has room for it. "automatic
-- auction scanning" is the settled vocabulary for the background mode (it is what
-- /bbb autoscan and the help list both print) and does not change.
L["AH_TAB_AUTOSCAN_ON"] = "automatic auction scanning: on"
L["AH_TAB_AUTOSCAN_OFF"] = "automatic auction scanning: off"
-- The Status view's check box for the same switch, drawn only where the player has
-- /bbb autoscan (IsScanUploadSupported) and bound to that command's own arm; where it
-- is drawn, the two state sentences above stand down from the panel.
L["AH_TAB_AUTOSCAN_BOX"] = "Scan automatically when the auction house opens"
-- Appended to the box's words while the sweep is not allowed. The shared token with /bbb autoscan's own qualifier is "nothing is scanned"; a
-- translation may reword around it but severing that token makes the two surfaces
-- say different things about the identical state.
L["AH_TAB_AUTOSCAN_IDLE"] = " (nothing is scanned yet)"

-- ── The panel's OTHER switch (added 2026-08-16) ──────────────────────────────
-- The item tooltip's price line, on or off, in the same shape as the pair directly
-- above and for the same reason: `/bbb tooltip` is this addon's ONE player-facing
-- toggle, and until this line existed the only way to read it from inside the game
-- was to type it twice — i.e. to change the preference in order to observe it. That
-- is exactly the defect AH_TAB_AUTOSCAN_ON/OFF's own promotion closed for the other
-- switch. /bbb status carries it too, but only as a qualifier inside its OPEN-window
-- arm, so a player with the line hidden and no window open reads it nowhere.
--
-- The panel renders this only where a delivery can arrive (BBB:CanReceivePriceDelivery
-- — the kill switch AND a price pool for this game version and region), which is the
-- same gate the command and the help row use. A translation must keep it a STATE
-- rather than an instruction: the command pointer is the separate key below, exactly
-- as the autoscan pair splits from AH_TAB_AUTOSCAN_CMD.
--
-- "tooltip" and "price line" are both borrowed rather than coined: /bbb tooltip
-- prints "Tooltip price line on./off." and /bbb status says "the tooltip price line
-- is hidden".
-- A fourth spelling of one concept is the drift every promotion in this file exists
-- to stop, so a translation should reuse whatever words it gives those two.
L["AH_TAB_TOOLTIP_ON"] = "Tooltip prices: on"
L["AH_TAB_TOOLTIP_OFF"] = "Tooltip prices: off"
-- UNCONDITIONAL: the gate that renders the line at all IS `/bbb tooltip`'s own arm
-- condition, so a client showing this has the command. The line stays read-only (no
-- price toggle is added to any panel), so the command is how it changes.
L["AH_TAB_TOOLTIP_CMD"] = " (/bbb tooltip)"

-- The diagnostic identity, on the panel's last line and dimmed. UNLABELLED: "key"
-- is our word, not the player's, and a bare "US/Realm-Faction" reads as an address
-- rather than as a status row. /bbb status keeps its "key " prefix — that line is a
-- diagnostic a player pastes into a bug report. The versions ride here so the three
-- strings a bug report needs are one copyable line.
--
-- THREE conversions: the data key, the GAME version and the addon version, in that
-- order. The middle one is GameVersionToken — the same pool slug /bbb status carries
-- ("tbc", "mists", "retail", ...) and never the word "Classic", which cannot tell
-- the Classic flavors apart. Only the addon version takes the `v` prefix: the game
-- version is a slug rather than a number, and prefixing it would read as a second
-- release.
L["AH_TAB_IDENTITY"] = "%s · %s · v%s"

-- Button hover tooltips. First line is the caption above, second is the sentence
-- under it; keep the second one a sentence rather than a caption.
--
-- Sync names the SAVE first and the reload as the mechanism, because saving is
-- what the player wants and reloading is what it costs. It says nothing about
-- where saved data goes next (owner 2026-09-25). Scan promises no
-- retention: only a paged crawl banks what it had when the window closes, while a
-- getAll — the commoner path by far — is discarded whole, so "walking away stores
-- what it had" was false on the path Scan now most often takes.
L["AH_TAB_SYNC_TIP"] = "Saves your collected data by reloading your interface."
L["AH_TAB_SCAN_TIP"] = "Reads this auction house's listings from the top down. Leave the"
    .. " window open and let it work: closing the auction house cuts the scan short."

-- Live scan progress. AH_TAB_SCAN_LINE wraps the panel's whole line and the rest
-- are the segments it joins with " · ", in this order: percentage, page, listings.
-- Only the segments the scanner can actually answer are rendered, so a translation
-- must keep each one a standalone phrase. AH_TAB_SCAN_SHORT and AH_TAB_SCAN_BUSY
-- are the auction house header's one-glance version and share its narrow space —
-- keep them very short. Digit grouping ("1,204") is applied by AuctionTab.lua.
--
-- The header pair names the addon, because the indicator sits inside BLIZZARD's
-- window on every auction-house visit and is the only BootyBayBroker surface most
-- players ever meet: unattributed, a live counter there is indistinguishable from
-- any of the five other addons a Classic player runs. Lowercase "bbb"
-- deliberately — it is byte-identical to the slash command, so the label doubles
-- as where to type for more. The gold is Blizzard's own NORMAL_FONT_COLOR and
-- wraps the PERCENT ONLY; a translation may move it but must keep it around a
-- substring no test pins verbatim.
--
-- SEVENTY-ONE CHARACTERS, for every string that can end up on the panel's scan
-- line. That FontString gets no SetWidth, so it does not wrap: a longer line runs
-- off the 440-px left column instead of folding. The twin of the "keep them very
-- short" note the header pair carries above.
--
-- 440 is the panel's left column since the two-column re-layout (AuctionTab.lua's
-- COLUMN_WIDTH; the 460 this note used to cite was the single-column figure). The
-- CEILING is not derived from it, though, and a translator should not try to: the
-- number is the longest sentence this addon already ships — Core.lua's settled
-- "scan stopped early — 40,000 listings captured; it carries on next visit", at a
-- five-digit grouped count, which is the widest a real auction house produces
-- (SCAN_MAX_ROWS is 40,000). The pixel width is why a ceiling exists; the shipped
-- copy is what sets its value. CHARACTERS, not bytes: the em dash is three bytes
-- and one glyph, so `#` is the wrong ruler here. Both halves are pinned together
-- by every_outcome_sentence_fits_the_line_it_is_rendered_on, which measures rather
-- than trusts this comment.
--
-- The band's OTHER two rows — AH_TAB_IDLE_*, AH_TAB_SYNC_HINT, AH_TAB_SCAN_REWARD
-- and the shut-lane sentences the idle row borrows from STATUS_SCAN_* — are bounded
-- to the same column and WRAP inside it, so length there costs a folded line rather
-- than an overflow. The one that still binds: an idle sentence renders 18 px above
-- a visible hint, so the two that share the band with one (AH_TAB_IDLE_AUTO,
-- AH_TAB_IDLE_PRESS) must fit a single row. every_band_sentence_that_shares_the_row_fits_it
-- measures those two and nothing else.
L["AH_TAB_SCAN_LINE"] = "Scanning: %s"
L["AH_TAB_SCAN_PAGE"] = "page %d"
L["AH_TAB_SCAN_OF"] = "%s of %s listings"
L["AH_TAB_SCAN_OF_ONE"] = "%s of %s listing"
L["AH_TAB_SCAN_SEEN"] = "%s listings so far"
L["AH_TAB_SCAN_SEEN_ONE"] = "%s listing so far"
L["AH_TAB_SCAN_EMPTY"] = "no listings to read"
L["AH_TAB_SCAN_WAIT"] = "waiting for the auction house to answer"
-- The two states where the percentage is TRUE and USELESS, added 2026-08-18 with the
-- opening sprint. On a hundred-thousand-listing realm a visit spends its first
-- seconds at 0% — reading fast, then waiting for the whole-market download it asks
-- for — and "0% · 350 of 135,780 listings" is an accurate rendering of a scan the
-- player reads as broken. These say what has actually been read instead, which is
-- both true and the number their next reload banks. VISIT-LOCAL: a resumed crawl
-- carries an earlier visit's pages, and "this visit" is the claim being made.
L["AH_TAB_SCAN_VISIT"] = "%s listings this visit"
L["AH_TAB_SCAN_VISIT_ONE"] = "%s listing this visit"
-- WHY THERE IS NO "…of N on this realm" SEGMENT, though the bar's denominator changed
-- under it (2026-08-22). The share percentage is now measured against
-- min(SCAN_MAX_ROWS, listingsTotal) — the slice one sweep can actually take — while
-- AH_TAB_SCAN_OF above goes on naming the REALM's own total, which is the secondary
-- text that makes the ceiling legible. A third segment naming both was measured and
-- refused: the widest wrapper ("can't query the auction house — ", 32 glyphs) leaves
-- 39 for the body against the 71-glyph ceiling this block states, and
-- "100% · 40,000 of 40,000 listings" already spends 32 of them. The realm figure has a
-- home; a segment for it does not fit, and truncating it in front of a player is worse
-- than leaving the arithmetic to the two numbers already on the line.
-- The wait itself, and the shortest true thing this row can say. It shipped once as
-- "asking for the whole listing (a busy realm can take a minute or more)" and that
-- measured 100 glyphs against a row that TRUNCATES at 71 and does not wrap — so the
-- hedge in the parenthesis, which was the entire reason the sentence existed, was the
-- part the player never saw. A translation has ~39 glyphs before the widest wrapper
-- ("can't query the auction house — ", 32) pushes it over the ceiling
-- every_outcome_sentence_fits_the_line_it_is_rendered_on measures; that case iterates
-- bodies as well as wrappers now, so a longer one fails the build rather than
-- truncating in front of a player. "at once" is what carries the reason the counter
-- has stopped moving: one request for everything, rather than a page at a time.
L["AH_TAB_SCAN_DOWNLOAD"] = "asking for the whole listing at once"
L["AH_TAB_SCAN_SHORT"] = "bbb scan: |cffffd100%d%%|r"
-- The header's own version of the same two states: a COUNT where the percentage
-- would be a zero. Same figure the panel's line carries, so the two surfaces cannot
-- disagree about one sweep. The gold wraps the number, exactly as it wraps the
-- percentage above.
L["AH_TAB_SCAN_SHORT_COUNT"] = "bbb scan: |cffffd100%s|r"
-- Three dots rather than U+2026. WoW swaps the font FILE per client locale
-- (FRIZQT___CYR.TTF on ruRU, CJK faces on koKR/zhCN/zhTW) and a glyph present in
-- FRIZQT__.TTF is not guaranteed in all of them; a missing one renders as a box or a
-- blank. This is the single string of ours that sits inside Blizzard's own window in
-- front of every player, so it is the one place that risk is not worth taking.
L["AH_TAB_SCAN_BUSY"] = "bbb scanning..."
-- The step-aside pair, i.e. what the header says while another addon's search holds
-- the query slot. The panel's line and /bbb status have said this for a while; this
-- surface froze its percentage and said nothing, which made a starved scan
-- indistinguishable from a healthy one waiting on a slow server. "paused" names the
-- state without naming a culprit the API cannot identify.
L["AH_TAB_SCAN_SHORT_YIELD"] = "bbb scan: |cffffd100%d%%|r paused"
L["AH_TAB_SCAN_BUSY_YIELD"] = "bbb scan paused"

-- ── Shared sentences, promoted onto BBB (Core.lua) ──────────────────────────
--
-- The keys the promoted methods read, in the second half of the rule at the head of
-- this file. Each is resolved through BBB.LocaleLabel/BBB.FormatLabel (Constants.lua,
-- the first file in every TOC), so a method stays the one source of truth for its
-- state AND can be translated — the two were never in tension.
--
-- Every value here is BYTE-IDENTICAL to the English the addon already shipped for
-- the same state, and to the inline fallback its method carries. That is not a
-- convention: `test_locales.lua` fails the build on either drift, in both
-- directions, so an edit to one copy alone is a build failure rather than a silent
-- no-op.

-- The one state where this addon has no auction house to read. Four hand-written
-- copies before the promotion — Scanner.lua twice, /bbb status, the auction panel —
-- and they had already drifted on the trailing period. No period here: the two
-- surfaces that join it into a longer line do not want one, and Scanner's two chat
-- sentences add their own.
L["STATUS_NOT_SCANNABLE"] = "This realm's auction house is not scannable by this addon version"

-- The characters-tracked cell the auction panel and /bbb characters both render.
-- UNKNOWN, not zero, when the ledger cannot be read: "0" asserts that nothing has
-- been captured, which a failed read does not support.
L["STATUS_CHARACTERS_UNKNOWN"] = "characters tracked: unknown"
L["STATUS_CHARACTERS_TRACKED"] = "characters tracked: %d"
-- The current character's balance, appended. "—" is the placeholder for a cell
-- BBB:FormatMoney refuses; a translation may want a different dash.
L["STATUS_CHARACTERS_GOLD"] = " · this character: %s"
-- The unit letters of money written as TEXT, "12g 34s 56c" (Bridge.lua's FormatMoney,
-- issue #164): the balance above, and the `/bbb ledger` and `/bbb dashboard` lines.
-- The client's own GOLD_AMOUNT_SYMBOL, SILVER_AMOUNT_SYMBOL and COPPER_AMOUNT_SYMBOL
-- win wherever the client publishes them, so these are read only on a client that
-- does not. A translation should therefore carry the SAME letters that locale's
-- client uses (deDE "G"/"S"/"K", frFR "o"/"a"/"c", ruRU "з"/"с"/"м"), so the two
-- paths agree. One short mark each, no space: the number is written straight in
-- front of it.
L["MONEY_GOLD_SYMBOL"] = "g"
L["MONEY_SILVER_SYMBOL"] = "s"
L["MONEY_COPPER_SYMBOL"] = "c"
-- Appended when NEITHER character sync nor the weaker local-gold tier is open, so a
-- count sitting under a green general verdict says why it is not moving. The token
-- "character sync is off" is shared verbatim with what /bbb characters prints for
-- the same state; a translation may reword around it but severing it makes the two
-- surfaces say different things about one axis. Joined with " · ", as the balance
-- above is: the cell is a row of short facts, not a sentence with a dash in it.
L["STATUS_CHARACTERS_CLOSED"] = " · character sync is off in the desktop app"
-- The same cell where this version or region has NO character upload (plain Era,
-- a CN realm): the lane that runs there is local gold capture, so that is
-- the switch it names — the wording CMD_CHAR_LOCAL_SHUT_REGION uses for it.
L["STATUS_CHARACTERS_LOCAL_GOLD_OFF"] = " · local gold capture is off in the desktop app"

-- The scan lane's own closed axes (BBB:ScanStatusText). Rung 1 is
-- STATUS_NOT_SCANNABLE above and rung 4 is AH_TAB_AUTOSCAN_OFF below — the ladder
-- renders those two through the keys they already had rather than growing twins of
-- them, since a second key carrying the same value is the duplication the
-- promotions exist to delete.
--
-- No trailing periods, for the reason STATUS_NOT_SCANNABLE has none: /bbb status
-- joins these into a longer line and the panel renders them as a cell. The chat
-- refusals that want one add it at the call site. Both open on a capital: every
-- surface draws them at the head of a line (the /bbb status verdict that leads its
-- row, the panel's idle line, the dock's phase line, a chat refusal), never after
-- another clause.
L["STATUS_SCAN_UNSUPPORTED"] = "Auction scan sharing is not available for this game version or region"
-- The scan lane closed by the desktop app's own state: since helper 1.21.0 the market
-- lane has no switch, pause or delete (owner 2026-09-25). It is closed while the app is
-- signed out or not linked, AND while a signed-in app holds its one-time "Continue /
-- Sign out" screen (`routes.rs` `consent_gate_open`; `sync.rs`
-- `addon_collection_policy` writes the same explicit false for both, so the game cannot
-- tell them apart). "Sign in" is false for the second, so the sentence names what is
-- true of both: open the app and do what it asks. Never "enable it" or "market
-- sharing": there is no switch to name. The scan lane's refusals (Scanner.lua,
-- ReplicateScan.lua, Collectors.lua) and this status sentence are one sentence.
-- CollectionStatusText's own rung says something shorter about a WIDER question
-- (every collection axis).
L["STATUS_SCAN_SHARING_OFF"] = "Auction scans are not collected; open the BootyBayBroker desktop app and follow its prompts, then /reload"

-- The OTHER closed state, and the one the sentence above was answering wrongly. When
-- a third-party addon manager replaces AppData.lua with the packaged placeholder,
-- every consent predicate fails closed (the placeholder carries no policy at all) —
-- but the desktop app is still signed in and collecting, so "sign in to the app" is
-- advice the player cannot act on and will report as a bug. Nothing here is broken and nothing
-- is lost: the helper rewrites the policy on its next sync cycle, and the file only
-- reaches the game on a /reload, so the honest sentence names the wait.
--
-- NO TRAILING PERIOD, for the reason its neighbour above has none: /bbb status joins
-- these into a longer line and the panel renders them as a cell. The character twin
-- (CMD_CHAR_POLICY_UNWRITTEN) is the same sentence WITH one, matching the lane it
-- sits in.
L["STATUS_POLICY_UNWRITTEN"] = "The desktop app has not written its settings to this install yet (an addon manager may"
    .. " have replaced AppData.lua); /reload after the desktop app's next sync"

-- The listing count, singular at one and grouped past a thousand. TWO WHOLE
-- PHRASES rather than a noun a caller concatenates: a translation may need a
-- different word order, a different separator, or no space at all.
L["STATUS_LISTING_ONE"] = "%s listing"
L["STATUS_LISTING_MANY"] = "%s listings"

-- The unique-item count that rides beside the listings in the chat capture
-- sentence, pluralized by the same rule so one sentence cannot say "1 listings
-- across 1 items".
L["SCANMSG_ITEM_ONE"] = "%s item"
L["SCANMSG_ITEM_MANY"] = "%s items"

-- The one instruction every save-now surface gives. WoW flushes SavedVariables on
-- /reload, logout and quit and at no other moment, so this is the single fact
-- standing between a captured scan and a desktop app that can read it. A WHOLE
-- SENTENCE including its period: the surfaces that want it inside a longer line
-- join it with their own separator.
L["SCANMSG_SYNC_HINT"] = "/reload or log out to sync."

-- What the sweep just captured, in chat, while the auction house is still open.
-- The two arms are the completeness axis and nothing else — the panel's own
-- ScanOutcomeText renders the parked/resumable distinction, and both ask one shared
-- predicate so they cannot name different verdicts for one record.
--
-- The trailing "%s" is the sync tail above. It is a conversion rather than a
-- concatenation so a translation can put the instruction first.
L["SCANMSG_CAPTURE_COMPLETE"] = "Scan complete: %s across %s captured. %s"
L["SCANMSG_CAPTURE_STOPPED"] = "Scan stopped early: %s across %s captured. %s"

-- The relative-age ladder (BBB:ScanAgeText). Four surfaces render it — /bbb status,
-- /bbb characters, /bbb bmah and the auction panel — off one stamp, which is why the
-- ladder is a method rather than a file-local.
--
-- NEVER and UNKNOWN are different claims and a translation must keep them apart:
-- "never" says nothing was ever stored, while "unknown" says this surface was handed
-- a stamp it could not read — a corrupt cell, a missing server clock, or a value from
-- the future. The elapsed forms are the one age form every surface shares
-- (UI_AGE_AGO over the TIME_UNIT_* spans), and JUST_NOW is its rung under a minute.
L["STATUS_AGE_NEVER"] = "never"
L["STATUS_AGE_UNKNOWN"] = "unknown"
L["STATUS_AGE_JUST_NOW"] = "just now"

-- The one closed collection axis worth naming (BBB:CollectionStatusText), which the
-- panel renders as its verdict line and /bbb status as a segment. The rungs are
-- ALTERNATIVES rather than additions and their order is the substance: an unresolved
-- region makes every axis below it undiagnosable, and consent is checked before
-- capability because capability describes the upload lanes only.
--
-- The collection-off rung answers for every collection axis at once, where
-- STATUS_SCAN_SHARING_OFF above answers for the scan lane alone: two questions, two
-- sentences — not a drift. Both name the one step that exists (opening the app and
-- following its prompts, which the mandatory market lane needs); "collection is off"
-- is the counterpart of AH_TAB_STATE_OK's "collection is on for this realm".
L["STATUS_COLLECTION_TEST_CLIENT"] = "Test client: no capture"
L["STATUS_COLLECTION_NO_REGION"] = "Region unresolved: no capture"
L["STATUS_COLLECTION_SHARING_OFF"] = "Collection is off; open the BootyBayBroker desktop app and follow its prompts, then /reload"
-- The capability rung, worded as STATUS_SCAN_UNSUPPORTED is ("this game version or
-- region"): on plain Classic Era the two render one above the other on the auction
-- panel, and "this realm's region" read as false to a player on a US realm, since the
-- lane that uploads is Season of Discovery's on the same region.
L["STATUS_COLLECTION_REGION_UNSUPPORTED"] = "Uploads: not available for this game version or region"
-- A WoW Forever hardcore character: the version and the region both upload, and the
-- Hardcore ruleset is the axis with no market on the wire.
L["STATUS_COLLECTION_FOREVER_HARDCORE"] = "Uploads: WoW Forever hardcore realms have no market yet"
-- A WoW Forever client whose ruleset reading cannot be taken. The lanes close through
-- the same unresolved identity as STATUS_COLLECTION_NO_REGION, and this names the
-- other cause: the addon will not guess between the normal and the Hardcore market.
L["STATUS_COLLECTION_FOREVER_RULESET_UNREADABLE"] = "WoW Forever ruleset unreadable: no capture"

-- What the sweep that just ended did (BBB:ScanOutcomeText), as the panel's status
-- line and one of /bbb status's segments. A refused WRITE comes first whatever the
-- sweep managed to read, then nothing-read, then the three completeness rungs.
--
-- These are STATUSES sitting above a Sync now button, which is what separates them
-- from the SCANMSG_CAPTURE_* pair: those are chat lines on a surface with no buttons,
-- so they name the action the player still owes and these deliberately do not. No
-- trailing periods, for the same reason the status cells above carry none. The "%s"
-- is the shared listing phrase (STATUS_LISTING_ONE/MANY), never a bare number.
L["OUTCOME_KEPT_BETTER"] = "scan finished: a larger recent scan is already saved"
L["OUTCOME_NO_CLOCK"] = "scan finished: this client published no server time to stamp it"
L["OUTCOME_IDENTITY"] = "scan finished: this character's realm or faction is unresolved"
-- WoW Forever only: the ruleset the sweep was keyed under was not confirmed when it was
-- written, so nothing it read was saved.
L["OUTCOME_RULESET"] = "scan finished: this character's WoW Forever ruleset is unconfirmed"
L["OUTCOME_NO_ROWS"] = "scan stopped: no listings were read"
-- Its counted twin, for the state it was swallowing: the sweep DID walk the listing
-- and the export kept none of it (an unresolved item, a bid-only auction, a stack
-- whose per-unit buyout rounds to nothing). "No listings were read" is a claim about
-- the auction house and this one is a claim about the rows, which is the difference
-- between a player looking at their client and a player looking at their market.
--
-- "None usable" rather than "none of them usable" because the phrase before it is
-- SINGULAR at one listing, and "1 listing read, none of them usable" is a plural
-- pronoun over one row. One quiet realm with one bid-only auction is enough to
-- render it.
L["OUTCOME_NOTHING_USABLE"] = "scan stopped: %s read, none usable"
-- A sweep an error killed, which is NOT the line above it. Every scheduled turn runs
-- inside a protected call, so an error in one is invisible to the player and to any
-- error-catching addon; this record is the only account of it. "No listings were
-- read" is a claim about the auction house, and the auction house is the one thing
-- that failure says nothing about — so this names what happened to the SWEEP and
-- leaves the market out of it.
L["OUTCOME_SWEEP_FAILED"] = "scan failed: nothing was saved"
L["OUTCOME_COMPLETE"] = "scan complete: %s captured"
-- The pair for a visit that banked NOTHING of its own. A resumed crawl begins
-- holding the pages an earlier visit read, so the counted forms below said
-- "2 listings captured" about a visit that read none of them — a capture claim over
-- work done minutes or days earlier. "Nothing new captured" is the exact negation of
-- those forms, deliberately sharing their verb: it stays true both for a visit that
-- read no page at all and for one whose page held nothing the export keeps.
L["OUTCOME_NOTHING_NEW_RESUMABLE"] = "scan stopped early: nothing new captured; it carries on next visit"
L["OUTCOME_NOTHING_NEW"] = "scan stopped early: nothing new captured"
-- "It carries on next visit" is keyed on a cursor actually WRITTEN, never on the
-- finisher's request, so a translation must not promise a continuation in the plain
-- stopped form below.
L["OUTCOME_STOPPED_RESUMABLE"] = "scan stopped early: %s captured; it carries on next visit"
L["OUTCOME_STOPPED"] = "scan stopped early: %s captured"

-- ── The scanner's own chat lines (Scanner.lua) ──────────────────────────────
--
-- Every one of these is a WHOLE SENTENCE the player reads in chat, trailing period
-- included, because that is what a chat line is. The sentences two surfaces share
-- are NOT here — they are the promoted methods above and in Core.lua, and the scan
-- refusals that want a period add it at the call site, which is why
-- STATUS_NOT_SCANNABLE and its two neighbours carry none.
--
-- Scanner.lua is listed AFTER Locales\enUS.lua in every TOC, so a
-- module-load capture would resolve here rather than staying nil — but it would
-- still shadow a translation installed later, so these resolve at CALL time like
-- every other string in this addon.
--
-- Chat is wider than the auction panel's 71-character line, so the length note
-- above AH_TAB_SCAN_LINE does not apply to this block.

-- The two ends of a manual /bbb scan. Neither names the query mechanism: "full
-- scan" and "throttled scan" were half a mechanism name each, and "throttled" reads
-- to a player as a degraded run rather than as the ordinary path on a realm the
-- server does not sanction a getAll for. The paged line carries the one thing the
-- player has to do, since closing the auction house is what cuts a crawl short.
L["SCANMSG_START_FULL"] = "Reading the whole auction house…"
L["SCANMSG_START_PAGED"] = "Reading the auction house page by page. Leave the window open."
-- ONE-BASED for the player: the cursor is 0-based internally and a checkpoint always
-- carries at least one banked page, so "resuming at page 0" reads as a bug.
L["SCANMSG_RESUME_PAGE"] = "Resuming scan at page %d…"

-- The refusals a manual scan can hit. The throttle line is the only one that may
-- advise waiting — the client's own gate really does clear on its own — while a
-- QueryAuctionItems that RAISED is a failing call, which waiting does not fix.
--
-- SCANMSG_THROTTLE_BUSY is printed ONCE PER REFUSAL EPISODE (StartScan), not once per
-- attempt: a player who cannot start a scan types the command again, the sentence is
-- true every time, and three of them in a row is how a correct message stops being
-- read. The commonest cause of a repeat is gone anyway — a live sweep no longer dies
-- on a shut gate, so a second /bbb scan reaches SCANMSG_ALREADY_RUNNING instead.
L["SCANMSG_NEEDS_AUCTION_HOUSE"] = "Open the auction house first. A scan reads the auctioneer's listing."
-- The Booty Bay, Gadgetzan and Everlook houses are one cross-faction market each,
-- separate from both faction houses, and the export can only be keyed to the player's
-- faction market — so the scan lane stands down there (Scanner.lua's
-- readAuctionHouseKind) and names where it does run.
L["SCANMSG_NEUTRAL_HOUSE"] = "This is a neutral auction house, a market of its own that this addon does not scan. Use"
    .. " your faction's auction house."
L["SCANMSG_ALREADY_RUNNING"] = "A scan is already running. It will report when it finishes."
L["SCANMSG_THROTTLE_BUSY"] = "Can't query the auction house right now. Wait a few seconds."
L["SCANMSG_QUERY_REFUSED"] = "The game refused the auction-house query. Try /reload."

-- What a sweep that captured nothing has to say. The EMPTY line and the
-- NEVER-ANSWERED line are deliberately different sentences: a player at a busy
-- auction house told it is empty reasonably concludes the addon is broken, and only
-- one of the two states is worth retrying.
L["SCANMSG_EMPTY"] = "Scan finished: no listings captured (auction house empty or not ready)."
L["SCANMSG_NO_ANSWER"] = "Scan finished: the auction house never answered; /bbb scan to retry."
-- A THIRD state, and it is not either of those two. The Forever lane
-- (ReplicateScan.lua) asks the server for the whole market in one message and then
-- has nothing to do but wait: a server that sends no listing, no drop and — on a
-- parked visit — no ready edge leaves the lane waiting on an answer that is not
-- coming, which is what `ANSWER_DEADLINE_SECONDS` now bounds. SCANMSG_NO_ANSWER
-- above cannot carry it: that one says the sweep FINISHED, which is the legacy
-- crawl's verdict after reading pages, and this scan was cancelled without reading
-- one. The wait is NAMED in the sentence because two minutes of nothing is the
-- player's own experience of it, and the retry is put a few minutes out rather than
-- offered immediately because the whole-market allowance really does need the time.
L["SCANMSG_ANSWER_TIMEOUT"] = "The auction house sent no listing within two minutes, so the scan was cancelled. Try again"
    .. " in a few minutes."
-- The Forever lane's refusal of a /bbb scan inside the account's whole-market
-- allowance window (ReplicateScan.lua's allowanceWait): a request there is ignored by
-- the server rather than refused, so the lane does not send one and says when it can.
L["SCANMSG_REPLICATE_WAIT"] = "The auction house allows one whole-market scan every 15 minutes. The next is available in"
    .. " %d min."
-- Neither of those, because the scan has NOT finished: the whole-market download came
-- back with nothing and the crawl is taking the listing from here. It is the same
-- promise SCANMSG_START_PAGED makes, said at the point the sweep changes lane, so a
-- player who was watching a download is told what is reading their auction house now.
L["SCANMSG_GETALL_FALLBACK"] = "The full download read nothing; reading the auction house page by page instead."

-- A capture that was read and then refused. The listing count is the shared
-- ListingPhrase above, so these carry the phrase rather than a number.
L["SCANMSG_KEPT_BETTER"] = "Scan finished: %s captured, keeping the larger recent scan already saved."
L["SCANMSG_NO_CLOCK"] = "Scan finished: %s captured, but the game published no server time to stamp them with."
L["SCANMSG_UNRESOLVED_IDENTITY"] = "Scan finished: %s captured, but this character's realm or faction could not be resolved for upload."
L["SCANMSG_RULESET"] = "Scan finished: %s captured, but this character's WoW Forever ruleset could not be confirmed, so nothing was saved."

-- The two ways a sweep dies mid-flight, and the one way a turn does. All three are
-- manual-only: they are diagnostics, and the automatic path would repeat them.
--
-- ONE JOIN EACH. All three used to stack an em dash AND a semicolon in a single
-- short sentence — "auction list changed — no data was saved; /bbb scan to retry." —
-- which is two heavy breaks around a five-word clause, and reading three of them in
-- a row is what made the scanner sound like one voice with one punctuation habit.
-- The cause now joins with a comma and the instruction stands as its own sentence,
-- which is also where a translation would naturally put it.
L["SCANMSG_LIST_CHANGED"] = "Auction list changed, so nothing was saved. /bbb scan to retry."
L["SCANMSG_LIST_CHANGED_LATE"] = "Auction list changed while finalizing, so nothing was saved. /bbb scan to retry."
L["SCANMSG_SCAN_FAILED"] = "Scan failed, so nothing was saved. /bbb scan to retry."

-- The step-aside. AH_TAB_SCAN_YIELD replaces AH_TAB_SCAN_LINE's wrapper while the
-- crawl is inside a yield window, over the identical segments — so the numbers do
-- not change, only the sentence around them.
--
-- A TRANSLATION MUST NOT NAME A CULPRIT. "Another search is running" is the
-- strongest claim this addon may make about a yield, and the reason is mechanical:
-- Scanner.lua's OnForeignAuctionQuery states it in full.
L["AH_TAB_SCAN_YIELD"] = "Another search is running: %s"
-- The empty-segment fallback for a step-aside, i.e. the first seconds of one, before
-- any page has landed. It says the one thing the player needs: nothing is required of
-- them. True because SCAN_MAX_YIELD_DEFERRAL bounds one episode and the wake-up is
-- armed at the deadline actually set, so the crawl does get its turn back.
L["AH_TAB_SCAN_YIELD_WAIT"] = "the scan carries on by itself"

-- The other two wrappers, chosen by the same read model and under the same rule: the
-- SEGMENTS never change, only the sentence around them.
--
-- THROTTLE is the client's own query gate, which a crawl now WAITS in rather than
-- dying to (Scanner.lua's SCAN_GATE_PATIENCE_SECONDS): without this clause the panel
-- held a frozen "33% · 2 of 6 listings" indistinguishable from a working sweep. It
-- deliberately echoes SCANMSG_THROTTLE_BUSY's opening rather than inventing a second
-- way to say one state, and it names no mechanism: "throttled" reads to a player as a
-- degraded run, which is the argument the manual-scan block above makes at length.
--
-- HELD BACK FOR TWO SECONDS. The gate shuts after EVERY query and reopens a fraction
-- of a second later, so a surface that rendered the state directly said this during a
-- sweep that was working perfectly — which is how the most accurate sentence in the
-- addon became the one a player learns to ignore. AuctionTab's GATE_NOTICE_SECONDS
-- holds it until the refusal has lasted, and the scanner goes on publishing the state
-- every second either way. A translation inherits the threshold; it is not in the copy.
--
-- CONTINUE is where the counts CAME FROM. A resumed crawl begins holding the pages an
-- earlier visit banked, so "scanning — 42% · 1,218 of 2,900 listings" implied all
-- 1,218 had been read in the last few seconds.
L["AH_TAB_SCAN_THROTTLE"] = "Can't query the auction house: %s"
L["AH_TAB_SCAN_CONTINUE"] = "Continuing an earlier scan: %s"
-- Two more empty-segment fallbacks, both replacing a sentence that was false in the
-- state they name. READING is the getAll readiness probe: the download has landed and
-- is being resolved row by row, while "waiting for the auction house to answer" said
-- the opposite for as long as it took. RESTARTED is a listing the sweep began again,
-- which zeroes the counts and the total together and left the collapse unexplained.
L["AH_TAB_SCAN_READING"] = "reading what the auction house sent"
L["AH_TAB_SCAN_RESTARTED"] = "starting the listing again"

-- ── The 0.10.0 auction-tab overhaul (AuctionTab.lua) ────────────────────────
-- Everything below is the panel's and the indicator's own vocabulary, added by the
-- in-game UI overhaul. ONE surface renders each of them, which is why they are the
-- panel's own keys rather than promoted methods — the first half of the rule at the
-- head of this file. Every sentence the panel shares with /bbb status goes through
-- Core's formatters instead, which read their own keys further up.

-- The tab button's own hover line. The entry point to the whole surface was the one
-- control here that said nothing, and the caption is four syllables of brand.
L["AH_TAB_TAB_TIP"] = "This addon's collection status and auction scan controls"

-- The two buttons' STATE lines — a third tooltip line, rendered only when there is
-- one. Everything else a button tooltip says is a constant; these two are why the
-- body is resolved from a provider on every hover instead of captured at build time.
--
-- WITH a full stop, unlike the panel's cells: they are whole sentences under a
-- sentence, not cells in a column. The scan lane's other refusals come from Core's
-- shared ladder (BBB:ScanStatusText) and carry none, by the same rule.
L["AH_TAB_SCAN_TIP_BUSY"] = "A scan is already running."
L["AH_TAB_SYNC_TIP_RUNNING"] = "A scan is running. Reloading now ends it."
-- The sync button's REFUSAL, and the one state that greys it. RequestSync declines a
-- reload in combat (Core.lua's first rung) and prints the refusal to CHAT, which on
-- this screen is behind the auction house window — so the button did nothing a player
-- could see, which is the dead affordance Scan now is greyed to avoid.
--
-- Byte-identical to CMD_SYNC_COMBAT's words on purpose, and a SEPARATE key on
-- purpose: that one is a whole chat line the player reads after pressing, this one
-- explains a button they have not pressed, and a translator may need them apart. What
-- they must not do is describe the same refusal in two ways.
L["AH_TAB_SYNC_TIP_COMBAT"] = "Not while you're in combat. Try again after the fight."

-- The progress band with nothing running. The band is RESERVED space the body never
-- uses, so it used to be hidden on the one visit a player is most likely to open the
-- tab on — their first of the session, before any scan has settled. Two rungs here;
-- the third is Core's shared ScanStatusText, rendered as-is when the lane is shut.
L["AH_TAB_IDLE_AUTO"] = "No scan yet this visit. The automatic scan starts on its own."
L["AH_TAB_IDLE_PRESS"] = "Press Scan now to read this auction house."

-- The dim line under the band, in the row the progress bar uses while a sweep runs.
-- Two states that can never both hold, so they share the row:
--
-- The SAVE pointer, when a sweep has just settled. A panel-owned line and not a
-- change to Core's outcome sentence, which is deliberately a status rather than an
-- instruction (Core.lua argues that at length, and the two surfaces would drift).
-- It names the press and not where the saved scan goes next (owner 2026-09-25).
L["AH_TAB_SYNC_HINT"] = "Press Sync now to write it to disk."
L["AH_TAB_SAVE_HINT"] = "Press Save now to write it to disk."
-- And what a scan EARNS, when none has run. A completed Classic scan earns the
-- device a bounded in-game tooltip window on the realm it read, and this is the only
-- in-game surface with a Scan now button on it. FORWARD-LOOKING AND STATIC by
-- design: it names no realm, no deadline and no price, reads no window and calls no
-- price accessor, so it is gated on the kill switch alone
-- (BBB.IN_GAME_PRICE_DELIVERY_ENABLED) and the panel's price sever is untouched. A
-- live countdown here would require consulting price state, which this panel may
-- never do — that clock lives on /bbb status and in the item tooltip.
L["AH_TAB_SCAN_REWARD"] = "A completed scan opens item-tooltip prices on this realm for a"
    .. " few hours."

-- ── The right column: what the addon holds for you ──────────────────────────
-- COUNTERS, never values. The owned-auction ledger carries the player's own buyout
-- and bid prices and neither renders anywhere on this panel; "%d stored" is a count
-- of rows this install is holding, which is what the sentence has to keep saying.
--
-- The cell's normal form wraps Collectors' promoted completeness ladder
-- (BBB:AuctionCompletenessText — the one shared copy of the rungs, rendered
-- verbatim by /bbb characters and the desktop's holdings::auction_completeness).
-- The %s is that ladder's own sentence; every rung of it is a count.
L["AH_TAB_AUCTIONS_HELD"] = "Your auctions: %s"
-- The count-only fallback, for a client whose collectors file never defined the
-- ladder (feature-detected at the call site).
L["AH_TAB_AUCTIONS"] = "Your auctions: %d stored"
-- Markets, not snapshots: the table is keyed by realm, so the count is how many
-- realms' Black Markets this install has seen — one row each, replaced per visit.
--
-- CAPITALIZED, and it is not a style preference: "Black Market" is the auction
-- house's name in Blizzard's own UI, and every other sentence this addon writes
-- about it — the /bbb bmah refusals, the capture confirmation, the help row — spells
-- it that way. The panel's other lines are lowercase because they are sentences;
-- this one carries a proper noun.
--
-- A PAIR, singular at one, which is the rule every count in this addon follows and
-- which /bbb status has always rendered off this same table (CMD_STATUS_BMAH_ONE /
-- _MANY below). The panel shipped the plural alone, so one realm's snapshot — the
-- state a player is in after their first Black Market visit — read "1 markets" on
-- the tab while chat said "1 market".
L["AH_TAB_BMAH_ONE"] = "Black Market: %d market"
L["AH_TAB_BMAH"] = "Black Market: %d markets"

-- The ship-default state's missing half. A fresh install renders "collection is off —
-- open the BootyBayBroker desktop app and follow its prompts, then /reload", which
-- names a prerequisite an addon-first installer (CurseForge, GitHub Releases) does not have.
-- This is where to GET that app, the one functional pointer at the site the panel
-- keeps, and only in the state where nothing is shared yet.
L["AH_TAB_APP_SOURCE"] = "The desktop app is at bootybaybroker.com"
-- The desktop helper's own version, dimmed beside the diagnostic identity: the
-- panel's hardest question is whether the app is talking to this install at all, and
-- APP_INFO has carried the answer into memory since the bridge existed. The VERSION
-- only — `lastSync` is price freshness desktop-side and a policy-only write carries
-- the previous value forward, so an age rendered from it would lie during exactly
-- the consent change a player is trying to diagnose.
L["AH_TAB_APP_VERSION"] = "desktop app v%s"
-- ── The slash surface (Core.lua's OnSlashCommand) ───────────────────────────
--
-- Core.lua read no locale key at all, and nothing about the rule at the head of this
-- file ever said it should not: the help rows, the command list, the confirmations
-- and the status segments are rendered by exactly ONE surface, which puts them
-- squarely in the first half of it. They had simply never been offered to a
-- translator, so a translated build would have shipped a localized panel beside an
-- entirely English /bbb.
--
-- EVERY read is at CALL time, and that is not a style note here: every TOC loads
-- Core.lua second and this file well after it, behind the whole UI block,
-- so a label captured during Core's module load is nil forever rather than merely
-- untranslated. The ORDER is the invariant and the numbers are not: test_toc.lua's
-- every_toc_loads_core_before_the_default_locale pins the half that matters, which
-- is what this paragraph used to assert with one figure that was wrong for two
-- flavors.
-- BBB.LocaleLabel/BBB.FormatLabel (Constants.lua, position 1) are the call-time
-- resolvers, and mock_wow loads files in shipped TOC order precisely so a load-time
-- capture fails a test.
--
-- The `%` conversions are the caller's arguments in the order the English uses
-- them; a translation may reorder the WORDS but not the arguments.

-- The identity line: addon version, GAME VERSION and data key. The middle field is
-- GetGameVersion's slug ("tbc", "mists", "wrath", "retail", ...) and not the word
-- "Classic", which collapsed five flavors into one token — a pasted bug report from
-- a Cata client read exactly like a TBC one, and after a progression client rolls
-- over to a flavor with no upload lane this is the only line that names what
-- changed.
L["CMD_STATUS_IDENTITY"] = "v%s · %s · realm %s"
-- That middle field, on the one client the version map cannot place. Interface
-- majors 6-9 have no row — Classic progression is walking toward them — and the slug
-- deliberately stays classic-era there rather than guessing an expansion nobody has
-- seen. So the reading has to ride WITH it: an unmapped client and a genuine Era
-- client are otherwise the same sentence, and Era is a real flavor with real players,
-- so the wrong one reads as ordinary rather than broken.
--
-- Shared by `/bbb status` and the auction panel's identity line through
-- BBB:GameVersionToken, which is why it is not spelled inside either surface's own
-- template. "interface" is the client's own word for this number
-- (`/dump select(4, GetBuildInfo())`).
--
-- `/bbb probe` deliberately does NOT read this key. Its output is transcribed into an
-- evidence file and diffed across runs, so every field it prints has to mean the same
-- thing in every locale — it therefore asks GameVersionToken for the untranslated
-- composition (`plain`), which is the same wording this value carries in English.
L["GAME_VERSION_UNMAPPED"] = "%s (interface %s)"
-- The one slug that is rendered as a NAME. Five of the six pool slugs are already the
-- thing they name — a player reading `tbc` or `mists` on the identity line knows which
-- client they are on — and `forever` is an adverb, so the line reads as a corrupted
-- field rather than as a game version. Blizzard's own product name is "WoW Forever".
--
-- A translator may localize the product name where their market uses one and should
-- otherwise leave it: this is a title, not a sentence. `/bbb probe` deliberately does
-- NOT read this key — it asks BBB:GameVersionToken for the untranslated composition,
-- because the wire slug (`Scan.gameVersion`, `game_versions.slug`, the pool name) has
-- to mean one thing in every locale and in every pasted evidence file.
L["GAME_VERSION_FOREVER"] = "WoW Forever"
-- SAVED, not merely last: the same distinction, and the same words, the panel's own
-- AH_TAB_LAST_SCAN carries.
L["CMD_STATUS_LAST_SCAN"] = "last saved scan: %s"
-- The load-failure honesty (Core.lua's SAVED_VARIABLES_TOO_LARGE handler). Shown in
-- place of the stored-scan age when the client discarded the DB on load, so a player
-- who has scanned is not told "never". It states the cause and the remedy in one line;
-- a translation keeps both and blames neither the scan nor the player.
L["CMD_STATUS_SCAN_TOO_LARGE"] = "last saved scan was too large to reload — scan again"
-- A sweep in flight. The share is omitted rather than faked when no honest
-- percentage exists (BBB:ScanSharePercent decides that, for every surface at once).
L["CMD_STATUS_SCANNING"] = "scanning now"
L["CMD_STATUS_SCANNING_SHARE"] = "scanning now — %d%%"
-- The step-aside, and the same rule AH_TAB_SCAN_YIELD carries above: a translation
-- must not name a culprit.
L["CMD_STATUS_YIELDED"] = "another search is running"
-- The SESSION tally behind that sentence, and the only surface any of it reaches.
-- Same no-culprit rule, one step stronger: this line reports how the scanner READ
-- each foreign query, not who made it, and a translation must keep that distinction
-- — "read as" is doing work. The split is the diagnostic: a query stream the
-- classifier cannot attribute is read as a person, spends the visit's interruption
-- budget and ends the sweep, and until this line existed that happened with no
-- trace on any surface. Dropped entirely when both counts are zero.
L["CMD_STATUS_YIELD_STATS"] = "other searches seen: %d read as a person, %d as an addon"
-- WHAT THE LAST AUCTION-HOUSE VISIT DID, in one line: how long the player stood
-- there, how much the crawl got through in that time, and what became of the
-- whole-market download it asked for. Every other scan sentence on /bbb status is
-- about NOW; this one is the diagnostic a player can read back to us hours later, and
-- the reason it exists is that the 2026-08-18 field failure needed a live client to
-- establish the last of those three facts because nothing recorded it.
--
-- Assembled from segments joined with " · " (Core.lua), so each has to be a
-- standalone phrase, and a figure that cannot be read costs its own segment and
-- nothing else.
L["CMD_STATUS_VISIT_SECONDS"] = "last visit: %d s"
-- A visit the client never told us had ENDED, which is what a /reload at the
-- auctioneer leaves behind — the owner's own field flow. Measuring such a record
-- against "now" would grow the number for as long as the character stayed logged in,
-- so the line says the visit is open and reports the counts without a duration. Ends
-- with a colon because the segments after it are what it introduces.
L["CMD_STATUS_VISIT_OPEN"] = "this visit so far:"
L["CMD_STATUS_VISIT_PAGE"] = "%d page"
L["CMD_STATUS_VISIT_PAGES"] = "%d pages"
-- The download's fate, out of the scanner's own closed vocabulary. "not answered"
-- deliberately covers two of them: a download that never came back and one whose
-- frame never stopped being the page we already had are the same fact to a player,
-- and the two are told apart in the record itself for whoever is diagnosing.
L["CMD_STATUS_VISIT_DOWNLOAD"] = "download: %s"
L["CMD_STATUS_DOWNLOAD_WAITING"] = "waiting"
L["CMD_STATUS_DOWNLOAD_LANDED"] = "landed"
L["CMD_STATUS_DOWNLOAD_NO_ANSWER"] = "not answered"
L["CMD_STATUS_DOWNLOAD_UNCHANGED"] = "not answered"
L["CMD_STATUS_DOWNLOAD_LATE"] = "arrived too late"
-- A search that was not ours claimed the listing frame while we were waiting. Not a
-- fault of the realm or the server, so it does not borrow "not answered".
L["CMD_STATUS_DOWNLOAD_INTERRUPTED"] = "interrupted"
L["CMD_STATUS_DOWNLOAD_NOT_OFFERED"] = "not offered"
L["CMD_STATUS_DOWNLOAD_OFF"] = "off"
-- The same line for WoW Forever's replicate lane, whose visit is one request and one
-- answer with no pages and no close stamp: the lane's own verdict, then what it
-- banked of the market the client advertised. The verdicts fold the lane's closed
-- stop reasons into what a player can act on; the record keeps the exact reason.
L["CMD_STATUS_REPLICATE_LAST"] = "last scan: %s"
-- A stop reason this version does not know keeps the lead and loses the word.
L["CMD_STATUS_REPLICATE_LAST_UNNAMED"] = "last scan"
L["CMD_STATUS_REPLICATE_RUNNING"] = "in progress"
L["CMD_STATUS_REPLICATE_COMPLETE"] = "complete"
L["CMD_STATUS_REPLICATE_INCOMPLETE"] = "incomplete"
L["CMD_STATUS_REPLICATE_NO_ANSWER"] = "not answered"
L["CMD_STATUS_REPLICATE_NOT_SENT"] = "not sent"
L["CMD_STATUS_REPLICATE_NOT_SAVED"] = "not saved"
L["CMD_STATUS_REPLICATE_ROWS_OF"] = "%s of %s listings"

-- The in-game price window. REALM, DEADLINE AND REASON, and nothing else: no price,
-- no market value and specifically no count of priced items — the ceiling the
-- desktop's own entitlement cue is held to, and the reason the empty-delivery
-- qualifier says "nothing delivered" rather than a number.
--
-- The no-lane sentence names the game versions that ARE served, not this client's,
-- so it cannot read as a promise about the realm the player is standing on.
--
-- WHO ACTUALLY READS IT is wider than the flavor list suggests, and the qualifier
-- carries the difference. Plain Era and Hardcore reach it because their
-- VERSION has no pool at all. But so does anyone whose REGION does not resolve into
-- one: a Retail client on a PTR or beta realm, a Retail client in CN, TBC or MoP
-- Classic in KR or TW, and any client whose GetCurrentRegion is missing, throws, or
-- answers an id outside the map. Those players are standing on a listed flavor and
-- receiving nothing, which is exactly why the sentence says "supported ... realms"
-- rather than naming the flavors flat: the versions are served, their particular
-- realm is not. `/bbb status` names their closed axis separately on its own verdict
-- line ("test client — no capture", "region unresolved — no capture"); `/bbb tooltip`
-- prints this sentence alone, which is what the hedge is for.
--
-- IT NO LONGER SAYS "earned by scanning", and the mechanism is the reason: a Classic
-- window is earned by a scan, while Retail is delivered hourly without one, so a
-- sentence built on scanning described only half of a lane it was meant to explain —
-- and it named Retail among the clients that had none, which is the flavor with the
-- largest served pool. "Delivered on" covers both routes and promises neither.
L["CMD_STATUS_PRICES_NO_LANE"] = "in-game prices: delivered on supported Retail, TBC,"
    .. " MoP Classic, SoD and WoW Forever realms"
-- The same segment on a WoW Forever hardcore character, who is standing on a WoW
-- Forever realm the sentence above would list as served.
L["CMD_STATUS_PRICES_FOREVER_HARDCORE"] = "in-game prices: WoW Forever hardcore realms have no price pool yet"
-- And on a WoW Forever client that cannot read its own ruleset, which closes the price
-- lane with the upload lanes rather than price one market with the other's figures.
L["CMD_STATUS_PRICES_FOREVER_RULESET_UNREADABLE"] = "in-game prices: this WoW Forever ruleset could not be read"
-- THREE FORMS OF "no window is open", and what separates them is which action, if
-- any, this client can be sent to. The lane reaching any of them is served by game
-- version and region — the POOL half of what CanReceivePriceDelivery answers, the
-- kill switch being the other half and already answered by the branch these sit in.
--
-- A scan ALSO needs a client that ships one at all (Retail does not), an auction
-- house this addon version can read, and market sharing switched on. Where the
-- scanner is simply absent the window is DELIVERED rather than earned, so the second
-- form names the app instead. Where a scanner exists and one of the other two axes
-- is shut, the addon declines the very scan the first sentence recommends and the
-- app is holding nothing back either — so the third form keeps the fact and drops
-- every instruction, leaving the closed axis to the report's own verdict line, which
-- has already said it.
--
-- The /reload clause belongs to the DELIVERED form alone and it is not decoration:
-- prices arrive in AppData.lua, which WoW sources at addon load and never again, so
-- a delivery made mid-session reaches the tooltip only after an interface reload. A
-- translation may reorder the clause but must not drop it — it is the step nothing
-- else in this file states for the INBOUND direction. The SCAN form needs none: the
-- player's own banked sweep prices the realm the moment it finishes (Scanner.lua's
-- scan-fresh source), and on WoW Forever there is no window to earn at all, so it
-- names neither a window nor a reload.
L["CMD_STATUS_PRICES_NONE"] = "in-game prices: none right now — a scan here prices this"
    .. " realm at once"
L["CMD_STATUS_PRICES_NONE_DELIVERED"] = "in-game prices: none right now — the desktop"
    .. " app delivers them; /reload picks them up"
L["CMD_STATUS_PRICES_NONE_SHUT"] = "in-game prices: none right now"
-- The realm key and the time left. The region is on the identity line above. On
-- Classic the key carries the faction, because a window is per realm AND faction
-- there; Retail's auction house is not faction-split, so its key is the bare realm.
L["CMD_STATUS_PRICES_OPEN"] = "in-game prices: %s for another %s"
-- Forever prices have no artificial retraction deadline. These forms deliberately
-- state the open source without borrowing the finite-window countdown vocabulary.
L["CMD_STATUS_PRICES_CONTINUOUS"] = "in-game prices: live for %s"
L["CMD_STATUS_PRICES_SCAN_CONTINUOUS"] = "in-game prices: %s from your own scan"
-- The same report when nothing was DELIVERED but the player's own auction-house
-- sweep is still pricing this realm (owner directive 2026-09-01). Same two
-- substitutions in the same order — the realm key, then the time left — so the two
-- sentences read as one report about one realm.
--
-- "from your own scan" is the whole reason this is a separate key rather than the one
-- above with a different deadline. A player reading a figure needs to know it is
-- their own reading and not the market feed's: the two can differ, the local one
-- covers only what that sweep walked, and the report is the surface that says so.
-- Never a next step here — the source is already open and there is nothing to do.
L["CMD_STATUS_PRICES_SCAN"] = "in-game prices: %s from your own scan for another %s"
-- The four "so why am I seeing nothing?" qualifiers, appended one at a time.
-- UNREADABLE sits beside HIDDEN because it stands in the same place: the tooltip
-- draws nothing when the saved preference is a scalar just as it draws nothing when
-- the switch is off, and only one of the two was named. Its subject is
-- CMD_CLOSED_SCANNER_UNREADABLE's below, so one corruption reads the same whichever
-- preference it landed in — but it stops at the CAUSE, with no "so the line is not
-- drawn" clause, because these ride a row held to 150 characters and the effect is
-- the question the whole ladder is answering.
--
-- EMPTY IS THE ONE THAT NAMES AN ACTION, and it did not use to. All three no-window
-- arms above end in a next step; this arm — the window is OPEN and the delivery is
-- empty — ended in a report and left the player nowhere to go, on the one state
-- where a /reload is exactly the answer: a delivery lands in AppData.lua, WoW
-- sources that file at addon load and at no other moment, so a chunk written while
-- the player is logged in is already on disk and unread. The tail is byte-identical
-- to CMD_STATUS_PRICES_NONE_DELIVERED's because it is the same instruction about the
-- same file, and a translation may reorder it but must not drop it.
--
-- TWO WORDS PAID FOR THE CLAUSE, and neither was carrying anything. The realm is
-- NAMED three words earlier in the sentence this is appended to
-- (CMD_STATUS_PRICES_OPEN's first "%s"), and a delivery is the only thing an open
-- window can hold — so "for this realm" and "delivered" were both restating the
-- subject. Dropping both says what to do AND comes in shorter than the bare report
-- it replaces; a translation is under the same obligation to end in the step.
--
-- REVOKED describes a CLASSIC provenance and Core.lua appends it only there: a window
-- earned by a scan uploaded while the desktop app was signed in, outliving a sign-out
-- (the market lane has no other off state since helper 1.21.0). On Retail — which is
-- delivered its window rather than earning one, and ships no scanner to earn it
-- with — the lane is routinely closed and the sentence would credit every delivered
-- window to a scan that never happened. The other three qualifiers are lane-neutral
-- and apply everywhere.
L["CMD_STATUS_PRICES_EMPTY"] = " — nothing yet; /reload when it lands"
L["CMD_STATUS_PRICES_UNREADABLE"] = " — this installation's tooltip preference is unreadable"
L["CMD_STATUS_PRICES_HIDDEN"] = " — the tooltip price line is hidden — /bbb tooltip"
L["CMD_STATUS_PRICES_REVOKED"] = " — from a scan you ran while signed in"
-- The same two rungs for the BAG line (owner decision 2026-09-23, issue #360 item 1):
-- the qualifier names whichever display is dark, the tooltip price line, the bag
-- value line or both, as ONE clause, in the words the two toggles confirm with. Each
-- state is its own whole sentence rather than parts Core.lua joins, so a translator
-- can order the clause as the language needs. An unreadable
-- preference never carries a command, because `/bbb tooltip` and `/bbb bags` refuse on
-- it; a hidden line carries the one that turns it back on. The two MIXED forms (one
-- preference unreadable, the other line hidden) name the unreadable one first, in the
-- ladder's falling order, and drop the "this installation's" subject to fit the row.
--
-- THE ROW'S WIDTH IS THE CONSTRAINT: the price segment has a `/bbb status` row of its
-- own, held to 150 characters with every one of these on it. A translation that runs
-- longer wraps the player's chat, so keep them as short as the language allows.
L["CMD_STATUS_PRICES_BAGS_UNREADABLE"] = " — this installation's bag preference is unreadable"
L["CMD_STATUS_PRICES_BAGS_HIDDEN"] = " — the bag value line is hidden — /bbb bags"
L["CMD_STATUS_PRICES_BOTH_UNREADABLE"] =
    " — this installation's tooltip and bag preferences are unreadable"
L["CMD_STATUS_PRICES_BOTH_HIDDEN"] =
    " — the tooltip price and bag value lines are hidden — /bbb tooltip, /bbb bags"
L["CMD_STATUS_PRICES_UNREADABLE_BAGS_HIDDEN"] =
    " — tooltip preference unreadable, bag value line hidden — /bbb bags"
L["CMD_STATUS_PRICES_HIDDEN_BAGS_UNREADABLE"] =
    " — bag preference unreadable, tooltip price line hidden — /bbb tooltip"

-- The capture ledger: counters and ages, never a listing, a price or a market value.
-- The characters COUNT itself is rendered through STATUS_CHARACTERS_TRACKED /
-- STATUS_CHARACTERS_UNKNOWN above — the promoted cell's own keys — so the two
-- surfaces cannot spell one number two ways.
--
-- The age is owed because two collectors deliberately keep a STALE value rather than
-- trust a suspicious read (an unvouched zero gold balance; an empty bag sweep), which
-- makes "how old is this?" a correctness question rather than a nicety.
L["CMD_STATUS_LAST_CAPTURE"] = "last capture: %s"
-- Singular at one, the rule every count in this addon follows. Capitalized for the
-- reason AH_TAB_BMAH is: it is the auction house's name, not a description of it.
L["CMD_STATUS_BMAH_ONE"] = "Black Market: %d market"
L["CMD_STATUS_BMAH_MANY"] = "Black Market: %d markets"

-- ── The desktop app's settings, when the addon refused them (issue #385) ─────
--
-- Its own /bbb status row, under the collection verdict: Bridge.lua refuses a policy
-- fail-closed and keeps WHY as one word, and this is that word in the player's terms.
-- The reason only, and never a figure from the refused settings: the row exists so a
-- player (or the bug report they paste) can tell "the app turned this off" from "the
-- addon would not take what the app wrote". "version stamp" is the policy's order
-- number, which is what decides which of two writes is the newer one.
L["CMD_STATUS_POLICY_REFUSED"] = "desktop app settings refused: %s"
L["CMD_STATUS_POLICY_REFUSED_UNREADABLE"] = "they could not be read"
L["CMD_STATUS_POLICY_REFUSED_STAMP_UNREADABLE"] = "their version stamp could not be read"
L["CMD_STATUS_POLICY_REFUSED_RECORD_DAMAGED"] = "the saved record of earlier settings is damaged"
L["CMD_STATUS_POLICY_REFUSED_UNSTAMPED"] = "they carry no version stamp, and earlier ones did"
L["CMD_STATUS_POLICY_REFUSED_OLDER"] = "they are older than settings already accepted"
L["CMD_STATUS_POLICY_REFUSED_CONFLICT"] = "they differ from settings already accepted with the same stamp"
L["CMD_STATUS_POLICY_REFUSED_UNNAMED"] = "for a reason this addon cannot name"

-- ── The saved data: the logout safety net and retention ─────────────────────
--
-- SavedVarsBudget.lua counts the account-wide SavedVariables file at every logout, the
-- way the game's compiler will, and past its safe line drops re-creatable entries so
-- the file still loads (Core.lua renders these off its record, once at the next login
-- and in /bbb status). "safe literals" is deliberately the precise word: the figure is a
-- count of distinct literals against the line the net holds the file to, and a player
-- pasting it into a bug report should paste the thing that was measured.
L["CMD_STATUS_SV_BUDGET"] = "saved data at logout: %s of %s safe literals (%d%%)"
-- Beside it, this character's own SavedVariables file: a chunk of its own with the same
-- line, counted when the status is asked for rather than at the last logout.
L["CMD_STATUS_SV_CHAR_FILE"] = "this character's file: %s (%d%%)"
L["CMD_STATUS_SV_EVICTED"] = "last logout dropped %s"
L["CMD_STATUS_SV_BREACH"] = "still over the safe line (%s of %s)"
L["CMD_STATUS_SV_FAULT"] = "the saved-data check failed at last logout"
-- Retention's own drop (Scanner.lua's PruneExports): a whole sweep evicted to make room
-- for a newer one under the aggregate budget. Market key, listings, how long ago.
L["CMD_STATUS_LAST_EVICTION"] = "scan dropped for room: %s, %s, %s"
L["CMD_STATUS_LAST_EVICTIONS"] = "%d scans dropped for room, last %s, %s, %s"
-- The pieces of "what went", joined by SV_DROPPED_AND: a single scan by its market and
-- size, several by their count, and the item-name lists by theirs.
L["SV_DROPPED_SCAN"] = "1 scan (%s, %s)"
L["SV_DROPPED_SCAN_BARE"] = "1 scan"
L["SV_DROPPED_SCANS"] = "%d scans"
L["SV_DROPPED_NAME_LIST"] = "1 item-name list"
L["SV_DROPPED_NAME_LISTS"] = "%d item-name lists"
-- The logout safety net's last rung (SavedVarsBudget.lua): a character's mailbox reading,
-- re-taken the next time that character opens a mailbox.
L["SV_DROPPED_MAIL"] = "1 mailbox reading"
L["SV_DROPPED_MAILS"] = "%d mailbox readings"
L["SV_DROPPED_AND"] = " and "
-- The login print, once per logout record. The rescan tail only where a scan went: a
-- name list refills on its own as items are seen.
L["SV_BUDGET_LOGIN_EVICTED"] = "At your last logout your saved data was over the size the"
    .. " game can safely load, so %s went to keep the rest"
L["SV_BUDGET_LOGIN_RESCAN"] = " — scan again to bring its prices back."
L["SV_BUDGET_LOGIN_END"] = "."
L["SV_BUDGET_LOGIN_BREACH"] = "At your last logout your saved data was still over the size the game can safely load after"
    .. " dropping what it could (%s of %s). See /bbb status."
L["SV_BUDGET_LOGIN_FAULT"] = "The saved-data check failed at your last logout: %s"
-- The scan lane's own readings on the report: a neutral house the lane stands down at
-- (Scanner.lua's readAuctionHouseKind), and the rows a replicate visit could not read,
-- the first three by item id.
L["CMD_STATUS_NEUTRAL_HOUSE"] = "neutral auction house — not scanned"
L["CMD_STATUS_REPLICATE_UNRESOLVED"] = "%s unresolved"
L["CMD_STATUS_REPLICATE_UNRESOLVED_ITEMS"] = "%s unresolved (items %s)"
L["CMD_STATUS_REPLICATE_UNRESOLVED_MORE"] = "%s unresolved (items %s and %d more)"

-- ── The command list, and why the player is looking at it ───────────────────
--
-- Every mistyped or unusable subcommand silently re-printed the whole block, so
-- "/bbb pacefoo" answered a one-token typo with nine lines, and a Retail player who
-- typed /bbb scan got the same nine instead of the one sentence that answers them.
-- These are that sentence. They are EXPLANATIONS, never refusals of something that
-- was about to happen: nothing behind them touches the scanner.
--
-- The echoed token is stripped of `|` and capped at 20 characters before it reaches
-- CMD_UNKNOWN. A translation must keep the quoting of `%s` visible — the point of
-- the line is that the player recognises what they typed. SINGLE quotes, and that
-- is mechanical rather than typographic: test_locales.lua compares these values
-- against the inline fallbacks by reading both as plain double-quoted literals, and
-- an escaped double quote inside one is not something its parser can follow.
L["CMD_UNKNOWN"] = "'%s' isn't a BootyBayBroker command."
L["CMD_CLOSED_RETAIL"] = "Auction scanning is Classic-only. Retail's prices come from Blizzard's own game data API."
L["CMD_CLOSED_NO_SCANNER"] = "This game version ships no auction scanner."
-- Its twin for `Locations.lua`. Both answer only a build whose file did not load:
-- every TOC carries Locations.lua, and every client but Retail, which
-- CMD_CLOSED_RETAIL answers first, loads Scanner.lua. Without it the token fell
-- through to CMD_UNKNOWN, and this addon denied that an arm it owns and documents
-- exists at all.
L["CMD_CLOSED_NO_LOCATIONS"] = "This game version does not track item locations."
L["CMD_CLOSED_SCANNER_UNREADABLE"] = "This installation's scanner preference is unreadable, so the scan commands are unavailable."
-- The tier names come off the scanner itself, never a second list — a sentence
-- naming tiers the setter would refuse is the drift the one-table rule exists to
-- prevent.
L["CMD_CLOSED_PACE_TIER"] = "There is no '%s' auction scan pace. The tiers are %s."
-- /bbb pace on WoW Forever: the tiers pace the paged crawl, and Forever's sweep is one
-- whole-market request that never reads a tier.
L["CMD_CLOSED_PACE_FOREVER"] = "WoW Forever reads the whole auction house in one request, so there is no pace to set."
L["CMD_CLOSED_TOOLTIP_OFF"] = "No in-game price line is drawn, so there is nothing to show or hide."
-- The tooltip twin of CMD_CLOSED_SCANNER_UNREADABLE above, against the same
-- corruption and owed for the same reason: the handler falls through on a saved
-- preference it cannot read, and without this rung the fall-through told the player
-- that a command the addon documents is not a command at all.
L["CMD_CLOSED_TOOLTIP_UNREADABLE"] = "This installation's tooltip preference is unreadable, so the tooltip command is unavailable."
-- The bag line's twin of the two rungs above. Separate keys rather than a shared
-- sentence with a "%s" for the surface: the two commands govern different surfaces
-- and a player debugging a missing figure needs to be told which preference the addon
-- could not read, and the build-level refusal names the LINE it does not draw rather
-- than the command it is refusing.
L["CMD_CLOSED_BAGS_OFF"] = "No in-game price line is drawn, so there is no bag value to show or hide."
L["CMD_CLOSED_BAGS_UNREADABLE"] = "This installation's bag preference is unreadable, so the bags command is unavailable."

-- The help block itself: one row per command, then the line the player copies.
-- MEANINGS FIRST, TYPED FORMS LAST — chat scrolls upward, so the final line is the
-- one sitting against the input box, which is where the list they are about to type
-- belongs. The hanging indent is NOT here — it is layout, prepended at the call site
-- (Core.lua) under this file's own no-leading-whitespace rule. A row is still a row
-- and not a sentence, so a translation must not give it a full stop.
L["CMD_HELP_ROW"] = "%s — %s"
L["CMD_HELP_TYPED"] = "Commands: %s"
-- The block's first line, printed only for /bbb help: it heads the rows, whose
-- command names are typed after /bbb.
L["CMD_HELP_HEADER"] = "Type /bbb followed by one of these:"
-- The line directly above the typed list, on /bbb help and after a refused command
-- alike, so it sits beside the input box where a default chat frame still shows it
-- (a header at the top of the block scrolled out of view). Bare /bbb opens the
-- window and no row says so. Printed only where a window can open.
L["CMD_HELP_WINDOW"] = "Type /bbb alone to open the BootyBayBroker window."

-- The MEANINGS themselves, one per row. Every gate that decides whether a row is
-- printed is its handler arm's own condition, so a row that appears is a command that
-- works — which is what makes these worth translating: they are the only place the
-- addon explains itself to a player who has not read a web page.
--
-- The `characters` row is not here. It is COMPOSED from the lanes a client actually
-- wires (CMD_HELP_CHARACTERS above), because a fixed sentence there promises two
-- collectors the local-gold-only tier never wires.
--
-- The wordings carry their arguments: "without waiting for" describes what the player
-- is asking for rather than claiming a background crawl exists, "off or on" is what
-- the autoscan handler does (it flips a preference; it does not restart anything),
-- and the pace row's "%s" is the tier list read off the scanner itself, never a
-- second copy of it.
L["CMD_HELP_MEANING_STATUS"] = "this addon's version, realm, and anything stopping collection"
L["CMD_HELP_MEANING_SYNC"] = "write your collected data to disk now; the UI reloads"
L["CMD_HELP_MEANING_BMAH"] = "Black Market snapshots this account has stored"
L["CMD_HELP_MEANING_SCAN"] = "scan this auction house now, without waiting for the automatic scan"
L["CMD_HELP_MEANING_AUTOSCAN"] = "turn automatic auction scanning off or on, or set it outright with autoscan on / autoscan off"
L["CMD_HELP_MEANING_PACE"] = "how much of each frame the auction scan may take, and how"
    .. " often it asks for a page: %s"
L["CMD_HELP_MEANING_TOOLTIP"] = "show or hide the price line on item tooltips"
-- "your bags", never "your inventory": the figure covers the carried containers and
-- the bank is deliberately not in it, while the character roster's own cell says
-- "inventory" for the count that DOES include the bank. Two surfaces, two claims, and
-- the words have to keep them apart.
L["CMD_HELP_MEANING_BAGS"] = "show or hide the total value of your bags on the bag window"
-- The one action the Wave 1 list carries is the acknowledgement (ECW-W1-10),
-- so the row names it: the list renders, explains, and marks — nothing else
-- acts. The row is offered on every flavor because plans are not a price
-- feature (workflow-plans design §5).
L["CMD_HELP_MEANING_TASKS"] = "your task list; /bbb tasks ack <number> marks one done"
-- The three rows for the surfaces that WORK that list (ES-SHOP-17's `shop`, and
-- ES-AUC-13's two). Each names the confirmation, because that is the promise the
-- whole surface is built on and the word a player is entitled to read before they
-- type the command: the addon searches, prices, orders and queues, and the player
-- performs every buy, post and cancel.
L["CMD_HELP_MEANING_SHOP"] = "work your shopping list at the auction house, one confirmed buy"
    .. " at a time; /bbb shop add <item> [quantity] [max price] adds a line"
L["CMD_HELP_MEANING_AUCTIONING"] = "your post queue, one confirmed post at a time"
L["CMD_HELP_MEANING_CANCELSCAN"] = "check your own listings against the market, then cancel the"
    .. " ones you choose"
L["CMD_HELP_MEANING_CRAFT"] = "your craft queue, one confirmed craft at a time; /bbb craft reset"
    .. " allows another after the game refuses one"
-- The logistics section, naming its mail allowlist by the typed form: a mail task's
-- "allow the name first" refusal leads here.
L["CMD_HELP_MEANING_LOGISTICS"] = "your warehouse, mail, vendor and destroy lists; /bbb logistics"
    .. " allow <name> lets this addon mail a character it has never seen; /bbb logistics"
    .. " unskip <item> stops skipping an item"
L["CMD_HELP_MEANING_HELP"] = "this list, and what each command is for"

-- ── The three commands that change something, and say so ────────────────────
--
-- /bbb sync. The refusal in combat is hostile-to-avoid rather than required (the
-- hardware-event rule permits it), and the mid-scan clause is what the announcement
-- never said: the non-refusal is deliberate — refusing the player's explicit save
-- command to protect a partial sweep is the wrong trade — but a player who syncs
-- mid-crawl loses the un-banked rows, and the sweep simply vanished.
L["CMD_SYNC_COMBAT"] = "Not while you're in combat. Try again after the fight."
L["CMD_SYNC_SAVING"] = "Saving your collected data now. The UI will reload."
L["CMD_SYNC_MID_SCAN"] = " The scan in progress loses whatever it has not banked yet."
L["CMD_SYNC_NO_RELOAD"] = "The game could not reload the UI. Type /reload, or log out, to save."

-- /bbb tooltip. Two whole sentences rather than a "%s" the caller fills with on/off,
-- the same choice AH_TAB_AUTOSCAN_ON/OFF made and for the same reason.
L["CMD_TOOLTIP_ON"] = "Tooltip price line on."
L["CMD_TOOLTIP_OFF"] = "Tooltip price line off."

-- /bbb bags, in the same two-whole-sentences shape and for the same reason. It names
-- the LINE rather than "bag prices": the surface is one figure about the whole bag,
-- not a price per item, and a player who read "bag prices off" would look for
-- something the addon never drew.
L["CMD_BAGS_ON"] = "Bag value line on."
L["CMD_BAGS_OFF"] = "Bag value line off."

-- /bbb tasks — the Wave 1 read-only task list (Bridge.lua owns the phrasing so
-- the slash arm and any later surface cannot drift about a plan's state). Every
-- no-content arm names what the player can do next, and the two delivery
-- sentences carry the /reload half because it is the least intuitive fact in
-- the product: AppData.lua is sourced at addon load and at no other moment.
-- "expired" deliberately does not say WHEN: the deadline was a fact about a
-- window that is over, and a stale figure invites clock arithmetic no player
-- should be doing. NONE names no site and asks the player to build nothing there
-- (owner 2026-09-25): the Tasks section renders it too, and the other sections work
-- from the player's own lists whether or not a task list ever arrives.
L["CMD_TASKS_NONE"] = "No task list is on this device. /reload after the desktop app delivers one."
L["CMD_TASKS_EXPIRED"] = "Your task list has expired. The desktop app fetches a fresh one; /reload picks it up."
L["CMD_TASKS_NO_CLOCK"] = "The game has not given a time yet, so the task list cannot be shown."
-- An EMPTY plan is a published fact (an explicit removal), not an absence, and
-- the two sentences must not collapse: "empty" means the website said so.
L["CMD_TASKS_EMPTY"] = "Your task list is empty: nothing is published for this account right now."
L["CMD_TASKS_HEADER"] = "Your task list: %d to do"
L["CMD_TASKS_ROW"] = "%d. %s"
-- The count of rows this build skipped — malformed rows and task kinds newer
-- than this addon version — so the loss is visible to the player instead of a
-- silently shorter list (spec §5.2 step 8).
L["CMD_TASKS_UNDISPLAYABLE"] = "%d rows need a newer addon version to display"
L["CMD_TASKS_UNDISPLAYABLE_ONE"] = "%d row needs a newer addon version to display"
-- The visit's targeted-search budget, spent (spec §9.3). Said ONCE per visit, and
-- it names the two numbers rather than a percentage because "spent" is the fact
-- and the ceiling is what makes it one. The instruction is the whole point: no
-- timer retries the search, so closing and reopening the auction house is
-- literally what continues the sweep.
L["CMD_TASKS_SEARCH_BUDGET_SPENT"] = "This visit's auction house searches are spent (%d of %d). Close and reopen the auction"
    .. " house to continue."
-- /bbb tasks ack <number> — the acknowledge action (WorkflowReceipts.lua).
-- %d is the DISPLAY number `/bbb tasks` prints, echoed back so the player can
-- check it against the list they just read. The two confirmations carry the
-- /reload half in the exact spelling SCANMSG_SYNC_HINT uses, because the
-- flush fact is the same fact: an acknowledgement reaches the website only
-- after SavedVariables flush and the helper's next sync. The refusal arms
-- each name the one thing standing in the way — a translation must keep
-- "recorded" in the consent arm (nothing is stored, not merely not shown)
-- and must not soften "already acknowledged" into a success.
L["CMD_TASKS_ACK_USAGE"] = "Acknowledge which task? Type /bbb tasks ack <number>. The numbers are on /bbb tasks."
L["CMD_TASKS_ACK_NO_SUCH"] = "There is no task %d on your list. /bbb tasks shows the numbers."
L["CMD_TASKS_ACK_NO_CONSENT"] = "Task sync is off, so acknowledgements are not recorded. Turn it on in the desktop app."
L["CMD_TASKS_ACK_ALREADY"] = "Task %d is already acknowledged. /reload or log out to sync."
L["CMD_TASKS_ACK_OK"] = "Task %d acknowledged. /reload or log out to sync."
L["CMD_TASKS_ACK_FAILED"] = "The acknowledgement could not be recorded"

-- The BLOCKED half of the rows /bbb tasks does not show, split off
-- CMD_TASKS_UNDISPLAYABLE above. A blocked row is an action task whose `action`
-- block this build refused when the plan was accepted (missing, disagreeing with its
-- task, fields this version does not know, an unattributable figure, over a ceiling),
-- or a note carrying one. It is NOT the action choke's runtime refusal — those rows
-- are shown, and /bbb tasks adapters explains them — so this names no adapter and no
-- client: only that the action could not be verified and the row is not shown.
L["CMD_TASKS_BLOCKED"] = "%d tasks carry an action this addon version could not verify,"
    .. " so they are not shown"
L["CMD_TASKS_BLOCKED_ONE"] = "%d task carries an action this addon version could not verify,"
    .. " so it is not shown"

-- /bbb tasks adapters — every declared action family and the state it is in
-- (ES-WIRE-24). Three states and they are NOT interchangeable: "not offered here"
-- is a capability, "switched off" is a choice somebody made, and "on" is neither.
-- A translation that merged the first two would hide a kill switch behind a
-- capability claim.
L["CMD_TASKS_ADAPTER_HEADER"] = "Action families here:"
L["CMD_TASKS_ADAPTER_STATE"] = "%s: %s"
L["CMD_TASKS_ADAPTER_ON"] = "on"
L["CMD_TASKS_ADAPTER_OFF"] = "switched off"
L["CMD_TASKS_ADAPTER_UNSUPPORTED"] = "not offered here"
L["CMD_TASKS_ADAPTERS_NONE"] = "No action family is loaded at all."

-- /bbb tasks receipts — both evidence queues. The two are named in the player's
-- terms rather than the wire's ("task receipts", "your own transaction evidence")
-- because a player has no reason to know the word "lane", and the depth is said as
-- "%d of %d" against the cap the ARMING GATE enforces — the number that decides
-- whether the next money row can be captured at all, not the structural ceiling
-- (BBB-430-101). The unreadable arms are separate sentences on purpose: "this
-- build cannot read that queue" is a different fact from a queue holding nothing,
-- and a zero would be a clean bill of health nobody issued.
L["CMD_TASKS_QUEUES_HEADER"] = "Evidence waiting for the desktop app:"
L["CMD_TASKS_RECEIPT_QUEUE"] = "task receipts: %d of %d"
-- The ceiling, on its own line and only where it differs from the cap: it is the
-- bound a row the queue may not drop is admitted past the cap up to.
L["CMD_TASKS_RECEIPT_CEILING"] = "receipts this addon must not drop are kept past"
    .. " that, up to %d"
L["CMD_TASKS_RECEIPT_OVERFLOW"] = "%d task receipts were dropped because the queue"
    .. " was full"
L["CMD_TASKS_RECEIPT_OVERFLOW_ONE"] = "%d task receipt was dropped because the queue"
    .. " was full"
L["CMD_TASKS_RECEIPT_UNREADABLE"] = "task receipts: that queue cannot be read"
L["CMD_TASKS_LEDGER_QUEUE"] = "your own transaction evidence: %d of %d"
L["CMD_TASKS_LEDGER_OVERFLOW"] = "%d rows were dropped because the queue was full"
L["CMD_TASKS_LEDGER_OVERFLOW_ONE"] = "%d row was dropped because the queue was full"
-- Seen, counted, and deliberately NOT recorded: an invoice keyed under an unstable
-- identity would be deduplicated against nothing. The sentence names the client
-- fact rather than blaming the addon.
L["CMD_TASKS_LEDGER_UNKEYABLE"] = "%d invoices were seen but not recorded: the game"
    .. " gives no server time"
L["CMD_TASKS_LEDGER_UNKEYABLE_ONE"] = "%d invoice was seen but not recorded: the game"
    .. " gives no server time"
L["CMD_TASKS_LEDGER_UNREADABLE"] = "your own transaction evidence:"
    .. " that queue cannot be read"

-- /bbb tasks support — what this build tells the desktop app it can decode. The
-- version sets are printed raw because they are the wire's own numbers and a
-- transcriber pastes them into a bug report; the stale line is the one that carries
-- an instruction, and it must keep the /reload half — SavedVariables flush only on
-- reload, logout or quit, so a declaration this session changed is one the desktop
-- app cannot see yet.
L["CMD_TASKS_SUPPORT_LINE"] = "addon %s reads task lists %s, receipts %s,"
    .. " ledger %s, professions %s"
L["CMD_TASKS_SUPPORT_STALE"] = "The desktop app is still reading an older declaration. /reload or log out to publish this"
    .. " one."
L["CMD_TASKS_SUPPORT_UNWRITTEN"] = "The declaration for the desktop app could not be stored."

-- /bbb tasks search — the visit's targeted-search budget and who holds the client's
-- one query slot. The spent sentence is CMD_TASKS_SEARCH_BUDGET_SPENT above, shared
-- with the surfaces that hit the ceiling mid-task so the two cannot drift.
L["CMD_TASKS_SEARCH_REMAINING"] = "auction house searches this visit: %d of %d used"
L["CMD_TASKS_SEARCH_SLOT"] = "auction house query slot: %s"
L["CMD_TASKS_SEARCH_SLOT_FREE"] = "free"
-- A slot that IS held by something this build cannot name. Its own word rather
-- than the free sentence above: reporting a held slot as free is the same
-- fabrication the read-out exists to avoid, in the other direction.
L["CMD_TASKS_SEARCH_SLOT_HELD"] = "held, unreadable"
L["CMD_TASKS_SEARCH_SLOT_UNREADABLE"] = "and who holds the auction house query slot"
    .. " cannot be read"
L["CMD_TASKS_SEARCH_UNREADABLE"] = "The auction house search budget cannot be read."

-- The nine enum vocabularies this wire introduces (spec 02 §9.2, ES-WIRE-24).
-- Declared once, consumed by id everywhere else: twelve surfaces minting twelve
-- parallel keys for one Qty column is the failure the shared vocabulary in
-- UI/Widgets.lua already prevents, and these are the same shape for the words that
-- travel on the wire.
--
-- EVERY ONE IS A PLAYER'S WORD, not the wire's token: `below_vendor` is what the
-- server sends and "worth less than the vendor pays" is what the player reads. A
-- translation that echoed the token would put an untranslated identifier on a
-- frame, which is precisely what these keys exist to prevent.

-- The three posting durations. Their HOURS are read from the client (the documented
-- tables disagree), so the label is the band rather than a number.
L["CMD_TASKS_DURATION_SHORT"] = "short"
L["CMD_TASKS_DURATION_MEDIUM"] = "medium"
L["CMD_TASKS_DURATION_LONG"] = "long"

-- Why a cancel scan wants a listing cancelled.
L["CMD_TASKS_CANCEL_RULE_UNDERCUT"] = "undercut"
L["CMD_TASKS_CANCEL_RULE_BELOW_MIN"] = "below your min price"
L["CMD_TASKS_CANCEL_RULE_EXPIRING"] = "expiring soon"
L["CMD_TASKS_CANCEL_RULE_ALL"] = "all listings"

-- Why a vendor task exists, split by direction — four selling reasons and three
-- buying ones, which is why the direction is its own vocabulary rather than a
-- prefix on these.
L["CMD_TASKS_VENDOR_REASON_BELOW_VENDOR"] = "worth less than the vendor pays"
L["CMD_TASKS_VENDOR_REASON_DESTROY_UNECONOMIC"] = "not worth milling or prospecting"
L["CMD_TASKS_VENDOR_REASON_RESTOCK_EXCESS"] = "more than your restock level"
L["CMD_TASKS_VENDOR_REASON_JUNK"] = "junk"
L["CMD_TASKS_VENDOR_REASON_RESTOCK_REAGENT"] = "restocking a reagent"
L["CMD_TASKS_VENDOR_REASON_RESTOCK_CONSUMABLE"] = "restocking a consumable"
L["CMD_TASKS_VENDOR_REASON_CHEAPER_THAN_AH"] = "cheaper here than at the auction house"
L["CMD_TASKS_VENDOR_DIRECTION_SELL"] = "sell"
L["CMD_TASKS_VENDOR_DIRECTION_BUY"] = "buy"

-- How a destroy task destroys. Verbs, because the surface says what the player is
-- about to do.
L["CMD_TASKS_DESTROY_METHOD_MILL"] = "mill"
L["CMD_TASKS_DESTROY_METHOD_PROSPECT"] = "prospect"
L["CMD_TASKS_DESTROY_METHOD_DISENCHANT"] = "disenchant"

-- Where a gather line says the material comes from. A checklist, so each is an
-- instruction rather than a category.
L["CMD_TASKS_GATHER_VIA_GATHER"] = "gather it"
L["CMD_TASKS_GATHER_VIA_VENDOR"] = "buy it from a vendor"
L["CMD_TASKS_GATHER_VIA_CRAFT"] = "craft it"
L["CMD_TASKS_GATHER_VIA_BUY"] = "buy it at the auction house"

-- Which side of an auction-house invoice this was.
L["CMD_TASKS_INVOICE_TYPE_BUYER"] = "you bought it"
L["CMD_TASKS_INVOICE_TYPE_SELLER"] = "you sold it"

-- How a recorded transaction came to be known, which is what decides whether it is
-- confirmed money or a click that has not been proved yet. The second is
-- deliberately hedged: a translation that dropped "unconfirmed" would present a
-- provisional row as a settled one.
L["CMD_TASKS_LEDGER_BASIS_CLIENT_EVENT"] = "the game confirmed it"
L["CMD_TASKS_LEDGER_BASIS_CONFIRM_TIME_UNVERIFIED"] = "recorded at your click,"
    .. " unconfirmed"
L["CMD_TASKS_LEDGER_BASIS_MAIL_INVOICE"] = "from the auction house invoice"
L["CMD_TASKS_LEDGER_BASIS_BAG_DIFF"] = "from what your bags changed by"

-- How well a storage location has been observed. "not seen yet" is never zero and
-- "this client does not have it" is an explanation rather than a warning — the
-- distinction the whole four-valued vocabulary exists for.
L["CMD_TASKS_COVERAGE_OBSERVED"] = "seen"
L["CMD_TASKS_COVERAGE_PARTIAL"] = "partly seen"
L["CMD_TASKS_COVERAGE_NOT_OBSERVED"] = "not seen yet"
L["CMD_TASKS_COVERAGE_UNSUPPORTED"] = "the game does not offer it"

-- /bbb autoscan. COLON-LESS, and deliberately not harmonized onto the promoted
-- BBB:AutoscanStateText the panel and /bbb status render: that one is the STATUS
-- spelling of a state, while this is a confirmation of a CHANGE and says more than
-- the state — the scope it applies to, and the consent that may still be standing in
-- front of it. The shared token with the panel's own qualifier is "nothing is
-- scanned"; a translation may reword around it, but severing it makes the two
-- surfaces say different things about one state.
L["CMD_AUTOSCAN_ON"] = "Automatic auction scanning on"
L["CMD_AUTOSCAN_OFF"] = "Automatic auction scanning off"
-- "this installation only" and not "this character's": Core passes `true` as AceDB's
-- defaultProfile, which maps to the shared "Default" profile, and this addon ships no
-- profile UI — so the switch is account-wide within the install. The no-consent
-- clause names the one step that opens the scan lane (STATUS_SCAN_SHARING_OFF says
-- why it is opening the app and following its prompts, and never a switch to enable).
L["CMD_AUTOSCAN_SCOPE"] = " (this installation only)"
L["CMD_AUTOSCAN_NO_CONSENT"] = " — nothing is scanned until you open the"
    .. " BootyBayBroker desktop app and follow its prompts, then /reload"
-- The same clause for an AppData.lua carrying no policy at all (an addon manager's
-- clean copy, or the app's first sync still to land): the app may be signed in and
-- sharing already, so the one step is the wait STATUS_POLICY_UNWRITTEN names for
-- /bbb scan and /bbb status. Keeps the shared "nothing is scanned" token.
L["CMD_AUTOSCAN_POLICY_UNWRITTEN"] = " — nothing is scanned until you /reload after the desktop app's next sync"

-- /bbb pace. ONE LINE PER TIER: three explanatory sentences concatenated run past 200
-- characters, and WoW's chat frame wraps them into a wall in which the names — the
-- only part the player has to type — stop being findable. The rows share the help
-- block's CMD_HELP_ROW, so there is one indent rule for both menus.
L["CMD_PACE_HEADER"] = "Auction scan pace: %s"
L["CMD_PACE_ROW_BARE"] = "%s"
-- What the tier they JUST CHOSE does, never what a slower one would have done.
L["CMD_PACE_SET_MEANING"] = "Auction scan pace: %s — %s (this installation only)"
L["CMD_PACE_SET"] = "Auction scan pace: %s (this installation only)"
-- What each tier BUYS, one key per tier, read at call time by Scanner.lua's own
-- paceMeaning. They live beside the rows that render them rather than in the scanner
-- because a translator meets them here — but the READER is the file that owns the
-- tier table, so a tier this addon stops shipping takes its sentence with it. Two
-- terms, in the order a player weighs them: how much of each frame the scan may take,
-- and how long it then takes to finish.
L["CMD_PACE_MEANING_BACKGROUND"] = "least frame time, slowest to finish"
L["CMD_PACE_MEANING_BALANCED"] = "half of fast's frame time"
L["CMD_PACE_MEANING_FAST"] = "most frame time, quickest to finish"

-- The `characters` row is COMPOSED from the lanes this client actually wires, so a
-- player under the local-gold-only tier, which wires neither Inventory.lua nor
-- OwnedAuctions.lua, is not promised two collectors that will never run. Gold is
-- unconditional: that lane is flavor-agnostic. The joiners are separate keys because
-- a translation may need a different list punctuation, or none.
L["CMD_HELP_LANE_GOLD"] = "gold"
L["CMD_HELP_LANE_INVENTORY"] = "inventory"
L["CMD_HELP_LANE_AUCTIONS"] = "auctions"
L["CMD_HELP_LANE_NEXT"] = ", %s"
L["CMD_HELP_LANE_LAST"] = " and %s"
L["CMD_HELP_CHARACTERS"] = "%s stored for your characters"

-- ── /bbb characters (Collectors.lua) ────────────────────────────────────────
--
-- The COUNT and the current character's gold are not here: they are the promoted
-- BBB:CharacterSummaryText, which the auction panel renders too. What is here is
-- everything this command says on its own.
--
-- The detail line drops the gold cell for that reason and gains the capture AGE,
-- which was stamped on every upsert and read by nothing player-facing: two
-- collectors deliberately keep a stale value rather than trust a suspicious read (an
-- unvouched zero balance; a bag sweep that saw no slots), so "how old is this?" is a
-- correctness question here.
L["CMD_CHAR_THIS_CHARACTER"] = "this character: inventory %s · auctions %s · updated %s"

-- Why the two PAYLOAD lanes are not collected. CONSENT first, capability as the
-- qualifier — the same order and the same bytes the no-record ladder uses, because it
-- is the same question asked about a client that happens to have a row. Blaming the
-- game version outright is what this ladder deliberately stopped doing: it sends a
-- plain-Era player to change the one thing they cannot.
L["CMD_CHAR_SYNC_OFF"] = "Character sync is off. Enable it in the BootyBayBroker desktop app, then /reload."
-- The character lane's twin of STATUS_POLICY_UNWRITTEN, which carries the whole
-- argument for both. Same sentence, with the trailing period this lane's rungs use.
L["CMD_CHAR_POLICY_UNWRITTEN"] = "The desktop app has not written its settings to this install yet (an addon manager may"
    .. " have replaced AppData.lua). /reload after the desktop app's next sync."
-- The capability qualifier, in two arms: the closed axis is this realm's REGION, and
-- the arms split on whether the local gold lane is open. The positive claim is made
-- only where `LocalGoldCaptureAllowed` is true, because a missing
-- `localGoldCaptureEnabled` is OFF by design and the addon was telling Era and
-- Hardcore players their gold was kept on a client recording nothing. The game-version
-- twins of both arms answered only a 3.x or 4.x build and went with those retired
-- manifests (Wrath's on 2026-09-24, owner: China only, not supported). The leading
-- space is deliberate: these ride a consent sentence. Where the consent is GRANTED and
-- only capability is shut, the qualifier is the whole answer and the caller trims it.
L["CMD_CHAR_LOCAL_ONLY_REGION"] = " This realm's region keeps gold locally and uploads nothing."
L["CMD_CHAR_LOCAL_SHUT_REGION"] = " This realm's region uploads nothing, and local gold capture is off in the desktop app."
L["CMD_CHAR_NO_PAYLOAD_COLLECTORS"] = "Only gold is collected on this game version."
L["CMD_CHAR_NO_REGION"] = "Region unresolved: no character data can be collected."
L["CMD_CHAR_NO_REALM"] = "Realm unresolved: no character data can be collected."
-- The open lane, NAMED: "bag changes record it" is false on any client that never
-- loads Inventory.lua, and that sentence was pinned on a Wrath client — the suite
-- asserted a mechanism absent from the client under test.
L["CMD_CHAR_EMPTY_FULL"] = "Nothing captured for this character yet. Gold and bag changes record it."
L["CMD_CHAR_EMPTY_GOLD"] = "Nothing captured for this character yet. A change in your gold records it."

-- The two stored-payload cells, promoted onto BBB (BBB:AuctionCompletenessText /
-- BBB:InventoryCountText) because three surfaces render them. The auction ladder is
-- the SAME rule the desktop applies to the same record (holdings::auction_completeness);
-- the two must not contradict each other about one snapshot. "%d of %d" is the exact
-- total the client answered for; "%d+" is the honest form when no total is usable.
L["CMD_CHAR_LISTINGS_OF"] = "%d of %d listings"
L["CMD_CHAR_LISTINGS_AT_LEAST"] = "%d+ listings"
L["CMD_CHAR_LISTINGS_ONE"] = "%d listing"
L["CMD_CHAR_LISTINGS_MANY"] = "%d listings"
L["CMD_CHAR_ITEMS_ONE"] = "%d item"
L["CMD_CHAR_ITEMS_MANY"] = "%d items"
-- Appended when the capture covered the bank as well as the bags.
L["CMD_CHAR_ITEMS_BANK"] = " (+bank)"
-- The mailbox's item reading (Mail.lua), counted in the character's holdings since the
-- owner's 2026-09-25 answer. A count cell beside the inventory cell, the reading's own age
-- after it (the %s is the shared age ladder, "2h ago"), the partial clause when the
-- reading did not cover every mail, and the line for a mailbox not read yet.
L["CMD_CHAR_MAIL_ITEMS_ONE"] = "%d item in the mail"
L["CMD_CHAR_MAIL_ITEMS_MANY"] = "%d items in the mail"
L["CMD_CHAR_MAIL_PARTIAL"] = " (not every mail was read)"
L["CMD_CHAR_MAIL_SEEN"] = ", seen at the mailbox %s"
L["CMD_CHAR_MAIL_UNREAD"] = "The mail is not counted yet. Open a mailbox on this character to count it."

-- The roster tail, when more alts are stored than one chat burst may name. Same
-- shape and the same cap discipline /bbb bmah already uses for market keys, indent
-- included — and the indent is the caller's, like every other row's.
L["CMD_CHAR_MORE_ONE"] = "… and %d more character"
L["CMD_CHAR_MORE_MANY"] = "… and %d more characters"

-- ── /bbb bmah (Collectors.lua) ──────────────────────────────────────────────
--
-- The AGE is not a nicety on this lane. Staleness is the DESIGNED steady state: an
-- emptied market is deliberately not allowed to overwrite a stocked snapshot until
-- two separated empty reads AND an hour have passed, and Black Market listings rotate
-- daily — so a player is SUPPOSED to keep seeing yesterday's count across a whole
-- visit, and a snapshot from three weeks ago rendered identically to one from thirty
-- seconds ago. The stamp was already computed and used only as a sort key.
-- The command's own header and its four refusals. WHOLE CHAT SENTENCES, trailing
-- period included, which is what separates them from the status cells above.
--
-- The sharing refusal is NOT here. That state is STATUS_SCAN_SHARING_OFF — the
-- sentence /bbb status, the auction panel and the scanner's own refusal already
-- render — and the copy that used to sit in Collectors.lua had drifted from it by
-- exactly one trailing period. A second key carrying the same words is the
-- duplication the promotions exist to delete, so this surface renders the shared
-- value and adds its own full stop at the call site.
L["CMD_BMAH_NO_VERSION"] = "The Black Market auction house does not exist on this game version."
L["CMD_BMAH_NO_REGION"] = "Region unresolved: no Black Market data can be collected."
L["CMD_BMAH_REGION_CLOSED"] = "The Black Market is not collected for this realm's region."
L["CMD_BMAH_EMPTY"] = "No Black Market data captured yet. Visit the Black Market auctioneer."
L["CMD_BMAH_SNAPSHOTS"] = "Black Market snapshots: %d"

L["CMD_BMAH_ROW"] = "%s · %s · %s"
L["CMD_BMAH_LISTINGS_ONE"] = "%d listing"
L["CMD_BMAH_LISTINGS_MANY"] = "%d listings"
-- A snapshot whose listings cell came off disk unreadable, said out loud rather than
-- rendered as a fabricated 0 — which would read as a market scanned and found empty.
L["CMD_BMAH_UNREADABLE"] = "unreadable"
-- Orientation: which of these rows is the market the player is standing in. Sorting
-- newest-first normally puts a just-taken snapshot on line one, but that is an
-- inference rather than a statement, and a player whose current capture silently
-- failed reads another realm's row as success.
L["CMD_BMAH_THIS_REALM"] = " (this realm)"
L["CMD_BMAH_NOT_HERE"] = "Nothing stored for this realm's Black Market yet."
L["CMD_BMAH_MORE_ONE"] = "… and %d more market"
L["CMD_BMAH_MORE_MANY"] = "… and %d more markets"

-- The capture's own confirmation, once per market key per session. This lane spoke
-- to the player only when it BROKE — per-event printing was correctly rejected, and
-- no cheaper cadence was ever tried, so a working collector was invisible unless the
-- player already knew an undocumented subcommand. The trailing "%s" is the shared
-- sync sentence.
L["CMD_BMAH_CAPTURED"] = "Black Market: %s recorded for %s. %s"

-- The two capture-side warnings, once per session each, and the only signal a player
-- gets that a whole lane has stopped filling. Both were written at their call sites
-- for as long as they have existed, so a deDE, ruRU or koKR player read English for
-- the one diagnostic they get — and the item-name cap fires BECAUSE of the client's
-- locale, which makes an English-only sentence there the least defensible of the two.
--
-- DECODE_FAILED is a tuple-shape failure: the client reports N listings and every row
-- fails its first guard, which is what Blizzard reordering GetItemInfoByIndex's
-- returns looks like from here. The capture path is otherwise deliberately silent, so
-- this sentence is its whole account of itself. LOCALE_CAP is the item-name index
-- refusing a ninth locale — %d is the cap and %s the locale it will not record.
L["CMD_BMAH_DECODE_FAILED"] = "The Black Market reported %d listings but none could be read. Nothing was stored."
-- The owner list's twin of the sentence above, deliberately the same shape: the same
-- failure (the client counts rows, every one fails its first guard) on the other
-- capture path, and the same consequence (nothing stored, prior ledger kept). A
-- SEPARATE key rather than a shared one because a translator needs the noun — one
-- says listings, the other auctions — and because the two surfaces are reached from
-- different lanes.
L["CMD_OWNED_DECODE_FAILED"] = "The owner list reported %d auctions but none could be read. Nothing was stored."
L["CMD_OWNED_COUNT_UNREADABLE"] = "The owner-list count could not be read. Nothing was stored."
L["CMD_NAMES_LOCALE_CAP"] = "Item names are already indexed for %d languages, the most the desktop app reads. Names for"
    .. " %s are not being recorded."

-- Appended to the shared "not scannable" sentence, once per session, when a Classic
-- realm turns out to be running the MODERN auction house. The panel's stand-down
-- there is correct and was silent: the player sees Blizzard's three tabs and nothing
-- of ours, which is indistinguishable from a broken or absent addon.
L["CMD_AH_MODERN_CUE"] = ". /bbb status shows what is still collected here."

-- ── The addon's four player-facing fault lines ──────────────────────────────
--
-- Each names a failure the player did not cause and cannot diagnose — a Lua error,
-- a listener, a file the desktop wrote — and none of them named a NEXT ACTION.
-- CMD_FAULT_REPORT is that next action, appended to all four so they read as one
-- voice and so a translation moves them together. Core.lua's startup `step` and
-- the `/bbb tasks ack` failure append it too.
--
-- CMD_FAULT_APPDATA is the bridge's own, and arguably the most important of the
-- four: it is what a player sees when the desktop wrote bytes this client cannot
-- read. Its second slot is a SCRUBBED Lua error — Bridge.lua drops the parser's
-- `near '<token>'` tail before it ever reaches this template, because for a PRICES
-- chunk that token is a delivered price.
L["CMD_FAULT_REPORT"] = " — please report it at bootybaybroker.com."
L["CMD_FAULT_APPDATA"] = "AppData %s could not be read (reported once): %s"
L["CMD_FAULT_OWNER_READ"] = "Owner list read failed (reported once): %s"
-- The two listener lines say what broke and where to report it, and nothing about
-- HOW OFTEN we will say it. Collectors.lua prints each of these at most once per
-- (event, method) key, which is the reason a permanently broken listener does not
-- fill the chat frame — but that budget is the addon's bookkeeping, not the
-- player's fault, and spelling it out took room from the half they can act on. The
-- other two still carry the phrase; the same argument applies to them and moving
-- them is a separate decision, since each has pinned callers of its own.
L["CMD_FAULT_LISTENER"] = "%s listener %s failed: %s"
L["CMD_FAULT_LISTENER_MISSING"] = "%s listener %s is not defined"

-- The owner-list lane's silent dead end: a client whose own predicate answers
-- "legacy" while GetOwnerAuctionItems is absent registers no completion event,
-- queries nothing on every visit, and renders an empty auctions cell exactly as a
-- character with no listings does.
L["CMD_CHAR_NO_OWNED_API"] = "The game does not report your auctions here. They are not captured."

-- The inventory cap, which is a SavedVariables-size guard rather than a fault. The
-- capture is insertion-ordered — bags first, then bank — so what a cap drops is the
-- TAIL of this character's stock, and naming that is what makes the number
-- actionable.
L["CMD_INVENTORY_CAPPED"] = "Inventory capped at %d unique items: the rest of this character's stock was not recorded."

-- ── /bbb probe (Probe.lua) ──────────────────────────────────────────────────
--
-- The read-only capability probe. Only the FRAME of its output is keyed: the header,
-- the identity line, the generation verdict, the row template and the closing
-- instruction. The cells themselves — `QueryAuctionItems=function`, `arity=18`,
-- `absent` — are deliberately NOT translated and never will be. They are tokens an
-- owner transcribes into an evidence file and a later reader diffs two runs of, so
-- they have to mean the same thing in every locale; a translated `absent` would make
-- two clients' records incomparable, which is the one thing this command exists to
-- prevent.
--
-- PROBE_HEADER is a whole sentence, trailing period included, like the other command
-- headers here. PROBE_ROW carries no period: it is a row, not a sentence, and the
-- indent in front of it is layout the caller prepends under this file's own rule.
L["PROBE_HEADER"] = "Capability probe: it reads this client and changes nothing."
L["PROBE_IDENTITY"] = "v%s · %s · build %s · interface %s · project %s · key %s · faction %s"
L["PROBE_GENERATION"] = "auction generation: %s (IsUsingLegacyAuctionClient: %s)"
L["PROBE_ROW"] = "%s: %s"
-- SavedVariables flush only on /reload, logout or quit — never live, never on login.
-- A player told "recorded" who then opens an empty file reads that as a bug in this
-- addon rather than as the client's write model, so the claim names what has to
-- happen for the record to exist on disk.
L["PROBE_RECORDED"] = "Copy the lines above into the probe result file; /reload or log out also writes them to"
    .. " SavedVariables."
L["PROBE_NOT_RECORDED"] = "Copy the lines above into the probe result file. This client could not store the record."

-- ── /bbb record (Recorder.lua) ──────────────────────────────────────────────
--
-- The in-client evidence recorder. Same split as the probe above and for the same
-- reason: the FRAME of the output is keyed — the header, the identity line, the row
-- template, the refusal line and the two closing instructions — while the cells
-- themselves (`call=PostAuction`, `arity=6`, `ret=unobserved`) are transcribed tokens
-- that must mean the same thing in every locale and are never translated.
--
-- RECORD_ROW carries no period and no indent: it is a row, not a sentence, and the
-- two leading spaces are layout the caller prepends under this file's own rule.
L["RECORD_ON"] = "Recording this client's calls. Perform the step, then /bbb record dump."
L["RECORD_ALREADY_ON"] = "Already recording. /bbb record dump prints what has been seen so far."
L["RECORD_OFF"] = "Recording stopped; /bbb record dump still prints what was seen."
L["RECORD_USAGE"] = "Usage: /bbb record on · /bbb record off · /bbb record dump"
L["RECORD_EMPTY"] = "Nothing recorded yet. /bbb record on, perform the step, then dump."
L["RECORD_HEADER"] = "Action recorder: %d rows, %d dropped, %s seconds"
L["RECORD_IDENTITY"] = "v%s · build %s · interface %s · project %s · key %s"
L["RECORD_ROW"] = "%d %s"
L["RECORD_REFUSAL"] = "Refused: %s · addon %s · action %s"
-- "Nothing was refused" is itself the observation a protection experiment goes
-- looking for, so the line prints either way rather than only on a refusal.
L["RECORD_NO_REFUSAL"] = "Refused: nothing, which is itself the observation."
-- A FULL refusal record keeps no new row, so a refusal inside the session had
-- nowhere to go; "nothing" would be a claim the channel cannot make there.
L["RECORD_REFUSAL_UNKNOWN"] = "Refused: unknown. The refusal record is full, so a refusal in this session could not be"
    .. " kept."
-- The whole mechanism is one client function. Where it is absent the command has to
-- fail VISIBLY and hand the owner the fallback the checklist prints, because the step
-- still has to be answered on that client.
L["RECORD_UNSUPPORTED"] = "Unsupported: this client publishes no secure post-hook, so nothing can be recorded."
L["RECORD_FALLBACK"] = "Run the checklist's hand-typed /dump macro for this step instead."
-- SavedVariables flush only on /reload, logout or quit, so the claim names what has
-- to happen for the record to exist on disk — the same sentence the probe makes.
L["RECORD_STORED"] = "Copy the lines above into the checklist step; /reload or log out also writes them to"
    .. " SavedVariables."
L["RECORD_NOT_STORED"] = "This client could not store the record, so the dump is the only copy."

-- ── The in-game shell (UI/) ─────────────────────────────────────────────────
--
-- Theme diagnostics. Not an error and not a warning: both name a game CAPABILITY
-- the addon did without, so the Settings section can say which degraded arm the
-- player is looking at instead of leaving them to guess why the window looks a
-- little different from a screenshot. Read at call time by Theme.diagnostics.
-- Worded about the game and the addon, never "this client" or "this build": a
-- player does not know which of those they are looking at (spec 2026-09-22 D10).
L["UI_THEME_FALLBACK_FONT"] = "The game refused the addon's font size, so text uses"
    .. " Blizzard's own fonts instead."
L["UI_THEME_FALLBACK_BORDER"] = "The game has no frame backdrop here, so borders are plain"
    .. " one-pixel edges."

-- ── The widget catalog's shared vocabularies (UI/Widgets.lua) ───────────────
--
-- COLUMN HEADERS, declared once and consumed by id. Twelve sections list the
-- player's own holdings, tasks and money in tables, and every one of those tables
-- has a Qty column: minting a parallel key per section is how one product comes to
-- call the same column three different things in three different languages. Headers
-- are LABELS, not sentences, so no trailing period and no baked indent.
L["UI_COL_ITEM"] = "Item"
L["UI_COL_QTY"] = "Qty"
L["UI_COL_NEED"] = "Need"
L["UI_COL_HAVE"] = "Have"
L["UI_COL_CAP"] = "Max price"
L["UI_COL_STATUS"] = "Status"
L["UI_COL_TIME_LEFT"] = "Time left"
L["UI_COL_REASON"] = "Reason"
L["UI_COL_RECIPE"] = "Recipe"
L["UI_COL_MAKE"] = "Make"
L["UI_COL_HAVE_MATS"] = "Have mats"
L["UI_COL_FROM"] = "From"
L["UI_COL_TO"] = "To"
L["UI_COL_BECAUSE"] = "Because"
L["UI_COL_WHEN"] = "When"
L["UI_COL_WHAT"] = "What"
L["UI_COL_AMOUNT"] = "Amount"
L["UI_COL_KIND"] = "Kind"
L["UI_COL_MONEY"] = "Money"
L["UI_COL_ACTION"] = "Action"
L["UI_COL_PROGRESS"] = "Progress"
L["UI_COL_VENDOR_VALUE"] = "Vendor value"
L["UI_COL_FOR"] = "For"
L["UI_COL_STATE"] = "State"
L["UI_COL_TASK"] = "Task"
-- The ordinal column. "No." rather than the number sign, which reads as a hash on
-- some faces and is a footnote marker in several locales; a translator can replace
-- it with whatever their tables actually use.
L["UI_COL_NUM"] = "No."

-- BUTTON CAPTIONS. Sentence case, no trailing period: these are the words ON the
-- control, not statements about it.
L["UI_BTN_CLOSE"] = "Close"
L["UI_BTN_RESET_POSITION"] = "Reset position"
L["UI_BTN_SEND_TO_LIST"] = "Send to list"
L["UI_BTN_SKIP"] = "Skip"
L["UI_BTN_RESCAN"] = "Rescan"
L["UI_BTN_ACKNOWLEDGE"] = "Acknowledge"
L["UI_BTN_BACK"] = "Back"

-- THE FOUR REASONS A CONTROL IS GREYED, and every one of them is a fact about the
-- game or the addon rather than a server verdict. A greyed control that does not say
-- why is the silence this addon's own auction panel already refuses (its Sync now
-- button states its combat refusal on hover), and these are that sentence,
-- generalized, in the player's words: none of them names "the client" or "the build".
L["UI_REASON_ADAPTER_OFF"] = "this action is switched off in the addon."
L["UI_REASON_ADAPTER_UNBUILT"] = "this version of WoW does not offer what that action needs."
L["UI_REASON_IN_COMBAT"] = "not while you are in combat."
L["UI_REASON_NOT_BUILT"] = "the game would not build this control."
L["UI_REASON_STEPPER_AT_MIN"] = "This is as low as it goes."
L["UI_REASON_STEPPER_AT_MAX"] = "This is as high as it goes."

-- FILTER LABELS and the search placeholder. The placeholder names the shift-click
-- convention because that is the one affordance a player cannot discover by looking
-- at the box: the client inserts a whole item hyperlink and the box reduces it to
-- the item's name.
L["UI_SEARCH_PLACEHOLDER"] = "Search, or shift-click an item link"
L["UI_SEARCH_PLACEHOLDER_SHORT"] = "Search"
L["UI_FILTER_ALL"] = "All"
L["UI_FILTER_KIND"] = "Kind"
L["UI_FILTER_WHO"] = "Who"
L["UI_FILTER_RANGE_7D"] = "7 days"
L["UI_FILTER_RANGE_30D"] = "30 days"
L["UI_FILTER_RANGE_ALL"] = "All"

-- The loading view's deadline. There is no indefinite spinner in this product: a
-- wait that outlives its deadline converts itself to an error and says so, rather
-- than turning forever over a read that is never going to answer.
L["UI_STATE_TIMED_OUT"] = "This took too long to answer, so the addon stopped waiting."
-- The converted view's own title and next step (UI.TimedOutTitle, UI.TimedOutNext):
-- a timed-out view no longer keeps the loading title over a sentence saying it
-- stopped waiting. The next step is a sentence, so it ends with a full stop.
L["UI_STATE_TIMED_OUT_TITLE"] = "No answer in time"
L["UI_STATE_TIMED_OUT_NEXT"] = "Close this and open it again to try once more."

-- The chart's axis line, and it exists because a graph that silently draws every
-- second day is a graph lying about its own resolution. `%s` is the caller's own
-- caption and may be empty; `%d` is how many series points share one pixel column.
L["UI_CHART_COMPRESSION"] = "%s (%d points per pixel)"

-- THE ROW STATUS VOCABULARY (UI.Badge:SetStatus): one word and one tone per state a
-- list row can be in, the same on every surface. Labels: capitalised, no full stop.
-- WAITING is not a fault — the row waits on something the player opens (the bank,
-- the mailbox, a merchant) — and ATTENTION is the one that asks the player to look.
L["UI_STATUS_READY"] = "Ready"
L["UI_STATUS_QUEUED"] = "Queued"
L["UI_STATUS_WAITING"] = "Waiting"
L["UI_STATUS_BLOCKED"] = "Blocked"
L["UI_STATUS_ATTENTION"] = "Needs a look"
L["UI_STATUS_DONE"] = "Done"
L["UI_STATUS_SKIPPED"] = "Skipped"
-- The reason drawn after a status word, "! Blocked · bank closed". %s is the
-- surface's own reason fragment, lower case.
L["UI_STATUS_REASON"] = "· %s"

-- ── The confirmation half (addon/UI/Widgets.lua, ES-UI-04) ──────────────────
--
-- Every string a player reads while an action is being confirmed. They are grouped
-- by what the player is doing rather than alphabetically, because a translator
-- working on "the moment the money moves" needs the whole moment in front of them.

-- The action captions. Shipped language: assisted execution, guided buying, "Buy
-- next" — never "auto-buy", never a word that implies the addon acts on its own.
L["UI_CONFIRM_BUY_NEXT"] = "Buy next"
L["UI_CONFIRM_POST_NEXT"] = "Post next"
L["UI_CONFIRM_CANCEL_NEXT"] = "Cancel next"
L["UI_CONFIRM_CRAFT_NEXT"] = "Craft next"
L["UI_CONFIRM_SEND_NEXT"] = "Send next"
L["UI_CONFIRM_TAKE_NEXT"] = "Take next"
L["UI_CONFIRM_MOVE_NEXT"] = "Move next"
L["UI_CONFIRM_DESTROY_NEXT"] = "Destroy next"
-- The vendor-sell mark records a sale the player made themselves, so it is a
-- non-action verb rather than one more "... next".
L["UI_CONFIRM_MARK_SOLD"] = "Mark as sold"
-- The modern commodity purchase costs two player clicks, because the client makes
-- it two protected calls with a server round trip between them.
L["UI_CONFIRM_COMPLETE_PURCHASE"] = "Complete purchase"
-- What a press stopped on a moved price says: its next click acts at the new figure,
-- after its own fresh re-check. Still one press of the player's, never automatic.
L["UI_CONFIRM_BUY_NEW_PRICE"] = "Buy at new price"
L["UI_CONFIRM_POST_NEW_PRICE"] = "Post at new price"
L["UI_CONFIRM_IN_COMBAT"] = "not while you are in combat."
-- The stale press's caption; the sentence under it is the state line's.
L["UI_CONFIRM_REFRESH"] = "Refresh"
L["UI_CONFIRM_STALE"] = "refresh the list, then press again."

-- The five shapes a confirmation button refuses to build in. A button that cannot
-- re-check itself can only act on stale numbers, so it does not exist — and the
-- surface says which piece was missing rather than showing an empty row.
L["UI_CONFIRM_NO_REVALIDATE"] = "this action has no way to re-check itself, so it is not offered."
L["UI_CONFIRM_NO_MECHANISM"] = "this action does not say how it would be confirmed, so it is not offered."
L["UI_CONFIRM_NO_PERFORM"] = "this action names no call to make, so it is not offered."
L["UI_CONFIRM_NO_SECURE"] = "this action names no secure button to hand your click to, so it is not offered."
L["UI_CONFIRM_NO_GUIDED"] = "this action has no instructions to give you, so it is not offered."

-- The "try the button" affordance. Most families ship guided-manual because the
-- game only lets secure code make their call; the player may ask us to try anyway,
-- once, and the warning states exactly what a failure looks like so a blocked-action
-- message is not read as a bug. The press names the press it brings back: `%s` is
-- that press's own caption ("Enable Buy next"); the plain words are for a press with
-- none. Neither may read as the addon buying or posting on its own.
L["UI_CONFIRM_TRY_BUTTON"] = "Use the addon's button"
L["UI_CONFIRM_TRY_ENABLE"] = "Enable %s"
L["UI_CONFIRM_TRY_WARNING"] = "The game may answer with a blocked-action message; nothing else happens if it does."
-- One armed action per task, across every copy of a list that is open.
L["UI_CONFIRM_TASK_HELD"] = "another copy of this list already has that task armed."
-- The unknown latch. A client that never said what happened is not a client that
-- said nothing happened, and re-arming on that silence is how one purchase becomes
-- two.
L["UI_CONFIRM_UNKNOWN_LATCH"] = "The game never said whether that went through. Check your bags and mail before trying again."
L["UI_CONFIRM_DISARMED"] = "something moved, so this stood down."
L["UI_CONFIRM_ARM_EXPIRED"] = "this action waited too long and stood down."
L["UI_CONFIRM_ARM_COMBAT"] = "the game will not let this be set up while you are in combat."

-- The diff panel: the one surface that exists purely to say NO. Title, the two
-- answers it offers, and the thirteen reasons an action stops.
L["UI_DIFF_TITLE"] = "Something changed"
L["UI_DIFF_REVIEW"] = "Check the new numbers"
L["UI_DIFF_NEXT_LISTING"] = "Show the next listing"
L["UI_DIFF_SKIP"] = "Skip this task"
L["UI_DIFF_REASON_PRICE_CHANGED"] = "the price changed before this could be confirmed."
L["UI_DIFF_REASON_QTY_CHANGED"] = "the quantity changed before this could be confirmed."
L["UI_DIFF_REASON_LISTING_GONE"] = "that listing is no longer there."
L["UI_DIFF_REASON_IDENTITY_UNPROVABLE"] = "the game cannot say which listing that row is."
L["UI_DIFF_REASON_FUNDS_SHORT"] = "you no longer have the money for this."
L["UI_DIFF_REASON_CAP_EXCEEDED"] = "this would go over the max price you set."
L["UI_DIFF_REASON_REALM_CHANGED"] = "this task list was built for another realm."
L["UI_DIFF_REASON_ITEM_CHANGED"] = "that is not the item this task named."
L["UI_DIFF_REASON_PLAN_STALE"] = "your task list is out of date; reload once the desktop app has fetched a new one."
L["UI_DIFF_REASON_QUOTE_CHANGED"] = "the auction house quoted a different price."
L["UI_DIFF_REASON_REVALIDATION_RAISED"] = "the addon hit an error while re-checking; nothing was pressed."
L["UI_DIFF_REASON_BID_CHANGED"] = "a bid landed on that listing before this could be confirmed."
L["UI_DIFF_REASON_TIME_LEFT_CHANGED"] = "the time left on that listing changed before this could be confirmed."
-- A stop's title names what changed; the reason above, or the lane's own sentence,
-- follows it on the state line after a colon. Titles: sentence case, no full stop.
L["UI_DIFF_TITLE_PRICE"] = "Price changed"
L["UI_DIFF_TITLE_QTY"] = "Quantity changed"
L["UI_DIFF_TITLE_LISTING_GONE"] = "Listing gone"
L["UI_DIFF_TITLE_LISTING_UNCLEAR"] = "Listing unclear"
L["UI_DIFF_TITLE_FUNDS"] = "Not enough gold"
L["UI_DIFF_TITLE_CAP"] = "Over your max price"
L["UI_DIFF_TITLE_REALM"] = "Another realm"
L["UI_DIFF_TITLE_ITEM"] = "Different item"
L["UI_DIFF_TITLE_TASK_LIST"] = "Task list out of date"
L["UI_DIFF_TITLE_CHECK_FAILED"] = "The re-check failed"
L["UI_DIFF_TITLE_BID"] = "Bid placed"
L["UI_DIFF_TITLE_TIME_LEFT"] = "Time left changed"

-- The eleven field labels a diff row may carry, and the only eleven: a field the
-- panel cannot name is a field the player cannot read.
L["DIFF_FIELD_UNIT_PRICE"] = "Unit price"
L["DIFF_FIELD_TOTAL_PRICE"] = "Total price"
L["DIFF_FIELD_QTY"] = "Quantity"
L["DIFF_FIELD_ITEM"] = "Item"
L["DIFF_FIELD_VARIANT"] = "Variant"
L["DIFF_FIELD_REALM"] = "Realm"
L["DIFF_FIELD_SLOT"] = "Listing"
L["DIFF_FIELD_FUNDS"] = "Your money"
L["DIFF_FIELD_CAP"] = "Max price"
L["DIFF_FIELD_PLAN_FRESHNESS"] = "Task list age"
L["DIFF_FIELD_BID"] = "Bid"

-- Guided-manual: the shipped experience for every family whose call the game
-- reserves to secure code. The addon identifies, values, orders and tracks; the
-- player performs the click in Blizzard's own UI.
L["UI_GUIDED_VENDOR"] = "open the merchant and shift-click this stack to sell it."
L["UI_GUIDED_DESTROY"] = "drag this item out of your bags and answer the game's warning."
L["UI_GUIDED_MAIL_SEND"] = "open the mailbox, attach this stack and send it yourself."
L["UI_GUIDED_GENERIC"] = "the game will not let an addon do this for you; do it yourself and this list follows along."
-- The auction families' own, per house: the tab named is the one each house's own
-- frame shows (legacy Browse / Bids / Auctions, modern Buy / Sell / Auctions).
L["UI_GUIDED_BUY_LEGACY"] = "buy it in the Browse tab; this list follows along."
L["UI_GUIDED_BUY_MODERN"] = "buy it in the Buy tab; this list follows along."
L["UI_GUIDED_POST_LEGACY"] = "post it in the Auctions tab; this list follows along."
L["UI_GUIDED_POST_MODERN"] = "post it in the Sell tab; this list follows along."
L["UI_GUIDED_CANCEL"] = "cancel it in the Auctions tab; this list follows along."

-- A refusal the client attributed to US, by name, on a call this family makes.
-- `%s` is the caption of the press the game blocked ("Buy next"); the second line is
-- for a press with none. A refusal blamed on another addon never reaches these lines.
L["UI_REFUSED_TITLE"] = "The game refused that"
L["UI_REFUSED_BECAUSE"] = "the game blocked the addon's %s press."
L["UI_REFUSED_BECAUSE_PRESS"] = "the game blocked the addon's press."
L["UI_REFUSED_NEXT"] = "you can still do it yourself; this list follows along."
L["UI_REFUSED_NEXT_STEP"] = "You can still do it yourself; this list follows along."

-- Blizzard's own confirmation, standing in front of our pending action. We never
-- click it and never hide it; the only thing this addon does about it is wait, and
-- say that it is waiting.
L["UI_STATE_BLIZZARD_CONFIRM"] = "nothing goes ahead until you answer it."

-- ONE TITLE PER STATE on the action bar's state line (spec 2026-09-22 section 2.4).
-- A single "refused" title used to head the stale sentence, the unknown latch, the
-- wait on the game's own window and a stood-down row, and an UNKNOWN purchase titled
-- "refused" invites the player to buy it again by hand. Titles are headings: sentence
-- case, no trailing period. `review` takes the stop's own UI_DIFF_TITLE_* (else
-- UI_DIFF_TITLE) and `refused` UI_REFUSED_TITLE. `disarmed` promises nothing: it
-- heads a limit, a by-hand instruction and a stand-down alike, and no timer brings
-- any of them back. `combat` is every press greyed for a fight.
L["UI_ACTION_TITLE_PENDING"] = "Waiting for the game"
L["UI_ACTION_TITLE_ASK"] = "Answer the game's window"
L["UI_ACTION_TITLE_STALE"] = "Numbers out of date"
L["UI_ACTION_TITLE_UNKNOWN"] = "Not confirmed"
L["UI_ACTION_TITLE_DISARMED"] = "Not done"
L["UI_ACTION_TITLE_GUIDED"] = "Your move"
L["UI_ACTION_TITLE_DONE"] = "Done"
L["UI_ACTION_TITLE_COMBAT"] = "In combat"
-- What the pending state says while the game has the action and nothing has
-- answered: the one reassurance a player needs is that nothing else will fire.
L["UI_ACTION_PENDING_BECAUSE"] = "the game has not answered yet; nothing else will be pressed."
L["UI_ACTION_COMBAT_BECAUSE"] = "this comes back when the fight ends."
-- The words beside the bar's unit price and total, where the line has room for them.
L["UI_ACTION_CONTEXT_EACH"] = "each"
L["UI_ACTION_CONTEXT_TOTAL"] = "total"

-- ── The virtualized list (addon/UI/List.lua) ────────────────────────────────
--
-- Three sentences, and every one of them is a REFUSAL the player would otherwise
-- read as a surface that simply did nothing: a column that ignores a click, a list
-- that draws no rows, and a list that has rows coming but none yet.
L["UI_LIST_UNSORTABLE"] = "this column cannot be sorted here."
L["UI_LIST_NO_CACHE_TITLE"] = "This list cannot be drawn"
L["UI_LIST_NO_CACHE"] = "The addon gave this list rows it cannot show."
L["UI_LIST_NO_CACHE_NEXT"] = "The rest of the window still works."
L["UI_LIST_LOADING_TITLE"] = "Reading the list"
L["UI_LIST_LOADING_ROWS"] = "The rows are still coming in."
L["UI_LIST_LOADING_NEXT"] = "They show here as soon as they arrive."
L["UI_LIST_READ_AGAIN"] = "Read again"
L["UI_LIST_TIMED_OUT_NEXT"] = "Press Read again to ask for the rows once more."
L["UI_LIST_NO_MATCH_TITLE"] = "No matches"
L["UI_LIST_NO_MATCH"] = "Nothing on this list matches your search."
L["UI_LIST_NO_MATCH_NEXT"] = "Clear the search to see the whole list."
L["UI_LIST_CLEAR_SEARCH"] = "Clear search"

-- The closed reason set every action surface renders (addon/Actions.lua). One
-- sentence per reason, declared once and consumed by id, which is what stops five
-- action surfaces minting five parallel keys for one refusal.
--
-- Written to a PLAYER rather than to a developer: `generation_mismatch` is a real
-- distinction — this realm runs the other auction house — but "generation" is our
-- word for it, not theirs, and a line the player cannot act on is a line that sends
-- them to a support thread.
L["ACTION_REASON_OK"] = "ready"
L["ACTION_REASON_KILL_SWITCH_OFF"] = "this action is switched off"
L["ACTION_REASON_API_ABSENT"] = "the game does not offer that action"
L["ACTION_REASON_GENERATION_MISMATCH"] = "this realm's auction house is not the one this action speaks to"
L["ACTION_REASON_FRAME_CLOSED"] = "open the window this action needs"
L["ACTION_REASON_PLAN_ABSENT"] = "no task list is loaded"
L["ACTION_REASON_PLAN_STALE"] = "your task list is out of date; reload once the desktop app has fetched a new one"
-- Ruling B.10: an unverified client is a statement about EVIDENCE, never a refusal.
-- The family still runs; nobody has yet confirmed it on this game version, and the
-- line says which of those two facts the player is looking at.
L["ACTION_REASON_UNVERIFIED_CLIENT"] = "nobody has confirmed this action on this game version yet"
-- The two halves of one absence. Every declared family's adapter file is in every
-- TOC, so the old single sentence ("this game version does not ship that action")
-- was true on no client and for no family; a Cataclysm player read it about buy,
-- move, mail, vendor and destroy. `not_registered` is the lazily-registering family
-- nobody has asked yet, and its next move is opening the surface.
L["ACTION_REASON_NOT_LOADED"] = "the addon has not loaded this action"
L["ACTION_REASON_NOT_REGISTERED"] = "this action has not been set up yet on this login"
-- The guided-manual fallback, said out loud. A family the client refused once keeps
-- refusing, so the honest line names the split — the addon still finds, values and
-- orders the action, and the click is the player's.
L["ACTION_REASON_PLAYER_EXECUTES"] = "the game will not let the addon make that call, so do it yourself; the addon keeps track"

-- The OTHER closed set (addon/Actions.lua's `ACTION_ARM_REFUSALS`): why the click
-- the player just made did not happen. The reason set above answers whether a
-- family is available at all; these answer a gesture, so every one of them names
-- the player's NEXT MOVE — press it again, leave the fight, run `/bbb verify`, do
-- it in Blizzard's own window. Nine of them had no words anywhere, and a refusal
-- with no words renders as nothing: a button that greys in silence.
--
-- `player_executes` is a member of BOTH sets and keeps the one key it already has
-- above; a second spelling of one sentence is what a single resolver prevents.
L["ACTION_ARM_REFUSAL_NOT_ARMED"] = "nothing is set up to confirm; press the button again to start this action."
L["ACTION_ARM_REFUSAL_ARM_SUPERSEDED"] = "another action was set up after this one; press this row's button again."
L["ACTION_ARM_REFUSAL_ARM_EXPIRED"] = "this confirmation ran out of time; press the button again to re-check the numbers."
L["ACTION_ARM_REFUSAL_IN_COMBAT"] = "you are in combat; leave the fight and press the button again."
L["ACTION_ARM_REFUSAL_NO_CLOCK"] = "the game has not given a time yet; wait a moment, then press the button again."
L["ACTION_ARM_REFUSAL_KILL_SWITCH_OFF"] = "this action is switched off; /bbb verify lists what is switched on."
L["ACTION_ARM_REFUSAL_NOT_PROBED"] = "this action is not ready here; open the window again, and /bbb verify says why."
L["ACTION_ARM_REFUSAL_ARM_FAILED"] = "this action could not be set up; press the button again, and /bbb verify if it keeps failing."
-- The one refusal that does NOT end in "try it again": the call was made and the
-- client did not answer, so whether it went through is unknown, and a line that
-- said "press again" would be inviting a second purchase.
L["ACTION_ARM_REFUSAL_COMMIT_FAILED"] = "the game did not answer that action; check whether it went through before pressing again."
L["ACTION_ARM_REFUSAL_UNKNOWN"] = "that action did not happen; press the button again to try it."

-- ── The shell's chrome and its sidebar nav (addon/UI/Window.lua) ────────────
--
-- THE WINDOW'S OWN NAME, which is the product's name and is deliberately not
-- translated: a player looking for this window in a stack of addon frames is
-- looking for the word on the website they synced from.
L["UI_WINDOW_TITLE"] = "BootyBayBroker"
-- The footer's two facts, shown nowhere else in the window: whose data this is
-- (%s · %s is the character's name, kept whole on WoW Forever, and its realm) and the
-- build a player names when they report a problem (%s is the addon's version).
L["UI_WINDOW_VERSION"] = "Version %s"
L["UI_WINDOW_CHARACTER"] = "%s · %s"
-- The small window the footer's bootybaybroker.com link opens: the site's address in a
-- box, all of it selected. A game addon cannot open a browser, so the player copies
-- the address. The title names the site; keep BootyBayBroker as it is. The hint is
-- one plain instruction: name the copy keys the player's keyboard shows (Ctrl+C, and
-- Cmd+C on a Mac) and nothing that invites them to the site.
L["UI_WINDOW_WEBSITE_TITLE"] = "BootyBayBroker website"
L["UI_WINDOW_WEBSITE_HINT"] = "Press Ctrl+C (Cmd+C on a Mac) to copy the address, then paste it into your browser."

-- The twelve sidebar rows and the four group headers above them. Declared once and
-- read by the nav builder alone, which is what stops twelve sections minting twelve
-- parallel names for the row that opens them. LABELS, not sentences: no trailing
-- period and no baked indent, because the layout lives at the call site.
L["UI_NAV_DASHBOARD"] = "Dashboard"
L["UI_NAV_TASKS"] = "Tasks"
L["UI_NAV_SHOPPING"] = "Shopping"
L["UI_NAV_AUCTIONING"] = "Auctioning"
L["UI_NAV_CANCEL"] = "Cancel scan"
L["UI_NAV_CRAFTING"] = "Crafting"
L["UI_NAV_MAIL"] = "Mail"
L["UI_NAV_VENDOR"] = "Vendor"
L["UI_NAV_WAREHOUSE"] = "Warehouse"
L["UI_NAV_DESTROY"] = "Destroy"
L["UI_NAV_LEDGER"] = "Ledger"
L["UI_NAV_SETTINGS"] = "Settings"
L["UI_GROUP_AH"] = "Auction house"
L["UI_GROUP_PRODUCTION"] = "Production"
L["UI_GROUP_LOGISTICS"] = "Logistics"
L["UI_GROUP_RECORDS"] = "Records"
-- What a nav row's badge means, on the row's hover: the status word its mark stands
-- for (UI_STATUS_*) and its count, "Blocked: 2".
L["UI_NAV_BADGE_COUNT"] = "%s: %d"
-- The title bar's sidebar toggle, on its hover: what a press does now.
L["UI_SIDEBAR_COLLAPSE"] = "Collapse the sidebar"
L["UI_SIDEBAR_EXPAND"] = "Expand the sidebar"

-- ── The Settings section (addon/UI/Window.lua) ──────────────────────────────
--
-- Presentation preferences and nothing else. There is no price control here and
-- there never will be: in-game price display is an ENTITLEMENT, the two
-- player-facing display toggles over it are `/bbb tooltip` and `/bbb bags`, and a
-- third switch on this surface would turn a gate into a preference.
L["UI_SETTINGS_WINDOW"] = "Window"
-- The second panel's heading: row height and colour vision, how the window draws.
L["UI_SETTINGS_DISPLAY"] = "Display"
L["UI_SETTINGS_SCALE"] = "Scale"
-- The scale stepper's read-out, a percentage of the shipped size with its unit (%d is
-- 70 to 140). The locale's own spelling of a percentage, space and all.
L["UI_SETTINGS_SCALE_VALUE"] = "%d%%"
-- The press on the Scale row. It puts back the shipped size as well as the position,
-- and says so.
L["UI_SETTINGS_RESET"] = "Reset size and position"
L["UI_SETTINGS_DENSITY"] = "Row height"
L["UI_SETTINGS_DENSITY_REGULAR"] = "Regular"
L["UI_SETTINGS_DENSITY_COMPACT"] = "Compact"
-- The sidebar row: its label in the label column, the switch's own words after it.
L["UI_SETTINGS_SIDEBAR_LABEL"] = "Sidebar"
L["UI_SETTINGS_SIDEBAR"] = "Keep it expanded"
L["UI_SETTINGS_COLOUR"] = "Colour vision"
L["UI_SETTINGS_COLOUR_OFF"] = "Standard"
L["UI_SETTINGS_COLOUR_DEUTER"] = "Deuteranopia"
L["UI_SETTINGS_COLOUR_PROTAN"] = "Protanopia"
L["UI_SETTINGS_COLOUR_TRITAN"] = "Tritanopia"
-- Said out loud rather than implied: the palette switch is a preference, not the
-- thing that makes a state readable, because every state also carries a symbol.
L["UI_SETTINGS_ACCESS"] = "Status marks always show a symbol as well as a colour."
-- The minimap row: its label in the label column, the switch's own words after it.
L["UI_SETTINGS_MINIMAP_LABEL"] = "Minimap"
L["UI_SETTINGS_MINIMAP"] = "Show the button"
-- The auction-house choice's own label, in the column the other choice rows use.
L["UI_SETTINGS_DOCK"] = "Auction house"
L["UI_SETTINGS_DOCK_AUTO"] = "Dock into the auction house"
L["UI_SETTINGS_DOCK_COMPANION"] = "Keep a separate window"
-- The press on the same row: it puts that separate window back beside the auction
-- house after the player dragged it somewhere else. Shown only while the lists have a
-- window of their own.
L["UI_SETTINGS_DOCK_RESET"] = "Reset window position"
-- The Settings help panel's title, over how to reach the window and what it
-- does; UI_SETTINGS_DIAG below heads only the lines about what this version of
-- WoW lacks, and shows only while one of them applies.
L["UI_SETTINGS_HELP"] = "Help"
L["UI_SETTINGS_DIAG"] = "What this version of WoW does without"
L["UI_SETTINGS_AH"] = "The shopping, auctioning and cancel lists move to the auction house"
    .. " while it is open."
-- The help list's right-hand column: what each way in does, beside the command
-- itself (/bbb, /bbb help, /bbb probe, typed the same in every language) or the
-- binding's own label. Short descriptions in a list, so no closing full stop.
L["UI_SETTINGS_SLASH"] = "Open or close this window"
L["UI_SETTINGS_SLASH_HELP"] = "List every command"
L["UI_SETTINGS_KEYBINDING_LABEL"] = "Key binding"
L["UI_SETTINGS_KEYBINDING"] = "Set one in the game menu: Key Bindings, then BootyBayBroker"
L["UI_SETTINGS_PROBE"] = "Check what this version of WoW can do"
-- A CAPABILITY THIS VERSION OF WOW DOES WITHOUT, said out loud for the reason the
-- theme's two diagnostics are: a difference the player cannot see is a difference
-- they will report as a bug in this addon.
L["UI_SETTINGS_NO_ESC"] = "This version of WoW has no Escape list, so the Close button is the only"
    .. " way out."
-- `Minimap` is a FrameXML global every shipping client has carried since 1.0, so
-- this line is written for a client SHAPE rather than for a flavor — and it names
-- what is left rather than only what is gone, because a player who reads "no
-- button" and nothing else has lost the addon.
L["UI_SETTINGS_NO_MINIMAP"] = "This version of WoW has no minimap frame, so there is no minimap"
    .. " button. /bbb and a key binding still open the window."

-- ── The minimap launcher's hover (addon/UI/Window.lua) ─────────────────────
--
-- Three hints, three keys, ONE tooltip region: the launcher joins them with
-- newlines, which a FontString renders as line breaks, and hands them to
-- UI.AttachTooltip's body resolver, drawn white. One per gesture, each in the same
-- "Gesture: what it does" shape, so each opens with a capital and none closes with a
-- full stop.
L["UI_LAUNCHER_HINT_OPEN"] = "Left-click: open or close the window"
L["UI_LAUNCHER_HINT_MORE"] = "Right-click: open the settings"
L["UI_LAUNCHER_HINT_DRAG"] = "Drag: move this button around the minimap"

-- ── The five section state views (addon/UI/Window.lua) ─────────────────────
--
-- One TITLE, one BECAUSE and one NEXT per variant, and the split is the whole
-- point: the title says what the player is looking at, the reason says why it looks
-- like that, and the next step says what would change it. A single sentence trying
-- to be all three is the "something went wrong" line this product refuses to ship.
--
-- `unsupported` HAS NO NEXT STEP, deliberately: the row is muted because this
-- version of WoW cannot do the thing at all, and a next step would be offering the
-- player something to do about a call the game does not publish. `refused` says
-- what the action bar says (UI_REFUSED_TITLE above), but its reason and next step are
-- sentences on rows of their own, where the bar's are lower-case fragments spliced
-- after its title and a colon: the reason is UI_STATE_REFUSED_BECAUSE below (the
-- bar's UI_REFUSED_BECAUSE_PRESS, said on its own) and the next step is
-- UI_REFUSED_NEXT_STEP above.
L["UI_STATE_EMPTY_TITLE"] = "Nothing here yet"
L["UI_STATE_EMPTY_BECAUSE"] = "There is nothing on this list."
L["UI_STATE_LOADING_TITLE"] = "Reading"
-- No next step: the wait carries its own deadline, and a view that outlives it is
-- re-titled and says so (UI_STATE_TIMED_OUT_TITLE).
L["UI_STATE_LOADING_BECAUSE"] = "This takes a moment."
L["UI_STATE_ERROR_TITLE"] = "That could not be read"
L["UI_STATE_ERROR_BECAUSE"] = "The addon could not read what it needed."
L["UI_STATE_ERROR_NEXT"] = "Sync with the desktop app, then reload."
-- The press under an error state: it reloads the interface from the player's own
-- click, the one in-game step that reads everything again. Greyed in a fight.
L["UI_STATE_RELOAD"] = "Reload"
L["UI_STATE_UNSUPPORTED_TITLE"] = "Not available in this version of WoW"
L["UI_STATE_UNSUPPORTED_BECAUSE"] = "The addon does not offer this on this version of WoW."
-- Why a section's refused state is up, when the section names no reason of its own.
L["UI_STATE_REFUSED_BECAUSE"] = "The game blocked the addon's press."
-- The hand-off, and it is the WINDOW'S sentence rather than the dock's: the dock
-- names its own tab, this names the hole the tab left behind in the sidebar.
L["UI_STATE_EMPTY_IN_AH"] = "This list is open at the auction house."
-- Where the dock holds the list: our tab on the legacy auction house, named by its
-- caption (%s is AH_TAB_LABEL), or the list's own tab in the window beside the modern
-- house (%s is that tab's caption: Shopping, Auctioning, Cancel scan). Never that
-- window's title, since the window the player is reading carries the same one. The
-- press under it (UI_STATE_HELD_SHOW) brings that window forward on the tab; on the
-- legacy house the press (UI_STATE_HELD_SHOW_AH) puts the window away so the auction
-- house it covered, and our tab on it, are in view. UI_STATE_EMPTY_IN_AH above is the
-- sentence for a hand-off whose mount no dock can name.
L["UI_STATE_HELD_TAB"] = "This list is open on the %s tab of the auction house."
L["UI_STATE_HELD_WINDOW"] = "This list is open on the %s tab beside the auction house."
L["UI_STATE_HELD_SHOW"] = "Show the list"
L["UI_STATE_HELD_SHOW_AH"] = "Show the auction house"

-- ONE EMPTY-STATE SENTENCE PER SECTION. A player looking at an empty Cancel scan
-- and an empty Crafting queue is looking at two different facts about their own
-- account, and a shared "nothing here" would describe neither. A capital and a
-- trailing period: each is drawn as a sentence of its own under the title, never
-- after a prefix.
L["UI_SECTION_EMPTY_DASHBOARD"] = "Nothing has been recorded for this character yet."
L["UI_SECTION_EMPTY_TASKS"] = "No tasks are waiting."
L["UI_SECTION_EMPTY_SHOPPING"] = "Nothing is on your shopping list yet."
L["UI_SECTION_EMPTY_AUCTIONING"] = "Nothing is queued to post."
L["UI_SECTION_EMPTY_CANCEL"] = "You have nothing posted on this realm."
L["UI_SECTION_EMPTY_CRAFTING"] = "Nothing is in the craft queue."
L["UI_SECTION_EMPTY_MAIL"] = "Your mailbox has nothing this list is waiting for."
L["UI_SECTION_EMPTY_VENDOR"] = "Nothing is queued for a vendor."
L["UI_SECTION_EMPTY_WAREHOUSE"] = "Nothing needs moving between your bags and banks."
L["UI_SECTION_EMPTY_DESTROY"] = "Nothing is queued to be destroyed."
L["UI_SECTION_EMPTY_LEDGER"] = "Nothing has been recorded on this character yet."
L["UI_SECTION_EMPTY_SETTINGS"] = "There is nothing to set here yet."
-- AND ONE TITLE PER SECTION over that sentence, naming what there is none of: a shared
-- "Nothing here yet" made every empty list in the window look the same at a glance.
-- Titles: a capital, no closing full stop.
L["UI_SECTION_EMPTY_TITLE_DASHBOARD"] = "No history yet"
L["UI_SECTION_EMPTY_TITLE_TASKS"] = "All clear"
L["UI_SECTION_EMPTY_TITLE_SHOPPING"] = "Nothing to buy"
L["UI_SECTION_EMPTY_TITLE_AUCTIONING"] = "Nothing to post"
L["UI_SECTION_EMPTY_TITLE_CANCEL"] = "Nothing to cancel"
L["UI_SECTION_EMPTY_TITLE_CRAFTING"] = "Nothing to craft"
L["UI_SECTION_EMPTY_TITLE_MAIL"] = "Nothing to collect"
L["UI_SECTION_EMPTY_TITLE_VENDOR"] = "Nothing to trade"
L["UI_SECTION_EMPTY_TITLE_WAREHOUSE"] = "Nothing to move"
L["UI_SECTION_EMPTY_TITLE_DESTROY"] = "Nothing to destroy"
L["UI_SECTION_EMPTY_TITLE_LEDGER"] = "No records yet"
L["UI_SECTION_EMPTY_TITLE_SETTINGS"] = "Nothing to set"

-- ── The Tasks section (addon/UI/ViewTasks.lua) ──────────────────────────────
--
-- The plan's own task list in the window. A row's number and the hidden-row counts are
-- `/bbb tasks`'s own (CMD_TASKS_*); the four list states below are written for a window,
-- in sentence case and with a press where the chat line names a command. A task's kind
-- reads as the nav word of the section that works it (UI_NAV_*), so a kind and its
-- section share a word; a note reads as a note. A row's state word is the shared status
-- vocabulary (UI_STATUS_*), so "Blocked" is the same word here as in every list.
L["UI_TASKS_KIND_NOTE"] = "Note"
-- The For column when a task names no character: a dash rather than a word, because
-- the column's own heading already says what the cell is about. The column shows only
-- while some task names a character.
L["UI_TASKS_FOR_ANYONE"] = "—"
L["UI_TASKS_PICK"] = "Select a task to see where it runs. Double-click one to go there."
-- The press that opens the section working the selected task, and the presses under
-- an empty list that open the player's own lists; %s is that section's own nav word.
L["UI_TASKS_GO_TO"] = "Go to %s"
-- The column that says where a task runs or why it cannot, and the title row's count.
L["UI_TASKS_COL_DETAILS"] = "Details"
L["UI_TASKS_META_ONE"] = "%d task"
L["UI_TASKS_META_MANY"] = "%d tasks"
-- One title per list state, so "no list", "out of date", "no clock" and "empty" never
-- read as the same thing at a glance.
L["UI_TASKS_TITLE_NONE"] = "No task list yet"
L["UI_TASKS_TITLE_EXPIRED"] = "Your task list is out of date"
L["UI_TASKS_TITLE_NO_CLOCK"] = "Waiting for the game's clock"
L["UI_TASKS_TITLE_EMPTY"] = "Your task list is empty"
L["UI_TASKS_TITLE_NO_LANE"] = "No task lists here"
-- A standalone install waits on no delivery, so its title has no "yet".
L["UI_TASKS_TITLE_STANDALONE"] = "No task list"
-- Each state's reason and next step. UI_TASKS_NONE waits on the desktop app and is said
-- only where one writes this install; a standalone install and a client with no task
-- lane get their own sentence. %s in UI_TASKS_EXPIRED_AT is a clock ("14:05") or a
-- short date and a clock ("Sep 03 14:05").
L["UI_TASKS_NONE"] = "The desktop app has not delivered a task list to this computer yet."
L["UI_TASKS_NONE_NEXT"] = "Once it has, reload the interface to load it."
L["UI_TASKS_NONE_STANDALONE"] = "Task lists come from the desktop app, which is not connected to this addon."
L["UI_TASKS_NONE_NO_LANE"] = "Task lists are not available on this version of WoW."
L["UI_TASKS_EXPIRED"] = "It has expired."
L["UI_TASKS_EXPIRED_AT"] = "It expired at %s."
L["UI_TASKS_EXPIRED_NEXT"] = "The desktop app fetches a new one; reload the interface to load it."
L["UI_TASKS_NO_CLOCK"] = "The game has not given a time yet, so the task list cannot be shown."
L["UI_TASKS_EMPTY"] = "Nothing on it is for this account right now."
-- The press that reloads the interface from the player's own click, and the line over
-- the presses that open the player's own lists.
L["UI_TASKS_RELOAD"] = "Reload now"
L["UI_TASKS_OWN_LISTS"] = "Your shopping lists, posting rules and crafting queue work without one."
-- The window a task needs, as a noun (a row that can run there now) and as what to do
-- (a row waiting on it). Whole phrases, so each language keeps its own article and case.
L["UI_TASKS_PLACE_AH"] = "Auction house"
L["UI_TASKS_PLACE_MAILBOX"] = "Mailbox"
L["UI_TASKS_PLACE_MERCHANT"] = "Merchant window"
L["UI_TASKS_PLACE_BANK"] = "Bank"
L["UI_TASKS_PLACE_PROFESSION"] = "Profession window"
L["UI_TASKS_OPEN_AH"] = "Open the auction house"
L["UI_TASKS_OPEN_MAILBOX"] = "Open a mailbox"
L["UI_TASKS_OPEN_MERCHANT"] = "Talk to a merchant"
L["UI_TASKS_OPEN_BANK"] = "Open your bank"
L["UI_TASKS_OPEN_PROFESSION"] = "Open the profession window"
-- The Details cell for a task with no window, a note, and an acknowledged note.
L["UI_TASKS_DETAIL_ANYWHERE"] = "Anywhere"
L["UI_TASKS_DETAIL_NOTE"] = "Read it, then acknowledge"
L["UI_TASKS_DETAIL_ACKED"] = "Acknowledged"
-- A blocked row's Details cell: a few words for the choke's refusal. The whole sentence
-- (LOGISTICS_BLOCKED_*) is the selected row's state line.
L["UI_TASKS_WHY_CHARACTER"] = "Another character's task"
L["UI_TASKS_WHY_REALM"] = "Another realm's task"
L["UI_TASKS_WHY_COMBAT"] = "In combat"
L["UI_TASKS_WHY_STALE"] = "Task list out of date"
L["UI_TASKS_WHY_OFF"] = "Switched off in the addon"
L["UI_TASKS_WHY_UNSUPPORTED"] = "Not on this version of WoW"
L["UI_TASKS_WHY_NEUTRAL"] = "At a neutral auction house"
L["UI_TASKS_WHY_OTHER"] = "Cannot run here"
-- The selected row's state line, after its state word and a colon. A blocked row's
-- sentence is the eligibility choke's own (LOGISTICS_BLOCKED_*); UI_TASKS_BLOCKED_BECAUSE
-- is for a refusal that sentence set does not cover. A row waiting on a shut window says
-- which, one whole fragment per window (UI_TASKS_QUEUED_*), so no noun is spliced into a
-- frame; UI_TASKS_QUEUED_BECAUSE is for a window none of them names.
L["UI_TASKS_READY_BECAUSE"] = "this task can run now from the %s section."
L["UI_TASKS_QUEUED_AH"] = "it runs once the auction house is open."
L["UI_TASKS_QUEUED_MAILBOX"] = "it runs once a mailbox is open."
L["UI_TASKS_QUEUED_MERCHANT"] = "it runs while you talk to a merchant."
L["UI_TASKS_QUEUED_BANK"] = "it runs once your bank is open."
L["UI_TASKS_QUEUED_PROFESSION"] = "it runs once the profession window is open."
L["UI_TASKS_QUEUED_BECAUSE"] = "it runs once its window is open."
L["UI_TASKS_BLOCKED_BECAUSE"] = "this task cannot run here."
L["UI_TASKS_WAITING_BECAUSE"] = "a note on your task list; press Acknowledge once you have read it."
-- A done note's two sentences, by where the answer is: still on this device, where the
-- next reload or logout hands it to the desktop app, or already delivered by it.
L["UI_TASKS_DONE_BECAUSE"] = "acknowledged; reload or log out to sync it."
L["UI_TASKS_DONE_SYNCED_BECAUSE"] = "acknowledged; the desktop app has synced it."

-- ── The dock (addon/UI/AHDock.lua) ─────────────────────────────────────────
--
-- FOUR TAB CAPTIONS AND ONE TOGGLE. The three surface captions are the DOCK'S OWN
-- and are read only while that surface has not registered a tab caption of its own
-- through UI.RegisterDockSurface: a registered surface carries its own pair and
-- wins, so the sidebar row and the dock tab for one list cannot describe it in two
-- different words once the owning story lands. They match the sidebar's nav rows
-- byte for byte today for exactly that reason.
--
-- Title Case, unlike the section sentences above: these are captions on a tab, not
-- reasons under a title.
L["UI_DOCK_TAB_STATUS"] = "Status"
L["UI_DOCK_TAB_SCAN"] = "Scan"
L["UI_DOCK_TAB_SHOPPING"] = "Shopping"
L["UI_DOCK_TAB_AUCTIONING"] = "Auctioning"
L["UI_DOCK_TAB_CANCEL"] = "Cancel scan"
-- The companion mount's toggle, drawn beside the auction house window's own tab row.
-- It carries the ADDON'S NAME rather than a verb because every neighbour in that row
-- is a noun the player reads as a place; the key is named for where the button puts
-- the lists rather than for the word on it. Untranslated on purpose — a product name
-- is the same string in every locale.
L["UI_DOCK_IN_AH"] = "BootyBayBroker"
-- The same toggle on the LEGACY auction house's row, where the player kept a separate
-- window: that row already ends in this addon's own "BootyBay" tab (AH_TAB_LABEL), so
-- this one is named for what its window holds (buying through the shopping lists,
-- selling through auctioning and the cancel scan). A noun the player reads as a place,
-- like its neighbours; a tab caption, so no full stop.
L["UI_DOCK_IN_AH_LEGACY"] = "Buying and selling"

-- ── The Forever scan section (the dock's own surface) ─────────────────
--
-- The one dock tab whose CONTENT this addon's dock draws itself, on the clients whose
-- scan lane is the modern house's whole-market replicate: WoW Forever, and MoP Classic
-- on a realm running the modern house. Neither has a legacy auction house to hang
-- AuctionTab.lua's panel on — the panel that holds "Scan now", the progress band and
-- the last-scan line on the legacy house — so a player at an auctioneer had nothing of
-- ours to press. These are that panel's sentences, in the dock.
--
-- SENTENCE CASE AND NO TRAILING PERIOD on the three status lines: they are readings
-- under a button, the same shape the panel's own band uses (AH_TAB_IDLE_*), and a
-- period on a two-word reading reads as a chat line that wandered onto a surface.
-- The hint and the tooltip DO carry one — they are prose.
--
-- NOT SHARED WITH THE AH_TAB_* BLOCK ABOVE, deliberately. Those describe a crawl over
-- a legacy house that reads pages; these describe one whole-market answer that either
-- arrives or does not. Two clients, two vocabularies, and a shared key would have to
-- be true of both.
L["UI_DOCK_SCAN_TITLE"] = "WoW Forever auction house scan"
-- The same section on MoP Classic's modern house, which is not Forever and must not be
-- titled as if it were.
L["UI_DOCK_SCAN_TITLE_CLASSIC"] = "Auction house scan"
L["UI_DOCK_SCAN_NOW"] = "Scan now"
L["UI_DOCK_SCAN_TIP"] = "Asks this auction house for every listing at once. Leave the"
    .. " window open until it finishes."
-- The scan section's STATE LINE titles: a glyph in the state's tone, one of these in
-- the player's words, and the lane's own sentence (the keys below) under it. A title,
-- so no full stop. UNAVAILABLE is a limit of the game or the realm (muted), OFF and
-- SETUP a lane the player can reopen, NEUTRAL a goblin house that is not scanned.
L["UI_DOCK_SCAN_STATE_READY"] = "Ready to scan"
L["UI_DOCK_SCAN_STATE_RUNNING"] = "Scanning"
L["UI_DOCK_SCAN_STATE_WAITING"] = "Waiting to scan"
L["UI_DOCK_SCAN_STATE_PARTIAL"] = "Scan incomplete"
L["UI_DOCK_SCAN_STATE_STOPPED"] = "Scan stopped"
L["UI_DOCK_SCAN_STATE_UNAVAILABLE"] = "Scans are not available here"
L["UI_DOCK_SCAN_STATE_OFF"] = "Scans are off"
L["UI_DOCK_SCAN_STATE_SETUP"] = "Waiting for the desktop app"
L["UI_DOCK_SCAN_STATE_NEUTRAL"] = "Neutral auction house"
-- The four live phases. READING carries the count the lane has banked and the total
-- the auction house advertised, with the noun on the total through the shared
-- ListingPhrase, so the grouping and the plural match chat's.
L["UI_DOCK_SCAN_IDLE"] = "Press Scan now to read every listing in this auction house."
L["UI_DOCK_SCAN_WAITING"] = "The auction house has not allowed a scan yet."
L["UI_DOCK_SCAN_ASKED"] = "Waiting for the auction house to answer."
L["UI_DOCK_SCAN_READING"] = "Read %s of %s."
-- The settled verdicts, one per stop reason the replicate lane can end on. A
-- reason this list does not know falls back to the idle sentence rather than being
-- narrated by a guess, so a record written by a future version cannot be described
-- wrongly here.
L["UI_DOCK_SCAN_DONE"] = "Scan complete"
L["UI_DOCK_SCAN_REFUSED"] = "The game refused the scan request. Try again after a reload."
L["UI_DOCK_SCAN_NO_API"] = "This version of WoW does not provide the auction house scan"
    .. " call."
-- The timed-out verdict is SCANMSG_ANSWER_TIMEOUT above rather than a key of its own:
-- the lane prints that sentence to a player who asked for the scan and the section
-- shows it to one who did not, and two wordings would be two accounts of one visit.
L["UI_DOCK_SCAN_DROPPED"] = "The auction house dropped the request. Try again in a few"
    .. " minutes."
L["UI_DOCK_SCAN_PARTIAL"] = "The game could not read some listings."
-- The OTHER partial, and the two are told apart by whose limit stopped the scan: above
-- the game could not answer for some listings, here it answered for all of them and
-- the addon's own export ceiling refused the rest (40,000 rows off Forever). No "try
-- again" — nothing the player does makes a market smaller than it is. Both stand under
-- the "Scan incomplete" title, so a partial scan is never read as a whole one.
L["UI_DOCK_SCAN_CAPPED"] = "Stopped at this addon's listing limit. The auction house holds"
    .. " more than one scan can save."
-- The Scan now button's reason while the account's whole-market allowance is spent
-- (ReplicateScan.lua's allowanceWait). The countdown itself is SCANMSG_REPLICATE_WAIT,
-- the lane's own sentence, on the line above the button; the hover says the rule.
L["UI_DOCK_SCAN_WAIT_REASON"] = "The auction house allows one whole-market scan every 15"
    .. " minutes."
-- The sweep this house last banked, which is a different question from the phase
-- above: the phase is about this visit, this is about the scan the store holds. "Last
-- scan", NOT the legacy panel's "Last saved scan" (AH_TAB_LAST_SCAN): the store reaches
-- disk at the next reload, and this section's save sentence (UI_DOCK_SCAN_SAVE_HINT,
-- with Save now beside it) says so one row down, so "saved" here contradicted it. The
-- never line says FINISHED for the reason AH_TAB_LAST_SCAN says saved: it sits under a
-- running scan, which has not banked yet, and must stay true there.
L["UI_DOCK_SCAN_LAST"] = "Last scan: %s, %s"
L["UI_DOCK_SCAN_LAST_NEVER"] = "No finished scan of this auction house yet."
-- The flush rule, shown only over a sweep this session reached and has not written out
-- yet, beside the Save now press (BBB:RequestSync, the panel's Sync now) that reloads
-- from the player's own click. It names no sync and not where a scan goes after it
-- (owner 2026-09-25), so one sentence serves both kinds of install.
L["UI_DOCK_SCAN_SAVE_HINT"] = "This scan is saved when you reload or log out."
L["UI_DOCK_SCAN_SAVE"] = "Save now"
L["UI_DOCK_SCAN_SAVE_TIP"] = "Reloads your interface to save this scan now."
-- What a scan does for a Forever player, whose prices carry no expiry: the scan-fresh
-- source prices the tooltip and the bag line on this realm. No window, no figure.
L["UI_DOCK_SCAN_REWARD_FOREVER"] = "A finished scan prices your item tooltips and bags on"
    .. " this realm."

-- ── `/bbb verify`, the action-capability readout (addon/Verify.lua) ─────────
--
-- The sibling of the probe block above, and held to the same contract: NOTHING the
-- readout prints inside these templates is translated. The owner pastes a run into
-- an in-client checklist and a later reader diffs two of them, so `yes`, `ok`,
-- `legacy` and `not_loaded` have to mean the same thing in every locale — a token
-- is not a sentence. What IS translated is the frame around the tokens: the header,
-- the noun that leads each block, and the two closing lines a player reads.
--
-- FIVE OF THESE ARE ONE-SLOT WRAPPERS over a packed run of `name=verdict` cells,
-- and one is a two-slot row whose first slot is the family name. The split is not
-- cosmetic: a block of fixed arity can carry its values inline (the generation line
-- does), while a block whose length depends on how many families registered, how
-- many refusals were seen or which lanes exist has to be packed to a byte ceiling
-- and wrapped — and a wrapped line keeps its own noun so a transcriber reading the
-- second half never has to look upward to know what a cell belongs to.
L["VERIFY_HEADER"] = "Action verify: it reads this client and changes nothing."
L["VERIFY_IDENTITY"] = "identity: %s"
L["VERIFY_GENERATION"] = "auction generation: %s (evidence: %s)"
L["VERIFY_PLAN"] = "task list: %s"
L["VERIFY_LANES"] = "lanes: %s"
L["VERIFY_ADAPTER_ROW"] = "%s: %s"
L["VERIFY_REFUSAL_ROW"] = "refusals: %s"
-- Not redundant with the count the row carries, and the release gate is why: the
-- client frequently blames a third party for our own taint, so "other addons: 3"
-- gives a gate asking for a refusal observed FOR THE ATTEMPTED ACTION no evidence
-- at all. The names and the actions are the evidence.
L["VERIFY_FOREIGN_REFUSAL_ROW"] = "other addons: %s"
-- The fresh-install state, said once rather than as fourteen identical rows: every
-- family reads as absent until an action file registers, and a wall of rows saying
-- the same thing is exactly what a transcriber cannot read off a chat frame.
L["VERIFY_NO_ADAPTERS"] = "No action adapter has registered on this client; every family reads as absent."
-- SavedVariables flush only on /reload, logout or quit, so the claim names what has
-- to happen for the record to exist on disk — the same rule the probe's two closing
-- lines follow, for the same reason.
L["VERIFY_RECORDED"] = "Copy the lines above into the in-client checklist; /reload or log out also writes them to"
    .. " SavedVariables."
L["VERIFY_NOT_RECORDED"] = "Copy the lines above into the in-client checklist. This client could not store the record."

-- ── The auction-house coordinator (addon/AHCoordinator.lua) ─────────────────
--
-- SEVEN SENTENCES FOR ONE REFUSAL VOCABULARY. `BBB:AHReady()` answers a token from
-- a closed set of six, and every surface that arbitrates through the coordinator —
-- shopping, auctioning, the cancel scan — has to explain the same six refusals. One
-- home for them is what stops three surfaces minting three ways to say "you are in
-- combat", which is exactly how a player comes to believe two of them are different
-- states. The seventh is the yield line, and it is deliberately ANONYMOUS:
-- `hooksecurefunc` carries no caller identity, so "another search is running" is the
-- strongest claim this addon may make about who holds the slot — the same rule the
-- scanner's own yield copy already follows, in the same words.
L["AHC_NOT_READY_AH_CLOSED"] = "open the auction house first"
L["AHC_NOT_READY_COMBAT"] = "not while you are in combat"
L["AHC_NOT_READY_THROTTLED"] = "the auction house is throttling; waiting for a turn"
L["AHC_NOT_READY_GENERATION"] = "this client's auction house is one this addon cannot identify"
L["AHC_NOT_READY_DISABLED"] = "auction-house actions are switched off"
L["AHC_NOT_READY_UNSUPPORTED"] = "this client does not support auction-house actions"
L["AHC_WAITING_FOREIGN"] = "waiting: you or another addon is searching"

-- ── The targeted search adapters (addon/AHSearch.lua) ───────────────────────
--
-- TEN SENTENCES, AND SEVEN OF THEM ARE REFUSALS. That ratio is the design rather
-- than an accident: a per-item search is one client call, and almost everything that
-- can go wrong with it goes wrong as something the surface would otherwise SAY.
--
-- The three coverage lines are the ones to read together. "checked all N listings"
-- is the only one that licenses the sold-out sentence beneath it; "checked N of M"
-- needs an M the client actually gave us (`numTotal`'s own scope is [H], so an
-- absent or impossible one falls through); and "checked the first N listings" is
-- where both of those fail to — deliberately the weakest claim, because reporting a
-- 200-row sample of a 135,780-row realm as the market is a false statement on a
-- surface the player spends money from.
--
-- The bid-only variant of the sold-out line exists for the same reason: on Classic
-- realms an item is often listed only at bid, and "nothing at or below your cap"
-- with no further word would be a partial truth about an item demonstrably on the
-- auction house.
L["AH_SEARCH_ITEM_INFO_UNAVAILABLE"] =
    "the game has not loaded this item yet; try again in a moment"
L["AH_SEARCH_ITEM_KEY_AMBIGUOUS"] =
    "the auction house search cannot tell this item's variants apart; use the auction house"
    .. " window"
L["AH_SEARCH_SHAPE_UNVERIFIED"] =
    "the auction house answered in a way this addon has not seen before; use the auction"
    .. " house's own search"
L["AH_SEARCH_NAME_TOO_LONG"] =
    "this item's name is too long to search for from here; try the auction house's own search"
L["AH_SEARCH_OWN_ONLY"] = "every listing for this item is your own"
L["AH_SEARCH_CLIENT_ERROR"] =
    "the game answered with numbers this addon cannot compare exactly"
L["AH_SEARCH_DISABLED"] = "auction-house searching is switched off"
L["AH_SEARCH_CHECKED_ALL"] = "checked all %d listings"
L["AH_SEARCH_CHECKED_OF"] = "checked %d of %d listings"
L["AH_SEARCH_CHECKED_SOME"] = "checked the first %d listings"
L["AH_SEARCH_CHECKED_ONLY_ONE"] = "checked the only listing"
L["AH_SEARCH_CHECKED_FIRST_ONE"] = "checked the first listing"
L["AH_SEARCH_SOLD_OUT"] = "nothing at or below your max price right now"
L["AH_SEARCH_SOLD_OUT_BID_ONLY"] =
    "nothing at or below your max price (%d bid-only listings not shown; guided buying buys at"
    .. " buyout)"
L["AH_SEARCH_SOLD_OUT_BID_ONLY_ONE"] =
    "nothing at or below your max price (%d bid-only listing not shown; guided buying buys at"
    .. " buyout)"

-- ── The post family's write half (addon/AHPost.lua) ─────────────────────────
--
-- One sentence per refusal the post adapter can reach, and each of them is what a
-- row says INSTEAD of a price: the lane never fails silently, so every word in
-- BBB.AH_POST_BLOCK_REASONS has a line here and the suite fails when one does not.
L["AH_POST_BLOCK_ADAPTER_DISABLED"] = "posting is switched off"
L["AH_POST_BLOCK_ADAPTER_UNSUPPORTED"] = "the game does not let this addon post"
L["AH_POST_BLOCK_WRONG_GENERATION"] =
    "this realm's auction house is not the one this post was prepared for"
L["AH_POST_BLOCK_WRONG_CHARACTER"] = "this post was selected for another character"
-- The same refusal with the character named, for the row that has room for it.
L["AH_POST_BLOCK_WRONG_CHARACTER_NAMED"] = "this post was selected for %s"
L["AH_POST_BLOCK_IN_COMBAT"] = "not while you are in combat"
L["AH_POST_BLOCK_CLIENT_REFUSED"] = "the game refused this post"
L["AH_POST_BLOCK_ITEM_ABSENT"] = "that item is not in your bags"
L["AH_POST_BLOCK_QTY_SHORT"] = "your bags hold fewer than this post needs"
L["AH_POST_BLOCK_VARIANT_UNRESOLVED"] =
    "the game has not said yet which version of that item this is"
L["AH_POST_BLOCK_CURSOR_STUCK"] = "your cursor is holding something; drop it first"
L["AH_POST_BLOCK_STAGING_MISMATCH"] =
    "the auction house is holding something else; nothing was posted"
L["AH_POST_BLOCK_INSUFFICIENT_FUNDS"] = "you cannot cover this auction's deposit"
L["AH_POST_BLOCK_VALIDATION_FAILED"] = "this task is not postable"
L["AH_POST_BLOCK_ACTION_BLOCKED"] =
    "the game blocked this action; it may not be allowed here"
L["AH_POST_BLOCK_ACTION_FORBIDDEN"] = "the game refused this action for this addon"
L["AH_POST_BLOCK_AWAITING_CONFIRMATION"] =
    "the game wants a second confirmation; click again to post"
-- The legacy house answered a post with its own warning (the maintenance
-- countdown). The lane never acknowledges that warning for the player, so it stops
-- and points at the window where the client's own Accept works.
L["AH_POST_BLOCK_CLIENT_WARNING"] =
    "the auction house warned about posting right now, so nothing was posted; post it in the"
    .. " auction house's own window to accept the warning"
-- A caged battle pet auctions as the Pet Cage item, so one id is thousands of
-- animals: the lane refuses rather than posting the wrong species.
L["AH_POST_BLOCK_CAGED_PET"] = "caged pets are not supported yet; post them by hand"
-- The floor refusal is a SKIP, not a block: the row is not unexecutable, the price
-- moved under the minimum the player set.
L["AH_POST_SKIP_BELOW_MIN"] = "the price this would post at is under your min price"
-- The one refusal that changed the player's bags before it happened. It follows the
-- refusal's own sentence as a clause of its own (AUC_STATUS_JOIN), so it stands alone.
L["AH_POST_SPLIT_STRANDED"] = "part of a stack was split off for this post and not used"
-- ── The post QUEUE (the same file's second half) ────────────────────────────
--
-- SIX WAITING STATES, AND NOT ONE OF THEM IS A REFUSAL. A row that is deferred
-- will price itself: on focus, when another row releases the stock it is holding,
-- when the client answers with the item's data, when the sweep finishes, or on the
-- next auction-house visit. They are separate from the block words above because a
-- player acts on them differently — "wait" and "this cannot be posted" are the two
-- states a single vocabulary would have blurred.
L["AH_POST_DEFER_NOT_PRICED"] = "not priced yet"
L["AH_POST_DEFER_RESERVED"] = "another row in this queue is holding these"
L["AH_POST_DEFER_ITEM_DATA"] = "the game has not loaded this item yet"
L["AH_POST_DEFER_SCAN_RUNNING"] = "a market scan is running; it finishes first"
L["AH_POST_DEFER_BUDGET_SPENT"] =
    "this visit's searches are spent; close and reopen the auction house"
L["AH_POST_DEFER_PRICE_STALE"] = "re-checking the price"
L["AH_POST_DEFER_OWNED_UNREAD"] = "reading your auctions to check your posting cap"
-- The undercut arithmetic's own refusal: a read that cannot support it BLOCKS
-- rather than approximating, because undercutting a number nobody read is how a
-- poster walks their own price down.
L["AH_POST_BLOCK_LOWEST_UNKNOWN"] =
    "the whole market could not be read; nothing was undercut"
-- What the observation window concluded. `unknown` is the EXPECTED outcome on a
-- legacy client, which publishes no per-action result signal at all, so its words
-- say what to do rather than implying something went wrong.
L["AH_POST_OUTCOME_CONFIRMED"] = "Listed"
L["AH_POST_OUTCOME_FAILED"] = "the game refused the post; nothing was listed"
L["AH_POST_OUTCOME_UNKNOWN"] = "the post could not be confirmed; check your auctions"
-- The three differences a revalidation can find. Each is confirmed on its OWN
-- fresh click, so each carries the number that click is agreeing to.
L["AH_POST_DIFF_SHORTFALL"] = "post %d instead of %d"
L["AH_POST_DIFF_PRICE_MOVED"] = "the price moved to %s each"
L["AH_POST_DIFF_CAP_REDUCED"] = "your posting cap allows %d more"
-- The visit's SHARED search budget, which the cancel lane spends from too.
L["AH_POST_SEARCHES_LEFT"] = "%d searches left this visit"
-- The plan choke's own words, rendered VERBATIM by the queue rather than folded
-- into one bucket. Only the ones neither the adapter's table nor the action
-- registry's already has a sentence for live here.
L["AH_POST_ROW_WRONG_REALM"] = "this post belongs to another realm and faction"
L["AH_POST_ROW_SCHEMA_UNSUPPORTED"] = "this task list is newer than this addon; update it"
L["AH_POST_ROW_REVALIDATION_DIFF"] = "something changed; check the difference before posting"
L["AH_POST_ROW_THROTTLED"] = "the auction house is busy; try again in a moment"
L["AH_POST_ROW_CAP_EXCEEDED"] = "your posting cap for this item is already full"
L["AH_POST_ROW_TASK_LISTED"] = "listed in full; nothing left to post"
-- ── The cancel-scan lane (addon/AHCancel.lua) ───────────────────────────────
--
-- SIX VERDICTS AND SEVEN REFUSALS, and they are separate vocabularies because they
-- answer different questions: a verdict says what the lane found out about one of
-- YOUR listings, a refusal says why the lane could not look. A single set would
-- have let "we could not check this" render in the column where "you are top
-- listed" belongs, which is the one confusion that costs a sale.
--
-- The verdicts are deliberately WORDS RATHER THAN NUMBERS. A row that is not the
-- one in flight renders its verdict and the player's own price and nothing else, so
-- "top listed" has to carry the whole meaning of "somebody else is dearer than you"
-- without naming what they are asking.
L["AHCANCEL_DISABLED"] = "cancel scanning is switched off"
L["AHCANCEL_UNSUPPORTED"] =
    "this version of WoW cannot cancel auctions from an addon; cancel them in the auction"
    .. " house's own window"
L["AHCANCEL_OWNED_STALE"] =
    "reading your auctions; the scan starts when the list arrives"
L["AHCANCEL_OWNED_UNREADABLE"] =
    "your auction list could not be read; nothing was scanned"
L["AHCANCEL_NO_ITEMS"] = "none of your listings is on this task's item list"
L["AHCANCEL_BUDGET_SPENT"] =
    "this visit's searches are spent; close and reopen the auction house to scan the rest"
L["AHCANCEL_VISIT_QUERY"] =
    "still waiting for the auction house to send your listings"
L["AHCANCEL_VERDICT_PROPOSE"] = "undercut"
L["AHCANCEL_VERDICT_TOP"] = "top listed"
L["AHCANCEL_VERDICT_THRESHOLD"] = "undercut by less than your threshold"
L["AHCANCEL_VERDICT_ABOVE_MIN"] = "at or above your min price"
L["AHCANCEL_VERDICT_NOT_EXPIRING"] = "not expiring yet"
L["AHCANCEL_VERDICT_UNAVAILABLE"] = "this listing could not be checked"
L["AHCANCEL_RESCAN_REQUIRED"] =
    "your listings moved when that auction was cancelled; scan again for the rest"
-- ── The cancel lane's WRITE half (addon/AHCancel.lua, ES-AUC-11) ────────────
--
-- TWELVE REFUSALS AND TWO COST SENTENCES, and the split is the whole design. A
-- cancel is one client call, everything before it is a fact the surface has to SAY,
-- and the two generations know different things about what the click costs: modern
-- publishes `GetCancelCost`, which is non-zero exactly when the auction has a bid,
-- while on the classic economy the deposit is simply forfeited and the deposit
-- actually paid is not readable back from an owned row. So one sentence carries a
-- number and the other carries none, rather than both pretending to.
--
-- `AH_CANCEL_BLOCK_INDEX_MISMATCH` is the one a player will see most on a legacy
-- realm and the one that is doing the most work: a legacy cancel addresses a
-- POSITION in a list the server rebuilds, so an owner list that moved between the
-- scan and the click is a click that would cancel the wrong stack.
L["AH_CANCEL_BLOCK_ADAPTER_DISABLED"] = "cancelling is switched off"
L["AH_CANCEL_BLOCK_ADAPTER_UNSUPPORTED"] =
    "the game does not let an addon cancel auctions; cancel it in the auction house's own"
    .. " window"
L["AH_CANCEL_BLOCK_WRONG_GENERATION"] =
    "this realm's auction house is not the one this cancel was prepared for"
L["AH_CANCEL_BLOCK_WRONG_CHARACTER"] = "this cancel was selected for another character"
L["AH_CANCEL_BLOCK_WRONG_CHARACTER_NAMED"] = "this cancel was selected for %s"
L["AH_CANCEL_BLOCK_IN_COMBAT"] = "not while you are in combat"
L["AH_CANCEL_BLOCK_CLIENT_REFUSED"] = "the game refused this cancel"
L["AH_CANCEL_BLOCK_VALIDATION_FAILED"] = "this task is not cancellable"
L["AH_CANCEL_BLOCK_REVALIDATION_DIFF"] =
    "this listing changed since it was scanned; nothing was cancelled"
L["AH_CANCEL_BLOCK_INDEX_MISMATCH"] =
    "your auction list moved; scan again before cancelling"
L["AH_CANCEL_BLOCK_ITEM_ABSENT"] = "that auction is no longer on your list"
L["AH_CANCEL_BLOCK_ACTION_BLOCKED"] =
    "the game blocked this action; it may not be allowed here"
L["AH_CANCEL_BLOCK_ACTION_FORBIDDEN"] = "the game refused this action for this addon"
L["AH_CANCEL_BLOCK_RECEIPT_QUEUE_FULL"] =
    "your cancel log is full; /reload before cancelling more"
L["AH_CANCEL_COST_FORFEIT"] = "cancelling forfeits the deposit"
L["AH_CANCEL_COST_WITH_BID"] = "cancelling costs %s: this auction has a bid"
-- ── The guided-buying core (addon/AHBuy.lua) ────────────────────────────────
--
-- SIXTEEN REFUSALS AND FOUR OUTCOMES, and the ratio is the design: a purchase is
-- one client call and everything that can go wrong before it is something the
-- surface has to SAY. Section 9.6's ten checks each answer one of these words, the
-- first failure wins, and a refusal a surface cannot render is a click the player
-- watched do nothing without being told why.
--
-- Three of them are worth reading together, because they are the ones a player
-- will actually meet. AH_BUY_WRONG_PAGE is the legacy client's own paging: the
-- browse frame holds ONE page, the ranked winner may be on another, and one press
-- loads it rather than the addon buying whatever sits at that index on the page
-- that IS loaded. AH_BUY_OVER_DELIVERY is a confirmation rather than a refusal —
-- a legacy stack is indivisible, so a task for ten units facing only twenty-stacks
-- would otherwise be permanently unfulfillable. And AH_BUY_UNCONFIRMED is the
-- legacy lane's EXPECTED outcome, not its failure: the client publishes no success
-- event, so "we could not confirm" is what honestly happened, and the press
-- beneath it (AH_BUY_TRY_AGAIN) is the only branch that neither strands a failed
-- purchase nor invites the player to pay twice for one that worked.
L["AH_BUY_PLAN_STALE"] = "your task list changed; the desktop app fetches a fresh one; /reload picks it up"
L["AH_BUY_NOT_AVAILABLE_HERE"] = "this task belongs to another realm or another character"
-- A plan auction task refused at a neutral (goblin) auction house: the player is on the
-- task's own realm, faction and character, and the house in front of them is the
-- neutral market, which no task is scoped to. Said on the post row, the auctioning bar
-- and the buy lane's refusal (Bridge.lua WorkflowNeutralHouseText).
L["AH_TASK_NEUTRAL_HOUSE"] = "this auction house is a neutral one;"
    .. " the task is for your faction's house"
L["AH_BUY_DISABLED"] = "guided buying is turned off"
L["AH_BUY_UNSUPPORTED"] = "buying is not supported here"
-- A buy block asking for a bid: every lane buys at buyout, so it is refused.
L["AH_BUY_BID_UNSUPPORTED"] = "this task asks for a bid, and guided buying buys only at buyout"
-- A block the server compiled `blocked`: one sentence per diagnosis it names,
-- and one for a reason this build does not know.
L["AH_BUY_NOT_BUYABLE_QTY"] = "this task sets no quantity, so nothing is bought for it"
L["AH_BUY_NOT_BUYABLE_CAP"] = "this task has no max price to buy under, so nothing is bought for it"
L["AH_BUY_NOT_BUYABLE"] = "nothing can be bought for this task"
L["AH_BUY_AH_CLOSED"] = "open the auction house first"
L["AH_BUY_COMBAT"] = "not while you are in combat"
L["AH_BUY_WRONG_GENERATION"] =
    "this realm's auction house is not the one this attempt spoke to"
L["AH_BUY_WRONG_PAGE"] = "load page %d to buy this listing"
-- The same refusal on a build whose page tracker never installed. Its own sentence
-- because AH_BUY_WRONG_PAGE names a press that would not help there.
L["AH_BUY_PAGE_UNTRACKED"] = "the game will not say which page the auction house"
    .. " is showing, so buying from the list is off here"
-- And the third reading of the same question: the tracker is installed and has
-- watched no query yet, so no page number is honest. A search is the press that
-- fires it, which is why this sentence names one rather than a page.
L["AH_BUY_PAGE_UNKNOWN"] = "search again so the page is known"
L["AH_BUY_LISTING_MOVED"] = "that listing changed while you were reading it; search again"
L["AH_BUY_OWN_AUCTION"] = "that listing is your own"
L["AH_BUY_OVER_DELIVERY"] = "this buys %d; you asked for %d more"
L["AH_BUY_CAP_EXCEEDED"] = "that costs more than your max price allows"
L["AH_BUY_CAP_EXCEEDED_TOTAL"] = "this costs %s, more than the %s you set for the whole purchase"
L["AH_BUY_CAP_STALE"] = "your max price has not been refreshed lately; check it before you buy"
L["AH_BUY_INSUFFICIENT_FUNDS"] = "you do not have enough gold for this"
L["AH_BUY_INSUFFICIENT_FUNDS_NAMED"] = "this costs %s and you have %s"
L["AH_BUY_COPPER_PRECISION"] = "the game accepts only whole silver for this purchase"
L["AH_BUY_THROTTLED"] = "the auction house is busy; try again in a moment"
L["AH_BUY_CLIENT_ERROR"] =
    "the game answered with numbers this addon cannot compare exactly"
L["AH_BUY_CONFIRMED"] = "bought"
L["AH_BUY_PROTECTION_REFUSED"] =
    "the game refused the action; it is not supported here"
L["AH_BUY_UNCONFIRMED"] = "the purchase could not be confirmed; check your bags and mail"
L["AH_BUY_TRY_AGAIN"] = "I checked my bags and mail — try again"
-- The same state where the attempt is ANOTHER character's at this market: the task
-- waits on it, but only that character's bags and mail can settle it, so no press
-- follows. %s is that character's name.
L["AH_BUY_UNCONFIRMED_ELSEWHERE"] = "waiting on a purchase by %s that could not be confirmed; check that character's bags and"
    .. " mail"
L["AH_BUY_UNCONFIRMED_ELSEWHERE_UNNAMED"] = "waiting on another character's purchase that could not be confirmed; check that"
    .. " character's bags and mail"
-- ── The modern house's own words (addon/AHBuy.lua, the commodity two-stage) ──
--
-- A commodity purchase is TWO clicks with a server round trip between them, and
-- every sentence below is something that can happen inside that gap. They read as
-- a set: the first pair is the quantity solve refusing before anything starts, the
-- middle four are the quote's own life — no price, not ready yet, a price that
-- moved, a price that aged out — and the last three are the player's own two
-- presses arriving in an order the client cannot answer.
--
-- AH_BUY_QUOTE_CHANGED is the one worth reading twice: the addon never confirms at
-- a figure the player has not seen, so a server re-quote between the clicks shows
-- BOTH numbers and waits for a fresh press rather than paying the new one.
L["AH_BUY_OVER_CAP_ONLY"] = "nothing at or below your max price right now"
L["AH_BUY_NOTHING_REMAINING"] = "you have already bought everything this task asked for"
L["AH_BUY_QUOTE_UNAVAILABLE"] = "the game did not quote a price for that quantity"
L["AH_BUY_THROTTLE_NOT_READY"] =
    "the auction house is still catching up; the button arms itself"
L["AH_BUY_QUOTE_CHANGED"] = "the price moved from %s to %s; check it before you confirm"
L["AH_BUY_QUOTE_CHANGED_UNNAMED"] = "the price changed; check it before you confirm"
L["AH_BUY_QUOTE_EXPIRED"] = "that quote expired; start the purchase again"
L["AH_BUY_LISTING_RECHECKING"] =
    "the price is above what your search showed; checking the listings again"
L["AH_BUY_QUANTITY_CHANGED"] =
    "the quantity changed, so the purchase was cancelled; start it again"
L["AH_BUY_NO_PURCHASE_STARTED"] = "there is no purchase waiting to be confirmed"
L["AH_BUY_RECEIPT_QUEUE_FULL"] = "your purchase log is full; /reload before buying more"
L["AH_BUY_AWAITING_CONFIRMATION"] =
    "the last purchase is still being confirmed; press again in a moment"
L["AH_BUY_PURCHASE_FAILED"] = "the auction house did not complete that purchase"

-- ── The four logistics sections (addon/Logistics.lua) ──────────────────────
--
-- Four groups, in the order the surface uses them. The REFUSALS are the load-
-- bearing set: `test_locales_logistics.lua` asserts set equality in BOTH
-- directions between the words `BBB:LogisticsBlockedReasons()` derives from the
-- shipped tables and the `LOGISTICS_BLOCKED_*` keys here, so a refusal word added
-- to the wire with no sentence, or a sentence for a word nothing can emit, fails
-- the suite rather than reaching a player as a blank row.

L["LOGISTICS_BLOCKED_PLAN_STALE"] =
    "your task list is out of date; reload once the desktop app has fetched a new one."
L["LOGISTICS_BLOCKED_SCHEMA_UNSUPPORTED"] =
    "the addon does not understand that task yet; update the addon."
L["LOGISTICS_BLOCKED_VALIDATION_FAILED"] =
    "that task did not survive checking and will not be offered."
L["LOGISTICS_BLOCKED_ADAPTER_DISABLED"] =
    "this action is switched off in the addon."
L["LOGISTICS_BLOCKED_ADAPTER_UNSUPPORTED"] =
    "this version of WoW does not offer what that action needs."
L["LOGISTICS_BLOCKED_WRONG_GENERATION"] =
    "this auction house is not the one that task was built for."
L["LOGISTICS_BLOCKED_WRONG_REALM"] = "that task belongs to another realm."
L["LOGISTICS_BLOCKED_WRONG_CHARACTER"] = "that task belongs to another character."
L["LOGISTICS_BLOCKED_HOUSE_CLOSED"] = "the window that action needs is not open."
L["LOGISTICS_BLOCKED_IN_COMBAT"] = "not while you are in combat."
L["LOGISTICS_BLOCKED_CLIENT_REFUSED"] =
    "the game refused the call that action needs."
L["LOGISTICS_BLOCKED_THROTTLED"] =
    "the auction house is busy with another sweep; try again shortly."
L["LOGISTICS_BLOCKED_ACTION_FORBIDDEN"] =
    "the game blocked that call from an addon; do it yourself and this list follows."
L["LOGISTICS_BLOCKED_ACTION_BLOCKED"] =
    "the game blocked that call here; do it yourself and this list follows."
L["LOGISTICS_FRAME_CLOSED_BANK"] = "Open your bank to work through this list."
L["LOGISTICS_FRAME_CLOSED_MAILBOX"] = "Open a mailbox to work through this list."
L["LOGISTICS_FRAME_CLOSED_MERCHANT"] = "Open a merchant to work through this list."
L["LOGISTICS_FRAME_CLOSED_GENERIC"] = "The window this list needs is not open."
L["LOGISTICS_TITLE_BANK_CLOSED"] = "Bank closed"
L["LOGISTICS_TITLE_MAILBOX_CLOSED"] = "Mailbox closed"
L["LOGISTICS_TITLE_MERCHANT_CLOSED"] = "Merchant closed"
L["LOGISTICS_STATE_LOADING"] = "Your task list's rows for this section are still coming in."
L["LOGISTICS_STATE_EMPTY"] = "Your task list has nothing for this section."
L["LOGISTICS_STATE_NO_PLAN"] = "No task list has arrived, or yours has expired. Sync the desktop app, then reload."
L["LOGISTICS_STATE_NO_PLAN_STANDALONE"] = "No task list on this install. Task lists come from the desktop app."
-- Plain words for a version of WoW with no character upload lane (plain Classic Era):
-- "character sync lane" is the addon's own term, not the player's.
L["LOGISTICS_NO_SYNC_LANE"] = "Task lists are not available on this version of WoW."
L["LOGISTICS_ADAPTER_DISABLED"] = "This action is switched off in the addon."
L["LOGISTICS_NOT_VERIFIED_ON_THIS_CLIENT"] = "Nobody has confirmed this action on this version of WoW yet."
L["LOGISTICS_STATE_READY"] = "Ready."
L["LOGISTICS_STATE_BLOCKED"] = "%d of %d rows cannot be started right now."
L["LOGISTICS_STATE_INTERRUPTED"] = "This stopped part-done: %d of %d."
L["LOGISTICS_STATE_IN_FLIGHT"] = "In progress: %d of %d."
L["LOGISTICS_MAIL_PLAN_NONE"] = "Nothing to send from a task list. Your mailbox below works on its own."
L["LOGISTICS_DESTROY_NONE_TITLE"] = "Nothing to destroy"
L["LOGISTICS_RELOAD"] = "Reload"
L["LOGISTICS_MOVES_FOOTER_ONE"] = "%d move"
L["LOGISTICS_MOVES_FOOTER_MANY"] = "%d moves"
L["LOGISTICS_MAIL_FOOTER_ONE"] = "%d mail"
L["LOGISTICS_MAIL_FOOTER_MANY"] = "%d mails"
L["LOGISTICS_VENDOR_FOOTER_ONE"] = "%d vendor row"
L["LOGISTICS_VENDOR_FOOTER_MANY"] = "%d vendor rows"
L["LOGISTICS_DESTROY_FOOTER_ONE"] = "%d stack"
L["LOGISTICS_DESTROY_FOOTER_MANY"] = "%d stacks"
L["LOGISTICS_TAB_MOVES"] = "Warehouse"
L["LOGISTICS_TAB_MAIL"] = "Mail"
L["LOGISTICS_TAB_VENDOR"] = "Vendor"
L["LOGISTICS_TAB_DESTROY"] = "Destroy"
L["LOGISTICS_FIELD_COD"] = "Cash on delivery"
L["LOGISTICS_FIELD_ATTACHED_MONEY"] = "Attached money"
L["LOGISTICS_FIELD_THRESHOLD"] = "Threshold"
L["LOGISTICS_FIELD_EXPECTED_UNIT"] = "Expected each"
L["LOGISTICS_FIELD_MAX_UNIT"] = "Max price each"
L["LOGISTICS_FIELD_INPUT_VALUE"] = "Value in"
L["LOGISTICS_FIELD_OUTPUT_VALUE"] = "Value out"
L["LOGISTICS_FIELD_MARGIN"] = "Margin"
-- A row's own state in its section's list: the shared status words (UI_STATUS_*) for
-- ready, waiting, blocked, done and skipped, and these two the vocabulary has no word
-- for, capitalised like it. The LOGISTICS_REASON_* fragments follow a status word after
-- " · " ("Waiting · bank closed"), so they keep lower case.
L["LOGISTICS_ROW_WORKING"] = "In progress"
L["LOGISTICS_ROW_STOPPED"] = "Stopped"
L["LOGISTICS_REASON_BANK_CLOSED"] = "bank closed"
L["LOGISTICS_REASON_MAILBOX_CLOSED"] = "mailbox closed"
L["LOGISTICS_REASON_MERCHANT_CLOSED"] = "merchant closed"
L["LOGISTICS_REASON_OTHER_REALM"] = "another realm"
L["LOGISTICS_REASON_OTHER_CHARACTER"] = "another character"
L["LOGISTICS_REASON_OUT_OF_DATE"] = "out of date"
L["LOGISTICS_REASON_SWITCHED_OFF"] = "switched off"
L["LOGISTICS_REASON_IN_COMBAT"] = "in combat"
-- The wire's location, direction and method tokens, in the player's words.
L["LOGISTICS_PLACE_BAGS"] = "bags"
L["LOGISTICS_PLACE_BANK"] = "bank"
L["LOGISTICS_PLACE_REAGENT_BANK"] = "reagent bank"
L["LOGISTICS_PLACE_WARBAND_BANK"] = "warband bank"
L["LOGISTICS_PLACE_GUILD_BANK"] = "guild bank"
L["LOGISTICS_PLACE_MAIL"] = "mailbox"
L["LOGISTICS_PLACE_AUCTIONS"] = "auctions"
L["LOGISTICS_PLACE_EQUIPPED"] = "equipped"
L["LOGISTICS_PLACE_UNKNOWN"] = "unknown place"
L["LOGISTICS_DIRECTION_SELL"] = "sell"
L["LOGISTICS_DIRECTION_BUY"] = "buy"
L["LOGISTICS_METHOD_MILL"] = "mill"
L["LOGISTICS_METHOD_PROSPECT"] = "prospect"
L["LOGISTICS_METHOD_DISENCHANT"] = "disenchant"
-- What the last sync saw of a move's two ends, on the Warehouse section's note line.
L["LOGISTICS_COVERAGE_OBSERVED"] = "seen"
L["LOGISTICS_COVERAGE_PARTIAL"] = "partly seen"
L["LOGISTICS_COVERAGE_NOT_OBSERVED"] = "not seen yet"
L["LOGISTICS_COVERAGE_UNSUPPORTED"] = "not readable in this version of WoW"
L["LOGISTICS_COVERAGE_DISABLED"] = "not collected"
L["LOGISTICS_NOTE_PLACE"] = "%s: %s"
L["LOGISTICS_NOTE_UNPLANNED_ONE"] = "%d move could not be worked out from what the last sync saw."
L["LOGISTICS_NOTE_UNPLANNED_MANY"] = "%d moves could not be worked out from what the last sync saw."
L["LOGISTICS_NOTE_BLOCKED"] = "This move cannot be made: %s"
-- The action bar: the context line's count and words-only note, the skip press, and
-- the sentence each outcome leaves on the state line.
L["LOGISTICS_CONTEXT_QTY"] = "×%d"
L["LOGISTICS_NOTE_MOVE"] = "%s → %s"
L["LOGISTICS_NOTE_MAIL"] = "to %s"
L["LOGISTICS_NOTE_SELL"] = "sell · %d of %d done"
L["LOGISTICS_NOTE_BUY"] = "buy · %d of %d still to buy"
L["LOGISTICS_META_JOIN"] = "%s · %s"
L["LOGISTICS_META_INBOX"] = "%d in your mailbox"
L["LOGISTICS_META_INBOX_OF"] = "%d of %d in your mailbox"
L["LOGISTICS_SKIP_ALWAYS"] = "Skip this item always"
L["LOGISTICS_SKIP_UNDO"] = "Stop skipping this item"
L["LOGISTICS_SKIP_FULL"] = "this market's skip list already holds %d items; stop skipping one first with /bbb logistics unskip."
L["LOGISTICS_SKIP_MARKETS_FULL"] = "skip lists are already kept for %d markets; clear one with /bbb logistics unskip all while playing on that market."
L["LOGISTICS_PICK_A_ROW"] = "pick a row in the list to work it."
L["LOGISTICS_TITLE_NOTHING_SELECTED"] = "Nothing selected"
L["LOGISTICS_PICK_A_MAIL_ROW"] = "pick a row in the task list above to send it."
L["LOGISTICS_DONE_THIS_SESSION"] = "you finished this one; pick the next row."
L["LOGISTICS_OUTCOME_MOVED"] = "the stack landed."
L["LOGISTICS_OUTCOME_NOT_MOVED"] = "the stack did not move."
L["LOGISTICS_OUTCOME_BOUGHT"] = "bought; it is in your bags."
L["LOGISTICS_OUTCOME_BOUGHT_PART"] = "bought; %d of %d still to buy."
L["LOGISTICS_OUTCOME_NOT_DESTROYED"] = "nothing was destroyed."
L["LOGISTICS_OUTCOME_SOLD"] = "%d sold; this list moves on."
L["LOGISTICS_OUTCOME_SOLD_PART"] = "sold; %d of %d still to sell."
L["LOGISTICS_OUTCOME_NOT_SOLD"] =
    "nothing has left your bags yet; sell it at the merchant, then press again."

-- ── Guided buying's surface (addon/UI/Shopping.lua) ─────────────────────────
--
-- Four render states and one closed status vocabulary. The two sentences that carry
-- no number at all are the load-bearing ones: SHOP_PICK_A_TASK (under the idle view's
-- SHOP_PICK_TITLE) and the empty list's own sentences (SHOP_EMPTY_*, in the overhaul
-- block below) are what the surface says when nothing is selected, and
-- docs/workflow-plans-design.md section 4.2 property 2 is why there is no figure
-- beside them — with no validated in-flight task there is nothing to attribute one
-- to. SHOP_NOT_SEARCHED is the same fence one step in: a task the player has
-- selected but not searched for renders its identity and its quantity and no price,
-- because the cap is a price and it carries plan-delivered market attribution.
--
-- SHOP_CAP_LABEL says "each" in words because the cap is a PER-UNIT number and the
-- listing band beside it renders both a unit and a total; a label reading "Cap" over
-- a column of unit prices next to a column of totals is the one ambiguity that costs
-- real money.
L["SHOP_PICK_TITLE"] = "Nothing selected"
L["SHOP_PICK_A_TASK"] = "Pick a task in the list to buy it."
L["SHOP_SEARCH"] = "Search this item"
L["SHOP_COL_EACH"] = "Unit price"
L["SHOP_COL_TOTAL"] = "Total"
L["SHOP_CAP_LABEL"] = "Max price each"
L["SHOP_NOT_SEARCHED"] = "Not searched yet."
L["SHOP_QTY_PROGRESS"] = "%d of %d"
L["SHOP_LIST_QTY"] = "%d/%d"
L["SHOP_STOCK_HAVE"] = "you already have %d here"
L["SHOP_STATUS_WAITING"] = "Waiting"
L["SHOP_STATUS_SELECTED"] = "Selected"
L["SHOP_STATUS_SEARCHED"] = "Searched"
L["SHOP_STATUS_UNCONFIRMED"] = "Unconfirmed"

-- ── The list run, the column choice and the two stock presses ───────────────
--
-- The run's five words and the closed status vocabulary section 9.6a fixes. Not one
-- of the status words carries a figure, and that is structural rather than a
-- promise: a run leaves at most one task in flight, so a number on any other row
-- would be a live market-derived value with no action to attribute it to — a market
-- table assembled one search at a time. SHOP_STATUS_UNDER_CAP is the badge, and it
-- is exactly the token: whether the surface may say anything stronger (a count, a
-- "cheapest is N% under") is an open section 4.2 question and is deliberately not
-- answered here.
--
-- SHOP_RUN_PACE is MEASURED and says so. A promised total is a claim the client's
-- own query gate can only make worse, and this surface does not make one on a money
-- screen.
--
-- SHOP_REDUCE_REMAINING carries no number: the count sits on SHOP_STOCK_HAVE right
-- beside it, and a caption re-resolved on every bag change is a caption that
-- flickers while the player loots. The press it labels is DISPLAY ONLY — it writes
-- no receipt at all — while SHOP_ALREADY_STOCKED closes the task out as a SKIP,
-- never as a completion: a completion with no purchase behind it is read by the
-- server as exact delivery.
L["SHOP_STATUS_UNDER_CAP"] = "Under max"
L["SHOP_STATUS_NONE_AT_CAP"] = "None at max"
L["SHOP_STATUS_OWN_ONLY"] = "Yours only"
L["SHOP_STATUS_PARTIAL"] = "Partial"
L["SHOP_STATUS_BLOCKED"] = "Blocked"
L["SHOP_STATUS_SKIPPED"] = "Skipped"
L["SHOP_SKIPPED"] = "Skipped. A later list can bring it back."
L["SHOP_RUN_START"] = "Run the list"
L["SHOP_RUN_STOP"] = "Stop"
L["SHOP_RUN_PROGRESS"] = "%d of %d searched"
L["SHOP_RUN_PACE"] = "%d ms each, measured"
L["SHOP_RUN_THROTTLED"] = "The auction house is throttling searches. It frees in %d seconds."
L["SHOP_RUN_THROTTLED_VISIT"] = "This visit's auction house searches are spent. Close and reopen the auction house to continue."
L["SHOP_RUN_DONE"] = "Every item on the list has been searched."
L["SHOP_REMAINING"] = "%d still wanted"
L["SHOP_REDUCE_REMAINING"] = "Reduce remaining to what I have"
L["SHOP_ALREADY_STOCKED"] = "I already have these"
L["SHOP_COL_SELLER"] = "Seller"
L["SHOP_COL_HEADROOM"] = "Under max"
L["SHOP_COL_STACKS"] = "Stacks"
L["SHOP_TIME_SHORT"] = "under 30 min"
L["SHOP_TIME_MEDIUM"] = "30 min – 2 h"
L["SHOP_TIME_LONG"] = "2 – 12 h"
L["SHOP_TIME_VERY_LONG"] = "over 12 h"

-- ── The two acknowledgements (AHBuy.lua checks 7 and 8a) ────────────────────
--
-- The lane answers two words that are QUESTIONS rather than stops: an indivisible
-- stack larger than the remainder (over-delivery is RECORDED, never refused and
-- never clamped) and a cap past its declared max age but inside the hard multiple.
-- Neither clears without a flag on the request, and only the surface can set one,
-- so these four strings are the whole of the player's way through both.
--
-- Each pair is a QUESTION and its ANSWER. The _WHY sentences name the lane's own
-- figures — the stack against the remainder, the cap's measured age against the
-- age the task allows — so the player is answering the thing that was actually
-- refused. The captions say what pressing DOES ("Buy the whole stack anyway"),
-- never what it means ("Confirm"): the press is not the purchase, and a caption
-- that read like one would put two buy affordances on a money screen.
L["SHOP_ACK_OVER_DELIVERY"] = "Buy the whole stack anyway"
L["SHOP_ACK_OVER_DELIVERY_WHY"] = "this listing is %d and you still need %d; buying it takes the extra."
L["SHOP_ACK_CAP_STALE"] = "Use this older max price anyway"
L["SHOP_ACK_CAP_STALE_WHY"] = "your max price was read %s, past the %s this task allows."
-- The commodity two-stage's own line, and it exists because the modern house
-- charges for a QUOTE the server returns rather than for the listing that was
-- ranked: `StartCommoditiesPurchase` and `ConfirmCommoditiesPurchase` are two
-- hardware events with a round trip between them, so the player reads this line and
-- the money beside it before spending the second one. "quoted" rather than "buying":
-- nothing has been bought when this is on screen.
--
-- TWO WORDS FOR TWO FIGURES (spec 2026-09-22 section 2.4). Between the two presses
-- the lane holds only our ESTIMATE of the fill until the server answers, and only
-- the server's figure is payable, so the estimate line says "estimated" and never
-- "quoted". The no-clock spelling is for a game version with no quote deadline to
-- read — the quote still expires there, and the addon must not invent the number.
L["SHOP_QUOTE_SERVER"] = "%d units · the auction house quoted %s · %ds left"
L["SHOP_QUOTE_ESTIMATE"] = "%d units · estimated %s · the auction house has not quoted yet"
L["SHOP_QUOTE_NO_CLOCK"] = "%d units · the auction house quoted %s · the game does not say for how long"
L["SHOP_QUOTE_WAITING"] = "waiting for the auction house to price this"
-- The search in flight, on the action bar's state line, and the press a wrong-page
-- stop offers: the page the player sees, counted from one.
L["SHOP_SEARCHING"] = "searching the auction house…"
L["SHOP_LOAD_PAGE"] = "Load page %d"
-- ── The warehouse family's write half (addon/MoveAdapter.lua) ───────────────
--
-- One sentence per refusal the move adapter can answer, plus the guided-manual
-- instruction the shipped fallback shows. Every one is resolved at CALL time by
-- the adapter, which loads before this file.
L["MOVE_REFUSAL_PLAN_STALE"] = "your task list is out of date; reload once the desktop app has fetched a new one."
L["MOVE_REFUSAL_SCHEMA_UNSUPPORTED"] = "the addon does not understand that move yet; update it."
L["MOVE_REFUSAL_VALIDATION_FAILED"] = "that move did not survive checking and will not be offered."
L["MOVE_REFUSAL_PLAN_INCONSISTENT"] = "your task list moves the same item both ways; none of it will be run."
L["MOVE_REFUSAL_WRONG_REALM"] = "that move belongs to another realm."
L["MOVE_REFUSAL_WRONG_CHARACTER"] = "that move belongs to another character."
L["MOVE_REFUSAL_ADAPTER_DISABLED"] = "moving is switched off."
L["MOVE_REFUSAL_ADAPTER_UNSUPPORTED"] = "the game does not offer the call this move needs."
L["MOVE_REFUSAL_IN_COMBAT"] = "not while you are in combat."
L["MOVE_REFUSAL_LOCALLY_IGNORED"] = "you asked this addon to skip this item."
L["MOVE_REFUSAL_VARIANT_MISMATCH"] = "that slot no longer holds the item this move named."
L["MOVE_REFUSAL_ITEM_ABSENT"] = "that item is not where this move expected it."
L["MOVE_REFUSAL_QTY_SHORT"] = "that stack is short once the amount held back is left behind."
L["MOVE_REFUSAL_SLOT_LOCKED"] = "the game is still moving that stack; wait for it to land."
L["MOVE_REFUSAL_DESTINATION_FULL"] = "there is no room for it where it is going."
L["MOVE_REFUSAL_DESTINATION_REJECTS_ITEM"] = "that bank will not take this item."
L["MOVE_REFUSAL_DESTINATION_UNSUPPORTED"] = "the game has nowhere of that kind to move it to."
L["MOVE_REFUSAL_HOUSE_CLOSED"] = "open your bank to work through this list."
L["MOVE_REFUSAL_ACTION_FORBIDDEN"] = "the game blocked that call from an addon; drag it yourself and this list follows."
L["MOVE_REFUSAL_ACTION_BLOCKED"] = "the game blocked that call here; drag it yourself and this list follows."
L["MOVE_REFUSAL_CLIENT_REFUSED"] = "the game did not pick that stack up."
L["MOVE_REFUSAL_CURSOR_BUSY"] = "your cursor is holding something; put it down, then press again."
L["MOVE_REFUSAL_CURSOR_STUCK"] = "something was left on your cursor; it has been put back."
L["MOVE_REFUSAL_REVALIDATION_DIFF"] = "something changed since this was checked; look at the difference first."
L["MOVE_GUIDED_DRAG"] = "drag the stack yourself; this list checks it landed and moves on."
-- ── The mail send lane (addon/MailAdapter.lua) ──────────────────────────────
--
-- One sentence per refusal the send lane can reach, because a click that does
-- nothing and says nothing is the failure mode "fail visibly" exists to prevent.
-- Every one of them is resolved at CALL time from that file, which is what makes
-- this locale table's position behind it safe.
L["MAIL_SEND_BLOCK_ADAPTER_DISABLED"] = "sending mail is switched off"
L["MAIL_SEND_BLOCK_ADAPTER_UNSUPPORTED"] = "the game does not let this addon send mail"
L["MAIL_SEND_BLOCK_MAILBOX_CLOSED"] = "open a mailbox first"
L["MAIL_SEND_BLOCK_IN_COMBAT"] = "not while you are in combat"
L["MAIL_SEND_BLOCK_VALIDATION_FAILED"] = "this task is not sendable"
L["MAIL_SEND_BLOCK_PLAN_STALE"] = "your task list is out of date; reload once the desktop app has fetched a new one"
L["MAIL_SEND_BLOCK_ITEM_IGNORED"] = "you asked to skip an item in this mail always; nothing will be sent"
L["MAIL_SEND_BLOCK_WRONG_CHARACTER"] = "this mail was selected for another character"
L["MAIL_SEND_BLOCK_MONEY_UNSUPPORTED"] = "the addon never sends gold or takes payment on delivery; send this one from the mailbox yourself"
L["MAIL_SEND_BLOCK_ATTACHMENTS_OVER_CAP"] =
    "this mail needs more attachment slots than the mailbox has"
L["MAIL_SEND_BLOCK_RECIPIENT_INCOMPATIBLE"] = "you cannot mail that character from here"
L["MAIL_SEND_BLOCK_RECIPIENT_UNVERIFIED"] =
    "this addon has never seen that character; allow the name with /bbb logistics allow <name>"
L["MAIL_SEND_BLOCK_COD_NOT_CLEARABLE"] =
    "the game would not clear the mail's payment fields"
L["MAIL_SEND_BLOCK_ITEM_ABSENT"] = "that item is not in your bags"
L["MAIL_SEND_BLOCK_QTY_SHORT"] = "your bags hold fewer than this mail needs"
L["MAIL_SEND_BLOCK_STACK_UNSPLIT"] = "split a stack to that exact amount and try again"
L["MAIL_SEND_BLOCK_VARIANT_MISMATCH"] =
    "the stack in that slot is a different version of the item"
L["MAIL_SEND_BLOCK_VARIANT_UNRESOLVED"] =
    "the game has not said yet which version of that item this is"
L["MAIL_SEND_BLOCK_CURSOR_STUCK"] =
    "your cursor was holding something; nothing was attached"
L["MAIL_SEND_BLOCK_STAGING_REFUSED"] =
    "the game will not let the addon attach items; drag them in yourself"
L["MAIL_SEND_BLOCK_STAGING_MISMATCH"] = "the mail is holding something else; nothing was sent"
L["MAIL_SEND_BLOCK_SEND_IN_FLIGHT"] = "a mail is already on its way; wait for it to finish"
L["MAIL_SEND_BLOCK_REVALIDATION_DIFF"] =
    "this mail changed since you read it; nothing was sent"
L["MAIL_SEND_BLOCK_SEND_FAILED"] = "the game refused this mail"
L["MAIL_SEND_BLOCK_CLIENT_REFUSED"] = "the game refused this mail"
L["MAIL_SEND_BLOCK_ACTION_BLOCKED"] =
    "the game blocked this action; it may not be allowed here"
L["MAIL_SEND_BLOCK_ACTION_FORBIDDEN"] = "the game refused this action for this addon"
L["MAIL_SEND_GUIDED"] = "attachments staged and checked; click Send on the mailbox"
L["MAIL_SEND_OUTCOME_CONFIRMED"] = "the mail was sent"
L["MAIL_SEND_OUTCOME_FAILED"] = "the mail was not sent"
L["MAIL_SEND_OUTCOME_CANCELLED"] = "you declined the game's confirmation; the mail was not sent"
L["MAIL_SEND_SECURE_CONFIRM"] = "the game is asking you to confirm this mail; answer its own dialog"
L["MAIL_SEND_OUTCOME_UNKNOWN"] =
    "the game never said whether the mail went; check your mailbox"
L["MAIL_SEND_TRY_AGAIN"] = "Try sending again"
-- ── The inbox collection lane (addon/MailAdapter.lua, second half) ──────────
--
-- One sentence per refusal the walk can reach, the five outcomes a press and its
-- settle can answer, the line that states what a press costs and the one a
-- payment-on-delivery confirmation carries. The send half's words
-- are NOT reused: the two vocabularies are disjoint — a mail being staged and a mail
-- being emptied fail in different ways — and one shared sentence for two facts is
-- how a player is told the wrong thing about the one that happened.
L["MAIL_COLLECT_BLOCK_ADAPTER_DISABLED"] = "collecting mail is switched off"
L["MAIL_COLLECT_BLOCK_ADAPTER_UNSUPPORTED"] =
    "the game cannot empty a mailbox through the addon"
L["MAIL_COLLECT_BLOCK_MAILBOX_CLOSED"] = "open a mailbox first"
L["MAIL_COLLECT_BLOCK_IN_COMBAT"] = "not while you are in combat"
L["MAIL_COLLECT_BLOCK_VALIDATION_FAILED"] = "this row is not collectable"
L["MAIL_COLLECT_BLOCK_NO_SUCH_MAIL"] = "that mail is no longer in your inbox"
L["MAIL_COLLECT_BLOCK_NOT_ARMED"] = "pick that mail first"
L["MAIL_COLLECT_BLOCK_REVALIDATION_DIFF"] =
    "this mail changed since you read it; nothing was taken"
L["MAIL_COLLECT_BLOCK_EVIDENCE_FULL"] =
    "your device is holding all the records it can; sync before paying"
L["MAIL_COLLECT_BLOCK_TAKE_IN_FLIGHT"] =
    "a mail is already being collected; wait for it to finish"
L["MAIL_COLLECT_BLOCK_INVENTORY_FULL"] = "your bags are full; make room and try again"
L["MAIL_COLLECT_BLOCK_CLIENT_REFUSED"] = "the game refused this mail"
L["MAIL_COLLECT_BLOCK_ACTION_BLOCKED"] =
    "the game blocked this action; it may not be allowed here"
L["MAIL_COLLECT_BLOCK_ACTION_FORBIDDEN"] = "the game refused this action for the addon"
L["MAIL_COLLECT_OUTCOME_REQUESTED"] = "collecting; the mailbox will answer in a moment"
L["MAIL_COLLECT_OUTCOME_TAKEN"] = "the mail was collected"
L["MAIL_COLLECT_OUTCOME_PARTIAL"] = "part of that mail is still in your inbox"
L["MAIL_COLLECT_OUTCOME_FAILED"] = "the mailbox did not hand that mail over; it is still there"
L["MAIL_COLLECT_OUTCOME_UNKNOWN"] =
    "the game never said whether the mail was collected; check your mailbox"
L["MAIL_COLLECT_COST"] = "One press collects one whole mail."
L["MAIL_COLLECT_PAYS"] = "This press pays the charge on delivery. There is no second prompt."
-- ── The vendor family's two arms (addon/VendorAdapter.lua) ──────────────────
--
-- One sentence per refusal either arm can answer, plus the two guided-manual
-- instructions. The sell arm's fallback is the SHIPPED shape rather than an error
-- state: the addon identifies, values, orders and verifies, and the player makes
-- the sale in Blizzard's own window. Every one is resolved at CALL time by the
-- adapter, which loads before this file.
L["VENDOR_REFUSAL_PLAN_STALE"] = "your task list is out of date; reload once the desktop app has fetched a new one."
L["VENDOR_REFUSAL_SCHEMA_UNSUPPORTED"] = "the addon does not understand that vendor row yet; update it."
L["VENDOR_REFUSAL_VALIDATION_FAILED"] = "that vendor row did not survive checking and will not be offered."
L["VENDOR_REFUSAL_WRONG_REALM"] = "that row belongs to another realm."
L["VENDOR_REFUSAL_WRONG_CHARACTER"] = "that row belongs to another character."
L["VENDOR_REFUSAL_ADAPTER_DISABLED"] = "vendoring is switched off."
L["VENDOR_REFUSAL_ADAPTER_UNSUPPORTED"] = "the game does not offer the call this row needs."
L["VENDOR_REFUSAL_IN_COMBAT"] = "not while you are in combat."
L["VENDOR_REFUSAL_LOCALLY_IGNORED"] = "you asked this addon to skip this item."
L["VENDOR_REFUSAL_HOUSE_CLOSED"] = "open a merchant to work through this list."
L["VENDOR_REFUSAL_THROTTLED"] = "there is no room to record this yet; /reload or log out so the desktop app can collect what is waiting."
L["VENDOR_REFUSAL_ITEM_ABSENT"] = "that item is not where this row expected it."
L["VENDOR_REFUSAL_VARIANT_MISMATCH"] = "that slot no longer holds the item this row named."
L["VENDOR_REFUSAL_VARIANT_UNRESOLVED"] = "the game will not say which item that is."
L["VENDOR_REFUSAL_QTY_SHORT"] = "there is not that much of it here."
L["VENDOR_REFUSAL_SLOT_LOCKED"] = "the game is still moving that stack; wait for it to land."
L["VENDOR_REFUSAL_VALUE_CHANGED"] = "this is worth more than your task list was willing to lose it for."
L["VENDOR_REFUSAL_QUOTE_UNAVAILABLE"] = "the game has not said what that is worth yet."
L["VENDOR_REFUSAL_EXTENDED_COST"] = "that one costs currency rather than gold."
L["VENDOR_REFUSAL_CAP_EXCEEDED"] = "that costs more than your max price."
L["VENDOR_REFUSAL_INSUFFICIENT_FUNDS"] = "you cannot afford that."
L["VENDOR_REFUSAL_ACTION_FORBIDDEN"] = "the game blocked that call from an addon; buy it yourself and this list follows."
L["VENDOR_REFUSAL_ACTION_BLOCKED"] = "the game blocked that call here; buy it yourself and this list follows."
L["VENDOR_REFUSAL_CLIENT_REFUSED"] = "the game did not make that purchase."
L["VENDOR_REFUSAL_CALL_REFUSED_UNATTRIBUTED"] = "the game did nothing and did not say why; buy it yourself and this list follows."
L["VENDOR_REFUSAL_REVALIDATION_DIFF"] = "something changed since this was checked; look at the difference first."
L["VENDOR_GUIDED_BUY"] = "buy it from the merchant yourself; this list checks it arrived and moves on."
L["VENDOR_GUIDED_BUY_ONE"] = "buy %d from the merchant yourself; this list checks it arrived and moves on."
L["VENDOR_GUIDED_BUY_MANY"] = "buy %d from the merchant yourself; this list checks they arrived and moves on."
L["VENDOR_GUIDED_SELL"] = "sell it at the merchant yourself; this list checks it went and moves on."
-- ── The crafting section (addon/Crafting.lua) ───────────────────────────────
--
-- The section's heading and its three tabs, the seven queue states, the six row
-- words, and the confirm pane's four field labels plus the one legend line every
-- rendered figure carries. The REFUSAL sentences are deliberately absent: those
-- words are the wire's, one sentence per word already ships beside the surface
-- that landed first, and a second copy here would be fourteen parallel
-- translations of one word set.
L["CRAFT_HEADING"] = "Crafting"
L["CRAFT_HEADING_TAB"] = "Crafting · %s"
L["CRAFT_TAB_QUEUE"] = "Queue"
L["CRAFT_TAB_GATHER"] = "Gather"
L["CRAFT_TAB_MATERIALS"] = "Materials"
L["CRAFT_STATE_NO_PLAN"] =
    "No task list is loaded. Reload once the desktop app has fetched one."
L["CRAFT_STATE_NO_TASKS"] = "Your task list has no crafts."
L["CRAFT_STATE_ADAPTER_OFF"] = "Crafting is switched off in the addon."
L["CRAFT_STATE_NOT_VERIFIED"] = "Crafting is not confirmed on this version of WoW yet."
L["CRAFT_STATE_WINDOW_CLOSED"] = "Open a profession window to craft from this list."
L["CRAFT_STATE_BLOCKED"] = "%d of %d cannot start yet."
L["CRAFT_STATE_BLOCKED_BECAUSE"] = "%d of %d cannot start yet: %s"
L["CRAFT_STATE_READY"] = "%s is open."
L["CRAFT_FOOTER"] = "%d queued · %d ready"
L["CRAFT_STATUS_READY"] = "Ready"
L["CRAFT_STATUS_SHORT"] = "Short %d"
L["CRAFT_STATUS_WRONG_PROFESSION"] = "Wrong profession"
L["CRAFT_STATUS_NO_WINDOW"] = "Window closed"
L["CRAFT_STATUS_BLOCKED"] = "Blocked"
L["CRAFT_STATUS_DISABLED"] = "Disabled"
L["CRAFT_STATUS_DONE"] = "Done"
L["CRAFT_STATUS_OTHER_CHARACTER"] = "Other character"
L["CRAFT_STATUS_OTHER_REALM"] = "Other realm"
L["CRAFT_STATUS_SWITCHED_OFF"] = "Switched off"
L["CRAFT_STATUS_UNCONFIRMED"] = "Not confirmed"
L["CRAFT_STATUS_REFUSED"] = "Game refused"
L["CRAFT_STATUS_STALE"] = "List out of date"
L["CRAFT_STATUS_UNREADABLE"] = "Unreadable"
L["CRAFT_STATUS_IN_COMBAT"] = "In combat"
L["CRAFT_STATUS_NOT_LISTED"] = "Not listed"
L["CRAFT_BLOCKED_GENERIC"] = "this craft cannot start yet."
L["CRAFT_ITEM_PENDING"] = "loading..."
L["CRAFT_FIELD_COST"] = "Cost each"
L["CRAFT_FIELD_REVENUE"] = "Sells for each"
L["CRAFT_FIELD_CUT"] = "AH cut"
L["CRAFT_FIELD_MARGIN"] = "Profit each"
L["CRAFT_FIELD_MARGIN_LOSS"] = "Loss each"
L["CRAFT_REAGENT_LINE"] = "%s  %d / %d"
L["CRAFT_COVERAGE_INCOMPLETE"] =
    "Some of these materials may be stored where the addon cannot count them."
-- What the section's action bars say about a press where the adapter has no word:
-- an outcome nobody saw (the craft may have happened, so the press stays down until
-- the player's own check), a task with every craft counted, and a recipe from the
-- enchanting window this lane cannot craft. The check's caption says what the player
-- did, never what the addon will do next.
L["CRAFT_OUTCOME_UNKNOWN"] =
    "The game never said whether that craft happened. Check your bags before crafting again."
L["CRAFT_UNKNOWN_CHECKED"] = "I checked my bags"
L["CRAFT_TASK_DONE"] = "this task is done; nothing is left to craft."
L["CRAFT_MADE_ELSEWHERE"] =
    "this recipe is made in the game's own window; this list cannot craft it."

-- The Gather tab. Counters and words only: this tab renders no money in any
-- state, so nothing here formats one. The "no plan" sentence is deliberately
-- absent — the queue's already ships and the tab consumes it, rather than
-- offering a translator two spellings of one fact.
L["CRAFT_GATHER_NO_TASKS"] = "Your task list has nothing to gather."
L["CRAFT_GATHER_EMPTY_TITLE"] = "Nothing to gather"
L["CRAFT_GATHER_BLOCKED"] = "%d of %d cannot be read in this version of WoW."
L["CRAFT_GATHER_PROGRESS"] = "%d of %d gathered."
L["CRAFT_GATHER_FOOTER"] = "%d to gather · %d done"
L["CRAFT_GATHER_STATUS_DONE"] = "Done"
L["CRAFT_GATHER_STATUS_SHORT"] = "Short %d"
L["CRAFT_GATHER_ITEM_UNKNOWN"] = "unreadable row"
L["CRAFT_GATHER_VIA_NONE"] = "no source given"
L["CRAFT_GATHER_MARK_DONE"] = "Mark done"
L["CRAFT_GATHER_MARK_UNDONE"] = "Clear tick"
L["CRAFT_GATHER_NO_SELECTION"] = "Select a row to tick it off."

-- The Materials tab: the local, plan-free bill of materials. Counters, item
-- names and locations only — this tab renders no money in any state, so nothing
-- here formats one. The empty state is its OWN sentence rather than the queue's
-- `CRAFT_STATE_WINDOW_CLOSED`: that one is about the window being shut right now,
-- and this one is about a game that has never shown the addon a recipe at all. Two
-- facts, two sentences, because a player who has opened a window once and closed
-- it is in the first state and not the second.
L["CRAFT_BOM_EMPTY"] = "Open one of your professions once to list its recipes here."
-- WoW Forever's Professions key opens an overview that lists no recipe: the
-- recipes appear once the player clicks a profession in that window.
L["CRAFT_BOM_EMPTY_FOREVER"] =
    "In the Professions window, click one of your professions once to list its recipes here."
-- The last capture of the open window was refused because the game said it is
-- another player's book (a linked profession, a guild view, a crafting order): the
-- empty state says so rather than asking for a click that cannot help.
L["CRAFT_BOM_EMPTY_FOREIGN"] =
    "The game marked the open profession window as another player's, so its recipes were not listed."
L["CRAFT_BOM_EMPTY_TITLE"] = "No recipes yet"
L["CRAFT_BOM_LISTING"] = "%d recipes seen in your profession windows."
L["CRAFT_BOM_LISTING_ONE"] = "%d recipe seen in your profession windows."
L["CRAFT_BOM_FOOTER"] = "%d recipes · %d you can make"
L["CRAFT_BOM_FOOTER_ONE"] = "%d recipe · %d you can make"
L["CRAFT_BOM_SHORT"] = "Short %s"
L["CRAFT_BOM_SHORT_ENTRY"] = "%d × %s"
L["CRAFT_BOM_MATS_UNREADABLE"] = "the game did not list what this takes."
L["CRAFT_BOM_NO_SELECTION"] = "Select a recipe to see its materials and costs."
L["CRAFT_BOM_SHOP"] = "Shop this"
-- The LOCAL craft lane (spec 05 §9.3): a quantity stepper and a Craft next button
-- over the client's own list, with no plan behind either. `CRAFT_BOM_MAKE_CAPPED`
-- is the honest half of the pair — one confirmation performs one batch and nothing
-- chains, so a stepper reading twelve over a button that makes one has to say so
-- rather than let the player infer a batch that never happens.
L["CRAFT_BOM_MAKE"] = "Make %d"
L["CRAFT_BOM_MAKE_CAPPED"] = "Make %d · each press makes %d"
L["CRAFT_BOM_CRAFT_NONE"] =
    "select a recipe the game listed the materials for."
-- The two prerequisite rows. `withdraw` is stock this character can walk to and
-- `retrieve` is stock only another character can reach, so the second names the
-- holder and the first deliberately does not.
L["CRAFT_BOM_WITHDRAW"] = "withdraw %d from your %s"
L["CRAFT_BOM_RETRIEVE"] = "retrieve %d from %s's %s"
-- The six locations a prerequisite row can name. The vocabulary is the crafting
-- section's own rather than the shared enum catalog's, because the shared one
-- carries no location words at all — and it stays whole (the guild bank and the
-- mailbox included) so the lane that starts collecting their contents needs no
-- new word.
L["CRAFT_BOM_LOC_BAGS"] = "bags"
L["CRAFT_BOM_LOC_BANK"] = "bank"
L["CRAFT_BOM_LOC_REAGENT_BANK"] = "reagent bank"
L["CRAFT_BOM_LOC_WARBAND_BANK"] = "warband bank"
L["CRAFT_BOM_LOC_MAIL"] = "mailbox"
L["CRAFT_BOM_LOC_GUILD_BANK"] = "guild bank"

-- ── The craft adapter (addon/CraftAdapter.lua) ──────────────────────────────
--
-- The refusal sentences this family owns: the words are the wire's and one sentence
-- per word already ships beside the logistics surface, so these are only the codes
-- that surface has none for — the three crafting codes spec 05 §5.7 adds and the
-- three spec 02 words this family reaches and the logistics lane does not — plus the
-- shared words whose shipped sentence names another lane's fact (the auction house's
-- sweep, "the window that action needs") and the settlement's word for a cast the
-- game stopped. Every one names what the player can do about it, because a refusal a
-- player cannot act on is a sentence that may as well not have been printed.
L["CRAFT_BLOCKED_ON_COOLDOWN"] = "that recipe is still on cooldown."
L["CRAFT_BLOCKED_RECIPE_UNAVAILABLE"] =
    "this character no longer knows that recipe."
L["CRAFT_BLOCKED_INDEX_MISMATCH"] =
    "the profession list moved; reopen the window and try again."
L["CRAFT_BLOCKED_INSUFFICIENT_MATERIALS"] =
    "you are not carrying every material this craft needs."
L["CRAFT_BLOCKED_INSUFFICIENT_BAG_SPACE"] = "make a bag slot free first."
L["CRAFT_BLOCKED_REVALIDATION_DIFF"] =
    "something about this craft moved; check the numbers and try again."
-- Three stops with a sentence of their own (CraftAdapter.lua's `BBB:CraftStopText`):
-- the game's list narrowed by a search or a collapsed category (condition 0), a
-- recipe with a quality or optional slot this lane cannot fill (condition 8), and a
-- material the bags hold too few of, named (condition 9: count carried, the item,
-- count needed).
L["CRAFT_BLOCKED_ROW_NOT_LISTED"] =
    "the profession window is not listing this recipe; clear its search or open its category."
L["CRAFT_BLOCKED_UNPINNED_SLOT"] = "this recipe has a material choice (a quality or an"
    .. " optional material); craft it in the game's profession window."
L["CRAFT_BLOCKED_MATERIAL_SHORT"] = "you carry %d %s; this craft needs %d."
-- The Recipes tab's press: it crafts the recipe on screen, so it is not "Craft next".
L["CRAFT_PRESS_CRAFT"] = "Craft"
L["CRAFT_BLOCKED_THROTTLED"] =
    "wait for the last craft to finish, then press again; if this keeps showing, reload."
L["CRAFT_BLOCKED_HOUSE_CLOSED"] = "open the profession window this craft needs."
L["CRAFT_BLOCKED_CLIENT_REFUSED"] = "the game refused that craft call; nothing was made."
L["CRAFT_BLOCKED_CAST_FAILED"] =
    "the game stopped that craft, so nothing was made; its own message says why."
L["CRAFT_BLOCKED_LATCHED"] =
    "the game refused a craft call this session; type /bbb craft reset to allow another."
-- The `/bbb craft` ladder and its one action, `/bbb craft reset`. The latch is
-- session state a player clears deliberately, so both halves of clearing it are
-- said: what set it (the game refusing a craft call, never the refusal's token), and
-- that there was nothing to clear. The ladder states a standing latch in
-- CRAFT_BLOCKED_LATCHED's own words.
L["CRAFT_LATCH_CLEARED"] = "Crafting is allowed again; the game had refused a craft call"
    .. " this session."
L["CMD_CRAFT_LATCH_NONE"] = "The craft family is not latched."
L["CMD_CRAFT_FAMILIES"] = "crafting: read %s · write %s"
L["CMD_CRAFT_ADAPTER"] = "adapter: %s"
L["CRAFT_PROFESSION_NOT_OPEN"] = "Open a profession window first."
L["CRAFT_UNSUPPORTED_CLIENT"] =
    "this version of WoW has no crafting call the addon can make."
L["CMD_CRAFT_UNAVAILABLE"] = "Crafting is not available here."
-- The batch the confirmation will actually make (ES-CRAFT-25). It says the NUMBER
-- even when it is one, because the cast ceiling is per game version and a player
-- who never sees the figure has no way to notice the day it becomes five.
L["CRAFT_BATCH_SIZE"] = "This press makes %d."

-- ── The two auctioning slash arms (addon/Core.lua, spec 03 §9.5) ────────────
--
-- FIVE sentences, and every one of them is a line the SECTIONS cannot say. The
-- section states have their own homes (UI/Auctioning.lua's `AUC_STATE_*`), the cancel
-- lane owns its refusal words (`AHCANCEL_*`) and the choke owns the shared ones
-- (`ACTION_REASON_*`); the arms resolve through those and re-spell none of them.
-- What is left is the four answers only chat has to give — a ready queue, a shut
-- auction house, a sweep that started, and a read the addon could not make — plus
-- the one line that claims nothing when a resolver answered nothing.
--
-- `ready` is the one section state with no sentence of its own: the panel says it by
-- rendering its rows and arming its button, and chat cannot, so this is the line it
-- gets. The two "could not be read" sentences say exactly that and never guess a
-- state, because a slash command confirming something untrue is the failure mode the
-- whole surface is written against.
L["CMD_AUCTIONING_READY"] = "Your post queue is ready; open the auction house to work it."
L["CMD_AUCTIONING_UNAVAILABLE"] = "The post queue could not be read here."
L["CMD_CANCELSCAN_CLOSED"] = "Open the auction house first. The cancel scan reads the listings in front of you."
L["CMD_CANCELSCAN_STARTED"] = "Checking your own listings against the market."
L["CMD_CANCELSCAN_UNAVAILABLE"] = "The cancel scan did not start, and the reason could not be read."

-- ── The two record read-outs: /bbb ledger and /bbb dashboard (addon/Core.lua) ─
--
-- A CHAT VOCABULARY, and deliberately not the two sections' own. The Ledger footer
-- and the Dashboard blocks below say the same things in a panel's length budget;
-- WoW's chat frame wraps a 150-codepoint sentence into rows with no hierarchy, so
-- these lines are shorter on purpose — the choice `/bbb status`'s own CMD_STATUS_*
-- block already made against the auction panel's wording. The ONE string shared
-- across the two surfaces is the negative sign's word (UI_LEDGER_NET_DOWN), because
-- a money figure that lost its sign reads as a profit and one sign needs one word.
--
-- Every figure named here is the player's OWN money — what they sold, bought, paid
-- in fees, hold across their characters, and are asking for their own listings.
-- None of it is market data and none of these lines can carry a market number.
L["CMD_LEDGER_FIGURES"] =
    "everything kept — sales %s · purchases %s · fees %s · net %s"
-- The row count and the retention, each a whole counted phrase singular at one (Core.lua
-- BBB:ListingPhrase's rule): the first %s is CMD_LEDGER_ROW_ONE/_MANY, the last
-- CMD_LEDGER_DAY_ONE/_MANY, and the %d between them is the store's capacity.
L["CMD_LEDGER_ROWS"] = "%s of %d kept here, for up to %s"
L["CMD_LEDGER_ROW_ONE"] = "%d row"
L["CMD_LEDGER_ROW_MANY"] = "%d rows"
L["CMD_LEDGER_DAY_ONE"] = "%d day"
L["CMD_LEDGER_DAY_MANY"] = "%d days"
-- BOTH counters, and which end each describes: "dropped" alone would leave a player
-- unable to tell an entry the website already has from one it never will.
L["CMD_LEDGER_OVERFLOW"] =
    "The oldest end was dropped to make room: %d already uploaded, %d never sent."
L["CMD_LEDGER_OVERFLOW_NONE"] = "Nothing has been dropped to make room."
-- The capability faults, each its own sentence, and the TWO ways of having none: a
-- client that looked and found nothing, and one whose mail pass has never looked.
-- A zero from a pass that never ran would claim a check this client did not make.
-- Each count in two whole sentences, the plural under the plain key and the
-- singular under `_ONE` (the AH_TAB_BMAH / AH_TAB_BMAH_ONE pair's shape).
L["CMD_LEDGER_FAULT_NO_CLOCK"] =
    "%d observations went unrecorded: the game's server clock did not answer"
L["CMD_LEDGER_FAULT_NO_CLOCK_ONE"] =
    "%d observation went unrecorded: the game's server clock did not answer"
L["CMD_LEDGER_FAULT_ARITY"] =
    "%d mails reported an invoice that cannot be read — /bbb probe has the detail"
L["CMD_LEDGER_FAULT_ARITY_ONE"] =
    "%d mail reported an invoice that cannot be read — /bbb probe has the detail"
L["CMD_LEDGER_FAULT_TEMP"] =
    "%d placeholder invoices were seen and deliberately not booked"
L["CMD_LEDGER_FAULT_TEMP_ONE"] =
    "%d placeholder invoice was seen and deliberately not booked"
L["CMD_LEDGER_INVOICE_CLOSED"] =
    "The game does not report sale invoices, so no sale is booked from mail."
L["CMD_LEDGER_FAULTS_NONE"] = "Nothing the game reported went unrecorded."
L["CMD_LEDGER_FAULTS_UNREAD"] =
    "No mailbox has been read yet, so nothing is known about sale invoices."
-- THREE consent states, not two: a lane the desktop has never spoken about is not
-- the same fact as one the player switched off, and neither may read "granted".
-- The granted state names the lane and not where its entries go (owner 2026-09-25).
L["CMD_LEDGER_SYNC_ON"] = "The transaction lane is on."
L["CMD_LEDGER_SYNC_OFF"] = "These entries stay on this computer. Turn the transaction lane on in the desktop app."
L["CMD_LEDGER_SYNC_UNKNOWN"] = "The desktop app has not said whether the transaction lane is on, so nothing leaves this"
    .. " computer."
L["CMD_LEDGER_LANE_OFF"] = "Transaction recording is switched off, so nothing new is written."
-- Worded exactly as UI_LEDGER_STORE_UNREADABLE: two surfaces read one store and say
-- its failure once, by the name the nav row and `/bbb ledger` give it. Short enough
-- for one line in the Dashboard's narrow column.
L["CMD_LEDGER_UNREADABLE"] = "This character's ledger could not be read."
-- The dashboard's readings, printed from the model the window paints. Each absence is
-- its own sentence rather than a zero: a `0` here would be this addon claiming the
-- player has no gold and no listings.
L["CMD_DASHBOARD_GOLD"] = "gold: %s across %d characters on this game version"
L["CMD_DASHBOARD_GOLD_ONE"] = "gold: %s for %d character on this game version"
L["CMD_DASHBOARD_GOLD_NONE"] = "Gold: no character has been recorded on this computer yet."
L["CMD_DASHBOARD_AUCTIONS"] = "your auctions: %d listed, %s asked in total"
L["CMD_DASHBOARD_AUCTIONS_CLIENT"] = "Your auctions: not tracked here."
L["CMD_DASHBOARD_AUCTIONS_PENDING"] = "Your auctions: nothing has been read from your auction house yet. Open it once."
L["CMD_DASHBOARD_UNBUILT"] = "The dashboard could not be built here, so there is nothing to read."
-- The two closed states, beside the tooltip and bag pair above and answering the
-- same question about a different saved cell: a truthy non-table survives AceDB's
-- copyDefaults, both arms refuse it, and the addon must name the cell rather than
-- deny that a command it documents exists.
L["CMD_CLOSED_LEDGER_UNREADABLE"] = "This installation's saved ledger view is unreadable, so the ledger command is unavailable."
L["CMD_CLOSED_DASHBOARD_UNREADABLE"] = "This installation's saved dashboard view is unreadable, so the dashboard command is unavailable."
-- The two help rows, in the block's own "what is this command for" voice.
L["CMD_HELP_MEANING_LEDGER"] =
    "the sales, purchases and fees this character has recorded"
L["CMD_HELP_MEANING_DASHBOARD"] =
    "your gold across characters, your daily net, and your own auctions"
-- `/bbb website`: one chat line naming the site's address (%s is
-- https://bootybaybroker.com, the same in every language), then the small window that
-- holds it ready to copy. Its help row is in the block's "what is this command for"
-- voice, lower case like the rows above it.
L["CMD_WEBSITE"] = "The BootyBayBroker website is %s"
L["CMD_HELP_MEANING_WEBSITE"] = "the website's address, ready to copy"

-- ── The Ledger section (addon/UI/ViewLedger.lua) ────────────────────────────
--
-- The player's OWN transactions, so the vocabulary is deliberately plain money
-- language rather than accounting language: "Sales", "Purchases", "Fees and
-- deposits", "Net (observed)". `observed` is the honest qualifier — the in-game
-- figure is what this client watched happen on this character, and the account-wide
-- reconciliation is the website's.
--
-- The five column heads here are the ones UI/Widgets.lua's shared catalog does not
-- carry; Date and Type reuse that catalog's WHEN and KIND rather than minting a
-- second spelling for one column. The section's heading is its nav word (UI_NAV_*);
-- the line under it says whose ledger this is. Where it is kept is the footer's to say.
L["UI_LEDGER_SCOPE"] = "This character's own record."
-- The title row's right-hand meta: the range on screen and how many rows it holds.
L["UI_LEDGER_META_ONE"] = "%s · %d row"
L["UI_LEDGER_META_MANY"] = "%s · %d rows"
-- The same meta while one item is drilled: its name (%s), its rows and the range's.
L["UI_LEDGER_META_DRILLED_ONE"] = "%s · %d of %d row"
L["UI_LEDGER_META_DRILLED_MANY"] = "%s · %d of %d rows"
-- The range chips use the Dashboard's words where the two share a span
-- (UI_DASH_RANGE_1D). The search box's hint is the kit's own (UI_SEARCH_PLACEHOLDER
-- and its one-word step-down).
L["UI_LEDGER_RANGE_24H"] = "1 day"
L["UI_LEDGER_RANGE_7D"] = "7 days"
L["UI_LEDGER_RANGE_30D"] = "30 days"
L["UI_LEDGER_RANGE_ALL"] = "All"
L["UI_LEDGER_KIND_SALE"] = "Sold"
L["UI_LEDGER_KIND_SALE_BUYER"] = "Bought at auction"
L["UI_LEDGER_KIND_PURCHASE"] = "Bought"
L["UI_LEDGER_KIND_POST"] = "Posted"
L["UI_LEDGER_KIND_CANCEL"] = "Cancelled"
L["UI_LEDGER_KIND_VENDOR_SALE"] = "Vendored"
L["UI_LEDGER_KIND_VENDOR_PURCHASE"] = "Bought from a vendor"
L["UI_LEDGER_KIND_MAIL_SENT"] = "Mailed"
L["UI_LEDGER_KIND_CRAFT"] = "Crafted"
L["UI_LEDGER_SUM_SALES"] = "Sales"
L["UI_LEDGER_SUM_PURCHASES"] = "Purchases"
L["UI_LEDGER_SUM_FEES"] = "Fees and deposits"
L["UI_LEDGER_SUM_NET"] = "Net (observed)"
-- Each summary tile's sub-line: how many rows in the range carried its class, or, for a
-- class no row has ever carried while the store holds rows, that it is not recorded yet
-- (the tile's hover then says what records it: UI_LEDGER_MISSING_*).
L["UI_LEDGER_SUB_SALES_ONE"] = "%d sale"
L["UI_LEDGER_SUB_SALES_MANY"] = "%d sales"
L["UI_LEDGER_SUB_PURCHASES_ONE"] = "%d purchase"
L["UI_LEDGER_SUB_PURCHASES_MANY"] = "%d purchases"
L["UI_LEDGER_SUB_FEES_ONE"] = "%d fee"
L["UI_LEDGER_SUB_FEES_MANY"] = "%d fees"
L["UI_LEDGER_NOT_RECORDED"] = "Not recorded yet"
L["UI_LEDGER_NET_DOWN"] = "down"
L["UI_LEDGER_COL_UNIT"] = "Unit price"
L["UI_LEDGER_COL_GROSS"] = "Gross"
L["UI_LEDGER_COL_FEE"] = "Fee"
L["UI_LEDGER_COL_NET"] = "Net"
L["UI_LEDGER_COL_WHO"] = "Character"
-- The Gross column head's hover: why a post's and a cancel's Gross is drawn grey.
L["UI_LEDGER_GROSS_TIP"] = "The money a row moved. A post or a cancel shows its listing"
    .. " price in grey: nobody paid it."
-- A row's own lines on its hover, each beside its figure: what the auction house took
-- from a sale, what a post put down, and the deposit a sale's mail or a cancel brought
-- back. None of the three has a column of its own.
L["UI_LEDGER_HOVER_CUT"] = "Auction house cut"
L["UI_LEDGER_HOVER_DEPOSIT"] = "Deposit"
L["UI_LEDGER_HOVER_DEPOSIT_BACK"] = "Deposit returned"

-- The hover of a summary tile whose class the store has never carried. A zero would
-- claim the addon looked and found nothing, so the tile shows a dash and its hover says
-- the class is unrecorded and names what records it. Expired-auction returns have no
-- recorder, and the Net tile's hover says so without a "yet".
L["UI_LEDGER_MISSING_SALES"] = "No sale has been recorded yet. Sales are read from invoice"
    .. " mail."
L["UI_LEDGER_MISSING_PURCHASES"] = "No purchase has been recorded yet. An auction-house"
    .. " purchase is recorded when you buy it or open its invoice mail."
L["UI_LEDGER_MISSING_FEES"] = "No fee or deposit has been recorded yet. Invoices and the"
    .. " addon's posts record them."
L["UI_LEDGER_MISSING_RETURNS"] = "Expired-auction returns are not recorded."

L["UI_LEDGER_BREAKDOWN_ITEM"] = "This item, in this range"
L["UI_LEDGER_BREAKDOWN_WHO"] = "All items, per character"
L["UI_LEDGER_BREAKDOWN_HINT"] = "Click a row to see that item on its own."
-- While one item is drilled: the line under the list, and the header's filter chip (%s
-- is the item's name, a close mark after it) with its hover.
L["UI_LEDGER_DRILLED_HINT"] = "Showing one item. Click its row again, or clear the filter"
    .. " above, to see every row."
-- The same line after a drill from another section, where no row here is selected.
L["UI_LEDGER_DRILLED_HINT_CHIP"] = "Showing one item. Clear the filter above to see every row."
L["UI_LEDGER_FILTER_CHIP"] = "%s ×"
L["UI_LEDGER_FILTER_TIP"] = "Show every row again."
L["UI_LEDGER_ITEM_MOVED"] = "Units in and out"
L["UI_LEDGER_ITEM_MOVED_VALUE"] = "%d in, %d out"
L["UI_LEDGER_ITEM_GROSS_IN"] = "Gross in"
L["UI_LEDGER_ITEM_GROSS_OUT"] = "Gross out"
L["UI_LEDGER_ITEM_NET"] = "Net"
L["UI_LEDGER_ITEM_AVERAGE"] = "Your own average sale price"
L["UI_LEDGER_ITEM_NO_SALES"] = "No sales in this range"
L["UI_LEDGER_ITEM_FALLBACK"] = "Item %d"
L["UI_LEDGER_WHO_MORE_ONE"] = "and %d more character"
L["UI_LEDGER_WHO_MORE_MANY"] = "and %d more characters"

-- The footer prints news only: how many rows are kept and for how long, rows removed to
-- make room, a lane the desktop app has not opened (owner 2026-09-25: no sent or shared
-- reminders, one trimmed lane-off line), and the three capability faults, each in its
-- own number. Nothing prints for what did not happen. The age clause (RETENTION) is
-- said only while the desktop app collects the rows; otherwise the count alone (KEPT).
L["UI_LEDGER_FOOTER_KEPT_ONE"] = "%d row of %d kept."
L["UI_LEDGER_FOOTER_KEPT_MANY"] = "%d rows of %d kept."
L["UI_LEDGER_FOOTER_RETENTION_ONE"] = "%d row of %d kept. Rows the desktop app has"
    .. " collected are removed after %d days."
L["UI_LEDGER_FOOTER_RETENTION_MANY"] = "%d rows of %d kept. Rows the desktop app has"
    .. " collected are removed after %d days."
L["UI_LEDGER_FOOTER_DROPPED_ONE"] = "%d old row was removed to make room."
L["UI_LEDGER_FOOTER_DROPPED_MANY"] = "%d old rows were removed to make room."
L["UI_LEDGER_FOOTER_CONSENT_OFF"] = "Entries stay on this computer."
L["UI_LEDGER_FOOTER_LANE_OFF"] = "Recording is switched off in the addon, so nothing new is"
    .. " written."
L["UI_LEDGER_FAULT_NO_CLOCK_ONE"] = "%d invoice could not be recorded: the game's server"
    .. " clock did not answer."
L["UI_LEDGER_FAULT_NO_CLOCK_MANY"] = "%d invoices could not be recorded: the game's server"
    .. " clock did not answer."
L["UI_LEDGER_FAULT_ARITY_ONE"] = "%d mail reported an invoice the addon cannot read."
L["UI_LEDGER_FAULT_ARITY_MANY"] = "%d mails reported an invoice the addon cannot read."
L["UI_LEDGER_FAULT_TEMP_ONE"] = "%d placeholder invoice was seen and deliberately not"
    .. " booked."
L["UI_LEDGER_FAULT_TEMP_MANY"] = "%d placeholder invoices were seen and deliberately not"
    .. " booked."
L["UI_LEDGER_STORE_UNREADABLE"] = "This character's ledger could not be read."

-- The list's empty view names WHICH emptiness it is: an empty STORE keeps the shell's
-- own title and sentence; these are the other two, plus the next step for an empty
-- store. An empty RANGE has a title and a press of its own (the record holds rows, so
-- "No records yet" over it was untrue; the press turns to "Everything kept",
-- UI_LEDGER_RANGE_ALL). A search that matched nothing is titled by the list's own
-- UI_LIST_NO_MATCH_TITLE and cleared by its UI_LIST_CLEAR_SEARCH press.
L["UI_LEDGER_EMPTY_RANGE"] = "Nothing was recorded in this range. A longer range reaches"
    .. " older rows."
L["UI_LEDGER_EMPTY_RANGE_TITLE"] = "Nothing to show"
L["UI_LEDGER_EMPTY_RANGE_ACTION"] = "Show all"
L["UI_LEDGER_EMPTY_FILTER"] = "No row in this range matches the search."
L["UI_LEDGER_EMPTY_NEXT"] = "Sales, purchases and posts appear here as the game reports"
    .. " them."

-- ── The Dashboard's ranges and dates (addon/UI/ViewDashboard.lua) ───────────
--
-- The four range chips that drive the whole page (owner 2026-09-25: "it should have
-- 1d 3d 7d and 30d"). The page's other words are in the overhaul block at the end of
-- this file.
L["UI_DASH_RANGE_1D"] = "1 day"
L["UI_DASH_RANGE_3D"] = "3 days"
L["UI_DASH_RANGE_7D"] = "7 days"
L["UI_DASH_RANGE_30D"] = "30 days"
-- A day bar that is a UTC day rather than the player's own says so beside its date:
-- the daily net is bucketed on the UTC day, and a bare date would put an evening
-- sale in the Americas on the next day's bar with nothing to say why.
L["UI_DASH_DAY_UTC"] = "%s UTC"
-- A short date, one key per month: the chart's first and last day, a sale in the
-- recent-transactions block and the task list's good-until date. %s is the day of
-- the month as two digits ("04"). Each value is the WHOLE date — the month's usual
-- abbreviation and where the day goes — so a language that writes the day first
-- puts the %s first ("%s. Sep."). Keep it about as short as the English: it sits in a
-- chart corner beside the other end's date.
L["UI_DASH_DATE_JAN"] = "Jan %s"
L["UI_DASH_DATE_FEB"] = "Feb %s"
L["UI_DASH_DATE_MAR"] = "Mar %s"
L["UI_DASH_DATE_APR"] = "Apr %s"
L["UI_DASH_DATE_MAY"] = "May %s"
L["UI_DASH_DATE_JUN"] = "Jun %s"
L["UI_DASH_DATE_JUL"] = "Jul %s"
L["UI_DASH_DATE_AUG"] = "Aug %s"
L["UI_DASH_DATE_SEP"] = "Sep %s"
L["UI_DASH_DATE_OCT"] = "Oct %s"
L["UI_DASH_DATE_NOV"] = "Nov %s"
L["UI_DASH_DATE_DEC"] = "Dec %s"

-- ── The two auction-house execution surfaces (addon/UI/Auctioning.lua and
--    addon/UI/CancelScan.lua) ───────────────────────────────────────────────
--
-- Two panes and one queue. The AUCTIONING section is the player's own listings
-- above the post queue, and the two are gated differently on purpose: pane 1
-- depends only on the auction house being open and the owned read having answered,
-- so a player with no posting operation yet still sees their own auctions rather
-- than an empty panel. The CANCEL SCAN section is the undercut sweep's proposals,
-- ranked by what is at risk.
--
-- The section states are a CLOSED set in both files, because an unenumerated reason
-- string is how a fail-visible rule becomes a blank panel — and every sentence here
-- is one of those states, one of the row words, or a counter. The counters are
-- ICU-style format keys rather than concatenations: a translator needs the whole
-- sentence to reorder it.
--
-- Words this pair deliberately does NOT own: every refusal `AHPost.lua`,
-- `AHCancel.lua` and `AHCoordinator.lua` already have a sentence for. Three homes
-- for one refusal is how a player comes to believe two of them are different
-- states, so the surfaces read those lanes' own accessors instead.
L["AUC_PANE_MY_AUCTIONS"] = "My auctions"
L["AUC_MY_EMPTY"] = "You have nothing posted on this realm."
L["AUC_MY_AH_CLOSED"] = "Open the auction house to see your own listings."
L["AUC_STATE_READING"] = "Reading your auctions."
-- The post queue's own states.
L["AUC_STATE_AH_CLOSED"] = "open the auction house to work this list."
L["AUC_STATE_WRONG_SCOPE"] = "These posting tasks belong to another character or realm."
L["AUC_STATE_ADAPTER_DISABLED"] = "posting is switched off."
L["AUC_STATE_ADAPTER_UNSUPPORTED"] = "The game will not let an addon post for you. Post in the auction house's own window and this list follows along."
L["AUC_STATE_IN_COMBAT"] = "not while you are in combat."
L["AUC_STATE_SWEEP_RUNNING"] = "A market scan is running. It finishes first."
L["AUC_STATE_PLAYER_RESULTS"] = "waiting: you or another addon is searching."
L["AUC_STATE_SEARCH_BUDGET"] = "No searches left this visit. Close and reopen the auction house."
L["AUC_STATE_THROTTLED"] = "The auction house is throttling. Waiting for a turn."
L["AUC_STATE_BUILDING"] = "pricing the queue."
L["AUC_STATE_REPRICE"] = "re-checking the price."
L["AUC_STATE_DIFF"] = "Something changed. Check the difference."
-- The queue before its build: the lane builds only when the player presses for it,
-- so an empty queue beside a plan is one nobody has priced yet.
L["AUC_STATE_ALL_BLOCKED"] = "Nothing here can be posted right now. Each row says why."
-- The four words one of the player's OWN listings carries. `undercut` and `lowest`
-- come from the current cancel-scan run alone; `expiring` is the listing's own
-- time-left band, which is the player's own fact rather than the market's.
L["AUC_OWNED_UNDERCUT"] = "Undercut"
L["AUC_OWNED_LOWEST"] = "Lowest"
L["AUC_OWNED_EXPIRING"] = "Expiring"
L["AUC_OWNED_UNKNOWN"] = "Unchecked"
L["AUC_OWNED_SOLD"] = "Sold"
-- The queue's own row words, for the states the lane's own vocabularies do not
-- carry a sentence for.
L["AUC_ROW_READY"] = "Ready"
L["AUC_ROW_SKIPPED"] = "Skipped"
L["AUC_ROW_QUEUED"] = "Queued"
-- The row's state as the one word its badge carries; the row's whole sentence is
-- the detail line's once the row is focused.
L["AUC_ROW_REPRICE"] = "Re-checking"
L["AUC_ROW_BLOCKED"] = "Blocked"
-- Column heads. Everything else reads out of the shared widget catalog, because one
-- Qty column reads "Qty" in every section in every language.
L["AUC_COL_UNIT"] = "Unit"
L["AUC_COL_TOTAL"] = "Total"
L["AUC_COL_DEPOSIT"] = "Deposit"
L["AUC_COL_YOUR_PRICE"] = "Your price"
L["AUC_COL_LOWEST"] = "Lowest"
-- The client's own time-left enum, as words. A bare 1..4 on a money screen is a
-- number the player has to decode. %d is the hour the client's Long band ends: 8 on
-- Classic Era, 12 everywhere else.
L["AUC_TIME_SHORT"] = "under 30 min"
L["AUC_TIME_MEDIUM"] = "30 min – 2 h"
L["AUC_TIME_LONG"] = "2 – %d h"
L["AUC_TIME_VERY_LONG"] = "over %d h"
-- The presses. "Post next" and "Cancel next" are the shared confirmation catalog's
-- (UI/Widgets.lua) and "Rescan"/"Skip" the shared button catalog's; only the words
-- neither of them owns live here.
-- The client's own second press: an ACTION caption, because it lists the auction the
-- player already confirmed; the state line beside it says why it is needed.
L["AUC_CONFIRM_CLIENT"] = "Confirm the post"
L["AUC_ACCEPT_DIFF"] = "Post the difference"
L["AUC_CANCEL_START"] = "Scan my auctions"
L["AUC_CANCEL_STOP"] = "Stop"
-- The counters and the confirm bar's own two lines.
L["AUC_STATUS_POSTED_UNDERCUT"] = "%d posted · %d undercut"
L["AUC_STATUS_QUEUE"] = "%d ready · %d blocked"
L["AUC_STATUS_PRICED"] = "priced %d of %d"
L["AUC_STATUS_SCANNED"] = "scanned %d of %d"
L["AUC_STATUS_BUDGET_LEFT"] = "%d searches left"
L["AUC_STATUS_BUDGET_LEFT_ONE"] = "%d search left"
-- Two counters on one meta line; the halves are whole phrases a translator reorders
-- on their own.
L["AUC_STATUS_JOIN"] = "%s · %s"
L["AUC_DURATION_HOURS"] = "%d h"
L["AUC_QTY_STACKS"] = "%d (x%d)"
-- The focused row's detail line on a legacy house, before the post stages the stack:
-- the client prices a deposit only for what is in its sell slot. The press stages,
-- reads, posts and empties the slot in one click, so the figure is said on the
-- listing's own outcome line instead (AUC_OUTCOME_DEPOSIT).
L["AUC_DEPOSIT_AT_STAGING"] = "deposit charged when it lists"
L["AUC_OUTCOME_DEPOSIT"] = "deposit %s"
L["AUC_LISTED_NAMED"] = "listed %s ×%d for %s"
L["AUC_POSTED_ITEM_FALLBACK"] = "Item %d"
-- The cancel-scan section's own sentences.
L["AUC_CANCEL_TITLE"] = "Cancel scan"
L["AUC_CANCEL_NOTHING"] = "None of your listings is undercut."
L["AUC_CANCEL_WRONG_SCOPE"] = "these cancel tasks belong to another character or realm."
L["AUC_CANCEL_PICK"] = "pick a listing to cancel it."
-- The sweep's own line, short enough for the compact dock's one-line state sentence
-- (the head beside it already says how far the sweep got).
L["AUC_CANCEL_SCANNING"] = "checking the market."
-- The bar's fragment while your own listings are read, after its title ("Waiting for
-- the game: reading your auctions."). The cancel scan's own key, in lower case: pane 1
-- of the Auctioning section draws AUC_STATE_READING as a sentence of its own.
L["AUC_CANCEL_READING"] = "reading your auctions."
L["AUC_CANCEL_TITLE_SCANNING"] = "Checking your listings"
L["AUC_CANCEL_SELECTED"] = "%d to cancel"
L["AUC_CANCEL_LOWEST_AGE"] = "read %s"
L["AUC_CANCEL_SKIPPED"] = "Left alone"
-- A cancel the player made, settled from the lane's own observation.
L["AUC_CANCEL_DONE"] = "cancelled; the item comes back to you in the mail."
-- The cancels the player made on this visit (the head), the queue their cancels
-- emptied, and a legacy row the owner list no longer accounts for.
L["AUC_CANCEL_CANCELLED_COUNT"] = "%d cancelled"
L["AUC_CANCEL_TITLE_CLEARED"] = "Nothing left to cancel"
L["AUC_CANCEL_CLEARED"] = "The listings this scan checked are cancelled or gone."
L["AUC_CANCEL_MOVED_RESCAN"] = "that listing moved on your list, so press Rescan to check it again."
-- The last cancel named on the bar (its item, or "item <id>" for one the client has
-- not named yet), and a Rescan the search rule refused over rows already checked.
L["AUC_CANCEL_DONE_NAMED"] = "cancelled %s ×%d, which comes back to you in the mail."
L["AUC_CANCEL_ITEM_FALLBACK"] = "Item %d"
L["AUC_CANCEL_RESCAN_REFUSED_TITLE"] = "Rescan did not run"
-- The verdict column's words for the four verdicts pane 1 has no word for; the two
-- it has (undercut, lowest) are AUC_OWNED_* above, so a listing reads the same in
-- both sections.
L["AUC_VERDICT_CLOSE"] = "Near lowest"
L["AUC_VERDICT_AT_FLOOR"] = "At min price"
L["AUC_VERDICT_NOT_EXPIRING"] = "Not expiring"
L["AUC_VERDICT_UNCHECKED"] = "Unchecked"
-- A legacy row the owner list no longer accounts for, in the verdict column.
L["AUC_CANCEL_MOVED"] = "Moved"
-- The cancel-scan head's result when nothing is left to cancel, the state view's
-- titles and next steps for the states that show no rows (each a sentence of its
-- own), the count of cancel tasks a task list holds (a count, nothing else), the
-- bar's title while a sweep runs, and the cost of cancelling as a labelled figure:
-- COST_BID and COST_DEPOSIT follow the label on its line and keep their lower case.
L["AUC_CANCEL_HEAD_NONE"] = "Nothing to cancel"
L["AUC_CANCEL_TITLE_UNSCANNED"] = "Not checked yet"
L["AUC_CANCEL_TITLE_NO_LISTINGS"] = "Nothing listed"
L["AUC_CANCEL_NO_LISTINGS_NEXT"] = "Post from your bags on the Auctioning tab, then scan them here."
L["AUC_CANCEL_TITLE_WRONG_SCOPE"] = "Not for this character"
L["AUC_CANCEL_TITLE_OFF"] = "Switched off"
L["AUC_CANCEL_CLOSED_NEXT"] = "Visit an auctioneer, then press Scan my auctions."
L["AUC_CANCEL_TASKS_WAITING"] = "%d cancel tasks on your task list are waiting."
L["AUC_CANCEL_TASKS_WAITING_ONE"] = "%d cancel task on your task list is waiting."
L["AUC_CANCEL_RESCAN_NEXT"] = "Press Rescan to check again."
L["AUC_CANCEL_BAR_SCANNING"] = "Scanning"
L["AUC_CANCEL_COST_LABEL"] = "Cancel fee"
L["AUC_CANCEL_COST_BID"] = "this auction has a bid"
L["AUC_CANCEL_COST_DEPOSIT"] = "your deposit"

-- The Dashboard's cards that keep their earlier words (addon/UI/ViewDashboard.lua).
--
-- TWO ABSENCES, TWO SENTENCES, AND NEVER A ZERO. `auctions are not tracked in this
-- version of WoW` is a client that publishes no owned-auction read at all; `nothing
-- has been read from your auction house yet` is a reading that has not happened. A
-- `0` under either would be this addon claiming the player has no listings, which is
-- a fact it does not have.
L["UI_DASH_AUCTIONS_TITLE"] = "Your auctions"
-- The sum of the player's own listings' buyouts: their own asking prices, which
-- nobody has paid, named in the auction house's own word.
L["UI_DASH_AUCTIONS_ASKED"] = "Total buyout"
L["UI_DASH_AUCTIONS_NO_CLIENT"] = "Auctions are not tracked in this version of WoW."
L["UI_DASH_AUCTIONS_PENDING"] = "Nothing read from your auction house yet. Open it once to"
    .. " count your listings."
L["UI_DASH_RECENT_TITLE"] = "Recent sales and purchases"
-- Two spellings of one line: the deadline is a `date()` call away and a client with
-- a stripped environment answers nothing, so the list then stands on its own rather
-- than beside the word "nil". Never its sequence ("task list #42"): that is the
-- delivery's generation, a number that means nothing to a player.
L["UI_DASH_SYNC_PLAN"] = "Task list good until %s"
L["UI_DASH_SYNC_PLAN_PLAIN"] = "Task list active"

-- ── The destroy family's write half (addon/DestroyAdapter.lua) ───────────────
--
-- One sentence per refusal the destroy adapter can answer, the two guided-manual
-- instructions the shipped fallback shows, and the value words the confirmation
-- renders. Every one is resolved at CALL time by the adapter, which loads before
-- this file.
--
-- The unknown word is its own key rather than a formatted zero: a destroy with no
-- yield data has an unknown margin, and rendering that as "0" would be a figure the
-- plan never carried on the one family a player cannot undo.
L["DESTROY_VALUE_UNKNOWN"] = "unknown"
L["DESTROY_CONFIRM_VALUE"] = "this stack is worth %s; the expected gain is %s"
L["DESTROY_PROGRESS"] = "%d of %d destroyed"
L["DESTROY_COMBINE_STACKS"] = "combine your stacks: %d of %d needed for one go"
L["DESTROY_GUIDED_PLAIN"] = "do it yourself from your bags; this list checks it happened."
L["DESTROY_GUIDED_SLOT"] = "cast %s yourself and pick bag %d slot %d; this list checks it happened."
L["DESTROY_CAST_FIRST"] = "cast %s first"
L["DESTROY_REFUSAL_ADAPTER_DISABLED"] = "destroying is switched off in the addon."
L["DESTROY_REFUSAL_ADAPTER_UNSUPPORTED"] = "the game does not offer the call this destroy needs."
L["DESTROY_REFUSAL_IN_COMBAT"] = "not while you are in combat."
L["DESTROY_REFUSAL_THROTTLED"] = "there is no room to record this one; reload to send what is waiting."
L["DESTROY_REFUSAL_PLAN_STALE"] = "your task list is out of date; reload once the desktop app has fetched a new one."
L["DESTROY_REFUSAL_SCHEMA_UNSUPPORTED"] = "the addon does not understand that destroy yet; update it."
L["DESTROY_REFUSAL_VALIDATION_FAILED"] = "that destroy did not survive checking and will not be offered."
L["DESTROY_REFUSAL_WRONG_REALM"] = "that destroy belongs to another realm."
L["DESTROY_REFUSAL_WRONG_CHARACTER"] = "that destroy belongs to another character."
L["DESTROY_REFUSAL_HOUSE_CLOSED"] = "open the window this destroy needs."
L["DESTROY_REFUSAL_CLIENT_REFUSED"] = "the game did not perform that destroy."
L["DESTROY_REFUSAL_MECHANIC_UNAVAILABLE"] = "the game offers no way to do that from a button; destroy it yourself."
L["DESTROY_REFUSAL_NO_PENDING_CAST"] = "cast the spell first; nothing was touched."
L["DESTROY_REFUSAL_SPELL_UNKNOWN"] = "this character has not learned that spell."
L["DESTROY_REFUSAL_ITEM_ABSENT"] = "that item is not where this destroy expected it."
L["DESTROY_REFUSAL_VARIANT_MISMATCH"] = "that slot no longer holds the item this destroy named."
L["DESTROY_REFUSAL_MIN_STACK_SHORT"] = "that stack is too small for one go; combine it first."
L["DESTROY_REFUSAL_LOCALLY_IGNORED"] = "you asked this addon to skip this item."
L["DESTROY_REFUSAL_NEGATIVE_MARGIN"] = "your task list expects that to lose money; it will not be offered."
L["DESTROY_REFUSAL_DESTROY_IN_FLIGHT"] = "the last one has not finished; wait for your bags to settle."
L["DESTROY_REFUSAL_REVALIDATION_DIFF"] = "something changed since this was checked; look at the difference first."
L["DESTROY_REFUSAL_ACTION_FORBIDDEN"] = "the game blocked that call from an addon; do it yourself and this list follows."
L["DESTROY_REFUSAL_ACTION_BLOCKED"] = "the game blocked that call here; do it yourself and this list follows."
L["DESTROY_REFUSAL_CALL_REFUSED_UNATTRIBUTED"] = "the game did nothing and did not say why."

-- ── The Mail section's inbox pane (addon/Logistics.lua, story ES-LOG-20) ────
--
-- The surface half of `MailAdapter.lua`'s collection lane. `LOGISTICS_COLLECT_COST`
-- is NOT here: the cost sentence is the adapter's own (`MAIL_COLLECT_COST`), read
-- through `BBB:MailCollectCostText()` so the surface and `/bbb verify` cannot come
-- to describe the granularity differently.
L["LOGISTICS_COLLECT_HEADING"] = "Your mailbox"
L["LOGISTICS_COLLECT_EMPTY_TITLE"] = "Mailbox empty"
L["LOGISTICS_COLLECT_READING_TITLE"] = "Reading your mailbox"
L["LOGISTICS_COLLECT_SHUT"] = "Open a mailbox to collect what is waiting in it."
L["LOGISTICS_COLLECT_EMPTY"] = "Your mailbox is empty."
L["LOGISTICS_COLLECT_UNSUPPORTED"] = "The game will not let an addon empty a mailbox. Use the mailbox itself."
L["LOGISTICS_COLLECT_ARMED_ONE"] = "%d mail queued."
L["LOGISTICS_COLLECT_ARMED_MANY"] = "%d mails queued."
L["LOGISTICS_COLLECT_CHARGE"] = "You will pay"
L["LOGISTICS_COLLECT_CHARGE_TO"] = "You will pay %s"
-- An inbox row's state word, in its State column: the inbox's own words, not the
-- shared status words (UI_STATUS_*), whose tones mean other things. "In mailbox" is a
-- mail no press will take, "To collect" one the player queued for the Collect next
-- press, "Collecting" the one being taken now, and "On delivery" a cash-on-delivery
-- mail, which keeps saying so once queued. Labels: capitalised, no full stop.
L["LOGISTICS_COLLECT_ROW_COD"] = "On delivery"
L["LOGISTICS_COLLECT_ROW_TO_COLLECT"] = "To collect"
L["LOGISTICS_COLLECT_ROW_IN_MAILBOX"] = "In mailbox"
L["LOGISTICS_COLLECT_ROW_TAKING"] = "Collecting"
L["LOGISTICS_COLLECT_ROW_TO_COLLECT_COD"] = "To collect, on delivery"
L["LOGISTICS_COLLECT_NOTHING_ARMED"] = "Queue a mail first: nothing is waiting on a confirmation."
L["LOGISTICS_COLLECT_PICK_ROW"] = "Pick a mail in the list first."
L["LOGISTICS_COLLECT_ALL"] = "Queue all"
L["LOGISTICS_COLLECT_THIS"] = "Queue this one"
L["LOGISTICS_COLLECT_STOP"] = "Clear queue"
L["LOGISTICS_COLLECT_NEXT"] = "Collect next"

-- ── The four logistics slash arms (addon/Core.lua, story ES-LOG-20) ─────────
--
-- `/bbb logistics [moves|mail|vendor|destroy]` opens the shell at a section and
-- prints nothing; the three arms that PRINT are here. Two of them manage a local
-- list the player owns — the mail allowlist (spec 07 section 9.4) and the "skip
-- always" list (section 5.5) — and the third is the coverage read-out the in-client
-- checklist pastes back (section 11.6 steps 2 and 11). `/bbb logistics unskip
-- <item|all>` rides the skip list's arm: it says what it stopped skipping, then
-- prints the same list; `i:2589` and `all` are what the player types, so they stay
-- as they are in every translation.
--
-- The read-out's own words (`open`, `shut`, `not delivered`, `(truncated)`) are
-- their own keys rather than literals inside the templates: they appear on several
-- lines each, and a translator handed one template with four English words baked
-- into it cannot move them.
--
-- The read-out's rows are indented, and the indent is Core.lua's under the rule at
-- the head of this file: four of the values below carried it until the translated
-- locales shipped. The logistics lists' row was nothing but that indent around a
-- name, so it has no key at all and Core.lua prints the name.
L["CMD_LOGISTICS_ALLOW_ADDED"] = "%s may now be offered as a mail recipient."
L["CMD_LOGISTICS_ALLOW_REMOVED"] = "%s will not be offered as a mail recipient any more."
L["CMD_LOGISTICS_ALLOW_FULL"] = "That list already holds %d names; remove one first."
L["CMD_LOGISTICS_ALLOW_MARKETS_FULL"] = "Mail names are already kept for %d markets; remove one market's names while playing there first."
L["CMD_LOGISTICS_ALLOW_INVALID"] = "That is not a character name this addon can mail."
L["CMD_LOGISTICS_ALLOW_UNREADABLE"] = "That list could not be changed here."
L["CMD_LOGISTICS_ALLOW_HEADER"] = "Characters this addon may offer to mail on %s:"
L["CMD_LOGISTICS_ALLOW_EMPTY"] = "No characters are on this realm's mail list yet."
L["CMD_LOGISTICS_IGNORED_HEADER"] = "Items you asked this addon to skip on %s (%d of %d):"
L["CMD_LOGISTICS_IGNORED_EMPTY"] = "Nothing is skipped on this market."
L["CMD_LOGISTICS_UNSKIP_REMOVED"] = "%s is no longer skipped on this market."
L["CMD_LOGISTICS_UNSKIP_NOT_SKIPPED"] = "%s is not skipped on this market."
L["CMD_LOGISTICS_UNSKIP_CLEARED"] = "Items cleared from this market's skip list: %d."
L["CMD_LOGISTICS_UNSKIP_USAGE"] = "Name a skipped item as the list below shows it, or all, as in /bbb logistics unskip i:2589."
L["CMD_LOCATIONS_HEADER"] = "Where this character's stock was read from on %s:"
L["CMD_LOCATIONS_STATE"] = "bank %s, mailbox %s, settings %s"
L["CMD_LOCATIONS_OPEN"] = "open"
L["CMD_LOCATIONS_SHUT"] = "shut"
L["CMD_LOCATIONS_NO_SETTINGS"] = "not delivered"
L["CMD_LOCATIONS_NONE"] = "No reading has been taken on this character yet."
L["CMD_LOCATIONS_BLOCK"] = "%s: %s, %d rows%s, read %s"
L["CMD_LOCATIONS_BLOCK_ONE"] = "%s: %s, %d row%s, read %s"
L["CMD_LOCATIONS_AMBIGUOUS"] = "%d ambiguous rows, %d keys%s"
L["CMD_LOCATIONS_TRUNCATED"] = " (truncated)"

-- ── The local-first foundation (owner 2026-09-25) ──────────────────────────
--
-- The strings Wave 0 of the in-game local-first overhaul ships
-- (docs/superpowers/specs/2026-09-25-ingame-local-first-overhaul.md): the refusals
-- the player's own shopping lists answer with (ShoppingLists.lua) — every one a
-- sentence the player can act on in game, and none of them sends anyone to the
-- website — the two sentences of the shared money box and item drop target
-- (UI/Widgets.lua), and the two phrases `/bbb status` and the login line use for a
-- menu cache the logout safety net dropped (Core.lua's droppedPhrase, beside the
-- mailbox readings). `%d` is a count; the cap sentence's `%s` is an amount already
-- written in the client's own coin marks, and the money box's `%s` an example amount
-- in the same form.
--
-- THE FIVE MARKED BLOCKS BELOW are the overhaul's Wave 1, one per surface lane:
-- shopping, auctioning, crafting, logistics (vendor and warehouse) and dashboard. A
-- lane adds its keys INSIDE its own block and nowhere else, so five branches written
-- in parallel merge without touching one line; every translation carries the same
-- five markers in the same place, and test_locale_translations.lua holds each key to
-- the block it has in this file.
L["SHOP_LIST_REFUSE_STORE"] = "Your shopping lists could not be read, so nothing was changed."
L["SHOP_LIST_REFUSE_LISTS_FULL"] = "You have %d shopping lists, the most this addon keeps. Delete one to make another."
L["SHOP_LIST_REFUSE_LIST_FULL"] = "This list holds %d items, the most one list keeps. Start another list for the rest."
L["SHOP_LIST_REFUSE_LINES_FULL"] = "Your lists hold %d items between them, the most this addon keeps. Remove some to add more."
L["SHOP_LIST_REFUSE_NAME"] = "A list needs a name that is not too long and has no vertical bar in it."
L["SHOP_LIST_REFUSE_NAME_TAKEN"] = "You already have a list with that name."
L["SHOP_LIST_REFUSE_LIST_MISSING"] = "That list is gone; it may have been deleted."
L["SHOP_LIST_REFUSE_LINE_MISSING"] = "That item is no longer on the list."
L["SHOP_LIST_REFUSE_ITEM"] = "That is not an item a shopping list can hold."
L["SHOP_LIST_REFUSE_QTY"] = "Enter a quantity from 1 to %d."
L["SHOP_LIST_REFUSE_CAP"] = "Enter a max price above zero and no more than %s."
L["SHOP_LIST_REFUSE_COUNT"] = "That purchase count could not be recorded."
L["UI_MONEY_INPUT_INVALID"] = "That is not an amount this box can read. Type it like %s."
L["UI_ITEM_DROP_PLACEHOLDER"] = "Shift-click or drag an item here"
L["SV_DROPPED_CACHE"] = "1 menu cache"
L["SV_DROPPED_CACHES"] = "%d menu caches"


-- ── overhaul: shopping ──
--
-- The player's own shopping lists, built and bought in game (UI/Shopping.lua, AHBuy.lua's
-- local lane; owner 2026-09-25, "shopping lists should also be buildable in game").
-- Every sentence says what to do IN GAME and none says a list goes anywhere: the lists
-- stay on this computer. `%s` is a list or item name, an amount already written in the
-- client's coin marks, or (SHOP_CAP_SET_AGE) a "3m ago" age; `%d` is a count, and
-- SHOP_CAP_RATIO's `%d%%` a whole percentage.
L["SHOP_BUY_LINE_DONE"] = "Everything on this line is bought. Raise the quantity or press Reset bought."
L["SHOP_BUY_LINE_REMOVED"] = "that item is no longer on your list, so nothing was bought"
L["SHOP_BUY_LINE_CHANGED"] = "you changed this line; check the new numbers, then press again"
L["SHOP_BUY_CAP_MISSING"] = "Set a max price for this line first."
L["SHOP_PICK_ALL_LISTS"] = "All lists"
L["SHOP_PICK_SYNCED"] = "Synced lists"
L["SHOP_PICK_ENTRY"] = "%s (%d)"
L["SHOP_LIST_DEFAULT_NAME"] = "Shopping list"
L["SHOP_LIST_NAME_PLACEHOLDER"] = "Name the list"
L["SHOP_LIST_NAME_LABEL"] = "List name"
L["SHOP_LIST_DELETE_CONFIRM"] = "Delete %s and its %d items?"
L["SHOP_LIST_DELETE_CONFIRM_ONE"] = "Delete %s and its %d item?"
L["SHOP_LIST_MOVED"] = "%s is now list %d of %d."
L["SHOP_ITEM_ADDED"] = "Added %s to %s."
L["SHOP_ITEM_RAISED"] = "Raised %s on %s to %d."
L["SHOP_LIST_COPIED"] = "Copied %d items to your list %s."
L["SHOP_LIST_COPIED_ONE"] = "Copied %d item to your list %s."
L["SHOP_LIST_COPY_AT_HOUSE"] = "Open the auction house to copy these lists."
L["SHOP_LIST_COPY_NOTHING"] = "Nothing on these lists is left to buy."
L["SHOP_LINE_ON_LIST"] = "On your list %s"
L["SHOP_LINE_ALSO_ON"] = "Also on %s"
L["SHOP_LINE_ALSO_ON_MORE"] = "Also on %s and %d more"
L["SHOP_EDIT_QTY"] = "Quantity"
L["SHOP_EDIT_CAP"] = "Max price each"
L["SHOP_EDIT_CAP_NONE"] = "None yet"
L["SHOP_EDIT_CAP_INVALID"] = "Type a price like %s, then press Enter."
L["SHOP_MARKET_VALUE"] = "Market value"
L["SHOP_LOWEST_BUYOUT"] = "Min buyout"
L["SHOP_NO_MARKET_PRICE"] = "No market price for this item right now."
L["SHOP_CAP_RATIO"] = "Your max price is %d%% of market value."
L["SHOP_CAP_BASIS_MANUAL"] = "your price"
L["SHOP_CAP_BASIS_MARKET"] = "from market value"
L["SHOP_CAP_BASIS_BUYOUT"] = "from min buyout"
L["SHOP_CAP_SET_AGE"] = "%s · set %s"
L["SHOP_EMPTY_NO_LISTS"] = "You have no shopping lists yet."
L["SHOP_EMPTY_NO_LISTS_NEXT"] = "Press New list, then drag an item onto it or shift-click one into the box above."
L["SHOP_EMPTY_LIST"] = "Nothing is on this list yet."
L["SHOP_EMPTY_LIST_NEXT"] = "Drag an item onto the list, or shift-click one into the box above it."
L["SHOP_PICK_A_LINE"] = "Pick an item to set its max price or buy it."
L["SHOP_STATUS_NO_CAP"] = "No max price"
L["SHOP_STATUS_BOUGHT"] = "Bought"
L["SHOP_LIST_NEW"] = "New list"
L["SHOP_LIST_RENAME"] = "Rename"
L["SHOP_LIST_DELETE"] = "Delete"
L["SHOP_LIST_MOVE_UP"] = "Move up"
L["SHOP_LIST_MOVE_DOWN"] = "Move down"
L["SHOP_LIST_SAVE"] = "Save"
L["SHOP_LIST_CANCEL"] = "Cancel"
L["SHOP_LIST_COPY"] = "Copy to my lists"
L["SHOP_USE_MARKET"] = "Use market value"
L["SHOP_USE_BUYOUT"] = "Use min buyout"
L["SHOP_RESET_BOUGHT"] = "Reset bought"
L["SHOP_REMOVE_LINE"] = "Remove from list"
L["SHOP_SLASH_ADD_USAGE"] = "Usage: /bbb shop add <item link or id> [quantity] [max price each, like 12g 40s]"
L["SHOP_SLASH_ADDED"] = "Added %d of %s to your list '%s'."
L["SHOP_SLASH_ADDED_CAP"] = "Added %d of %s to your list '%s', at up to %s each."
L["SHOP_SLASH_BAD_PRICE"] = "That max price could not be read. Type it like %s."
L["SHOP_BUY_DRAFT"] = "Press Enter to save your changes first."
L["SHOP_BUY_CAP_REFUSED"] = "Fix the max price in the box first."
-- Why Buy next is greyed over a reading with nothing to buy, on the press's hover: a
-- sentence each. The status column's chips for the same two readings ("None at max",
-- "Partial") name a row's state in a word and do not say why a press is greyed.
L["SHOP_BUY_NONE_AT_MAX"] = "Nothing is listed at your max price."
L["SHOP_BUY_PARTIAL"] = "Only part of the listings was checked."
L["SHOP_CAP_BASIS_SYNCED"] = "from your synced list"
L["SHOP_LIST_COPIED_NO_CAP"] = "%d of them came without a max price; set one before Buy next."
L["SHOP_COL_MAX_PRICE"] = "Max price"
L["SHOP_ROW_SYNCED"] = "Synced"
L["SHOP_LIST_COPIED_LISTS"] = "Copied %d items into %d new lists of yours."
L["SHOP_FUNDS_SHORT_TITLE"] = "Not enough gold"
L["SHOP_CAP_TOTAL_LABEL"] = "Max total"
L["SHOP_OVER_CEILING"] = "no listing fits the %s you set for the whole purchase"
L["SHOP_OVER_CEILING_SAMPLE"] = "no listing checked so far fits the %s you set for the whole purchase"


-- ── overhaul: auctioning ──
L["AUC_PANE_POST_BAGS"] = "Post from your bags"
L["AUC_STATE_BAGS_EMPTY"] = "Nothing in your bags can be auctioned. Carry something to sell and it shows up here."
L["AUC_STATE_CHOOSE"] = "pick an item to price and post it, or price them all."
L["AUC_TITLE_CLOSED"] = "Auction house closed"
L["AUC_TITLE_CHOOSE"] = "Nothing selected"
L["AUC_ROW_CHECKING"] = "Checking"
L["AUC_ROW_NEEDS_PRICE"] = "Needs price"
L["AUC_COL_HAVE"] = "In bags"
L["AUC_COL_SOURCE"] = "Price from"
L["AUC_COL_DURATION"] = "Time"
L["AUC_CHECK_PRICES"] = "Price all items"
L["AUC_STATUS_ITEMS"] = "%d items"
L["AUC_STATUS_ITEMS_ONE"] = "%d item"
L["AUC_SOURCE_AGE_UNKNOWN"] = "age unknown"
L["AUC_SOURCE_FIXED"] = "your price"
L["AUC_SOURCE_LIVE"] = "lowest listing · %s"
L["AUC_SOURCE_LIVE_EMPTY"] = "nobody else is selling it · %s"
L["AUC_SOURCE_BUYOUT"] = "undercut min buyout · %s"
L["AUC_SOURCE_MARKET"] = "market value · %s"
L["AUC_SOURCE_LAST"] = "last posted · %s"
L["AUC_SOURCE_BELOW_FLOOR"] = "under your min price"
L["AUC_CHEAPER_WARNING"] = "a listing at %s each is cheaper"
L["AUC_EDIT_PRICE"] = "Price"
L["AUC_EDIT_PRICE_HINT"] = "type a price"
L["AUC_EDIT_STACK"] = "Stack"
L["AUC_EDIT_QUANTITY"] = "Quantity"
L["AUC_EDIT_STACKS"] = "Stacks"
L["AUC_EDIT_DURATION"] = "Duration"
L["AUC_EDIT_RESET"] = "Use suggested"
L["AUC_DURATION_SHORT"] = "Short"
L["AUC_DURATION_MEDIUM"] = "Medium"
L["AUC_DURATION_LONG"] = "Long"
L["AUC_RULES_OPEN"] = "Posting rules"
L["AUC_RULES_CLOSE"] = "Back to your items"
L["AUC_RULES_UNDERCUT"] = "Undercut"
L["AUC_RULES_UNDERCUT_SILVER"] = "Undercut in whole silver"
L["AUC_RULES_FLOOR"] = "Min price"
L["AUC_RULES_CEILING"] = "Max price"
L["AUC_RULES_OF_VALUE"] = "of value"
L["AUC_RULES_VENDOR"] = "Never post below the vendor price"
L["AUC_RULES_NOTE"] = "An item's value is its market value, else its min buyout, else what you last posted it at. A price you type on an item replaces these rules for it."
L["AUC_DEFAULT_REFUSED_INVALID"] = "That is not a value this setting takes. Nothing was changed."
L["AUC_DEFAULT_REFUSED_ORDER"] = "Your min price has to stay at or under your max price. Nothing was changed."
L["AUC_DEFAULT_REFUSED_UNREADABLE"] = "Your auctioning settings could not be read. Nothing was changed."
L["AUC_TERMS_REFUSED_NOT_LOCAL"] = "Only an item from your bags takes your own price."
L["AUC_TERMS_REFUSED_IN_FLIGHT"] = "A post of this item is still being confirmed. Wait for it first."
L["AUC_TERMS_REFUSED_TOO_LOW"] = "This auction house takes whole silver. Type at least 1 silver."
L["AH_POST_DEFER_NEEDS_PRICE"] = "Nothing prices this item yet. Type the price you want."
L["AUC_NEEDS_PRICE_UNREAD"] = "No listings could be read for this item yet. Type the price you want."
L["AUC_SOURCE_CEILING"] = "your max price · %s"
L["AUC_SUB_HAVE"] = "%d in bags"
L["AUC_SUB_STACKS_ONE"] = "stack of %d"
L["AUC_SUB_STACKS"] = "%d stacks of %d"
L["AUC_SUB_TO_POST"] = "%d to post"
L["AUC_SUB_LISTED"] = "%d of %d listed"
L["AUC_SUB_DURATION"] = "%d h listing"
L["AUC_SUB_NEUTRAL_HOUSE"] = "neutral auction house"
L["AUC_OFFER_LINE"] = "no market value to compare with · offered from the lowest listing · %s"
L["AUC_EDIT_ACCEPT"] = "Use this price"
L["AUC_EDIT_ACCEPT_FLOOR"] = "Use min price"
L["AUC_CANCEL_NO_LISTINGS"] = "You have nothing listed here. Post from your bags on the Auctioning tab, then scan."
L["AUC_CANCEL_UNSCANNED"] = "Press Scan my auctions to check your listings against the market."
L["AUC_STATE_NEEDS_PRICE"] = "This item needs your price. Type one, or use the price on offer."
L["AUC_STATE_NEEDS_PRICE_TYPED"] = "This item needs your price. Type one above."
L["AUC_PRESS_STACK"] = "stack %d of %d"
L["AUC_DETAIL_POST"] = "%d × %s each"
L["AUC_PLAN_TAG"] = "task list"
L["AUC_PLAN_TERMS"] = "set by your task list"
L["AUC_MY_SHOW"] = "Show"
L["AUC_MY_HIDE"] = "Hide"
L["AUC_SETTINGS_NOTE"] = "How your items are posted: the undercut, the limits you accept and the duration."
L["AUC_SKIP_FIGURES"] = "lowest listing %s · your min price %s"
L["AUC_SKIP_FIGURES_AGED"] = "lowest listing %s · %s · your min price %s"
L["AUC_STATE_BELOW_FLOOR"] = "The listings are under your min price. Use it, or type a price to post anyway."


-- ── overhaul: crafting ──
-- The crafting menu working on its own in game (Crafting.lua, CraftQueue.lua):
-- the Recipes tab, the player's own queue, the Materials tab and the figures
-- beside each. Every figure names its source and age; no line here says where
-- data goes or sends the player anywhere but the game (owner 2026-09-25).
L["CRAFT_TAB_RECIPES"] = "Recipes"
L["CRAFT_COL_PROFIT"] = "Profit"
L["CRAFT_COL_COST"] = "Cost"
L["CRAFT_COL_AGE"] = "Age"
L["CRAFT_COL_BAGS"] = "Bags"
L["CRAFT_COL_BANK"] = "Bank"
L["CRAFT_COL_ALTS"] = "Alts"
L["CRAFT_COL_SHORT"] = "Short"
L["CRAFT_COL_UNIT"] = "Each"
L["CRAFT_COL_SHORT_COST"] = "To buy"
L["CRAFT_ORIGIN_LOCAL"] = "Yours"
L["CRAFT_ORIGIN_PLAN"] = "Task list"
L["CRAFT_RECIPE_QUEUE"] = "Queue"
L["CRAFT_RECIPE_QUEUE_NONE"] = "select a recipe to queue it."
L["CRAFT_RECIPE_SHOP_NONE"] = "select a recipe that is short of something."
L["CRAFT_QUEUED"] = "Queued: %s × %d. It is on the Queue tab."
L["CRAFT_QUEUE_EMPTY"] = "Pick a recipe on the Recipes tab, set how many, and press Queue."
L["CRAFT_QUEUE_EMPTY_TITLE"] = "Your queue is empty"
L["CRAFT_SHOW_RECIPES"] = "Show recipes"
L["CRAFT_QUEUE_READY"] = "%s is open · %d ready to craft."
L["CRAFT_QUEUE_NOT_LISTED"] = "Open %s once so the game lists this recipe."
L["CRAFT_QUEUE_OPEN_LINE"] = "Open %s to craft this."
-- What one press of the queue's Craft next makes, on its bar: the section's own
-- sentence (the adapter's `CRAFT_BATCH_SIZE` follows a name on a pane, and the bar
-- carries none over a selected row). As short as the adapter's line on purpose: the
-- count closes the sentence, and a longer one lost it to the ellipsis on a translated
-- bar at a 1.4x text scale.
L["CRAFT_QUEUE_PRESS_MAKES"] = "This makes %d."
L["CRAFT_QUEUE_REMOVE"] = "Remove"
L["CRAFT_QUEUE_REMOVE_NONE"] = "select a row of your own to remove it."
L["CRAFT_QUEUE_CLEAR"] = "Clear queue"
L["CRAFT_QUEUE_CLEAR_YES"] = "Yes, clear"
L["CRAFT_QUEUE_CLEAR_CONFIRM"] = "Take all %d recipes off your queue? Press again to confirm."
L["CRAFT_QUEUE_CLEAR_CONFIRM_ONE"] = "Take this recipe off your queue? Press again to confirm."
L["CRAFT_QUEUE_QTY"] = "Queued"
L["CRAFT_QUEUE_REFUSE_STORE"] = "Your craft queue could not be read, so nothing was changed."
L["CRAFT_QUEUE_REFUSE_FULL"] = "Your craft queue holds %d recipes, the most it keeps. Remove one to add another."
L["CRAFT_QUEUE_REFUSE_QTY"] = "A queued recipe holds between 1 and %d crafts."
L["CRAFT_QUEUE_REFUSE_RECIPE"] = "That recipe cannot be queued: the game has not listed it for this character."
L["CRAFT_QUEUE_REFUSE_MISSING"] = "That recipe is not in your queue."
L["CRAFT_NO_PRICES"] = "No market prices here yet. Scan the auction house to see costs and profit."
L["CRAFT_FIGURE_COST"] = "Cost to make"
L["CRAFT_FIGURE_COST_MISSING"] = "no price for %s"
L["CRAFT_FIGURE_VALUE"] = "Sells for"
L["CRAFT_FIGURE_CUT"] = "AH cut · %s%%"
L["CRAFT_FIGURE_PROFIT"] = "Profit"
L["CRAFT_FIGURE_LOSS"] = "Loss"
L["CRAFT_FIGURE_COST_ONE"] = "Cost of one craft"
L["CRAFT_FIGURE_PROFIT_ONE"] = "Profit per craft"
L["CRAFT_FIGURE_LOSS_ONE"] = "Loss per craft"
L["CRAFT_FIGURE_EACH"] = "Each"
L["CRAFT_FIGURE_OLDEST"] = "oldest price: %s"
L["CRAFT_FIGURE_VENDOR"] = "vendor"
L["CRAFT_FIGURE_VENDOR_AGED"] = "vendor · seen %s"
L["CRAFT_AGE_SCAN"] = "your scan · %s"
L["CRAFT_AGE_LAST_SCANNED"] = "last scanned %s"
L["CRAFT_AGE_VENDOR"] = "vendor · %s"
L["CRAFT_AGE_UPDATED"] = "updated %s"
-- A guildmate's or groupmate's scan in a list cell: whose scan it was, then the age
-- (TOOLTIP_PEER_AGED shortened the way CRAFT_AGE_SCAN shortens TOOLTIP_SCAN_AGED).
L["CRAFT_AGE_PEER"] = "%s's scan · %s"
L["CRAFT_SHOP_LIST_NAME"] = "Crafting materials"
L["CRAFT_SHOP_ADDED"] = "Added %d materials to your list '%s'."
L["CRAFT_SHOP_ADDED_ONE"] = "Added %d material to your list '%s'."
L["CRAFT_SHOP_ALREADY"] = "Your list '%s' already has what this is short of."
L["CRAFT_SHOP_FAILED"] = "Your shopping list could not be changed."
L["CRAFT_NEEDS_EMPTY"] = "Queue a recipe and what it takes shows here: what you have, what is short, and what that costs."
L["CRAFT_NEEDS_EMPTY_TITLE"] = "No materials yet"
L["CRAFT_NEEDS_LISTING"] = "%d materials for your queue · %d short."
L["CRAFT_NEEDS_LISTING_ONE"] = "%d material for your queue · %d short."
L["CRAFT_NEEDS_FOOTER"] = "%d materials · %d short"
L["CRAFT_NEEDS_FOOTER_ONE"] = "%d material · %d short"
L["CRAFT_NEEDS_NO_SELECTION"] = "Select a material to see where else you hold it."
L["CRAFT_NEEDS_HELD_NOWHERE"] = "None in your banks, your mail or on your other characters."
L["CRAFT_NEEDS_SHOP"] = "Shop missing"
L["CRAFT_NEEDS_SHOP_NONE"] = "nothing on your queue is short."
L["CRAFT_NEEDS_UNPRICED"] = "plus %d with no price"
L["CRAFT_STATUS_ELSEWHERE"] = "Game window"
L["CRAFT_NO_PRICES_OFF"] = "Prices are switched off in the addon; counts and materials still work."
L["CRAFT_NO_PRICES_NO_POOL"] = "This realm has no market prices; counts and materials still work."
L["CRAFT_NO_PRICES_NO_SCAN"] = "No market prices yet; counts and materials still work."
L["CRAFT_FIGURE_EACH_SOURCE"] = "each · %s"
L["CRAFT_FIGURE_EACH_BARE"] = "each"
L["CRAFT_NEEDS_NOT_LISTED"] = "Open %s once so the game lists what your queue takes."
L["CRAFT_NEEDS_NOT_LISTED_ANY"] = "Open your profession windows once so the game lists what your queue takes."
L["CRAFT_COL_QUEUED"] = "Queued"
L["CRAFT_STATUS_READY_PART"] = "Ready %d/%d"
L["CRAFT_STATUS_NEXT"] = "Next · %s"
L["CRAFT_COL_PROFESSION"] = "Profession"
L["CRAFT_PROFESSION_ALL"] = "All professions"
-- The Blizzard profession-window overlay (CraftOverlay.lua, owner 2026-09-26): the
-- figures drawn INSIDE the game's own profession windows. `CRAFT_OVERLAY_TITLE` heads
-- the detail block so a player can tell the addon's lines from the game's — the
-- addon's full name, never "BootyBay" alone, which in Classic is the neutral goblin
-- auction house (a 15% cut) and would read as that house's prices. The three
-- `CELL_` forms are a recipe row's compact figure — a profit, a loss (the minus is
-- the loss's whole marker in a cell too narrow for the word) and, for a recipe that
-- makes nothing to sell, its cost; `%s` is the rounded amount with its coin. The
-- detail's own labels are the crafting menu's (`CRAFT_FIGURE_*`); `VALUE_MANY` is
-- "Sells for" where one craft makes several, `%d` the count. The last five are the
-- block's one-line notes: an enchant, a product or material list the game did not
-- name, and why no figure shows (the scan case reuses `CRAFT_NO_PRICES`).
L["CRAFT_OVERLAY_TITLE"] = "BootyBayBroker"
L["CRAFT_OVERLAY_CELL_PROFIT"] = "+%s"
L["CRAFT_OVERLAY_CELL_LOSS"] = "-%s"
L["CRAFT_OVERLAY_CELL_COST"] = "cost %s"
L["CRAFT_OVERLAY_VALUE_MANY"] = "Sells for · %d made"
L["CRAFT_OVERLAY_COST_ONLY"] = "No item to sell: cost only."
L["CRAFT_OVERLAY_OUTPUT_UNKNOWN"] = "The game did not name what this makes."
L["CRAFT_OVERLAY_QTY_UNKNOWN"] = "The game did not say how many this makes: cost only."
L["CRAFT_OVERLAY_MATS_UNREADABLE"] = "The game did not list what this takes."
L["CRAFT_OVERLAY_NO_PRICES_OFF"] = "Prices are switched off in the addon."
L["CRAFT_OVERLAY_NO_PRICES_NO_POOL"] = "This realm has no market prices."
L["CRAFT_OVERLAY_NO_PRICES_NO_SCAN"] = "No market prices yet."
-- Retail's quality tiers: the block's cost takes the cheapest priced tier of each
-- material, which the form's own "Use Best Quality Reagents" allocation need not
-- match, so the block says which it priced.
L["CRAFT_OVERLAY_CHEAPEST_TIER"] = "Cost uses the cheapest quality of each material."


-- ── overhaul: logistics ──
-- The vendor and warehouse menus' own strings (VendorHistory.lua, Warehouse.lua,
-- MoveAdapter.lua's two local refusals, Logistics.lua's warehouse banners, and the
-- merchant and bank docks in UI/AHDock.lua). VENDOR_* is the vendor History tab, its
-- merchant dock and the chat line after a sale worth five times more at auction;
-- WAREHOUSE_* is the Rules tab, the one-press move list and the bank dock. In the
-- money sentences a `%s` is an amount already written in the client's coin marks, the
-- `%s` inside parentheses is a price's source and age (BBB:PriceAgeText), and an
-- item's `%s` is its link or name; `%d` is a count. The policy phrases
-- (WAREHOUSE_POLICY_*_N and *_TEXT) and the lowercase run and refusal sentences follow
-- an item name and a colon, so they start lowercase and carry no final stop of their
-- own where the English has none.
L["VENDOR_ITEM_FALLBACK"] = "Item %d"
L["VENDOR_WARN_SOLD"] = "You sold %s for %s; it is worth %s on the auction house now. Buy it back on the merchant's Buyback tab."
L["VENDOR_WARN_BEFORE"] = "%s: a vendor pays %s, the auction house %s now. Sell it there instead."
L["VENDOR_WARN_WITH_AGE"] = "%s (%s)"
L["VENDOR_WARN_BEFORE_MORE_ONE"] = "1 more item in your bags is worth five times its vendor price on the auction house; open the Vendor panel beside the merchant to see it."
L["VENDOR_WARN_BEFORE_MORE"] = "%d more items in your bags are worth five times their vendor price on the auction house; open the Vendor panel beside the merchant to see them all."
L["VENDOR_TAB_HISTORY"] = "History"
L["VENDOR_TAB_TASKS"] = "Task list"
L["VENDOR_RANGE_1D"] = "1 day"
L["VENDOR_RANGE_7D"] = "7 days"
L["VENDOR_RANGE_30D"] = "30 days"
L["VENDOR_RANGE_ALL"] = "All"
L["VENDOR_COL_WHEN"] = "When"
L["VENDOR_COL_SOLD"] = "Sold for"
L["VENDOR_COL_AUCTION"] = "Auction now"
L["VENDOR_COL_MERCHANT"] = "Merchant"
L["VENDOR_EMPTY_TITLE"] = "Nothing sold yet"
L["VENDOR_EMPTY_BECAUSE"] = "Sell something to a merchant the usual way and it is listed here, with what it would fetch on the auction house now."
L["VENDOR_EMPTY_RANGE"] = "Nothing was sold to a merchant in this range."
L["VENDOR_EMPTY_RANGE_TITLE"] = "Nothing in this range"
L["VENDOR_HISTORY_OFF"] = "The vendor history is switched off in the addon."
L["VENDOR_VALUES_CLOSED"] = "No auction prices are open right now, so the Auction now column is empty."
L["VENDOR_BOUGHT_BACK"] = "Bought back"
L["VENDOR_BOUND"] = "Bound"
L["VENDOR_COL_NOTE"] = "Note"
L["VENDOR_BUYBACK_POINTER"] = "It is still in this session's buyback list: buy it back on the merchant's Buyback tab."
L["VENDOR_CLEAR_OLDER"] = "Clear %d older sales"
L["VENDOR_CLEAR_OLDER_ONE"] = "Clear 1 older sale"
L["VENDOR_CLEAR_ALL"] = "Clear all %d sales"
L["VENDOR_CLEAR_ALL_ONE"] = "Clear the 1 sale"
L["VENDOR_CLEAR_NONE_OLDER"] = "No older sales"
L["VENDOR_CLEAR_AGAIN"] = "Press again to clear %d"
L["VENDOR_CLEAR_TIP"] = "Clears the sales older than the range chosen above and keeps the ones listed. With All chosen, it clears them all."
L["VENDOR_CLEAR_NONE_WHY"] = "Every sale kept is inside this range. Choose a shorter range to clear the older ones."
L["VENDOR_OPEN_HISTORY"] = "Open history"
L["VENDOR_DOCK_TAB"] = "Vendor"
L["VENDOR_DOCK_WORTH_MORE"] = "Worth more on the auction house"
L["VENDOR_DOCK_NOTHING_WORTH"] = "Nothing in your bags is worth five times its vendor price on the auction house right now."
L["VENDOR_DOCK_NO_PRICES"] = "No auction prices are open right now, so nothing can be checked before you sell."
L["VENDOR_DETAIL_SOLD"] = "%s x%d sold for %s (%s each)."
L["VENDOR_DETAIL_SOLD_AT"] = "%s x%d sold to %s for %s (%s each)."
L["VENDOR_DETAIL_BOUND"] = "It was bound, so it could not have been listed on the auction house."
L["VENDOR_DETAIL_AUCTION"] = "On the auction house now: %s (%s each; %s)."
L["VENDOR_VALUES_SOURCE"] = "Auction now: min buyout, else market value · %s"
L["VENDOR_VALUES_OLDEST"] = "Auction now: min buyout, else market value · several readings (oldest: %s)"
L["VENDOR_TOTALS"] = "Total: %d sales, %d items"
L["VENDOR_TOTALS_ONE"] = "Total: 1 sale"
L["VENDOR_TOTALS_PRICED"] = "%d of %d priced"
L["VENDOR_TOTALS_BACK"] = "%d bought back, not counted"
L["VENDOR_TOTALS_JOIN"] = "%s · %s"
L["VENDOR_KEPT"] = "%d of %d sales kept on this character."
L["VENDOR_REFUSED"] = "%d more were not recorded because the history is full; pick a range and clear the older sales to record again."
L["VENDOR_REFUSED_ONE"] = "1 more was not recorded because the history is full; pick a range and clear the older sales to record again."
L["VENDOR_SALES_ONE"] = "%d sale"
L["VENDOR_SALES_MANY"] = "%d sales"
L["VENDOR_COL_VENDOR_PAYS"] = "Vendor"
L["VENDOR_DOCK_VISIT"] = "This visit: sold %d items in %d sales for %s."
L["VENDOR_DOCK_VISIT_ONE"] = "This visit: sold %s x%d for %s."
L["VENDOR_DOCK_VISIT_NONE"] = "Nothing sold at this merchant yet; your sales are recorded as you make them."
L["VENDOR_DOCK_VISIT_ALL_BACK"] = "This visit: you bought back everything you sold."
L["VENDOR_BOUGHT_BACK_NOT_COUNTED"] = "Bought back, not counted: %d."
L["VENDOR_DOCK_SOURCE"] = "Auction values: min buyout, else market value · %s"
L["VENDOR_DOCK_SOURCE_OLDEST"] = "Auction values: min buyout, else market value · several readings (oldest: %s)"
L["VENDOR_WARN_WORTH"] = "%s x%d is worth %s on the auction house"
L["VENDOR_WARN_NEXT"] = "Buy it back on the merchant's Buyback tab."
L["VENDOR_DOCK_UNRECORDED_ONE"] = "Your vendor history is full, so this sale was not recorded; clear older sales in the Vendor section's History tab."
L["VENDOR_DOCK_UNRECORDED"] = "Your vendor history is full, so %d sales at this visit were not recorded; clear older sales in the Vendor section's History tab."
L["WAREHOUSE_ITEM_FALLBACK"] = "Item %d"
L["WAREHOUSE_REFUSE_STORE"] = "Your warehouse rules could not be read, so nothing was changed."
L["WAREHOUSE_REFUSE_FULL"] = "You have %d rules, the most the warehouse keeps. Remove one to add another."
L["WAREHOUSE_REFUSE_ITEM"] = "Drag or shift-click an item into the box first."
L["WAREHOUSE_REFUSE_POLICY"] = "Choose what the rule does with the item."
L["WAREHOUSE_REFUSE_COUNT"] = "Enter a number from 0 to %d."
L["WAREHOUSE_REFUSE_DUPLICATE"] = "You already have a rule for that item; it is selected so you can change it."
L["WAREHOUSE_REFUSE_MISSING"] = "That rule is not there any more."
L["WAREHOUSE_REFUSE_CHARACTER"] = "This character cannot be named yet, so the rule cannot be limited to it."
L["WAREHOUSE_POLICY_KEEP_BAGS_N"] = "keep %d in bags, rest to bank"
L["WAREHOUSE_POLICY_STOCK_BAGS_N"] = "fill bags to %d from bank"
L["WAREHOUSE_POLICY_EXACT_BAGS_N"] = "keep exactly %d in bags"
L["WAREHOUSE_POLICY_ALL_BANK_TEXT"] = "all to bank"
L["WAREHOUSE_POLICY_ALL_BAGS_TEXT"] = "all to bags"
L["WAREHOUSE_POLICY_UNREADABLE"] = "a rule this version cannot read"
L["WAREHOUSE_POLICY_BANK_FLOOR"] = "%s, leave %d in bank"
L["WAREHOUSE_TAB_RULES"] = "Rules"
L["WAREHOUSE_TAB_MOVES"] = "Moves"
L["WAREHOUSE_ADD_RULE"] = "Add rule"
L["WAREHOUSE_SAVE_RULE"] = "Save rule"
L["WAREHOUSE_NEW_RULE"] = "New rule"
L["WAREHOUSE_CLEAR_EDITOR"] = "Clear"
L["WAREHOUSE_EDIT_RULE_HEADING"] = "Edit rule: %s"
L["WAREHOUSE_REMOVE_RULE"] = "Remove"
L["WAREHOUSE_RULE_UP"] = "Move up"
L["WAREHOUSE_RULE_DOWN"] = "Move down"
L["WAREHOUSE_RULE_OFF"] = "Turn off"
L["WAREHOUSE_RULE_ON"] = "Turn on"
L["WAREHOUSE_THIS_CHARACTER"] = "This character only"
L["WAREHOUSE_COUNT"] = "Count"
L["WAREHOUSE_LEAVE_IN_BANK"] = "Leave in bank"
L["WAREHOUSE_MOVE_ALL"] = "Move all"
L["WAREHOUSE_MOVE_ALL_TIP"] = "Moves every stack on the list, each one after the last has landed. Any change to your bags or bank stops it."
L["WAREHOUSE_MOVE_ALL_UNVERIFIED"] = "Nobody has confirmed moves on this version of WoW yet. If the game refuses one, the list becomes moves you make by hand."
L["WAREHOUSE_STOP"] = "Stop"
L["WAREHOUSE_COL_RULE"] = "Rule"
L["WAREHOUSE_COL_BAGS"] = "Bags"
L["WAREHOUSE_COL_BANK"] = "Bank"
L["WAREHOUSE_COL_VALUE"] = "Value"
L["WAREHOUSE_COL_SCOPE"] = "For"
L["WAREHOUSE_SCOPE_ACCOUNT"] = "every character"
L["WAREHOUSE_SCOPE_CHARACTER"] = "this character"
L["WAREHOUSE_SCOPE_OTHER"] = "another character"
L["WAREHOUSE_EMPTY_TITLE"] = "No rules yet"
L["WAREHOUSE_EMPTY_BECAUSE"] = "Drag an item from your bags into the box above, choose how many to keep in your bags, and press Add rule."
L["WAREHOUSE_PICK_ITEM"] = "Drag or shift-click an item into the box, then choose what the rule does."
L["WAREHOUSE_VALUES_CLOSED"] = "No auction prices are open right now, so no values are shown."
L["WAREHOUSE_BANK_SHUT"] = "Bank counts show while your bank is open."
L["WAREHOUSE_DOCK_TAB"] = "Warehouse"
L["WAREHOUSE_EDIT_RULES"] = "Edit rules"
L["WAREHOUSE_DOCK_NO_RULES"] = "No warehouse rules yet. Press Edit rules to say what to keep in your bags."
L["WAREHOUSE_DOCK_NOTHING"] = "Your bags and bank already match your rules."
L["WAREHOUSE_RUN_NOTHING"] = "nothing to move right now."
L["WAREHOUSE_POLICY_KEEP_BAGS"] = "Keep in bags, rest to bank"
L["WAREHOUSE_POLICY_STOCK_BAGS"] = "Fill bags from bank"
L["WAREHOUSE_POLICY_EXACT_BAGS"] = "Keep exactly in bags"
L["WAREHOUSE_POLICY_ALL_BANK"] = "All to bank"
L["WAREHOUSE_POLICY_ALL_BAGS"] = "All to bags"
L["WAREHOUSE_RULE_OFF_TEXT"] = "%s (off)"
L["WAREHOUSE_PREVIEW_BANK_SHUT"] = "%s: %s. Open your bank to see what that would bring to your bags."
L["WAREHOUSE_PREVIEW"] = "%s: %s. As your bags and bank are now, that moves %d to the bank and %d to your bags."
L["WAREHOUSE_PREVIEW_OTHER"] = "%s: %s. Another character follows this rule, so it moves nothing here."
L["WAREHOUSE_VALUES_SOURCE"] = "Value: what you hold at min buyout, else market value · %s"
L["WAREHOUSE_VALUES_OLDEST"] = "Value: what you hold at min buyout, else market value · several readings (oldest: %s)"
L["WAREHOUSE_RULES_ONE"] = "%d rule"
L["WAREHOUSE_RULES_MANY"] = "%d rules"
L["WAREHOUSE_RUN_DONE"] = "moved %d items in %d stacks."
L["WAREHOUSE_RUN_DONE_ONE"] = "moved one stack of %d."
L["WAREHOUSE_RUN_STOPPED"] = "stopped as you asked, after %d stacks."
L["WAREHOUSE_RUN_STOPPED_ONE"] = "stopped as you asked, after one stack."
L["WAREHOUSE_RUN_CHANGED"] = "your bags changed while the list worked (%s wanted, now %s); press Move all to go on."
L["WAREHOUSE_RUN_CHANGED_ITEM"] = "your bags changed while the list worked; press Move all to go on."
L["WAREHOUSE_RUN_CHANGED_NAMED"] = "your %s changed while the list worked (%s wanted, now %s); press Move all to go on."
L["WAREHOUSE_RUN_UNKNOWN"] = "a stack did not land where it was sent, so the list stopped; check your bags and bank."
L["WAREHOUSE_RUN_PROGRESS"] = "moving: %d of about %d stacks done; each goes when the last one lands."
L["WAREHOUSE_RUN_PROGRESS_ONE"] = "moving the one stack; the list ends when it lands."
L["WAREHOUSE_RUN_SUMMARY_ONE"] = "1 move, %d items in about %d stacks"
L["WAREHOUSE_RUN_SUMMARY_ONE_STACK"] = "1 move, one stack of %d"
L["WAREHOUSE_RUN_SUMMARY_MANY"] = "%d moves, %d items in about %d stacks"
L["WAREHOUSE_DOCK_HEAD"] = "%d moves to make at this bank, from %d rules."
L["WAREHOUSE_DOCK_HEAD_ONE"] = "1 move to make at this bank."
L["WAREHOUSE_DOCK_HEAD_ONE_RULE"] = "%d moves to make at this bank, from 1 rule."
L["MOVE_REFUSAL_RULE_SATISFIED"] = "your bags already hold what this rule asks for."
L["MOVE_REFUSAL_RUN_ACTIVE"] = "the move list is still working; let it finish or press Stop."
L["LOGISTICS_WAREHOUSE_OPEN_BANK"] = "Nothing goes to the bank right now; open your bank to see what your rules would bring to your bags."
L["LOGISTICS_WAREHOUSE_NO_RULES"] = "Tell the warehouse what to keep in your bags: open the Rules tab and add a rule."
L["LOGISTICS_WAREHOUSE_OPEN_BANK_ONE"] = "Open your bank to make this move."
L["LOGISTICS_WAREHOUSE_OPEN_BANK_MOVES"] = "Open your bank to make these %d moves."
L["LOGISTICS_WAREHOUSE_READY_ONE"] = "1 move ready. Press Move all."
L["LOGISTICS_WAREHOUSE_READY"] = "%d moves ready. Press Move all."
L["LOGISTICS_WAREHOUSE_RUNNING"] = "Move all is working through this list. Stop ends it after the stack in flight."
L["LOGISTICS_NOTE_COVERED_ONE"] = "%d task-list move is left to your own rule for that item."
L["LOGISTICS_NOTE_COVERED_MANY"] = "%d task-list moves are left to your own rules for those items."


-- ── overhaul: dashboard ──
-- The Dashboard, redesigned (owner 2026-09-25: "needs a huge quality upgrade";
-- addon/UI/ViewDashboard.lua and the chat read-out in Core.lua). Short words: most of
-- these sit in a KPI tile, a card title or a table head.
--
-- `UI_DASH_KPI_SINCE` is "<percent> since <date>" under the gold change ("+8.0% since
-- Sep 18"); the first %s is already a signed percentage. `UI_DASH_KPI_TRADES` counts
-- the range's sales and purchases. The item-value words name WHY no figure stands:
-- the kill switch is off, or no price source is open for this realm right now.
-- The four "part" words head the item value's breakdown: where the items are.
-- `CMD_DASHBOARD_RANGE` is one chat line: the range's own chip word, then the gold
-- change, the profit, and the three sums it is made of. `_NO_CHANGE` is the same line
-- for a range with no gold change figure, which drops that clause.
L["UI_DASH_SCOPE_ALL"] = "All characters"
L["UI_DASH_GOLD"] = "Gold"
L["UI_DASH_KPI_CHANGE"] = "Change"
L["UI_DASH_KPI_PROFIT"] = "Profit"
L["UI_DASH_KPI_VALUE"] = "Item value"
L["UI_DASH_KPI_CHARS_ONE"] = "%d character"
L["UI_DASH_KPI_CHARS_MANY"] = "%d characters"
L["UI_DASH_KPI_SINCE"] = "%s since %s"
L["UI_DASH_KPI_SINCE_PLAIN"] = "since %s"
-- The decimal mark in the gold change's percentage ("+1.4%"), read only where the
-- client publishes no DECIMAL_SEPERATOR of its own, so it is that client's own mark.
L["UI_DASH_DECIMAL_MARK"] = "."
L["UI_DASH_KPI_NO_HISTORY"] = "No history yet"
L["UI_DASH_KPI_TRADES"] = "%d sold · %d bought"
L["UI_DASH_KPI_UNPRICED"] = "%d without a price"
L["UI_DASH_KPI_MAIL"] = "incl. %s in mail"
L["UI_DASH_VALUE_OFF"] = "Item values are off"
L["UI_DASH_VALUE_CLOSED"] = "No prices open right now"
L["UI_DASH_VALUE_CLOSED_SCAN"] = "No prices open: scan the auction house"
L["UI_DASH_VALUE_EMPTY"] = "Nothing counted yet"
L["UI_DASH_VALUE_TOP"] = "Largest holdings"
L["UI_DASH_ITEM_FALLBACK"] = "Item %d"
L["UI_DASH_PART_BAGS"] = "Bags"
L["UI_DASH_PART_BANK"] = "Bank"
L["UI_DASH_PART_AUCTIONS"] = "Auctions"
L["UI_DASH_PART_MAIL"] = "Mailbox"
L["UI_DASH_GOLD_NONE"] = "Your gold history starts the first time your gold changes."
L["UI_DASH_FLOW_TITLE"] = "Sales and purchases"
L["UI_DASH_FLOW_NONE"] = "No sales or purchases in this range."
L["UI_DASH_SOLD"] = "Sold"
L["UI_DASH_SPENT"] = "Spent"
L["UI_DASH_FEES"] = "Fees"
L["UI_DASH_SPENT_FEES"] = "Spent incl. fees"
L["UI_DASH_TOP_TITLE"] = "Top items"
L["UI_DASH_TOP_NONE"] = "The items you sell and buy are ranked here."
L["UI_DASH_TOP_PARTIAL"] = "Another character's oldest rows are not in this list."
L["UI_DASH_START_TITLE"] = "Start here"
L["UI_DASH_START_WHY"] = "This page fills in as you play and trade."
L["UI_DASH_START_SCAN"] = "Visit an auctioneer and scan the auction house."
L["UI_DASH_START_VISIT"] = "Visit an auctioneer to count the auctions you have listed."
L["UI_DASH_START_LISTS"] = "Make a shopping list of the items you want to buy."
L["UI_DASH_START_RULES"] = "Set warehouse rules for what stays in your bags and what goes to"
    .. " the bank."
L["UI_DASH_RECENT_NONE"] = "A sale is booked when you open your mailbox; a purchase when you buy."
L["UI_DASH_OPEN_LEDGER"] = "Open ledger"
L["UI_DASH_AUC_LISTED"] = "Listed"
L["UI_DASH_AUC_SOLD"] = "Sold in range"
L["UI_DASH_AUC_SHORT"] = "Ending soon"
L["UI_DASH_TODO_TITLE"] = "To do"
L["UI_DASH_TODO_NONE"] = "Nothing is waiting in your lists, queues or rules."
L["UI_DASH_STATUS_TITLE"] = "Prices and sync"
L["UI_DASH_STATUS_PRICES"] = "Price data"
-- The player's OWN latest auction-house scan, beside the price data's line whose age
-- is the prices' own ("last scanned 3 d ago" on WoW Forever): "Price data" over "Your
-- own scan" keeps the two from reading as one fact that contradicts itself.
L["UI_DASH_STATUS_SCAN"] = "Your own scan"
L["UI_DASH_STATUS_APP"] = "Desktop app"
L["UI_DASH_STATUS_NONE_OPEN"] = "None open"
L["UI_DASH_STATUS_OFF"] = "Off"
L["UI_DASH_STATUS_NO_APP"] = "Not connected"
L["UI_DASH_STATUS_TASKS_EXPIRED"] = "Task list expired"
L["UI_DASH_CHARS_TITLE"] = "Characters"
L["UI_DASH_CHARS_TOTAL"] = "Total"
L["UI_DASH_COL_CHARACTER"] = "Character"
L["UI_DASH_COL_MAIL"] = "Mail"
L["UI_DASH_COL_ITEMS"] = "Items"
L["UI_DASH_COL_SEEN"] = "Last seen"
L["UI_DASH_COL_SOLD_BOUGHT"] = "Sold / bought"
L["CMD_DASHBOARD_RANGE"] = "%s: change %s · profit %s (sold %s, spent %s, fees %s)"
L["CMD_DASHBOARD_RANGE_NO_CHANGE"] = "%s: profit %s (sold %s, spent %s, fees %s)"
L["CMD_DASHBOARD_ITEMS"] = "items: %s (%s)"
L["CMD_DASHBOARD_ITEMS_OFF"] = "Items: values are off."
L["CMD_DASHBOARD_ITEMS_CLOSED"] = "Items: no prices are open right now."
L["CMD_DASHBOARD_ITEMS_NONE"] = "Items: nothing counted yet."
L["CMD_DASHBOARD_TODO"] = "to do: %s"
L["CMD_DASHBOARD_TODO_NONE"] = "To do: nothing is waiting."
L["UI_DASH_STATUS_APP_ON"] = "Connected"
-- The Desktop app line's value where the app named its version: the version alone,
-- since the line's own name already says whose it is.
L["UI_DASH_STATUS_APP_VERSION"] = "v%s"
L["UI_DASH_AUC_READ"] = "read %s"
L["UI_DASH_TODO_MORE"] = "… and %d more"
-- The review round's words. The ledger's three: why the profit shows no figure
-- (no desktop app has connected, so nothing is recorded; recording switched off;
-- a character known only from before this build). `UI_DASH_VALUE_OLDEST` /
-- `_MIXED` wrap a price's own age sentence ("updated 3h ago"). `UI_DASH_SCOPE_MORE`
-- and `_FIRST` page the character picker. `UI_DASH_COL_SEEN` heads the column of
-- when each character was last read.
L["UI_DASH_VALUE_NO_POOL"] = "No prices for this realm"
L["UI_DASH_VALUE_NOT_HERE"] = "Not priced at this auction house"
L["UI_DASH_VALUE_NOT_HERE_N_ONE"] = "%d character not priced here"
L["UI_DASH_VALUE_NOT_HERE_N_MANY"] = "%d characters not priced here"
L["UI_DASH_VALUE_OLDEST"] = "oldest price: %s"
L["UI_DASH_VALUE_MIXED"] = "mixed sources · oldest price: %s"
L["UI_DASH_BLOCK_UNREADABLE"] = "Could not be read"
L["UI_DASH_LEDGER_UNRECORDED"] = "Recorded once the desktop app is connected"
L["UI_DASH_LEDGER_OFF"] = "Transaction recording is off"
L["UI_DASH_LEDGER_UNPLAYED"] = "Shown after you next play this character"
L["UI_DASH_AUC_PARTIAL"] = "part of the list"
L["UI_DASH_SCOPE_FIRST"] = "Back to the first"
L["UI_DASH_SCOPE_MORE"] = "… %d more"
L["CMD_DASHBOARD_PROFIT_UNRECORDED"] = "Profit: sales and purchases are recorded once the desktop app is connected."
L["CMD_DASHBOARD_PROFIT_UNPLAYED"] = "Profit: shown after you next play this character."
L["CMD_DASHBOARD_ITEMS_NO_POOL"] = "Items: there are no prices for this realm."
L["CMD_DASHBOARD_ITEMS_NOT_HERE"] = "Items: not priced at this auction house."
L["CMD_DASHBOARD_ITEMS_UNREADABLE"] = "Items: could not be read."
L["CMD_DASHBOARD_GOLD_UNREADABLE"] = "Gold: could not be read."

-- Standalone mode (ledger, dashboard)
--
-- An install no desktop app has ever written runs on its own (owner 2026-09-29): its
-- ledger records into a store on this computer that nothing uploads (Ledger.lua
-- "Standalone mode"), so the Dashboard shows the profit it recorded, and the
-- "recorded once the desktop app is connected" sentences above now read only on an
-- install the desktop app did write whose settings file is not loaded. "the desktop
-- app" is the BootyBayBroker desktop app, as everywhere in this file, and none of
-- these says where data goes or sends the player anywhere.
--
-- The Ledger section's footer, in standalone mode. Lowercase, like the footer's other
-- sentences. The count of the rows kept, against the store's cap, and the number of
-- days a row is kept for (nothing is ever removed from this store to make room: a row
-- leaves after that many days, or when the player clears it); how many more a full
-- store could not keep; the line that stands where the transaction-lane line stands
-- with the app, saying the addon runs on its own and shares nothing; and, once a
-- desktop app is connected, how many rows recorded before then are still kept beside
-- the new ones. Each count reads in its own number.
L["UI_LEDGER_FOOTER_LOCAL_KEPT_ONE"] = "%d row of %d kept on this computer; a row is"
    .. " dropped after %d days, never to make room."
L["UI_LEDGER_FOOTER_LOCAL_KEPT_MANY"] = "%d rows of %d kept on this computer; a row is"
    .. " dropped after %d days, never to make room."
L["UI_LEDGER_FOOTER_LOCAL_FULL_ONE"] = "%d more row could not be recorded because the"
    .. " ledger on this computer is full."
L["UI_LEDGER_FOOTER_LOCAL_FULL_MANY"] = "%d more rows could not be recorded because the"
    .. " ledger on this computer is full."
L["UI_LEDGER_FOOTER_STANDALONE"] = "Running without the desktop app: transactions are recorded on this computer, and nothing"
    .. " is shared."
L["UI_LEDGER_FOOTER_LOCAL_HISTORY_ONE"] = "%d row recorded before the desktop app was"
    .. " connected stays on this computer."
L["UI_LEDGER_FOOTER_LOCAL_HISTORY_MANY"] = "%d rows recorded before the desktop app was"
    .. " connected stay on this computer."
-- The Dashboard's "Prices and sync" card: the value beside its "Desktop app" line
-- name (UI_DASH_STATUS_APP) where the addon runs on its own — the desktop app is not
-- in use on this install, which "not connected" made sound like a fault. Lowercase,
-- like "not connected", and about as short: it shares one line with its name.
L["UI_DASH_STATUS_STANDALONE"] = "Not in use"
-- The Ledger section's clear press, the full local store's one action (Ledger.lua
-- `LedgerLocalClear`), on the Vendor history's clear press (VENDOR_CLEAR_*): shown
-- under the footer's "could not be recorded because the ledger on this computer is
-- full" sentence, it forgets the rows older than the range chosen on the chip row and
-- keeps the ones listed, or every row under "Everything kept" (UI_LEDGER_RANGE_ALL).
-- Its caption names that scope and the count; the second press names the count again;
-- greyed, it says why. Title Case like the Vendor press, as a button; "row" is the
-- footer's own word for one recorded transaction.
L["UI_LEDGER_LOCAL_CLEAR_OLDER_ONE"] = "Clear 1 older row"
L["UI_LEDGER_LOCAL_CLEAR_OLDER"] = "Clear %d older rows"
L["UI_LEDGER_LOCAL_CLEAR_ALL_ONE"] = "Clear the 1 row"
L["UI_LEDGER_LOCAL_CLEAR_ALL"] = "Clear all %d rows"
L["UI_LEDGER_LOCAL_CLEAR_AGAIN"] = "Press again to clear %d"
L["UI_LEDGER_LOCAL_CLEAR_NONE_OLDER"] = "No older rows"
L["UI_LEDGER_LOCAL_CLEAR_NONE_WHY"] = "Every row kept is inside this range. Choose a"
    .. " shorter range to clear the older ones."
L["UI_LEDGER_LOCAL_CLEAR_TIP"] = "Clears the rows older than the range chosen above and"
    .. " keeps the ones listed. With Everything kept chosen, it clears them all."
-- The Dashboard's Profit tile, after its "%d sold · %d bought" (UI_DASH_KPI_TRADES)
-- and joined to it with " · ", when the character playing runs standalone and its
-- full local ledger has refused rows: the figure stands, and leaves out this many
-- transactions. Lowercase, like the trades text; it shares the tile's three small lines.
L["UI_DASH_LEDGER_FULL_ONE"] = "%d trade not recorded: the ledger is full"
L["UI_DASH_LEDGER_FULL_MANY"] = "%d trades not recorded: the ledger is full"
-- Standalone mode (scanning, status)
--
-- An install the desktop app has never written to runs on its own (Bridge.lua
-- `IsStandalone`, owner 2026-09-29): it scans for the player's own prices and shares
-- nothing. These are its sentences. None of them says where a player's data would go
-- or sends them to the website to set anything up (owner 2026-09-25); naming the
-- desktop app as the source of DELIVERED prices is the AH_TAB_APP_SOURCE precedent.
--
-- STATUS_STANDALONE* is the GREEN verdict /bbb status and the auction panel render in
-- place of "collection is on for this realm" (Core.lua `StandaloneStatusText`), one
-- per what the client can do: a client whose own sweeps price it, Retail (never
-- scanned, so its prices arrive only through the app), and a client with no scan lane
-- at all. Under that verdict the panel keeps the plain AH_TAB_APP_SOURCE address (owner
-- 2026-10-10: a line saying what the app adds read as a promotion). CMD_CHAR_STANDALONE and CMD_BMAH_STANDALONE replace the
-- unwritten-policy wait on /bbb characters and /bbb bmah: no sync is coming, and the
-- lanes are the app's. They say the data is RECORDED only when the app is in use, never
-- that it is "shared with" the app: a standalone install captures none of it (no policy,
-- so neither the character nor the market lane opens), and "shared" names a recipient
-- the data never reaches.
L["STATUS_STANDALONE"] = "Running without the desktop app: prices come from your own scans, and nothing is shared"
L["STATUS_STANDALONE_RETAIL"] = "Running without the desktop app: nothing is shared, and Retail prices arrive only through the desktop app"
L["STATUS_STANDALONE_NO_SCAN"] = "Running without the desktop app: nothing is shared"
L["CMD_CHAR_STANDALONE"] = "Characters are recorded only when the desktop app is in use, and this install runs without it."
L["CMD_BMAH_STANDALONE"] = "Black Market data is recorded only when the desktop app is in use, and this install runs without it."
-- The two "waiting on the app" sentences spec 2026-10-09 § 7.4 names, for an install
-- with no app to wait on. CMD_TASKS_NONE_STANDALONE replaces CMD_TASKS_NONE on
-- /bbb tasks, /bbb tasks ack and the Tasks section (lowercase, no closing stop, like
-- its twin): task lists still come only from the desktop app, and the player's own
-- lists are already in those three sections, named by their nav-rail words
-- (UI_NAV_SHOPPING, UI_NAV_AUCTIONING, UI_NAV_CRAFTING). The section's reason row holds
-- two lines at the smallest window, so a translation stays about as short as this one
-- (test_ui_tasks.lua holds every locale to it). UI_STATE_ERROR_NEXT_STANDALONE
-- replaces UI_STATE_ERROR_NEXT, a section's "That could not be read" next step, which
-- told the player to sync from an app this install does not have; the Reload press
-- (UI_STATE_RELOAD) sits under it.
L["CMD_TASKS_NONE_STANDALONE"] = "No task list is on this device. The desktop app delivers them; your own lists are in"
    .. " Shopping, Auctioning and Crafting."
L["UI_STATE_ERROR_NEXT_STANDALONE"] = "Reload to read it again."
-- The scanner's chat after a sweep on an install running without the desktop app,
-- which syncs nothing. SCANMSG_SAVE_HINT_STANDALONE replaces SCANMSG_SYNC_HINT (Core.lua
-- `SyncHintText`) wherever that sentence stands — the tail of the capture line, the AH
-- dock's scan hint, the character and Black Market read-outs — with the same flush
-- rule and no upload: "it" is what was just captured. A whole sentence with its
-- period, like its twin. SCANMSG_UNRESOLVED_IDENTITY_STANDALONE replaces
-- SCANMSG_UNRESOLVED_IDENTITY, which said "for upload", when a sweep's realm or faction
-- cannot be read: the sweep's own prices are not kept either.
L["SCANMSG_SAVE_HINT_STANDALONE"] = "/reload or log out to keep it."
L["SCANMSG_UNRESOLVED_IDENTITY_STANDALONE"] = "Scan finished: %s captured, but this character's realm or faction could not be resolved,"
    .. " so nothing was saved."

-- ── Screen export (lane D) ──────────────────────────────────────────────────
--
-- ScreenExport.lua's strip (docs/superpowers/specs/2026-10-14-live-lanes.md § 5): the
-- player's own sweep, drawn at the top of the screen for the desktop app to read
-- without a /reload. No line names a recipient or the website (owner 2026-09-25).
-- SCREEN_SENDING is the one-line caption under the strip; %d is the share of the
-- frames shown so far, and `%%` is a literal percent sign. SCREEN_STATUS,
-- SCREEN_STATUS_RECEIVED, SCREEN_OFF and SCREEN_NOTHING are what `/bbb screen` prints
-- (lowercase, no closing stop, like the other `/bbb status` segments), and the first
-- three are also its `/bbb status` row: the market key last sent, then the age of that
-- scan in the shared age form ("5 min ago"), then whether the desktop app has said it
-- received it. CMD_HELP_MEANING_SCREEN is the `/bbb help` row.
L["SCREEN_SENDING"] = "BootyBayBroker: saving your scan… %d %%"
L["SCREEN_STATUS"] = "screen export: %s, scanned %s: sent, unconfirmed"
L["SCREEN_STATUS_RECEIVED"] = "screen export: %s, scanned %s: received by the desktop app"
L["SCREEN_OFF"] = "screen export: off"
L["SCREEN_NOTHING"] = "screen export: on, nothing to send yet"
L["CMD_HELP_MEANING_SCREEN"] = "the strip at the top of the screen that saves each scan without a /reload;"
    .. " /bbb screen on or /bbb screen off sets it"
-- ── Peer prices (lane B) ────────────────────────────────────────────────────
--
-- PeerPrices.lua: a guildmate's or groupmate's own scan, carried over addon messages.
-- `/bbb peers` prints PEER_STATUS or PEER_STATUS_OFF (also the confirmation of
-- `/bbb peers on|off`) and, while a peer scan prices this auction house,
-- PEER_STATUS_HOLDING with TOOLTIP_PEER_AGED inside it. `/bbb peers ask` answers
-- PEER_ASKED, PEER_ASK_WAIT (the minutes left), PEER_ASK_NOBODY or PEER_NO_OFFERS. A
-- transfer the player took ends in PEER_RECEIVED (whose scan, how many items),
-- PEER_REFUSED, PEER_TIMED_OUT (no new part for a while) or PEER_TOO_SLOW (past the
-- deadline its part count set); one the player was sending ends early in
-- PEER_SEND_STOPPED (whom to) when the game throttled it six times in a row.
-- TOOLTIP_PEER_AGED is the tooltip's source-and-age row
-- for a peer figure, "from Name's scan · 12 m ago", the age in /bbb status's own form.
-- No sentence here names the website: the lane never reaches it.
L["PEER_STATUS"] = "Sharing auction scans with your guild and group is on."
L["PEER_STATUS_OFF"] = "Sharing auction scans with your guild and group is off."
L["PEER_STATUS_HOLDING"] = "In use here: %s"
L["PEER_ASKED"] = "Asked your guild and group for a newer scan of this auction house."
L["PEER_ASK_WAIT"] = "You asked a moment ago; ask again in %s."
L["PEER_ASK_NOBODY"] = "Join a guild or a group to ask for a scan."
L["PEER_NO_OFFERS"] = "Nobody in your guild or group has a newer scan of this auction house right now."
L["PEER_RECEIVED"] = "Prices for this auction house arrived from %s's scan (%s items)."
L["PEER_REFUSED"] = "The scan %s sent was not used: it did not check out."
L["PEER_TIMED_OUT"] = "The scan %s was sending stopped arriving, so it was dropped."
L["PEER_TOO_SLOW"] = "The scan %s was sending took too long, so it was dropped."
L["PEER_SEND_STOPPED"] = "Stopped sending your scan to %s: the game kept holding the messages back."
L["PEER_UNAVAILABLE"] = "Sharing auction scans is not available on this client."
L["TOOLTIP_PEER_AGED"] = "from %s's scan · %s"
L["CMD_HELP_MEANING_PEERS"] = "share auction scans with your guild and group; /bbb peers on, off or ask"
-- ── Live slots and paste (lanes A and C, docs/superpowers/specs/2026-10-14-live-lanes.md) ──
--
-- LiveSlots.lua's two once-per-session chat lines, each a whole sentence, also the
-- `/bbb status` row in those two states: the game reads its addon list at launch, so
-- slots the desktop app created later need a restart (not a /reload); and a session
-- loads each of its slots once.
L["LIVE_RESTART_NEEDED"] = "Live updates from the desktop app start after you restart the game."
L["LIVE_SLOTS_EXHAUSTED"] = "Live updates are used up for this session; /reload resets them."
-- `/bbb status`'s slot row, a fragment of a " · " report: the slot that loaded last (%d
-- of %d), how long ago (a STATUS_AGE form, "12 m ago"), and how long until the next is
-- due ("3 m"). The second is the same row before any slot has loaded.
L["LIVE_STATUS"] = "live updates: slot %d of %d, loaded %s, next in %s"
L["LIVE_STATUS_WAITING"] = "live updates: none loaded yet, next in %s"
-- `/bbb sync`'s line when it loaded a slot, printed before the reload's own line.
L["LIVE_SYNC_LOADED"] = "Loaded the desktop app's newest data."
-- The paste window (PasteImport.lua): its title, the one instruction under it (the
-- desktop app's button is named in English, as that app shows it; "Import" is this
-- window's own press, PASTE_IMPORT), and the press.
L["PASTE_TITLE"] = "Paste prices"
L["PASTE_HELP"] = "Press Copy for in-game paste in the desktop app, paste the text here, then press Import."
L["PASTE_IMPORT"] = "Import"
-- The outcome, in chat and under the box: refused (any reason), a scan pasted where
-- prices go, text another install of the desktop app copied (or any paste where no
-- desktop app writes this install), a paste holding only other realms' prices, and
-- imported (the count of realms whose prices changed here and the newest delivery's age,
-- a STATUS_AGE form), with its singular twin.
L["PASTE_REFUSED"] = "Those prices could not be imported; copy them again from the desktop app."
L["PASTE_WRONG_KIND"] = "That text carries a scan rather than the desktop app's prices, so nothing was imported."
L["PASTE_WRONG_INSTALL"] = "That text was copied for another install of the desktop app, so nothing was imported."
L["PASTE_IMPORTED_NONE_HERE"] = "Those prices are for other realms; nothing changed for this one."
L["PASTE_IMPORTED"] = "Prices imported for %d realms, the newest updated %s."
L["PASTE_IMPORTED_ONE"] = "Prices imported for 1 realm, updated %s."
-- `/bbb help`'s rows: `sync` where the desktop app offers live slots (it replaces
-- CMD_HELP_MEANING_SYNC there), and `paste`.
L["CMD_HELP_MEANING_SYNC_LIVE"] = "load the desktop app's newest data if a live update is due, then write"
    .. " your collected data to disk; the UI reloads"
L["CMD_HELP_MEANING_PASTE"] = "paste the prices the desktop app copied for this game, without a reload"
-- `/bbb paste` where the in-game price kill switch is thrown.
L["CMD_CLOSED_PASTE_OFF"] = "No in-game prices are drawn, so there is nothing to paste."


-- ── Key binding (addon/Bindings.xml) ────────────────────────────────────────
--
-- GLOBALS, not L entries, and that is the whole point: the CLIENT reads these two
-- names off _G to label the row in Game Menu -> Key Bindings, and nothing in this
-- addon ever reads them. An L entry would therefore be an orphan key —
-- test_locales.every_shipped_key_has_a_reader fails exactly that — and a
-- translator would be asked to translate a string no surface here shows.
--
-- They live in this file rather than in a Lua module because this is the file every
-- translated locale mirrors: a header and a binding name are player-facing text like
-- every other value here, and each translation assigns the same two globals again on
-- its own client. A source guard in test_ui_theme.lua pins that no third one exists
-- and that nothing outside the locale files assigns either.
_G.BINDING_HEADER_BOOTYBAYBROKER = "BootyBayBroker"
_G.BINDING_NAME_BBB_TOGGLE_WINDOW = "Toggle the BootyBayBroker window"
