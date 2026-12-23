-- enUS.lua — default locale strings, and the table every translation is held to.
--
-- Seven translated locales load after this file in every TOC (Locales/<code>.lua for
-- deDE, esES, esMX, frFR, itIT, ptBR and ruRU). Each is inert on every client but its
-- own, where it overwrites the values it translates. Every translation carries every key
-- here, so a key added here is added to all seven in the same change. The comment above a
-- key is the only context a translator gets.
--
-- No value carries a leading indent: a hanging indent is layout and belongs at the call
-- site, since translation tooling strips leading spaces. A single leading space on a
-- FRAGMENT a caller appends (" (+bank)", " and %s") is the join, not a margin; a
-- translation keeps each value's leading and trailing whitespace as the English has it.

local _, BBB = ...

BBB.L = BBB.L or {}
local L = BBB.L

-- The item-tooltip price rows, set as the game sets its own: a label on the left, its figure
-- on the right. Every label here is written as it stands inside a sentence, and Tooltip.lua
-- raises its first letter where it opens a row ("Min buyout each"); TOOLTIP_LABEL and
-- TOOLTIP_MARKET_LABEL also follow the sell word on the first row ("Auction it · min buyout
-- each"). The last row carries the addon's FULL name and the age ("BootyBayBroker · 2 m ago"),
-- never "BootyBay" alone (Booty Bay is the neutral goblin auction house, so the short form
-- reads as that house's price).
--
-- "each": every figure on these rows is the price of ONE of the item, because a stack's
-- total can be drawn beside them (TOOLTIP_STACK_TOTAL). Translate it as the plain
-- per-unit word a price tag uses ("je Stück", "por unidad", "à l'unité"), not "per stack".
L["TOOLTIP_LABEL"] = "min buyout each"
L["TOOLTIP_MARKET_LABEL"] = "market value each"
-- The same two rows over a VARIANT link (a random suffix, or bonus ids; the other is
-- TOOLTIP_ANY_VARIANT_MIN_BUYOUT). The figure is the item's, the lowest listing of ANY variant
-- of it, and the label says so rather than claiming it is this one's.
L["TOOLTIP_MARKET_LABEL_ANY_VARIANT"] = "market value each, any variant"
-- WoW Forever: the hovered weapon or armor piece is one variant ("of the Bear") and the
-- addon holds no price of that variant's own. _UNPRICED_LABEL opens the first row, alone or
-- after the sell word ("Auction it · this variant"), and _UNPRICED stands on the right where a
-- figure would ("no price": none is held for this variant; it says nothing about whether the
-- variant is listed). Under them the item's own figures: _ANY_VARIANT_MIN_BUYOUT and
-- TOOLTIP_MARKET_LABEL_ANY_VARIANT. Keep each short: the tooltip is narrow.
L["TOOLTIP_VARIANT_UNPRICED_LABEL"] = "this variant"
L["TOOLTIP_VARIANT_UNPRICED"] = "no price"
L["TOOLTIP_ANY_VARIANT_MIN_BUYOUT"] = "min buyout each, any variant"
-- The muted row drawn directly under the first price row when the tooltip shows a stack of
-- more than one from the player's bags or bank: its figure is that row's price for one,
-- times the stack. %d is how many are in the stack (20 reads "stack of 20"); keep the one
-- conversion. It labels a money figure to its right, so keep it short.
L["TOOLTIP_STACK_TOTAL"] = "stack of %d"
-- TOOLTIP_WINDOW_SOON follows the age on the tooltip's last row through the last half hour of
-- the delivered window ("BootyBayBroker · 2 h ago · prices end in 12 m"): %s is how long the
-- window has left. TOOLTIP_DELIVERY_AGED is the age as a sentence outside the tooltip, %s how
-- old the figures are ("2 h ago", down to "just now").
--
-- "updated", never "priced", and a translation must keep that distinction: the age is
-- when the market was last read, which says what was listed, never that anything traded.
L["TOOLTIP_WINDOW_SOON"] = "prices end in %s"
L["TOOLTIP_DELIVERY_AGED"] = "updated %s"
-- The same row when the figure above it came from the player's OWN auction-house sweep
-- rather than from a delivery. %s is how old that sweep is, on the same ladder as the
-- delivered forms. It names the source because the other forms describe a delivery;
-- "your scan" is second person because the player took this reading, and it is the
-- same "<whose> scan · <age>" shape as WoW Forever's scan row and a guildmate's
-- (TOOLTIP_PEER_AGED). Keep "updated" rather than "priced" here too.
L["TOOLTIP_SCAN_AGED"] = "your scan · updated %s"
-- WoW Forever: each item carries its own observation instant. %s is the age ("3 d 2 h"). A
-- missing or unreadable stamp says so plainly, as the phrase "age unknown", which closes the
-- item tooltip too ("BootyBayBroker · age unknown").
-- "updated", never "scanned": a delivered row may come from a player's scan or from the
-- auction house's own snapshot, so the sentence says when the price was read, not how.
L["TOOLTIP_FOREVER_ITEM_AGE"] = "updated %s ago"
L["TOOLTIP_FOREVER_ITEM_AGE_UNKNOWN"] = "age unknown"
-- The same row under a minute old: a count of seconds since a reading that young is
-- noise, and "0 s ago" read as a broken clock. The row keeps ticking and turns into
-- "1 m 0 s" on the second it should.
L["TOOLTIP_FOREVER_ITEM_AGE_JUST_NOW"] = "updated just now"
L["TOOLTIP_FOREVER_SCAN_ITEM_AGE"] = "your scan · %s ago"
L["TOOLTIP_FOREVER_SCAN_ITEM_AGE_UNKNOWN"] = "your scan · age unknown"
L["TOOLTIP_FOREVER_SCAN_ITEM_AGE_JUST_NOW"] = "your scan · just now"
-- A second age row, drawn only when the min buyout came from the player's own sweep
-- and a DELIVERED market value is drawn beneath it: the row above names the sweep, and
-- the market value (which a sweep cannot produce) is as old as its delivery. %s is
-- that figure's own age sentence, one of TOOLTIP_DELIVERY_AGED, TOOLTIP_FOREVER_ITEM_AGE
-- or TOOLTIP_FOREVER_ITEM_AGE_UNKNOWN ("updated 2 d ago", "updated 3 d 2 h ago",
-- "age unknown").
L["TOOLTIP_MARKET_AGED"] = "market value · %s"
-- WoW Forever's last-seen line, muted under the promoted market value of an item the
-- house's newest complete sweep did not list: TOOLTIP_LAST_SEEN (%s the buyout the last
-- scan that listed it saw, coin icons), then TOOLTIP_NOT_IN_NEWEST_SCAN, joined by " · ": "last
-- seen 4g 50s · not in the newest scan"; the tooltip's last row says how long ago.
-- Lowercase fragments like the other age rows. TOOLTIP_LAST_SEEN is also
-- the right side of a WoW Forever variant's leading row (TOOLTIP_VARIANT_UNPRICED_LABEL) for
-- the min buyout that variant was last seen at, with TOOLTIP_SEEN_AGED on the row beneath: keep
-- it a phrase that reads whole before a money figure. TOOLTIP_SEEN_AGED says when a scan last saw
-- it, %s being the age (UI_AGE_AGO, "3 d ago", or STATUS_AGE_JUST_NOW): "Seen 3 d ago".
-- TOOLTIP_YOU_SAW_AGED follows the addon's name where a listing the player himself looked at this
-- session leads: "BootyBayBroker · you saw it 2 m ago". Two sources, so never the same words.
L["TOOLTIP_LAST_SEEN"] = "last seen %s"
L["TOOLTIP_SEEN_AGED"] = "seen %s"
L["TOOLTIP_YOU_SAW_AGED"] = "you saw it %s"
L["TOOLTIP_NOT_IN_NEWEST_SCAN"] = "not in the newest scan"
-- Two rows under the market value (Retail and WoW Forever, from the prices the
-- desktop app delivers), each a label with its figure on the right. TOOLTIP_SOLD_PER_DAY
-- labels how many of the item are ESTIMATED to sell in a day: keep it marked as an
-- estimate ("est."), never a count of sales. TOOLTIP_SOLD_PER_DAY_RANGE is its figure:
-- the estimate, then the low and high ends of its likely range ("120 (80-200)"); the
-- three %s are already-written numbers, keep all three in that order of meaning.
-- TOOLTIP_CHANGE_* labels how far the item's price moved over the span the player picked
-- in Settings, with a signed percentage on the right ("+4.2%"); keep each as short as
-- the English.
L["TOOLTIP_SOLD_PER_DAY"] = "est. sold per day"
L["TOOLTIP_SOLD_PER_DAY_RANGE"] = "%s (%s-%s)"
L["TOOLTIP_CHANGE_1D"] = "price change, 24 hours"
L["TOOLTIP_CHANGE_3D"] = "price change, 3 days"
L["TOOLTIP_CHANGE_7D"] = "price change, 7 days"
-- The age row under those two rows when the leading figure has another source (the
-- player's own scan, a guildmate's) and no market value row is drawn: %s is the delivered
-- figures' own age sentence, as in TOOLTIP_MARKET_AGED ("updated 2 h ago"). "sales and
-- trend" names the two rows above it, as the Settings page's switch does.
L["TOOLTIP_TREND_AGED"] = "sales and trend · %s"
-- The same age row when the market value row AND either of the two rows above are drawn
-- under the other source's figure: one age dates all of them, so the row names them all.
-- Compose it from TOOLTIP_MARKET_AGED's and TOOLTIP_TREND_AGED's own words, in that order.
L["TOOLTIP_MARKET_TREND_AGED"] = "market value, sales and trend · %s"
-- Retail and WoW Forever: how many auctions list the item, never how many units, drawn on
-- the right of the age row that dates the delivered prices it comes with. %s is the count,
-- already digit-grouped ("1,240"); _ONE is a count of one. Lowercase like the age row it
-- shares, and short.
L["TOOLTIP_AUCTIONS_ONE"] = "1 auction"
L["TOOLTIP_AUCTIONS"] = "%s auctions"
-- What to do with a stack in the player's bags, on the tooltip's first row (Retail and WoW
-- Forever): _AUCTION where the player's Bag highlight rule would mark it, followed by the price
-- row's label ("Auction it · min buyout each"); _VENDOR, on a row of its own with
-- AUC_SOURCE_VENDOR_MORE_CUT at its right, where a vendor pays more than its auction figures
-- bring after the house's cut. Short imperatives; _VENDOR is the Auctioning row's
-- AUC_ROW_VENDOR, so use that translation.
L["TOOLTIP_SELL_AUCTION"] = "Auction it"
L["TOOLTIP_SELL_VENDOR"] = "Vendor it"
-- At the right of _VENDOR over grey goods the auction house would bring a little more for, too little
-- to be worth listing: %s how much more, coins, for the whole stack after the house's cut.
L["TOOLTIP_SELL_VENDOR_LITTLE"] = "only %s more at auction"
-- WoW Forever, for a character who can disenchant. _SELL_DISENCHANT is the third of those words,
-- on a row of its own with TOOLTIP_ABOUT at its right ("about 14s 20c", what the materials bring on
-- average after the house's cut; %s is money in coin icons). TOOLTIP_DISENCHANT is the label of the
-- same figure where another word stands or none does, an age behind it at times ("disenchant · 3 h
-- ago"): what the piece gives, never advice, so not the words of _SELL_DISENCHANT. Use the game's own
-- word for disenchanting.
L["TOOLTIP_SELL_DISENCHANT"] = "Disenchant it"
L["TOOLTIP_ABOUT"] = "about %s"
L["TOOLTIP_DISENCHANT"] = "disenchant"
-- Retail and WoW Forever: an item a merchant sells without limit for less than the min buyout above
-- it, his price for one at the right; behind it TOOLTIP_SEEN_AGED where one of the player's characters
-- read that price himself ("a merchant sells it · seen 3 d ago"). "Merchant", never "vendor", which on
-- this tooltip is where the player sells.
L["TOOLTIP_MERCHANT"] = "a merchant sells it"
-- Retail and WoW Forever, one muted line right over the tooltip's last row: who else of the player's
-- characters holds the item, and how many lie in this one's bank, joined by " · ": "40 on Bankalt ·
-- 28 in your bank". _HOLDS and _HOLDS_AGED: %s the count, digits grouped, then the character's
-- name, then, once that is over a day old, how long ago he was last played ("6 d ago"). _BANK: %s
-- the count. Keep them short: two of them share a line.
L["TOOLTIP_WHO_HOLDS"] = "%s on %s"
L["TOOLTIP_WHO_HOLDS_AGED"] = "%s on %s, %s"
L["TOOLTIP_WHO_BANK"] = "%s in your bank"
-- Retail and WoW Forever: the rows a held Shift adds under the prices. _KEY is that key, and _KEYS the
-- two held together where the player shows the prices themselves with Shift: %s in
-- TOOLTIP_VARIANTS_FOLDED, PREF_TOOLTIP_SELL_HINT and PREF_TOOLTIP_WHO_HINT is one or the other. Name
-- them as PREF_TOOLTIP_KEY_SHIFT and _ALT do, joined by a plus. _AUCTION and _VENDOR: what the
-- stack pointed at brings at auction once the house took its cut, and what a vendor pays for it.
-- _AMOUNT: how many of a material disenchanting gives, from the least to the most ("Strange Dust, 4 to
-- 6 · 75%"). _COST: %s what the materials of one cost, coins, for an item a recipe makes; _PAID: what
-- the character paid on average for one of what it holds. Both are for one under sums for the whole
-- stack, so both say it in the words of TOOLTIP_LABEL ("each").
L["TOOLTIP_DETAIL_AUCTION"] = "auction, after the cut"
L["TOOLTIP_DETAIL_VENDOR"] = "vendor"
L["TOOLTIP_DETAIL_AMOUNT"] = "%d to %d"
L["TOOLTIP_DETAIL_COST"] = "costs %s each to make"
L["TOOLTIP_DETAIL_PAID"] = "you paid, each"
L["TOOLTIP_DETAIL_KEY"] = "Shift"
L["TOOLTIP_DETAIL_KEYS"] = "Shift+Alt"
-- WoW Forever: a weapon's or armor's tooltip lists each variant of the item ("of the Bear")
-- the addon holds a price for, one muted row each, a label on the left and its figure on
-- the right in a narrow tooltip: keep each as short as the English. A variant is the
-- item's suffix form; use one word for it everywhere, the one the "any variant" rows above
-- use. %s in _THIS and _MARKET is the variant's name as the game writes it ("of the Bear").
-- _THIS marks the row of the variant the player is hovering; _MARKET marks a row whose
-- figure is the market value because no min buyout is held. _FOLDED is the row under ten
-- of them when more are held: the first %d is how many are shown, the second how many
-- there are, %s the key that shows them all (TOOLTIP_DETAIL_KEY). _UNNAMED stands where the game
-- gives no name for a variant.
L["TOOLTIP_VARIANT_THIS"] = "%s · this one"
L["TOOLTIP_VARIANT_MARKET"] = "%s · market value"
L["TOOLTIP_VARIANTS_FOLDED"] = "%d of %d variants · hold %s for all"
L["TOOLTIP_VARIANT_UNNAMED"] = "unnamed variant"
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
-- Chat, once per session, and only for a player who was seeing prices: %s is the realm
-- the closed window covered. Two forms: where the player's own scan is the only price
-- source (no desktop app, or a realm no delivery reaches), the renewable form names the
-- action that opens another; elsewhere the bare form states the fact only. Keep the
-- renewable clause OUT of the bare form, and imply neither that prices are purchasable
-- nor that a window is permanent.
L["TOOLTIP_WINDOW_CLOSED"] = "Your in-game prices for %s have ended."
L["TOOLTIP_WINDOW_CLOSED_RENEWABLE"] = "Your in-game prices for %s have ended; scan again to bring them back."
-- The bare form's fact on an install the desktop app writes, on every edition: delivered
-- prices return only with the app's next delivery, which it makes only while it is
-- running. It names no scan (delivery needs none) and implies no purchase.
L["TOOLTIP_WINDOW_CLOSED_DELIVERED"] = "Your in-game prices for %s have ended until the desktop app's next delivery."
-- The age row when a delivered chunk carries no instant the market was read at (the
-- server leaves it out when no clock dates its rows): %s is how long ago the desktop app
-- FETCHED the chunk ("2 h ago", "just now"), which says when it arrived, never how old
-- the figures are. "delivered", never "updated": a translation must not claim the
-- market was read then.
L["TOOLTIP_DELIVERY_FETCHED_AGED"] = "delivered %s"

-- The bag window's total (Bags.lua). %s is the money figure, rendered with texture
-- escapes the addon builds, so keep the conversion and spell no currency of your own; or,
-- when an open source prices nothing carried, BAG_NONE_PRICED's words below, so the label
-- must read naturally in front of either.
--
-- "bag value", not "bag worth" and not "total": the figure covers the carried bags only
-- (never the bank) at the prices this realm was last read at, an estimate, which "value"
-- claims and "worth" overstates. The brand is the addon's full name, as on the tooltip.
--
-- KEEP THE " · " AFTER THE BRAND: where the label is wider than the narrow backpack row,
-- Bags.lua breaks it there, the brand on one line and the label's words on the next.
L["BAG_TOTAL_LABEL"] = "BootyBayBroker · bag value: %s"
-- Appended only when a price source is open for this realm and the figure leaves one or
-- more carried items out. %d counts DISTINCT ITEMS, never bag slots and never units. Keep
-- the leading space and the parentheses (the suffix joins the one-line label above), and
-- keep "unpriced" rather than "worthless": a missing price says nothing about worth. Items
-- no auction house lists (soulbound, quest, account-bound, conjured) are not counted.
L["BAG_UNPRICED_ONE"] = " (%d item unpriced)"
L["BAG_UNPRICED_MANY"] = " (%d items unpriced)"
-- The same count on the figure's own line, in the backpack's two-line form (label
-- above, "48g 20s 0c · 3 unpriced" below). One key for every count: it is a figure
-- and a word, not a sentence. Keep the leading " · ", which joins it to the figure.
L["BAG_UNPRICED_SHORT"] = " · %d unpriced"
-- The label's %s when a source is open and prices NONE of the carried items, so the
-- player learns why no figure is drawn. %d is the number of distinct carried items an
-- auction house could list. Both forms carry the number and neither says "this" or
-- "these" (the count can be one item in a bag of many). The singular is drawn only for a
-- count of 1. With no source open the line stays silent.
L["BAG_NONE_PRICED_ONE"] = "no price for %d item"
L["BAG_NONE_PRICED_MANY"] = "no prices for %d items"
-- Appended to the line only when the OLDEST price behind the figure is more than a day old
-- (WoW Forever's prices never expire). %s is that price's age ("5 d 2 h ago"). Keep the
-- leading " · ", which joins it to the line; inside the backpack it stands on a line of
-- its own and the " · " is dropped there.
L["BAG_OLDEST_PRICE"] = " · oldest price %s"
-- The bag value line's hover (Retail and WoW Forever), where the figure has two parts: a
-- title, then two rows, each a label with its money figure at the tooltip's right edge.
-- "Auction house" is the part priced at auction figures (the carried items an auction
-- house could list); "Vendor" is the part counted at what a vendor pays (bound items, and
-- items a vendor pays more for). Keep both labels short: each shares a row with a figure.
L["BAG_HOVER_TITLE"] = "Bag value"
-- The title in its place where a click on the line opens the Bag space list (Retail and WoW
-- Forever): what the click does, the window by its own name (BAG_SPACE_TITLE).
L["BAG_HOVER_OPEN"] = "Click: open Bag space"
L["BAG_HOVER_AUCTION"] = "Auction house"
L["BAG_HOVER_VENDOR"] = "Vendor"
-- Under the two rows, only when some carried items an auction house could list have no
-- auction price on this realm and so were counted at what a vendor pays. %d counts
-- DISTINCT ITEMS, never bag slots; the singular is drawn only for a count of 1.
L["BAG_HOVER_VENDOR_ONLY_ONE"] = "%d item has no auction price here and is counted at vendor price."
L["BAG_HOVER_VENDOR_ONLY_MANY"] = "%d items have no auction price here and are counted at vendor price."
-- The bag highlight (BagHighlight.lua; Retail and WoW Forever). A PROFILE is a named pair
-- of amounts, both for ALL THE PLAYER CARRIES of an item (every stack of it in the bags
-- that could be listed, together, never one of it): the least auction price, and the least
-- they must bring over their vendor price after the auction house's cut. "Default" names the first profile until the player
-- renames it, and "Profile %d" (%d its place in the list) every later one. Keep both short:
-- they are drawn in a dropdown.
L["BAG_HIGHLIGHT_PROFILE_DEFAULT"] = "Default"
L["BAG_HIGHLIGHT_PROFILE_NUMBERED"] = "Profile %d"
-- The rule in force as one sentence, on the hover of the tickbox and under the profile's
-- amounts in Settings. Both %s are money amounts ("10s 0c"). "after the auction house's
-- cut" belongs to the second amount: the first is the auction price before the cut, for
-- all of them together.
L["BAG_HIGHLIGHT_RULE"] = "Marks items that would sell at auction for at least %s in total, and for at least %s more than a vendor pays, after the auction house's cut."
-- The hover of the tickbox beside the bag value: a title saying what ticking it does,
-- then the rule above, then "Profile" as the label of a row whose value is the name of
-- the profile in force.
L["BAG_HIGHLIGHT_TICK_TITLE"] = "Highlight items worth auctioning"
L["BAG_HIGHLIGHT_TICK_PROFILE"] = "Profile"
-- What a change to the profiles could not do, drawn under the control that asked. %d is
-- how many profiles may be kept.
L["BAG_HIGHLIGHT_UNREADABLE"] = "Your bag settings could not be read. Nothing was changed. Type /reload, then try again."
L["BAG_HIGHLIGHT_NAME_REFUSED"] = "A profile needs a name. Nothing was changed."
L["BAG_HIGHLIGHT_NAME_TAKEN"] = "Another profile already has that name. Nothing was changed."
L["BAG_HIGHLIGHT_FULL"] = "You can keep %d profiles. Delete one to add another."
L["BAG_HIGHLIGHT_LAST"] = "This is your only profile, so it cannot be deleted."
L["BAG_HIGHLIGHT_MISSING"] = "That profile no longer exists."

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

-- ── The panel body ──────────────────────────────────────────────────────────
-- A line one surface renders is a key resolved at its own call site; a line two surfaces
-- render is a shared BBB: method (Core.lua's ScanAgeText, CollectionStatusText and their
-- siblings) that resolves its own key here, so no state is spelled twice.

-- The panel's verdict line, the positive counterpart of Core:CollectionStatusText's
-- closed-axis sentences. The panel adds its colour escape from the outside.
L["AH_TAB_STATE_OK"] = "Collection is on for this realm"
-- The same green verdict where this client scans (Classic and WoW Forever) and the scan
-- lane stands open. It names the sharing, the positive of STATUS_SCAN_UNSUPPORTED, never
-- the scanning: the panel's automatic-scan check box and /bbb status's "automatic auction
-- scanning: off" sit under it, so it must not read as the scanner's own switch.
-- AH_TAB_STATE_OK stays for Retail, whose scans are never shared, so "collection" is
-- what runs. A state, no full stop.
L["AH_TAB_STATE_SCANS_ON"] = "Auction scan sharing: on for this realm"
-- The two column headings of the Status view: small labels over what the addon is
-- doing at this auction house (left) and what it holds for the player (right).
L["AH_TAB_HEAD_HOUSE"] = "This auction house"
L["AH_TAB_HEAD_ACCOUNT"] = "Your account"
-- The verdict at a neutral (goblin) auction house, in place of the green line: the lane
-- is open but this house is a market of its own that no export key holds, so nothing is
-- scanned here, and the band under it stays down. A fact, so the badge is muted.
L["AH_TAB_NEUTRAL"] = "Neutral auction house: its market is its own, so it is not scanned."
    .. " Scan at your faction's auction house."

-- "saved", not merely "last": this reads a STORED export, so a sweep that ran and banked
-- nothing leaves it "never" while the line above may say a scan is running. Keep the
-- qualifier (CMD_STATUS_LAST_SCAN carries the same word).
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
-- Appended to the box's words while the sweep is not allowed. "nothing is scanned" is
-- shared with /bbb autoscan's own qualifier for the same state; reword around it, but
-- keep the two surfaces saying the same thing.
L["AH_TAB_AUTOSCAN_IDLE"] = " (nothing is scanned yet)"

-- ── The panel's other switch: the item tooltip's price line ─────────────────
-- A STATE, not an instruction: the command pointer is the separate key below, as the
-- autoscan pair splits from AH_TAB_AUTOSCAN_CMD. Rendered only where a delivery can
-- arrive (BBB:CanReceivePriceDelivery). "tooltip" and "price line" are the words
-- /bbb tooltip and /bbb status print; reuse whatever words a translation gives those.
L["AH_TAB_TOOLTIP_ON"] = "Tooltip prices: on"
L["AH_TAB_TOOLTIP_OFF"] = "Tooltip prices: off"
-- UNCONDITIONAL: the gate that renders the line at all IS `/bbb tooltip`'s own arm
-- condition, so a client showing this has the command. The line stays read-only (no
-- price toggle is added to any panel), so the command is how it changes.
L["AH_TAB_TOOLTIP_CMD"] = " (/bbb tooltip)"

-- The diagnostic identity, on the panel's last line, dimmed and unlabelled. Three
-- conversions in order: the data key, the game version slug (GameVersionToken: "tbc",
-- "mists", "retail"; never "Classic") and the addon version. Only the addon version takes
-- the `v` prefix.
L["AH_TAB_IDENTITY"] = "%s · %s · v%s"

-- Button hover tooltips. First line is the caption above, second is the sentence under
-- it; keep the second one a sentence rather than a caption. Sync names the save first and
-- the reload as its cost, and says nothing about where saved data goes next. Scan
-- promises no retention: a whole-market download is discarded whole when the window
-- closes.
L["AH_TAB_SYNC_TIP"] = "Saves your collected data by reloading your interface."
L["AH_TAB_SCAN_TIP"] = "Reads this auction house's listings from the top down. Leave the"
    .. " window open and let it work: closing the auction house cuts the scan short."

-- Live scan progress. AH_TAB_SCAN_LINE wraps the panel's whole line and the rest are the
-- segments it joins with " · ", in this order: percentage, page, listings. Only the
-- segments the scanner can answer are rendered, so keep each one a standalone phrase.
-- Digit grouping ("1,204") is applied by AuctionTab.lua.
--
-- AH_TAB_SCAN_SHORT and AH_TAB_SCAN_BUSY are the auction house header's one-glance
-- version: keep them very short. They name the addon because the indicator sits inside
-- Blizzard's window; lowercase "bbb" is the slash command. The gold (NORMAL_FONT_COLOR)
-- wraps the percentage only; a translation may move it but keeps it around the figure.
--
-- SEVENTY-ONE CHARACTERS (glyphs, not bytes) for every string that can end up on the
-- panel's scan line: that line does not wrap, so a longer one runs off the 440-px column.
-- The band's other rows (AH_TAB_IDLE_*, AH_TAB_SYNC_HINT, AH_TAB_SCAN_REWARD and the
-- STATUS_SCAN_* sentences) wrap inside the column, but AH_TAB_IDLE_AUTO and
-- AH_TAB_IDLE_PRESS share the band with a hint and must fit a single row.
L["AH_TAB_SCAN_LINE"] = "Scanning: %s"
L["AH_TAB_SCAN_PAGE"] = "page %d"
L["AH_TAB_SCAN_OF"] = "%s of %s listings"
L["AH_TAB_SCAN_OF_ONE"] = "%s of %s listing"
L["AH_TAB_SCAN_SEEN"] = "%s listings so far"
L["AH_TAB_SCAN_SEEN_ONE"] = "%s listing so far"
L["AH_TAB_SCAN_EMPTY"] = "no listings to read"
L["AH_TAB_SCAN_WAIT"] = "waiting for the auction house to answer"
-- The two states where the percentage is true and useless (the first seconds of a
-- whole-market download sit at 0%): these say what has actually been read instead.
-- "this visit" is the claim, since a resumed crawl carries an earlier visit's pages.
L["AH_TAB_SCAN_VISIT"] = "%s listings this visit"
L["AH_TAB_SCAN_VISIT_ONE"] = "%s listing this visit"
-- The wait itself. A translation has about 39 glyphs before the widest wrapper ("can't
-- query the auction house — ", 32) pushes it past the 71-glyph line. "at once" carries why
-- the counter stopped moving: one request for everything rather than a page at a time.
L["AH_TAB_SCAN_DOWNLOAD"] = "asking for the whole listing at once"
L["AH_TAB_SCAN_SHORT"] = "bbb scan: |cffffd100%d%%|r"
-- The header's own version of the same two states: a COUNT where the percentage
-- would be a zero. Same figure the panel's line carries, so the two surfaces cannot
-- disagree about one sweep. The gold wraps the number, exactly as it wraps the
-- percentage above.
L["AH_TAB_SCAN_SHORT_COUNT"] = "bbb scan: |cffffd100%s|r"
-- Three dots rather than U+2026: WoW swaps the font file per client locale and a glyph
-- missing from it renders as a box or a blank, and this string sits inside Blizzard's own
-- window. Keep the three ASCII dots.
L["AH_TAB_SCAN_BUSY"] = "bbb scanning..."
-- The header's step-aside pair: what it says while another addon's search holds the query
-- slot. "paused" names the state without naming a culprit.
L["AH_TAB_SCAN_SHORT_YIELD"] = "bbb scan: |cffffd100%d%%|r paused"
L["AH_TAB_SCAN_BUSY_YIELD"] = "bbb scan paused"

-- ── Shared sentences, promoted onto BBB (Core.lua) ──────────────────────────
--
-- The keys the shared methods read, each resolved through BBB.LocaleLabel or
-- BBB.FormatLabel. Each value is byte-identical to the inline fallback its method carries
-- (the locale tests check both directions), so change the two together.

-- The one state where this addon has no auction house to read. No period: two surfaces
-- join it into a longer line, and Scanner's chat sentences add their own.
L["STATUS_NOT_SCANNABLE"] = "This realm's auction house is not scannable by this addon version"

-- The characters-tracked cell the auction panel and /bbb characters both render.
-- UNKNOWN, not zero, when the ledger cannot be read: "0" asserts that nothing has
-- been captured, which a failed read does not support.
L["STATUS_CHARACTERS_UNKNOWN"] = "characters tracked: unknown"
L["STATUS_CHARACTERS_TRACKED"] = "characters tracked: %d"
-- The same cell on an install that runs without the desktop app: it keeps no character
-- records, only each character's gold history, so it counts the characters whose gold it
-- recorded rather than read "0". It counts only the game version being played, and says
-- so. Lowercase, like the cell it replaces.
L["STATUS_CHARACTERS_GOLD_RECORDED_ONE"] = "gold recorded on this computer for 1 character on this game version"
L["STATUS_CHARACTERS_GOLD_RECORDED"] = "gold recorded on this computer for %d characters on this game version"
-- The current character's balance, appended. "—" is the placeholder for a cell
-- BBB:FormatMoney refuses; a translation may want a different dash.
L["STATUS_CHARACTERS_GOLD"] = " · this character: %s"
-- The unit letters of money written as TEXT, "12g 34s 56c" (Bridge.lua's FormatMoney):
-- the balance above, and the /bbb ledger and /bbb dashboard lines. The client's own
-- GOLD_AMOUNT_SYMBOL, SILVER_AMOUNT_SYMBOL and COPPER_AMOUNT_SYMBOL win wherever the
-- client publishes them, so carry the SAME letters that locale's client uses (deDE
-- "G"/"S"/"K", frFR "o"/"a"/"c", ruRU "з"/"с"/"м"). One short mark each, no space.
L["MONEY_GOLD_SYMBOL"] = "g"
L["MONEY_SILVER_SYMBOL"] = "s"
L["MONEY_COPPER_SYMBOL"] = "c"
-- Appended when neither character sync nor local gold capture is open, so a count under a
-- green verdict says why it is not moving. "character sync is off" is shared verbatim with
-- /bbb characters for the same state; reword around it, but keep it shared. Joined with
-- " · " like the balance above.
L["STATUS_CHARACTERS_CLOSED"] = " · character sync is off in the desktop app"
-- The same cell where this version or region has NO character upload (plain Era,
-- a CN realm): the lane that runs there is local gold capture, so that is
-- the switch it names, by the desktop app's own name for it ("Track gold on this
-- computer", kept in English as the app shows it).
L["STATUS_CHARACTERS_GOLD_TRACKING_OFF"] = " · Track gold on this computer is off in the"
    .. " desktop app"

-- The scan lane's own closed axes (BBB:ScanStatusText). Rung 1 is STATUS_NOT_SCANNABLE
-- above and rung 4 is AH_TAB_AUTOSCAN_OFF below. No trailing periods (/bbb status joins
-- these into a longer line; chat refusals add one at the call site). Each opens on a
-- capital: every surface draws them at the head of a line.
L["STATUS_SCAN_UNSUPPORTED"] = "Auction scan sharing is not available for this game version or region"
-- The scan lane closed by the desktop app's own state: signed out, not linked, or holding
-- its one-time "Continue / Sign out" screen, which the game cannot tell apart. So the
-- sentence names what is true of all three: open the app and do what it asks. Never
-- "enable it" or "market sharing": there is no switch to name. The scan lane's chat
-- refusals use this same sentence.
L["STATUS_SCAN_SHARING_OFF"] = "Auction scans are not collected; open the BootyBayBroker desktop app and follow its prompts, then /reload"

-- The other closed state: an addon manager replaced AppData.lua with the packaged
-- placeholder while the desktop app is still signed in and collecting. Nothing is broken
-- or lost; the helper rewrites the settings on its next sync and they reach the game on a
-- /reload, so the sentence names the wait. No trailing period, like its neighbour above;
-- the character twin (CMD_CHAR_POLICY_UNWRITTEN) is the same sentence with one.
L["STATUS_POLICY_UNWRITTEN"] = "The desktop app has not written its settings to this install yet (an addon manager may"
    .. " have replaced AppData.lua); /reload after the desktop app's next sync"

-- The listing count, singular at one and grouped past a thousand. TWO WHOLE
-- PHRASES rather than a noun a caller concatenates: a translation may need a
-- different word order, a different separator, or no space at all.
L["STATUS_LISTING_ONE"] = "%s listing"
L["STATUS_LISTING_MANY"] = "%s listings"

-- The one instruction every save-now surface gives: WoW writes saved data only on
-- /reload, logout and quit. A whole sentence including its period; surfaces that want it
-- inside a longer line join it with their own separator.
L["SCANMSG_SYNC_HINT"] = "/reload or log out to sync."

-- What the sweep just captured, in chat, while the auction house is still open: the
-- listing count (STATUS_LISTING_*) and the one thing still owed. The two arms are
-- completeness only; what the scan priced is the Scan tab's to say. The trailing "%s" is
-- SCANMSG_CHAT_SAVE, a conversion so a translation can put the instruction first.
L["SCANMSG_CAPTURE_COMPLETE"] = "Scan complete: %s. %s"
L["SCANMSG_CAPTURE_STOPPED"] = "Scan stopped early: %s. %s"
-- The stopped line where the house's own listing total is known and the save instruction
-- ends it: how much of the house this sweep read, as a whole percentage (%d%% is the number
-- and the percent sign), or "under 1%" below one. "this house" is the auction house just
-- scanned.
L["SCANMSG_CAPTURE_STOPPED_SHARE"] = "Scan stopped early: %s, %d%% of this house. %s"
L["SCANMSG_CAPTURE_STOPPED_SHARE_SMALL"] = "Scan stopped early: %s, under 1%% of this house. %s"
-- A whole-market scan that read every listing and priced every item but those whose data
-- the game never loaded (the Scan tab's UI_DOCK_SCAN_ITEMS_UNREAD): the listings read
-- (STATUS_LISTING_*), how many items (ITEM_COUNT), then SCANMSG_CHAT_SAVE.
L["SCANMSG_CAPTURE_ITEMS_UNREAD"] = "Scan read %s, priced all but %s the game did not load. %s"
-- The same line on Retail and WoW Forever (FirstOpen.lua), short enough to end on
-- SCANMSG_CHAT_SAVE_LOGOUT within one chat line: the listings read (STATUS_LISTING_*), how
-- many items the game never loaded (ITEM_COUNT), then the save.
L["SCANMSG_CAPTURE_ITEMS_UNLOADED"] = "Scan read %s; %s the game did not load. %s"
-- The same two lines on Retail and WoW Forever for a scan nothing outside the game waits for:
-- they end at the count (STATUS_LISTING_*, then ITEM_COUNT). Then the scan that brings a
-- realm its first prices, which says that in place of the count.
L["SCANMSG_CAPTURE_KEPT"] = "Scan complete: %s."
L["SCANMSG_CAPTURE_ITEMS_KEPT"] = "Scan read %s; the game did not load %s."
L["SCANMSG_CAPTURE_PRICED"] = "Scan complete: item tooltips now show prices."
-- The capture line's instruction, synced or kept alike.
L["SCANMSG_CHAT_SAVE"] = "/reload to save."
-- The same on Retail and WoW Forever (FirstOpen.lua): the game writes the scan to disk at a
-- /reload or a logout, so it names both. Never that it saves by itself.
L["SCANMSG_CHAT_SAVE_LOGOUT"] = "/reload or log out to save."
-- After UI_DOCK_SCAN_PRICED under the dock's "Scan complete" title on a Retail scan, where
-- one price per item cannot describe an item whose listings differ: weapons, armor,
-- profession gear, battle pets and caged pets get no price from the scan. "Battle pets" is
-- the game's own term for them.
L["SCANMSG_CAPTURE_VARIANTS_UNPRICED"] = "Gear and battle pets are not priced from a scan:"
    .. " their price depends on the exact item."

-- The relative-age ladder (BBB:ScanAgeText), rendered by /bbb status, /bbb characters,
-- /bbb bmah and the auction panel. NEVER and UNKNOWN are different claims and must stay
-- apart: "never" says nothing was ever stored, "unknown" says the stamp could not be
-- read. The elapsed forms are UI_AGE_AGO over the TIME_UNIT_* spans; JUST_NOW is the rung
-- under a minute.
L["STATUS_AGE_NEVER"] = "never"
L["STATUS_AGE_UNKNOWN"] = "unknown"
L["STATUS_AGE_JUST_NOW"] = "just now"

-- The one closed collection axis worth naming (BBB:CollectionStatusText): the panel's
-- verdict line and a /bbb status segment. The rungs are alternatives, checked in this
-- order. The collection-off rung answers for every collection axis at once, where
-- STATUS_SCAN_SHARING_OFF answers for the scan lane alone; both name the one step that
-- exists (open the app and follow its prompts). "collection is off" is the counterpart of
-- AH_TAB_STATE_OK.
L["STATUS_COLLECTION_TEST_REALM"] = "Test realm: nothing is collected"
L["STATUS_COLLECTION_REGION_UNKNOWN"] = "Couldn't tell this realm's region: nothing is collected"
L["STATUS_COLLECTION_SHARING_OFF"] = "Collection is off; open the BootyBayBroker desktop app and follow its prompts, then /reload"
-- The capability rung, worded as STATUS_SCAN_UNSUPPORTED is ("this game version or
-- region"): on plain Classic Era the two render one above the other on the auction
-- panel, and "this realm's region" read as false to a player on a US realm, since the
-- lane that uploads is Season of Discovery's on the same region.
L["STATUS_COLLECTION_REGION_UNSUPPORTED"] = "Uploads: not available for this game version or region"
-- A WoW Forever hardcore character: uploads are not offered on hardcore realms yet, though
-- the game version and the region upload elsewhere. Worded as
-- STATUS_COLLECTION_REGION_UNSUPPORTED is.
L["STATUS_COLLECTION_FOREVER_HARDCORE"] = "Uploads: not available on WoW Forever hardcore realms yet"
-- A WoW Forever client where the game does not answer whether the realm is a hardcore one.
-- The lanes close through the same unresolved identity as STATUS_COLLECTION_REGION_UNKNOWN,
-- and this names the other cause: the addon will not guess between the normal and the
-- hardcore market. "Collection" is AH_TAB_STATE_OK's word; said as a chat sentence too, with a
-- stop added.
L["STATUS_COLLECTION_FOREVER_RULESET_UNREADABLE"] = "Collection is off because the game does not"
    .. " say whether this WoW Forever realm is hardcore"

-- What the sweep that just ended did (BBB:ScanOutcomeText): the panel's status line and a
-- /bbb status segment. These are statuses above a Sync now button, so unlike the chat
-- SCANMSG_CAPTURE_* pair they name no action. No trailing periods. "%s" is the shared
-- listing phrase (STATUS_LISTING_ONE/MANY), never a bare number.
L["OUTCOME_KEPT_BETTER"] = "scan not saved: your larger recent scan is kept"
L["OUTCOME_NO_SERVER_TIME"] = "scan finished but not saved: the game did not report the server time"
L["OUTCOME_IDENTITY"] = "scan not saved: your realm or faction could not be read"
-- WoW Forever only: whether the realm is normal or hardcore, which the scan was saved under,
-- was not confirmed when it was written (the game's answer changed), so nothing it read was
-- saved. The panel's line is unwrapped: at most 70 characters in English.
L["OUTCOME_RULESET"] = "scan finished but not saved: could not tell if the realm is hardcore"
L["OUTCOME_NO_ROWS"] = "scan stopped: no listings were read"
-- The sweep DID walk the listing and the export kept none of it (an unresolved item, a
-- bid-only auction, a per-unit buyout that rounds to nothing): a claim about the rows,
-- not the auction house. "none usable" rather than "none of them usable", since the
-- phrase before it is singular at one listing.
L["OUTCOME_NOTHING_USABLE"] = "scan stopped: %s read, none usable"
-- A sweep an error killed: this names what happened to the sweep and says nothing about
-- the auction house.
L["OUTCOME_SWEEP_FAILED"] = "scan failed: nothing was saved"
L["OUTCOME_COMPLETE"] = "scan complete: %s captured"
-- SCANMSG_CAPTURE_ITEMS_UNREAD's status: the listings read, then how many items
-- (ITEM_COUNT) are unpriced because the game never loaded their data.
L["OUTCOME_ITEMS_UNREAD"] = "scan read %s, priced all but %s the game did not load"
-- A visit that banked nothing of its own (a resumed crawl begins holding an earlier
-- visit's pages). "Nothing new captured" is the negation of the counted forms below and
-- shares their verb.
L["OUTCOME_NOTHING_NEW_RESUMABLE"] = "scan stopped early: nothing new captured; it carries on next visit"
L["OUTCOME_NOTHING_NEW"] = "scan stopped early: nothing new captured"
-- "It carries on next visit" is keyed on a cursor actually WRITTEN, never on the
-- finisher's request, so a translation must not promise a continuation in the plain
-- stopped form below.
L["OUTCOME_STOPPED_RESUMABLE"] = "scan stopped early: %s captured; it carries on next visit"
L["OUTCOME_STOPPED"] = "scan stopped early: %s captured"

-- ── The scanner's own chat lines (Scanner.lua) ──────────────────────────────
--
-- Each is a whole chat sentence, trailing period included. Chat is wider than the
-- auction panel, so the 71-character limit above does not apply here.

-- The two ends of a manual /bbb scan. Neither names the query mechanism ("throttled"
-- reads as a degraded run). The paged line carries the one thing the player has to do,
-- since closing the auction house cuts a crawl short.
L["SCANMSG_START_FULL"] = "Reading the whole auction house…"
L["SCANMSG_START_PAGED"] = "Reading the auction house page by page. Leave the window open."
-- ONE-BASED for the player: the cursor is 0-based internally and a checkpoint always
-- carries at least one banked page, so "resuming at page 0" reads as a bug.
L["SCANMSG_RESUME_PAGE"] = "Resuming scan at page %d…"

-- The refusals a manual scan can hit. Only the throttle line may advise waiting (the
-- client's gate clears on its own). SCANMSG_THROTTLE_BUSY prints once per refusal
-- episode, not once per attempt.
L["SCANMSG_NEEDS_AUCTION_HOUSE"] = "Open the auction house first. A scan reads the auctioneer's listing."
-- The Booty Bay, Gadgetzan and Everlook houses are one cross-faction market each,
-- separate from both faction houses, and the export can only be keyed to the player's
-- faction market — so the scan lane stands down there (Scanner.lua's
-- readAuctionHouseKind) and names where it does run.
L["SCANMSG_NEUTRAL_HOUSE"] = "Neutral auction houses are not scanned: use your faction's."
-- The same house where the WoW Forever scan lane keys it as a market of its own
-- (ReplicateScan.lua's NeutralHouseKeyed): its sweep is saved apart from the faction
-- market and prices none of this client's tooltips, so it must not read as the faction's.
L["SCANMSG_NEUTRAL_HOUSE_KEYED"] = "This is a neutral auction house. Its scan is saved"
    .. " separately from your faction's."
-- WoW Forever: the auctioneer is neither of the player's own faction nor one of the goblin
-- auctioneers the addon recognises (Scanner.lua's IsUnidentifiedAuctionHouse), so the house
-- could be the neutral goblin one and is not scanned. Said to a typed /bbb scan and on the
-- Scan tab under "Scans are not available here": what the addon cannot tell, then to use the
-- player's own faction's auction house ("your faction's" stands for it), in
-- UI_DOCK_SCAN_NEUTRAL_UPDATE's words for the faction. One chat line.
L["SCANMSG_UNIDENTIFIED_HOUSE"] = "Can't tell which auction house this is. Use your faction's."
L["SCANMSG_ALREADY_RUNNING"] = "A scan is already running. It will report when it finishes."
L["SCANMSG_THROTTLE_BUSY"] = "Can't query the auction house right now. Wait a few seconds."
L["SCANMSG_QUERY_REFUSED"] = "The game refused the auction-house query. Try /reload."

-- What a sweep that captured nothing has to say. The EMPTY line and the
-- NEVER-ANSWERED line are deliberately different sentences: a player at a busy
-- auction house told it is empty reasonably concludes the addon is broken, and only
-- one of the two states is worth retrying.
L["SCANMSG_EMPTY"] = "Scan finished: no listings (the auction house is empty or not ready)."
L["SCANMSG_NO_ANSWER"] = "The auction house never answered."
-- The modern house's whole-market request got no answer before the deadline, so the scan
-- was cancelled without reading anything. The wait is named because it is what the
-- player saw.
L["SCANMSG_ANSWER_TIMEOUT"] = "No listings arrived in two minutes, so the scan was cancelled."
-- The same on Retail and WoW Forever, whose scan waits five minutes for the answer.
L["SCANMSG_ANSWER_TIMEOUT_LONG"] = "No listings arrived in five minutes, so the scan was cancelled."
-- A Retail scan whose listings stopped being readable before the last was read, as when
-- the auction house is closed mid-scan: a Retail scan is kept only whole, so it priced
-- nothing. Chat prints it and the dock's Scan tab shows it under "Scan stopped". It names
-- no retry command: the next whole-market scan waits for the allowance.
L["SCANMSG_LIST_GONE"] = "The auction house stopped answering, so the scan priced nothing."
-- /bbb scan on Retail where the desktop app has this install's scan switched off (it is
-- signed out, or holding its one-time screen). A Retail scan is never collected or
-- shared, so this does not borrow STATUS_SCAN_SHARING_OFF's "not collected". A whole
-- sentence with its period.
L["SCANMSG_SCAN_OFF"] = "Scans are off on this install: open the BootyBayBroker desktop app"
    .. " and follow its prompts, then /reload."
-- The Forever lane's refusal of a /bbb scan inside the account's whole-market
-- allowance window (ReplicateScan.lua's allowanceWait): a request there is ignored by
-- the server rather than refused, so the lane does not send one and says when it can.
-- Both times take the same short minute form, so one sentence spells the unit one way.
L["SCANMSG_REPLICATE_WAIT"] = "One whole-market scan every 15 min: the next in %d min."
-- Neither of those, because the scan has NOT finished: the whole-market download came
-- back with nothing and the crawl is taking the listing from here. It is the same
-- promise SCANMSG_START_PAGED makes, said at the point the sweep changes lane, so a
-- player who was watching a download is told what is reading their auction house now.
L["SCANMSG_GETALL_FALLBACK"] = "The full download read nothing; reading the auction house page by page instead."

-- A capture that was read and then refused. The listing count is the shared
-- ListingPhrase above, so these carry the phrase rather than a number. The RULESET pair is
-- WoW Forever's refusal when the game's answer on whether the realm is hardcore changed
-- under the scan, in OUTCOME_RULESET's words after the colon (use that translation); the
-- BARE line is for a visit that read nothing.
L["SCANMSG_KEPT_BETTER"] = "Scan read %s; your larger recent scan is kept."
L["SCANMSG_NO_CLOCK"] = "Not saved: the game gave no server time (%s read)."
L["SCANMSG_UNRESOLVED_IDENTITY"] = "Not saved: realm or faction could not be read (%s read)."
L["SCANMSG_RULESET"] = "Not saved: could not tell if the realm is hardcore (%s read)."
L["SCANMSG_RULESET_BARE"] = "Not saved: could not tell if the realm is hardcore."
-- A WoW Forever scan that read the house but could keep no item with every one of its
-- listings, so it saved nothing; manual scans only.
L["SCANMSG_NO_WHOLE_ITEM"] = "No item was read in full; your last saved scan is kept."

-- How a sweep dies mid-flight (the list changed under it, early or while finishing) and
-- how a turn does; manual scans only.
L["SCANMSG_LIST_CHANGED"] = "The auction list changed, so nothing was saved."
L["SCANMSG_SCAN_FAILED"] = "Scan failed, so nothing was saved."

-- The step-aside: AH_TAB_SCAN_YIELD replaces AH_TAB_SCAN_LINE's wrapper while another
-- search holds the query slot, over the same segments. A translation must not name a
-- culprit: "another search is running" is the most the addon can know.
L["AH_TAB_SCAN_YIELD"] = "Another search is running: %s"
-- The empty-segment fallback for a step-aside, before any page has landed: nothing is
-- required of the player, and the crawl does get its turn back.
L["AH_TAB_SCAN_YIELD_WAIT"] = "the scan carries on by itself"

-- The other two wrappers, under the same rule: the segments never change, only the
-- sentence around them. THROTTLE is the client's own query gate, which a crawl waits in;
-- it echoes SCANMSG_THROTTLE_BUSY's opening and names no mechanism. It is shown only once
-- a refusal has lasted two seconds (AuctionTab's GATE_NOTICE_SECONDS), since the gate
-- shuts briefly after every query. CONTINUE says where the counts came from: a resumed
-- crawl begins holding an earlier visit's pages.
L["AH_TAB_SCAN_THROTTLE"] = "Can't query the auction house: %s"
L["AH_TAB_SCAN_CONTINUE"] = "Continuing an earlier scan: %s"
-- Two more empty-segment fallbacks. READING: the download has landed and is being
-- resolved row by row. RESTARTED: the listing began again, which zeroes the counts.
L["AH_TAB_SCAN_READING"] = "reading what the auction house sent"
L["AH_TAB_SCAN_RESTARTED"] = "starting the listing again"

-- ── The auction tab's own vocabulary (AuctionTab.lua) ───────────────────────
-- One surface renders each of these, so they are the panel's own keys.

-- The tab button's own hover line.
L["AH_TAB_TAB_TIP"] = "This addon's collection status and auction scan controls"

-- The two buttons' state lines: a third tooltip line, rendered only when there is one.
-- With a full stop, unlike the panel's cells: they are whole sentences under a sentence.
L["AH_TAB_SCAN_TIP_BUSY"] = "A scan is already running."
-- The first press while a crawl the player can pause runs: its caption, its hover body
-- and the reason line while the pause waits on the page already asked for.
L["AH_TAB_PAUSE"] = "Pause scan"
L["AH_TAB_PAUSE_TIP"] = "Stops the market scan for this visit so your own searches can run. Press Scan now to carry on."
L["AH_TAB_PAUSE_PENDING"] = "Pausing once the page in hand is read."
-- The auction-house bars' title and sentence while the market sweep holds the visit's
-- searches; the hint follows where the Pause scan press beside it can lift the hold.
L["AH_SWEEP_TITLE"] = "Market scan running"
L["AH_SWEEP_WAITS"] = "Your searches start when it finishes."
-- The same on Retail and WoW Forever (FirstOpen.lua): the searches go out once the house has
-- answered, long before the scan is read, so it names no end. "it" is the scan of the title.
L["AH_SWEEP_WAITS_FOR_IT"] = "Your searches wait for it."
L["AH_SWEEP_PAUSE_HINT"] = "Pause it to search now; it carries on next visit."
L["AH_TAB_SYNC_TIP_RUNNING"] = "A scan is running. Reloading now ends it."
-- The sync button's refusal, the one state that greys it: a reload is declined in
-- combat. Byte-identical to CMD_SYNC_COMBAT's words and a separate key: that one is a
-- chat line read after pressing, this one explains a button not yet pressed. Keep the two
-- describing the same refusal the same way.
L["AH_TAB_SYNC_TIP_COMBAT"] = "Not while you're in combat."

-- The progress band with nothing running. Two rungs here; the third is Core's shared
-- ScanStatusText, rendered as-is when the lane is shut.
L["AH_TAB_IDLE_AUTO"] = "No scan yet this visit. The automatic scan starts on its own."
L["AH_TAB_IDLE_PRESS"] = "Press Scan now to read this auction house."
-- The same press where no automatic scan will come: off by the install's default (the
-- desktop app's install) or by the player's /bbb autoscan off.
L["AH_TAB_IDLE_MANUAL"] = "The automatic scan is off. Press Scan now to read this auction house."

-- The dim line under the band, in the row the progress bar uses while a sweep runs. Two
-- states that never both hold share it: the save pointer when a sweep has just settled
-- (it names the press, not where the saved scan goes next), and what a scan does when
-- none has run.
L["AH_TAB_SYNC_HINT"] = "Press Sync now to write it to disk."
L["AH_TAB_SAVE_HINT"] = "Press Save now to write it to disk."
-- What the player's own finished scan does: its prices reach the item tooltips and the
-- bag line on the realm it read at once (the dock says it in the same words,
-- UI_DOCK_SCAN_REWARD_FOREVER). Forward-looking and static: it names no realm, no
-- deadline and no price, and never ties delivered prices to a scan (they need none).
L["AH_TAB_SCAN_REWARD"] = "When a scan finishes, your item tooltips and bags show this"
    .. " realm's prices right away."

-- ── The right column: what the addon holds for you ──────────────────────────
-- COUNTERS, never values: "%d stored" counts the rows this install holds, and the
-- player's own prices render nowhere on this panel. The cell's normal form wraps
-- BBB:AuctionCompletenessText's sentence (%s), whose every rung is a count.
L["AH_TAB_AUCTIONS_HELD"] = "Your auctions: %s"
-- The count-only fallback, for a client whose collectors file never defined the
-- ladder (feature-detected at the call site).
L["AH_TAB_AUCTIONS"] = "Your auctions: %d stored"
-- Markets, not snapshots: the table is keyed by realm, so the count is how many realms'
-- Black Markets this install has seen. "Black Market" is capitalized: it is the auction
-- house's name in Blizzard's own UI. A pair, singular at one, like every count here.
L["AH_TAB_BMAH_ONE"] = "Black Market: %d market"
L["AH_TAB_BMAH"] = "Black Market: %d markets"

-- Where to get the desktop app, shown only while nothing is shared yet: a fresh install's
-- verdict names the app, which a player who installed the addon alone does not have.
L["AH_TAB_APP_SOURCE"] = "The desktop app is at bootybaybroker.com"
-- The same line on a Mac (the client's IsMacClient), where the desktop app does not run:
-- which computer it runs on, no address, and no promise of a Mac version.
L["AH_TAB_APP_SOURCE_MAC"] = "The desktop app runs on Windows"
-- The desktop helper's own version, dimmed beside the diagnostic identity: it tells a
-- player whether the app is talking to this install at all. The version only, never an
-- age.
L["AH_TAB_APP_VERSION"] = "desktop app v%s"
-- The panel's Sync now (or Save now) press while a scan runs: still pressable, and the
-- reload it makes cuts the scan short, so the caption says so. A press caption, kept
-- short; the hover (AH_TAB_SYNC_TIP_RUNNING) says the same as a sentence.
L["AH_TAB_SYNC_RUNNING"] = "Reload (ends scan)"
-- ── The slash surface (Core.lua's OnSlashCommand) ───────────────────────────
--
-- Every read is at CALL time: every TOC loads Core.lua before this file, so a label
-- captured at Core's load would be nil. The `%` conversions are the caller's arguments in
-- the order the English uses them; a translation may reorder the words but not the
-- arguments.

-- The identity line: addon version, game version and realm. The middle field is the game
-- version's name ("TBC Anniversary", "MoP Classic", "WoW Forever"), so a pasted bug report
-- names the client. The realm reads "US/Atiesh-Alliance" on the Classic clients and
-- "Thunderstrike" on Retail and WoW Forever, as the report's other rows name it.
L["CMD_STATUS_IDENTITY"] = "v%s · %s · realm %s"
-- The action families the website switched off for this addon release, by their /bbb
-- tasks adapters names, so a pasted status names exactly what stopped.
L["CMD_STATUS_RELEASE_OFF"] = "switched off for this addon release: %s"
-- The compiled release differs from the manifest's ## Version: the game reports: a fact
-- appended to the identity line, never an instruction. The first %s is the version on
-- disk, the second the one the game read.
L["CMD_STATUS_FILES_NEWER"] = "Files on disk v%s; this session read v%s"
-- The one row a UI suite's skin earns: the addon took the suite's font, accent and ground
-- (UI/HostSkin.lua). Absent otherwise, so a standalone or Forever status says nothing of it.
L["CMD_STATUS_HOST_SKIN_MATCHING"] = "Matching EllesmereUI's look"
-- That middle field on a client the version map cannot place (an interface major with no
-- row): the slug stays classic-era there, so the reading rides with it and an unmapped
-- client does not read as a genuine Era one. "interface" is the client's own word for
-- this number. /bbb probe does not read this key: its output is compared across runs, so
-- it uses the untranslated form.
L["GAME_VERSION_UNMAPPED"] = "%s (interface %s)"
-- The one slug rendered as a NAME: "forever" alone reads as a corrupted field, and
-- Blizzard's product name is "WoW Forever". Localize it only where your market uses its
-- own product name; it is a title, not a sentence. /bbb probe does not read this key.
L["GAME_VERSION_FOREVER"] = "WoW Forever"
-- The other game versions by the names players use for them, read on the /bbb status
-- identity row in place of the wire slug (retail, classic-era, tbc, mists). They are
-- product names, so most markets keep them; localize one only where your market uses
-- its own name for that game. /bbb probe and the auction panel keep the slug.
L["GAME_VERSION_RETAIL"] = "Retail"
L["GAME_VERSION_CLASSIC_ERA"] = "Classic Era"
L["GAME_VERSION_TBC"] = "TBC Anniversary"
L["GAME_VERSION_WRATH"] = "Wrath Classic"
L["GAME_VERSION_CATA"] = "Cataclysm Classic"
L["GAME_VERSION_MISTS"] = "MoP Classic"
-- SAVED, not merely last: the same distinction, and the same words, the panel's own
-- AH_TAB_LAST_SCAN carries.
L["CMD_STATUS_LAST_SCAN"] = "last saved scan: %s"
-- The scan row on Retail where the desktop app has this install's scan switched off:
-- SCANMSG_SCAN_OFF as a row segment, so lower case and no period.
L["CMD_STATUS_SCAN_OFF"] = "scans are off on this install: open the BootyBayBroker desktop app"
    .. " and follow its prompts, then /reload"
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
-- The session tally behind that sentence: how the scanner READ each foreign query, not
-- who made it, so keep "read as". Dropped entirely when both counts are zero.
L["CMD_STATUS_YIELD_STATS"] = "other searches seen: %d read as a person, %d as an addon"
-- What the last auction-house visit did, in one line: how long the player stood there,
-- how much the crawl got through, and what became of the whole-market download. Assembled
-- from segments joined with " · " (Core.lua), so each must be a standalone phrase. On WoW
-- Forever and Retail a whole-market visit's line ends on when it read the house (an age,
-- "28 d ago") and never on how long.
L["CMD_STATUS_VISIT_SECONDS"] = "last visit: %d s"
-- A visit the client never reported as ended (a /reload at the auctioneer leaves one):
-- the line says the visit is open and reports the counts without a duration. Ends with a
-- colon because the segments after it are what it introduces.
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
-- The house answered with no listings: nothing was read, so never "complete".
L["CMD_STATUS_REPLICATE_EMPTY"] = "empty answer"
L["CMD_STATUS_REPLICATE_NOT_SENT"] = "not sent"
L["CMD_STATUS_REPLICATE_NOT_SAVED"] = "not saved"
L["CMD_STATUS_REPLICATE_ROWS_OF"] = "%s of %s listings"
-- A scan that read every listing: what it read (STATUS_LISTING_MANY), and the rows the
-- desktop app's upload carries where that is fewer.
L["CMD_STATUS_REPLICATE_READ"] = "%s read"
L["CMD_STATUS_REPLICATE_SHARED"] = "%s in the shared copy"

-- The in-game price window: realm, deadline and reason, and nothing else (no price, no
-- market value, no count of priced items).
--
-- The no-lane sentence names the game versions that ARE served, not this client's, so it
-- cannot read as a promise about the player's realm. Players on a served flavor whose
-- region is not served (a PTR or beta realm, CN, KR or TW) read it too, which is why it
-- says "supported ... realms", and ends "not this one" so the player reading it on such a
-- realm learns there is no price here. "Delivered on" is the desktop app's delivery,
-- which needs no scan on any of them.
L["CMD_STATUS_PRICES_NO_LANE"] = "in-game prices: delivered on supported Retail, TBC, MoP Classic, SoD and WoW Forever realms, not this one"
-- The same segment on a WoW Forever hardcore character, who is standing on a WoW
-- Forever realm the sentence above would list as served. Worded as
-- STATUS_COLLECTION_FOREVER_HARDCORE is.
L["CMD_STATUS_PRICES_FOREVER_HARDCORE"] = "in-game prices: not available on WoW Forever hardcore realms yet"
-- And on a WoW Forever client where the game does not answer whether the realm is a hardcore
-- one, which closes the price lane with the upload lanes rather than price one market with
-- the other's figures.
L["CMD_STATUS_PRICES_FOREVER_RULESET_UNREADABLE"] = "in-game prices: none until the game says"
    .. " whether this WoW Forever realm is hardcore"
-- Three forms of "no window is open", split by which action, if any, this client can be
-- sent to: a scan on an install running without the desktop app, whose own sweep is its
-- one source (first), the desktop app on every install it writes, which delivers with
-- or without a scan (second), and the bare fact where a lane is shut (third, whose
-- reason the report's verdict line gives).
--
-- The /reload clause belongs to the delivered form alone: prices arrive in AppData.lua,
-- which WoW reads only at addon load. A translation may reorder the clause but must not
-- drop it. The scan form needs none: a finished sweep prices the realm at once.
L["CMD_STATUS_PRICES_NONE"] = "in-game prices: none yet. Scan this auction"
    .. " house to get them right away"
L["CMD_STATUS_PRICES_NONE_DELIVERED"] = "in-game prices: none right now — the desktop"
    .. " app delivers them; /reload picks them up"
-- The delivered form where the desktop app offers live updates and this session has one
-- left: the live-slot timer loads a delivery on its own, so the /reload is the quick way,
-- not the only one.
L["CMD_STATUS_PRICES_NONE_DELIVERED_LIVE"] = "in-game prices: none right now; the desktop app"
    .. " delivers them, and they load on their own within minutes, or at once on /reload"
-- The delivered form for a realm the desktop app does not plan yet: its saved registry
-- row was last seen too long ago (a returning player), and this login's fresh stamp
-- reaches the app only at the next /reload or logout. Names no number of days.
L["CMD_STATUS_PRICES_NONE_AFTER_RELOAD"] = "in-game prices: none yet; the desktop app delivers this realm's prices within the hour after your next /reload or logout"
-- The delivered form for a TBC, MoP Classic or Season of Discovery realm the desktop app
-- has not planned yet: only the realm list this addon saves plans a Classic realm, and
-- this login's entry reaches the app at the next /reload or logout. Names no time.
L["CMD_STATUS_PRICES_NONE_AFTER_FLUSH"] = "in-game prices: none yet; the desktop app delivers"
    .. " this realm's prices after your next /reload or logout"
L["CMD_STATUS_PRICES_NONE_SHUT"] = "in-game prices: none right now"
-- The realm key and the time left. The region is on the identity line above. On
-- Classic the key carries the faction, because a window is per realm AND faction
-- there; Retail's auction house is not faction-split, so its key is the bare realm.
L["CMD_STATUS_PRICES_OPEN"] = "in-game prices: %s for another %s"
-- Forever prices have no artificial retraction deadline. These forms deliberately
-- state the open source without borrowing the finite-window countdown vocabulary.
-- CONTINUOUS is WoW Forever's delivered prices (from the desktop app), with no age.
L["CMD_STATUS_PRICES_CONTINUOUS"] = "in-game prices: %s, delivered"
L["CMD_STATUS_PRICES_SCAN_CONTINUOUS"] = "in-game prices: %s from your own scan"
-- The delivered form with how old its newest reading is: the realm key, then an age
-- ("10 m ago", "just now"; UI_AGE_AGO's word order). Never a time left: these prices do
-- not expire. The whole row stays within 150 characters with a display qualifier on it.
L["CMD_STATUS_PRICES_CONTINUOUS_AGED"] = "in-game prices: %s, delivered, newest %s"
-- The same two forms for BootyBayBroker Data's WoW Forever prices, where the desktop app
-- holds no current prices for the realm: the addon's name is the source, and nothing here may
-- say "delivered". The same substitutions in the same order (realm key, then the newest
-- reading's age). The player's own scan keeps its own row under it.
L["CMD_STATUS_PRICES_PACKAGED"] = "in-game prices: %s, from BootyBayBroker Data"
L["CMD_STATUS_PRICES_PACKAGED_AGED"] = "in-game prices: %s, from BootyBayBroker Data, newest %s"
-- The same report when nothing was delivered but the player's own auction-house sweep is
-- still pricing this realm. The same two substitutions in the same order (realm key, time
-- left). "from your own scan" is why this is its own key: the player needs to know the
-- figure is their own reading, not the market feed's. No next step: there is nothing to
-- do.
L["CMD_STATUS_PRICES_SCAN"] = "in-game prices: %s from your own scan for another %s"
-- The same report when neither a delivery nor the player's own sweep prices this realm but
-- a guild or group member's shared scan does (the tooltip names it "<name>'s scan"): the
-- realm key, the sender's character name, then the time left; PEER_OPEN where the time
-- left cannot be read. Never a figure, and never a claim that anything was delivered.
L["CMD_STATUS_PRICES_PEER"] = "in-game prices: %s from %s's scan for another %s"
L["CMD_STATUS_PRICES_PEER_OPEN"] = "in-game prices: %s from %s's scan"
-- The price row on a market no delivery reaches but the player's own sweep prices
-- (Constants.lua LocalSweepOnlyMarket: plain Classic Era, Hardcore Era), when no sweep is
-- pricing it now. It replaces CMD_STATUS_PRICES_NO_LANE there, which would say the
-- realm has no price at all. Names no data source and no website.
L["CMD_STATUS_PRICES_OWN_SCANS"] = "in-game prices: only from your own scans on this realm. Scan here to get them right away"
-- The same row on a WoW Forever client in a region with no WoW Forever delivery (KR,
-- TW): it names the regions that are served, so the player learns why this one is not.
L["CMD_STATUS_PRICES_OWN_SCANS_FOREVER_REGION"] = "in-game prices: from your own scans only — WoW Forever prices are delivered in the Americas and Europe"
-- The four "why am I seeing nothing?" qualifiers, appended one at a time to a /bbb status
-- row held to 150 characters, so keep them short. UNREADABLE stops at the cause; its
-- subject matches CMD_CLOSED_SCANNER_UNREADABLE's below.
--
-- EMPTY is the one that names an action: the window is open and the delivery is empty,
-- and a delivery written while the player is logged in is read only after a /reload. The
-- subject is the prices the row names ("in-game prices: ..."); a translation may reorder the
-- /reload but must not drop it.
--
-- REVOKED is a Classic provenance, appended only there: a window the desktop app
-- delivered while it was signed in, outliving a sign-out. It names no scan: the delivery
-- needed none. The other three apply everywhere.
L["CMD_STATUS_PRICES_EMPTY"] = " — none loaded until your next /reload"
-- EMPTY where a live update can still load the delivery (as NONE_DELIVERED_LIVE): "They" is
-- the prices.
L["CMD_STATUS_PRICES_EMPTY_LIVE"] = " — none loaded yet. They load within minutes, or at once"
    .. " on /reload"
L["CMD_STATUS_PRICES_UNREADABLE"] = " — this install's tooltip preference is unreadable"
L["CMD_STATUS_PRICES_HIDDEN"] = " — the tooltip price line is hidden — /bbb tooltip"
L["CMD_STATUS_PRICES_REVOKED"] = " — delivered while you were signed in"
-- The same two rungs for the BAG line: the qualifier names whichever display is dark (the
-- tooltip price line, the bag value line, or both) as ONE clause, in the words the two
-- toggles confirm with. Each state is a whole sentence so a translator can order it. An
-- unreadable preference never carries a command (/bbb tooltip and /bbb bags refuse on
-- it); a hidden line carries the one that turns it back on. The MIXED forms name the
-- unreadable one first and drop "this install's" to fit.
--
-- The row is held to 150 characters with all of these on it; a longer translation wraps
-- the player's chat, so keep them as short as the language allows.
L["CMD_STATUS_PRICES_BAGS_UNREADABLE"] = " — this install's bag preference is unreadable"
L["CMD_STATUS_PRICES_BAGS_HIDDEN"] = " — the bag value line is hidden — /bbb bags"
L["CMD_STATUS_PRICES_BOTH_UNREADABLE"] =
    " — this install's tooltip and bag preferences are unreadable"
L["CMD_STATUS_PRICES_BOTH_HIDDEN"] =
    " — the tooltip price and bag value lines are hidden — /bbb tooltip, /bbb bags"
L["CMD_STATUS_PRICES_UNREADABLE_BAGS_HIDDEN"] =
    " — tooltip preference unreadable, bag value line hidden — /bbb bags"
L["CMD_STATUS_PRICES_HIDDEN_BAGS_UNREADABLE"] =
    " — bag preference unreadable, tooltip price line hidden — /bbb tooltip"

-- Right after the characters count (STATUS_CHARACTERS_TRACKED / _UNKNOWN above): how long
-- ago the addon last read those characters' gold and bags from the game (the newest
-- reading of any of them). It names what it dates, so it is not taken for an auction scan
-- or a price beside "last saved scan". %s is an age ("2 h ago"), "never" or "unknown", so
-- "read" is past ("were read 2 h ago"). Kept short: it rides the collection row, which the
-- report holds to its measured width. Never a listing, a price or a market value.
L["CMD_STATUS_LAST_CAPTURE"] = "gold and bags read: %s"
-- Singular at one, the rule every count in this addon follows. Capitalized for the
-- reason AH_TAB_BMAH is: it is the auction house's name, not a description of it.
L["CMD_STATUS_BMAH_ONE"] = "Black Market: %d market"
L["CMD_STATUS_BMAH_MANY"] = "Black Market: %d markets"

-- ── The desktop app's settings, when the addon refused them ─────────────────
--
-- Its own /bbb status row, under the collection verdict: the reason the addon refused the
-- app's settings, in the player's terms, and never a figure from them. "version stamp" is
-- the settings' order number, which decides which of two writes is newer.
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
-- SavedVarsBudget.lua counts the account-wide SavedVariables file at every logout and,
-- past its safe line, drops re-creatable entries so the file still loads (Core.lua
-- renders these at the next login and in /bbb status). The reading is a percentage of the
-- size the game can safely load (the net counts distinct literals against its line), and
-- /bbb status shows it only when it is near that line or the last logout dropped something.
L["CMD_STATUS_SV_BUDGET"] = "saved data at logout: %d%% of the size the game can safely load"
-- Beside it, this character's own SavedVariables file: a chunk of its own with the same
-- line, counted when the status is asked for rather than at the last logout.
L["CMD_STATUS_SV_CHAR_FILE"] = "this character's file: %d%%"
L["CMD_STATUS_SV_EVICTED"] = "last logout dropped %s"
L["CMD_STATUS_SV_BREACH"] = "still over the safe line (%s of %s)"
L["CMD_STATUS_SV_FAULT"] = "the saved-data check failed at last logout"
-- Retention's own drop (ScanStore.lua's PruneExports): a whole sweep evicted to make room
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
-- The login print, once per logout record: one line, the first that applies (a failed
-- check, a file still too large after trimming, a trim), the detail left to /bbb status.
L["SV_BUDGET_LOGIN_EVICTED"] = "Saved data was trimmed at your last logout. See /bbb status."
L["SV_BUDGET_LOGIN_BREACH"] = "Saved data is still too large after trimming. See /bbb status."
L["SV_BUDGET_LOGIN_FAULT"] = "The saved-data check failed at your last logout. See /bbb status."
-- The one chat line an install running without the desktop app prints at its first login,
-- once per account: where opening the auction house scans it (_SCAN_OPENS), where the
-- scan waits for the "Scan now" press (_SCAN_PRESS, AH_TAB_SCAN / UI_DOCK_SCAN_NOW, the
-- press's own words; Retail, whose automatic scan is off unless the player turns it on),
-- and where no scan prices a tooltip (_WINDOW: a realm with no market, prices or the
-- tooltip line switched off), which promises no price. Names neither the website nor the
-- desktop app.
L["LOGIN_NOTE_SCAN_OPENS"] = "Open the auction house once to price your tooltips; /bbb opens the"
    .. " window."
-- _SCAN_OPENS on Retail and WoW Forever (FirstOpen.lua): the player waits at the auction house
-- until the scan is over, since leaving sooner can lose it.
L["LOGIN_NOTE_SCAN_WAIT"] = "Open the auction house and wait for the scan to price your tooltips; /bbb opens the window."
L["LOGIN_NOTE_SCAN_PRESS"] = "Press Scan now at the auction house to price your tooltips; /bbb"
    .. " opens the window."
L["LOGIN_NOTE_WINDOW"] = "Type /bbb to open the window."
-- The scan lane's own readings on the report: a neutral house the lane stands down at
-- (Scanner.lua's readAuctionHouseKind), and the rows a replicate visit could not read,
-- the first three by item id.
L["CMD_STATUS_NEUTRAL_HOUSE"] = "neutral auction house — not scanned"
L["CMD_STATUS_NEUTRAL_HOUSE_KEYED"] = "neutral auction house — scanned as its own market"
-- A WoW Forever house the scan lane cannot name, for the same reason as SCANMSG_UNIDENTIFIED_HOUSE.
L["CMD_STATUS_UNIDENTIFIED_HOUSE"] = "auction house not identified — not scanned"
L["CMD_STATUS_REPLICATE_UNRESOLVED"] = "%s unresolved"
L["CMD_STATUS_REPLICATE_UNRESOLVED_ITEMS"] = "%s unresolved (items %s)"
L["CMD_STATUS_REPLICATE_UNRESOLVED_MORE"] = "%s unresolved (items %s and %d more)"
-- The owned-auction asker's state during a visit (OwnedAuctions.lua's
-- OwnedAuctionsStatusText): an ask parked behind the auction house's own message
-- gate, one in flight, or a recent post or cancel the owned list has not shown yet.
L["CMD_STATUS_OWNED_ASKER_WAITING"] = "your auctions: waiting for the auction house"
L["CMD_STATUS_OWNED_ASKER_REFRESHING"] = "your auctions: refreshing"
L["CMD_STATUS_OWNED_ASKER_CHECKING"] = "your auctions: checking a recent change"

-- ── The command list, and why the player is looking at it ───────────────────
--
-- A mistyped or unusable subcommand gets one sentence explaining it rather than the whole
-- command list. These are explanations, never refusals of something about to happen.
--
-- The echoed token is stripped of `|` and capped at 20 characters. Keep the quoting of
-- `%s` visible so the player recognises what they typed, in SINGLE quotes: the locale
-- tests read these values as plain double-quoted literals.
L["CMD_UNKNOWN"] = "'%s' isn't a BootyBayBroker command."
-- /bbb scan, autoscan and pace on a Retail client in a region no scan runs in (or one
-- whose region cannot be read). It names no sharing: a Retail scan is never shared.
L["CMD_CLOSED_SCAN_REGION"] = "This addon does not scan the auction house in this region."
-- /bbb scan, autoscan and pace on a build whose Scanner.lua did not load: the addon lacks
-- the scanner on this game version, not the game.
L["CMD_CLOSED_NO_SCANNER"] = "This addon has no auction scanner for this game version."
-- Its twin for Locations.lua, answering only a build whose file did not load, so the
-- token is not denied as a command. Every game version ships the file, so the reply blames
-- no game version: it did not load, and a reinstall restores it.
L["CMD_CLOSED_NO_LOCATIONS"] = "Item locations didn't load. Reinstall the addon."
L["CMD_CLOSED_SCANNER_UNREADABLE"] = "This install's scanner preference is unreadable, so the scan commands are unavailable."
-- The tier names come off the scanner itself, never a second list — a sentence
-- naming tiers the setter would refuse is the drift the one-table rule exists to
-- prevent.
L["CMD_CLOSED_PACE_TIER"] = "There is no '%s' auction scan pace. The tiers are %s."
-- /bbb pace where the sweep is one whole-market replicate request that never reads a tier
-- (WoW Forever, Retail, MoP Classic's modern house): the tiers pace only the paged crawl.
L["CMD_CLOSED_PACE_ONE_REQUEST"] = "This auction house is read whole in one request, so there is no pace to set."
-- /bbb tooltip on a build whose in-game prices are switched off as a whole: no setting
-- of the player's turns them back on.
L["CMD_CLOSED_TOOLTIP_OFF"] = "Prices are switched off in the addon, so there is nothing to show or hide."
-- The tooltip twin of CMD_CLOSED_SCANNER_UNREADABLE above: the saved preference cannot be
-- read, so the command cannot act.
L["CMD_CLOSED_TOOLTIP_UNREADABLE"] = "This install's tooltip preference is unreadable, so the tooltip command is unavailable."
-- The bag line's twin of the two rungs above. Separate keys rather than one with a "%s"
-- for the surface: the player needs to know which preference could not be read, and the
-- build-level refusal names the LINE it does not draw.
L["CMD_CLOSED_BAGS_OFF"] = "No in-game price line is drawn, so there is no bag value to show or hide."
L["CMD_CLOSED_BAGS_UNREADABLE"] = "This install's bag preference is unreadable, so the bags command is unavailable."
-- The same rung for the other commands that read a profile section of their own: the
-- saved item locations, the logistics lists and the shopping lists. A real command is
-- never answered with CMD_UNKNOWN.
L["CMD_CLOSED_LOCATIONS_UNREADABLE"] = "This install's saved item locations are unreadable, so the locations command is unavailable."
L["CMD_CLOSED_LOGISTICS_UNREADABLE"] = "This install's saved warehouse, mail, vendor and destroy lists are unreadable, so the logistics commands are unavailable."
L["CMD_CLOSED_SHOP_UNREADABLE"] = "This install's saved shopping lists are unreadable, so the shop command is unavailable."
-- A command that only opens a section of the window (/bbb shop, /bbb mail, /bbb settings
-- and the rest), where the window cannot open.
L["CMD_CLOSED_WINDOW"] = "The BootyBayBroker window cannot open here, so this command has nothing to show."

-- The help block itself: one row per command. The typed list (CMD_HELP_TYPED) answers a
-- bare /bbb that opened no window, so the list to type sits against the chat input box;
-- /bbb help prints each command once, on its row. The hanging indent is layout, prepended
-- at the call site (Core.lua). A row is not a sentence: no full stop.
L["CMD_HELP_ROW"] = "%s — %s"
L["CMD_HELP_TYPED"] = "Commands: %s"
-- The block's first line, printed only for /bbb help: it heads the rows, whose
-- command names are typed after /bbb.
L["CMD_HELP_HEADER"] = "Type /bbb followed by one of these:"
-- The one line under a refused command's reason, in place of the list: where the
-- commands are, and that bare /bbb opens the window (no row says so). Printed only where
-- a window can open; CMD_HELP_REFUSED_HINT is the same line where none can. "help" is
-- typed in English on every client. /bbb help ends on CMD_HELP_WINDOW_SECTIONS instead.
L["CMD_HELP_WINDOW"] = "Type /bbb help for the commands, or /bbb alone to open the BootyBayBroker window."
L["CMD_HELP_REFUSED_HINT"] = "Type /bbb help for the commands."

-- The meanings themselves, one per row. A row prints only where its command works. The
-- `characters` row is composed from the lanes a client wires (CMD_HELP_CHARACTERS
-- above). The scan row promises no automatic scan, which an install of the desktop app
-- does not run unless the player turns it on. The autoscan row has one sentence per
-- install, each naming that install's default (the bare command reports the state, `on`
-- and `off` set it): off where the desktop app delivers prices with no scan, on without
-- the app, and on, naming no app, where an older desktop app still needs the scan; on
-- Retail it is off on every install, so _OFF names no app either. The pace row's "%s" is
-- the tier list read off the scanner. The status row says what the report answers in the
-- words of the Help tab's line in Settings (UI_SETTINGS_STATUS), with a lower-case first
-- letter: whether this realm's prices are in, and each thing switched off.
L["CMD_HELP_MEANING_STATUS"] = "whether this realm has prices yet, and anything switched off"
L["CMD_HELP_MEANING_SYNC"] = "write your collected data to disk now; the UI reloads"
L["CMD_HELP_MEANING_BMAH"] = "Black Market snapshots this account has stored"
L["CMD_HELP_MEANING_SCAN"] = "start a scan of this auction house now"
L["CMD_HELP_MEANING_AUTOSCAN"] = "say whether automatic auction scanning is on (off by default with the desktop app), or set it with autoscan on / autoscan off"
L["CMD_HELP_MEANING_AUTOSCAN_ALONE"] = "say whether automatic auction scanning is on (on by default without the desktop app), or set it with autoscan on / autoscan off"
L["CMD_HELP_MEANING_AUTOSCAN_ON"] = "say whether automatic auction scanning is on (on by default), or set it with autoscan on / autoscan off"
L["CMD_HELP_MEANING_AUTOSCAN_OFF"] = "say whether automatic auction scanning is on (off by default), or set it with autoscan on / autoscan off"
L["CMD_HELP_MEANING_PACE"] = "how quickly the auction scan finishes, against how smoothly the game runs while it does: %s"
-- The tooltip row also defines the tooltip's two figures, the only place in game that
-- does: min buyout (TOOLTIP_LABEL) is the cheapest listing when the auction house was
-- last read; market value (TOOLTIP_MARKET_LABEL) is a typical price, steadier than one
-- listing. Use the same two words those labels use, after the command. Names no data source.
L["CMD_HELP_MEANING_TOOLTIP_TERMS"] = "show or hide the prices on item tooltips with /bbb tooltip on or off. Min buyout is the cheapest listing when the auction house was last read. Market value is a typical price, steadier than one listing"
-- The same command's row in the short list (/bbb help), without the two definitions.
L["CMD_HELP_MEANING_TOOLTIP_SHORT"] = "show or hide the prices on item tooltips with /bbb tooltip on or off"
-- The row of /bbb settings, which opens the settings page, and with words behind it finds the
-- settings that say them. Give a word a player of your language would type for the button at
-- the minimap: the search reads the page in that language. "One" is a setting: avoid your
-- language's fixed phrase for "one by one".
L["CMD_HELP_MEANING_SETTINGS"] = "open the settings, or find one: /bbb settings minimap"
-- "your bags", never "your inventory": the figure covers the carried containers and
-- the bank is deliberately not in it, while the character roster's own cell says
-- "inventory" for the count that DOES include the bank. Two surfaces, two claims, and
-- the words have to keep them apart.
L["CMD_HELP_MEANING_BAGS"] = "show or hide the total value of your bags on the bag window; /bbb bags on or off sets it"
-- The one action the task list carries is the acknowledgement, so the row names it, and
-- names it a note's: an action task is done by doing it (CMD_TASKS_ACK_NOT_NOTE). The
-- row is offered on every flavor: plans are not a price feature.
L["CMD_HELP_MEANING_TASKS"] = "your task list; /bbb tasks ack <number> acknowledges a note"
-- The three rows for the surfaces that work that list. Each names the confirmation: the
-- addon searches, prices, orders and queues, and the player performs every buy, post and
-- cancel.
L["CMD_HELP_MEANING_SHOP"] = "work your shopping list at the auction house, one confirmed buy"
    .. " at a time; /bbb shop add <item> [quantity] [max price] adds a line"
L["CMD_HELP_MEANING_AUCTIONING"] = "your post queue, one confirmed post at a time"
L["CMD_HELP_MEANING_CANCELSCAN"] = "check your own listings against the market, then cancel the"
    .. " ones you choose"
-- /bbb help's row for /bbb market: the Market, opened with the words after it typed into
-- its search. Lower case like its sibling rows; keep `/bbb market` as typed.
L["CMD_HELP_MEANING_MARKET"] = "every item with a price at your auction house; /bbb market <name> searches it"
-- No count per press: one press makes one craft on most clients and the whole batch the
-- bags cover on WoW Forever (CRAFT_CASTS_PER_CONFIRM_BY_FLAVOR), so the row promises only
-- that nothing is crafted without the player's press. It names that press by its caption,
-- UI_CONFIRM_CRAFT_NEXT, exactly as the translation of that caption reads.
L["CMD_HELP_MEANING_CRAFT"] = "your craft queue (nothing is crafted until you press Craft next);"
    .. " /bbb craft reset lets you try again after the game refuses a craft"
-- The logistics section, naming its mail allowlist by the typed forms: a mail task's
-- "allow the name first" refusal leads here, and `forget` is the one way off the list: it
-- undoes the allow, so the name may no longer be mailed.
L["CMD_HELP_MEANING_LOGISTICS"] = "your warehouse, mail, vendor and destroy lists. /bbb logistics allow <name> lets this addon mail a character it has never seen, and /bbb logistics forget <name> undoes that. /bbb logistics unskip <item> stops skipping it"
L["CMD_HELP_MEANING_HELP"] = "this list, and what each command is for"
-- The window line /bbb help ends on, in place of CMD_HELP_WINDOW: it also names the
-- sidebar's own words as commands (/bbb mail, /bbb settings and the rest open that
-- section). Those words are typed in English on every client, which a translation
-- says. A refusal prints CMD_HELP_WINDOW under its reason instead.
-- On a standalone install (no desktop app ever wrote here) two rows change:
-- CMD_HELP_CHARACTERS_STANDALONE, since /bbb characters there keeps each character's gold
-- and bags and auctions need the app, and CMD_HELP_MEANING_TASKS_STANDALONE, since /bbb tasks
-- there says task lists need the app and points to the player's own lists by their nav words
-- (UI_NAV_SHOPPING, UI_NAV_AUCTIONING, UI_NAV_CRAFTING), as UI_NAV_HINT_TASKS_STANDALONE.
L["CMD_HELP_WINDOW_SECTIONS"] = "Type /bbb alone to open the BootyBayBroker window, or /bbb and a section's name (/bbb mail) to open that section."
L["CMD_HELP_CHARACTERS_STANDALONE"] = "gold stored for your characters; bags and auctions need the desktop app"
L["CMD_HELP_MEANING_TASKS_STANDALONE"] = "task lists need the desktop app; your own lists are in Shopping, Auctioning and Crafting"

-- ── The three commands that change something, and say so ────────────────────
--
-- /bbb sync. It refuses in combat; mid-scan it goes ahead, and the clause says the
-- unsaved rows of the sweep are lost.
L["CMD_SYNC_COMBAT"] = "Not while you're in combat."
L["CMD_SYNC_SAVING"] = "Saving your collected data now. The UI will reload."
L["CMD_SYNC_MID_SCAN"] = " The running scan stops unsaved."
L["CMD_SYNC_NO_RELOAD"] = "The game could not reload the UI. Type /reload to save."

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
-- Printed after CMD_BAGS_ON when the player's bag addon opens a window of its own and
-- keeps the game's bag window off the screen, so the line (which sits only in the game's
-- window) is never drawn; BBB:BagLineNoticeText answers it for other surfaces. A whole
-- sentence that names no addon.
L["CMD_BAGS_NO_WINDOW"] = "Your bag addon replaces the game's bag window, so the bag value line"
    .. " has nowhere to show."

-- /bbb tasks, the task list (WorkflowPlan.lua owns the phrasing, so every surface states a
-- plan's state the same way). Every no-content arm names what the player can do next, and
-- the two delivery sentences carry the /reload half: AppData.lua is read only at addon
-- load. "expired" does not say when. NONE names no site and asks the player to build
-- nothing there; the Tasks section renders it too.
L["CMD_TASKS_NONE_HERE"] = "No task list is on this computer. /reload after the desktop app"
    .. " delivers one."
L["CMD_TASKS_EXPIRED"] = "Your task list has expired. The desktop app fetches a fresh one; /reload picks it up."
L["CMD_TASKS_NO_CLOCK"] = "The game has not given a time yet, so the task list cannot be shown."
-- An EMPTY plan is a published fact (an explicit removal), not an absence, and
-- the two sentences must not collapse: "empty" means the website said so.
L["CMD_TASKS_EMPTY"] = "Your task list is empty: nothing is published for this account right now."
L["CMD_TASKS_HEADER"] = "Your task list: %d to do"
L["CMD_TASKS_ROW"] = "%d. %s"
-- The count of rows this build skipped (malformed rows and task kinds newer than this
-- addon version), so the loss is visible instead of a silently shorter list.
L["CMD_TASKS_UNDISPLAYABLE"] = "%d rows need a newer addon version to display"
L["CMD_TASKS_UNDISPLAYABLE_ONE"] = "%d row needs a newer addon version to display"
-- The visit's targeted-search budget, spent. Said once per visit, with both numbers. The
-- instruction is the point: no timer retries the search, so closing and reopening the
-- auction house is what continues.
L["CMD_TASKS_SEARCH_BUDGET_SPENT"] = "No auction house searches left this visit (%d of %d); reopen it"
    .. " to search again."
-- /bbb tasks ack <number>, the acknowledge action (WorkflowReceipts.lua). %d is the
-- display number /bbb tasks prints, echoed back. The two confirmations carry the /reload
-- half in SCANMSG_SYNC_HINT's spelling: an acknowledgement reaches the website only after
-- a save and the helper's next sync. Keep "recorded" in the consent arm (nothing is
-- stored), and do not soften "already acknowledged" into a success.
L["CMD_TASKS_ACK_USAGE"] = "Acknowledge which task? Type /bbb tasks ack <number>. The numbers are on /bbb tasks."
L["CMD_TASKS_ACK_NO_SUCH"] = "There is no task %d on your list. /bbb tasks shows the numbers."
-- An action task (buy, post, craft, mail...) is done by doing it, so the arm refuses it
-- before anything is stored; "Tasks" is the section's nav word (UI_NAV_TASKS).
L["CMD_TASKS_ACK_NOT_NOTE"] = "Task %d is something to do, not a note to acknowledge. The"
    .. " window's Tasks section shows where to do it."
-- The acknowledge refusal: "Results of tasks you run in game" is the desktop app's own
-- setting, under Settings > Characters and gold, and stays in English, in quotes, as the
-- app shows it (UI_TASKS_NOTE_SYNC_OFF). Each opens on the acknowledging the player just
-- asked for. OFF where the app's settings say the setting is off: turn it on, then /reload,
-- which reads the app's new settings. UNKNOWN where the app has not said, which is not a
-- switch the player turned, so it says only that the setting must be on.
L["CMD_TASKS_ACK_SYNC_OFF"] = "To acknowledge tasks, turn on \"Results of tasks you run in game\""
    .. " in the desktop app and /reload."
L["CMD_TASKS_ACK_SYNC_UNKNOWN"] = "To acknowledge tasks, \"Results of tasks you run in game\" must be"
    .. " on in the desktop app."
L["CMD_TASKS_ACK_ALREADY"] = "Task %d is already acknowledged. /reload or log out to sync."
L["CMD_TASKS_ACK_OK"] = "Task %d acknowledged. /reload or log out to sync."
L["CMD_TASKS_ACK_FAILED"] = "The acknowledgement could not be recorded"

-- The BLOCKED rows /bbb tasks does not show: an action task whose action block this
-- build refused when the plan was accepted, or a note carrying one. Not the runtime
-- refusal (those rows are shown), so this names no adapter and no client. Not a version
-- gap either (CMD_TASKS_UNDISPLAYABLE is that one), so it names no addon version.
L["CMD_TASKS_BLOCKED"] = "%d tasks are not shown because this addon could not verify"
    .. " their actions"
L["CMD_TASKS_BLOCKED_ONE"] = "%d task is not shown because this addon could not verify"
    .. " its action"

-- /bbb tasks adapters: every declared action family and its state. Three states, not
-- interchangeable: "not offered here" is a capability, "switched off" is a choice, and
-- "on" is neither. Do not merge the first two. "here" is the game version the header
-- names.
L["CMD_TASKS_ADAPTER_HEADER"] = "Task actions on this game version:"
L["CMD_TASKS_ADAPTER_STATE"] = "%s: %s"
L["CMD_TASKS_ADAPTER_ON"] = "on"
L["CMD_TASKS_ADAPTER_OFF"] = "switched off"
L["CMD_TASKS_ADAPTER_UNSUPPORTED"] = "not offered here"
-- No task action (buy, post, craft, mail and the rest) loaded this session, so none of them
-- can run.
L["CMD_TASKS_ADAPTERS_NONE"] = "No task action can run this session."

-- /bbb tasks receipts: both evidence queues, named in the player's terms rather than the
-- wire's. Each count stands beside its limit, the cap that decides whether the next row
-- can be captured, in the "(limit %d)" form of UI_LEDGER_FOOTER_KEPT_MANY. The receipt
-- count is rows waiting for the desktop app; the transaction count is every row kept,
-- collected or not. The unreadable arms are separate sentences: an unreadable queue is
-- not an empty one.
L["CMD_TASKS_QUEUES_HEADER"] = "Evidence waiting for the desktop app:"
-- A receipt records what happened to one of the player's tasks (shown, done, skipped,
-- refused), kept until the desktop app collects it. This line calls them task results, the
-- word the app's "Results of tasks you run in game" uses; the next line's "receipts" are
-- these.
L["CMD_TASKS_RECEIPT_QUEUE"] = "task results waiting for the desktop app: %d (limit %d)"
-- The ceiling, on its own line and only where it differs from the cap: it is the
-- bound a row the queue may not drop is admitted past the cap up to.
L["CMD_TASKS_RECEIPT_CEILING"] = "receipts this addon must not drop are kept past"
    .. " that, up to %d"
L["CMD_TASKS_RECEIPT_OVERFLOW"] = "%d task receipts were dropped because the queue"
    .. " was full"
L["CMD_TASKS_RECEIPT_OVERFLOW_ONE"] = "%d task receipt was dropped because the queue"
    .. " was full"
L["CMD_TASKS_RECEIPT_UNREADABLE"] = "task receipts: that queue cannot be read"
L["CMD_TASKS_LEDGER_QUEUE"] = "your transactions: %d kept (limit %d)"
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

-- /bbb tasks support: what this build tells the desktop app it can decode. The version
-- sets are printed raw for bug reports; the stale line must keep its /reload half, since
-- a declaration changed this session reaches the app only after a save. The two lines
-- under it speak of that record, the line above, as what this addon can read; UNWRITTEN
-- with the line's own verb, "what it reads".
L["CMD_TASKS_SUPPORT_LINE"] = "addon %s reads task lists %s, receipts %s,"
    .. " ledger %s, professions %s"
L["CMD_TASKS_SUPPORT_STALE"] = "The desktop app still has older details about what this addon"
    .. " can read. /reload or log out to update them."
L["CMD_TASKS_SUPPORT_UNWRITTEN"] = "This addon could not tell the desktop app what it reads."

-- /bbb tasks search — the visit's targeted-search budget and who holds the client's
-- one query slot. The spent sentence is CMD_TASKS_SEARCH_BUDGET_SPENT above, shared
-- with the surfaces that hit the ceiling mid-task so the two cannot drift.
L["CMD_TASKS_SEARCH_REMAINING"] = "auction house searches this visit: %d of %d used"
-- Where no visit budget binds (Retail and WoW Forever): the visit's count alone.
L["CMD_TASKS_SEARCH_COUNT"] = "auction house searches this visit: %d"
L["CMD_TASKS_SEARCH_SLOT"] = "auction house query slot: %s"
L["CMD_TASKS_SEARCH_SLOT_FREE"] = "free"
-- A slot that IS held by something this build cannot name. Its own word rather
-- than the free sentence above: reporting a held slot as free is the same
-- fabrication the read-out exists to avoid, in the other direction.
L["CMD_TASKS_SEARCH_SLOT_HELD"] = "held, unreadable"
-- The slot's own line where the addon cannot read whether it is free or who holds it. The
-- game runs one auction house search at a time, and whoever holds it decides whether a task
-- may search: "who is using" that one search is not known.
L["CMD_TASKS_SEARCH_SLOT_UNREADABLE"] = "who is using the auction house search: unknown"
L["CMD_TASKS_SEARCH_UNREADABLE"] = "The auction house search budget cannot be read."

-- The enum vocabularies the task wire carries, each declared once and read by id
-- everywhere else. EVERY ONE IS A PLAYER'S WORD, not the wire's token: `below_vendor` is
-- what the server sends and "worth less than the vendor pays" is what the player reads.

-- The three posting durations. Their hours are read from the client, so the label is the
-- band rather than a number.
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

-- /bbb autoscan: a confirmation of a CHANGE, so it says more than the status spelling the
-- panel uses (the scope, and the consent that may still stand in front of it). "nothing
-- is scanned" is shared with the panel's own qualifier; reword around it, but keep it.
L["CMD_AUTOSCAN_ON"] = "Automatic auction scanning on"
L["CMD_AUTOSCAN_OFF"] = "Automatic auction scanning off"
-- "this install only", not "this character's": the switch is account-wide within the
-- install. The no-consent clause names the one step that opens the scan lane (opening the
-- app and following its prompts, never a switch to enable).
L["CMD_AUTOSCAN_SCOPE"] = " (this install only)"
L["CMD_AUTOSCAN_NO_CONSENT"] = " — nothing is scanned until you open the"
    .. " BootyBayBroker desktop app and follow its prompts, then /reload"
-- The same clause for an AppData.lua carrying no policy at all (an addon manager's
-- clean copy, or the app's first sync still to land): the app may be signed in and
-- sharing already, so the one step is the wait STATUS_POLICY_UNWRITTEN names for
-- /bbb scan and /bbb status. Keeps the shared "nothing is scanned" token.
L["CMD_AUTOSCAN_POLICY_UNWRITTEN"] = " — nothing is scanned until you /reload after the desktop app's next sync"
-- Whose choice the state is, appended to it by /bbb status ("automatic auction scanning:
-- off") and by the bare /bbb autoscan, which reports and changes nothing: the install's
-- default (off where the desktop app delivers prices with no scan, on where it never has
-- written, and on, naming no app, where an older desktop app still needs the scan) or the
-- player's own `on` / `off`. The bare report ends on CMD_AUTOSCAN_HOW, which keeps both
-- slash commands as typed.
L["CMD_AUTOSCAN_DEFAULT_APP"] = ", the default with the desktop app"
L["CMD_AUTOSCAN_DEFAULT_ALONE"] = ", the default without the desktop app"
L["CMD_AUTOSCAN_DEFAULT"] = ", the default"
L["CMD_AUTOSCAN_SET_BY_YOU"] = ", as you set it"
L["CMD_AUTOSCAN_HOW"] = ". Type /bbb autoscan on or /bbb autoscan off to change it."

-- /bbb pace, one line per tier, so the names the player types stay findable in chat. The
-- rows share the help block's CMD_HELP_ROW.
L["CMD_PACE_HEADER"] = "Auction scan pace: %s"
L["CMD_PACE_ROW_BARE"] = "%s"
-- What the tier they JUST CHOSE does, never what a slower one would have done.
L["CMD_PACE_SET_MEANING"] = "Auction scan pace: %s — %s (this install only)"
L["CMD_PACE_SET"] = "Auction scan pace: %s (this install only)"
-- What each tier buys, one key per tier, read by Scanner.lua's paceMeaning. Two terms, in
-- the order a player weighs them: how much of each frame the scan may take, and how long
-- it then takes to finish.
L["CMD_PACE_MEANING_BACKGROUND"] = "least frame time, slowest to finish"
L["CMD_PACE_MEANING_BALANCED"] = "half of fast's frame time"
L["CMD_PACE_MEANING_FAST"] = "most frame time, quickest to finish"

-- The `characters` row is COMPOSED from the lanes this client wires, so a client that
-- wires neither inventory nor owned auctions is not promised them. Gold is unconditional.
-- The joiners are separate keys because a translation may need different list
-- punctuation, or none.
L["CMD_HELP_LANE_GOLD"] = "gold"
L["CMD_HELP_LANE_INVENTORY"] = "inventory"
L["CMD_HELP_LANE_AUCTIONS"] = "auctions"
L["CMD_HELP_LANE_NEXT"] = ", %s"
L["CMD_HELP_LANE_LAST"] = " and %s"
L["CMD_HELP_CHARACTERS"] = "%s stored for your characters"

-- ── /bbb characters (Collectors.lua) ────────────────────────────────────────
--
-- The count and the current character's gold are the shared BBB:CharacterSummaryText. The
-- detail line carries the capture AGE: two collectors keep a stale value rather than
-- trust a suspicious read, so how old it is matters.
L["CMD_CHAR_THIS_CHARACTER"] = "this character: inventory %s · auctions %s · updated %s"

-- Why the two payload lanes are not collected: consent first, capability as the
-- qualifier, the same order and words the no-record ladder uses.
L["CMD_CHAR_SYNC_OFF"] = "Character sync is off. Enable it in the BootyBayBroker desktop app, then /reload."
-- The character lane's twin of STATUS_POLICY_UNWRITTEN, which carries the whole
-- argument for both. Same sentence, with the trailing period this lane's rungs use.
L["CMD_CHAR_POLICY_UNWRITTEN"] = "The desktop app has not written its settings to this install yet (an addon manager may"
    .. " have replaced AppData.lua). /reload after the desktop app's next sync."
-- The capability qualifier, in two arms: the closed axis is this realm's REGION, and the
-- arms split on whether local gold capture is on (the positive claim only where it is).
-- It says why the bags and auctions cells are empty: only gold is tracked there. With
-- that switch off, not even gold is: nothing at all is kept for the character. The
-- leading space is deliberate: these ride a consent sentence. Where consent is granted
-- and only capability is shut, the caller trims it. "Track gold on this computer" is the
-- desktop app's own switch and stays in English, in quotes.
L["CMD_CHAR_LOCAL_ONLY_REGION"] = " In this region, only gold is tracked, and it stays on this computer."
L["CMD_CHAR_LOCAL_SHUT_REGION"] = " In this region, not even gold is tracked while \"Track gold on this computer\" is off in the desktop app."
L["CMD_CHAR_NO_PAYLOAD_COLLECTORS"] = "Only gold is collected on this game version."
L["CMD_CHAR_REGION_UNKNOWN"] = "Couldn't tell this realm's region, so no character data can be"
    .. " collected."
L["CMD_CHAR_REALM_UNKNOWN"] = "Couldn't tell which realm this is, so no character data can be"
    .. " collected."
-- The open lanes, named: a client that never loads Inventory.lua gets a form that does
-- not mention bag changes.
L["CMD_CHAR_EMPTY_FULL"] = "Nothing recorded for this character yet. Recording starts when your gold or bags change."
L["CMD_CHAR_EMPTY_GOLD"] = "Nothing recorded for this character yet. Recording starts when your gold changes."

-- The two stored-payload cells, promoted onto BBB (BBB:AuctionCompletenessText /
-- BBB:InventoryCountText) because three surfaces render them. The auction ladder is
-- the SAME rule the desktop applies to the same record (holdings::auction_completeness);
-- the two must not contradict each other about one snapshot. "%d of %d" is the exact
-- total the client answered for; "%d+" is the honest form when no total is usable.
L["CMD_CHAR_LISTINGS_OF"] = "%d of %d listings"
L["CMD_CHAR_LISTINGS_AT_LEAST"] = "%d+ listings"
L["CMD_CHAR_LISTINGS_ONE"] = "%d listing"
L["CMD_CHAR_LISTINGS_MANY"] = "%d listings"
-- After the auctions cell on /bbb characters and its roster: when the listings were read
-- (%s is the shared age ladder, "2h ago"), which the line's "updated" does not date.
L["CMD_CHAR_AUCTIONS_SEEN"] = ", seen at the auction house %s"
L["CMD_CHAR_ITEMS_ONE"] = "%d item"
L["CMD_CHAR_ITEMS_MANY"] = "%d items"
-- Appended when the capture covered the bank as well as the bags.
L["CMD_CHAR_ITEMS_BANK"] = " (+bank)"
-- The mailbox's item reading (Mail.lua), counted in the character's holdings. A count
-- cell beside the inventory cell, the reading's age after it (%s is the shared age
-- ladder, "2h ago"), the partial clause when the reading did not cover every mail, and
-- the line for a mailbox not read yet.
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
-- The age matters here: an emptied market does not overwrite a stocked snapshot until two
-- separated empty reads and an hour have passed, so a stale count is the designed steady
-- state. The command's header and refusals are whole chat sentences, trailing period
-- included. The sharing refusal is STATUS_SCAN_SHARING_OFF with a full stop added at the
-- call site.
L["CMD_BMAH_NO_VERSION"] = "The Black Market auction house does not exist on this game version."
L["CMD_BMAH_REGION_UNKNOWN"] = "Couldn't tell this realm's region, so no Black Market data can"
    .. " be collected."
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

-- The capture's own confirmation, once per market key per session: the listing count
-- (CMD_BMAH_LISTINGS_ONE/_MANY), then the market key.
L["CMD_BMAH_CAPTURED"] = "Black Market: %s recorded for %s."

-- The two capture-side warnings, once per session each: the only signal a player gets
-- that a whole lane has stopped filling. DECODE_FAILED: the client reports N listings and
-- every row fails its first check (what a changed client API looks like from here).
-- LOCALE_CAP: the item-name index refusing another locale; %s is the locale it will not
-- record and %d the cap, in that order.
L["CMD_BMAH_DECODE_FAILED"] = "The Black Market's %d listings could not be read, so nothing was stored."
-- The owner list's twin of the sentence above: the same failure and consequence on the
-- other capture path. A separate key because the noun differs (listings, auctions).
L["CMD_OWNED_DECODE_FAILED"] = "Your %d auctions could not be read, so nothing was stored."
L["CMD_OWNED_COUNT_UNREADABLE"] = "The owner-list count could not be read. Nothing was stored."
L["CMD_NAMES_LOCALE_CAP"] = "Item names for %s are not recorded: %d languages is the most."

-- Appended to the shared "not scannable" sentence, once per session, when a Classic realm
-- runs the MODERN auction house, where the panel stands down silently.
L["CMD_AH_MODERN_CUE"] = ". See /bbb status."

-- ── The addon's five player-facing fault lines ──────────────────────────────
--
-- Each names a failure the player did not cause and cannot diagnose. CMD_FAULT_REPORT is
-- the next action, appended to all five (and to Core.lua's startup step and the
-- /bbb tasks ack failure). CMD_FAULT_APPDATA's second slot and CMD_FAULT_PACKAGED's one
-- are a scrubbed Lua error: Bridge.lua drops the parser's `near '<token>'` tail, since
-- that token can be a price.
L["CMD_FAULT_REPORT"] = " — please report it at bootybaybroker.com."
-- A startup step that raised, in chat: the first of a load, by its name, with the error
-- itself left to /bbb status. %s is the step's name, which is not translated.
L["CMD_FAULT_STARTUP"] = "Startup step %s failed. See /bbb status."
-- What /bbb's fault boundary names when the fault has no text of its own.
L["CMD_FAULT_UNNAMED"] = "An unnamed fault"
-- The file the desktop app writes for the addon (AppData.lua). The brackets hold what a
-- report needs: the first %s names its part (PRICES, APP_INFO) and is not translated, and
-- the second is the error. These three lines print once a session and do not say so:
-- CMD_FAULT_REPORT follows, asking the player to report it.
L["CMD_FAULT_APPDATA"] = "The desktop app's data could not be read (%s: %s)"
-- BootyBayBroker Data's prices for this realm, which another addon of ours hands over.
L["CMD_FAULT_PACKAGED"] = "BootyBayBroker Data could not be read: %s"
-- Reading the player's own auctions raised an error.
L["CMD_FAULT_OWNER_READ"] = "Your auctions could not be read: %s"
-- The two listener lines say what broke and where to report it. Collectors.lua prints
-- each at most once per (event, method) key, but the line does not say so.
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
L["CMD_INVENTORY_CAPPED"] = "Inventory capped at %d unique items: the rest was not recorded."

-- ── /bbb probe (Probe.lua) ──────────────────────────────────────────────────
--
-- The read-only capability probe. Only the FRAME of its output is keyed: the header, the
-- identity line, the generation verdict, the row template and the closing instruction.
-- The cells (`QueryAuctionItems=function`, `arity=18`, `absent`) are never translated:
-- they are compared across runs and must mean the same in every locale. PROBE_HEADER is a
-- whole sentence; PROBE_ROW is a row, with no period and no indent (the caller adds it).
L["PROBE_HEADER"] = "Capability probe: it reads this client and changes nothing."
L["PROBE_IDENTITY"] = "v%s · %s · build %s · interface %s · project %s · key %s · faction %s"
L["PROBE_GENERATION"] = "auction generation: %s (IsUsingLegacyAuctionClient: %s)"
L["PROBE_ROW"] = "%s: %s"
-- Saved data is written only on /reload, logout or quit, so the line names what has to
-- happen for the record to exist on disk.
L["PROBE_RECORDED"] = "Copy the lines above into the probe result file; /reload or log out also writes them to"
    .. " SavedVariables."
L["PROBE_NOT_RECORDED"] = "Copy the lines above into the probe result file. This client could not store the record."

-- ── /bbb record (Recorder.lua) ──────────────────────────────────────────────
--
-- The in-client evidence recorder, split like the probe above: the frame of the output is
-- keyed, while the cells (`call=PostAuction`, `arity=6`, `ret=unobserved`) are never
-- translated. RECORD_ROW is a row, with no period and no indent (the caller adds it).
L["RECORD_ON"] = "Recording this client's calls. Perform the step, then /bbb record dump."
L["RECORD_ALREADY_ON"] = "Already recording. /bbb record dump prints what has been seen so far."
L["RECORD_OFF"] = "Recording stopped; /bbb record dump still prints what was seen."
L["RECORD_USAGE"] = "Usage: /bbb record on · /bbb record off · /bbb record dump"
L["RECORD_EMPTY"] = "Nothing recorded yet. /bbb record on, perform the step, then dump."
L["RECORD_HEADER"] = "Action recorder: %d rows, %d dropped, %s seconds"
L["RECORD_IDENTITY"] = "v%s · build %s · interface %s · project %s · key %s"
L["RECORD_ROW"] = "%d %s"
L["RECORD_REFUSAL"] = "Refused: %s · addon %s · action %s"
-- The line prints either way rather than only on a refusal: here the game blocked no
-- protected action during this recording, which a tester pasting the block needs to see.
-- It names the game as the one that refuses.
L["RECORD_NO_REFUSAL"] = "The game refused nothing in this recording."
-- A FULL refusal record keeps no new row, so a refusal inside the session had
-- nowhere to go; "nothing" would be a claim the channel cannot make there.
L["RECORD_REFUSAL_UNKNOWN"] = "Refused: unknown. The refusal record is full, so a refusal in this session could not be"
    .. " kept."
-- The mechanism is one client function; where it is absent the command fails visibly and
-- names the fallback the checklist prints.
L["RECORD_UNSUPPORTED"] = "Unsupported: this client publishes no secure post-hook, so nothing can be recorded."
L["RECORD_FALLBACK"] = "Run the checklist's hand-typed /dump macro for this step instead."
-- SavedVariables flush only on /reload, logout or quit, so the claim names what has
-- to happen for the record to exist on disk — the same sentence the probe makes.
L["RECORD_STORED"] = "Copy the lines above into the checklist step; /reload or log out also writes them to"
    .. " SavedVariables."
L["RECORD_NOT_STORED"] = "This client could not store the record, so the dump is the only copy."

-- ── The in-game shell (UI/) ─────────────────────────────────────────────────
--
-- Theme diagnostics: not errors, but a game capability the addon did without, so the
-- Settings section can say why the window looks a little different. Worded about the
-- game and the addon, never "this client" or "this build". The font line is said when the
-- game would not take the addon's font file: about the font, never its size.
L["UI_THEME_FALLBACK_FONT"] = "The game could not load the addon's font, so text uses Blizzard's fonts."

-- ── The widget catalog's shared vocabularies (UI/Widgets.lua) ───────────────
--
-- COLUMN HEADERS, declared once and read by id, so every section's Qty column carries one
-- word. Headers are labels: no trailing period and no indent.
L["UI_COL_ITEM"] = "Item"
L["UI_COL_QTY"] = "Qty"
L["UI_COL_NEED"] = "Need"
L["UI_COL_HAVE"] = "Have"
L["UI_COL_CAP"] = "Max price"
L["UI_COL_STATUS"] = "Status"
L["UI_COL_TIME_LEFT"] = "Time left"
L["UI_COL_REASON"] = "Reason"
L["UI_COL_RECIPE"] = "Recipe"
-- How many crafts the materials you carry cover: a count, not a verb (the Recipes list's
-- column).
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

-- The reasons a control is greyed, each a fact about the game or the addon, in the
-- player's words; none names "the client" or "the build". Lower-case fragments with a
-- full stop: the hover opens each on a capital, and a bar splices them after a colon.
-- The two stepper reasons say an end press has nothing further to step to.
L["UI_REASON_ADAPTER_OFF"] = "this action is switched off in the addon."
L["UI_REASON_ADAPTER_UNBUILT"] = "this version of WoW does not offer what that action needs."
L["UI_REASON_IN_COMBAT"] = "not while you are in combat."
L["UI_REASON_NOT_BUILT"] = "the game would not build this control."
L["UI_REASON_STEPPER_AT_MIN"] = "as low as it goes."
L["UI_REASON_STEPPER_AT_MAX"] = "as high as it goes."
L["UI_CONFIRM_NOT_READY"] = "ready in a moment."

-- FILTER LABELS and the search placeholder. The placeholder names the shift-click
-- convention because that is the one affordance a player cannot discover by looking
-- at the box: the client inserts a whole item hyperlink and the box reduces it to
-- the item's name.
L["UI_SEARCH_PLACEHOLDER"] = "Search, or shift-click an item link"
L["UI_SEARCH_PLACEHOLDER_SHORT"] = "Search"

-- The loading view's deadline. There is no indefinite spinner in this product: a
-- wait that outlives its deadline converts itself to an error and says so, rather
-- than turning forever over a read that is never going to answer.
L["UI_STATE_TIMED_OUT"] = "This took too long to answer, so the addon stopped waiting."
-- The timed-out view's own title and next step (UI.TimedOutTitle, UI.TimedOutNext). The
-- next step is a sentence, so it ends with a full stop.
L["UI_STATE_TIMED_OUT_TITLE"] = "No answer in time"
L["UI_STATE_TIMED_OUT_NEXT"] = "Close this and open it again to try once more."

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

-- ── The confirmation half (UI/Confirm.lua) ──────────────────────────────────
--
-- Every string a player reads while an action is being confirmed, grouped by what the
-- player is doing so a translator has the whole moment in front of them.

-- The action captions: assisted execution, guided buying, "Buy next"; never "auto-buy",
-- never a word that implies the addon acts on its own.
L["UI_CONFIRM_BUY_NEXT"] = "Buy next"
L["UI_CONFIRM_POST_NEXT"] = "Post"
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

-- The four shapes a confirmation button refuses to build in. A button that cannot
-- re-check itself can only act on stale numbers, so it does not exist — and the
-- surface says which piece was missing rather than showing an empty row. NO_PERFORM
-- happens only on a fault in the addon, so it says that instead.
L["UI_CONFIRM_NO_REVALIDATE"] = "this action has no way to re-check itself, so it is not offered."
L["UI_CONFIRM_NO_MECHANISM"] = "this action does not say how it would be confirmed, so it is not offered."
L["UI_CONFIRM_NO_PERFORM"] = "this action is not offered because of an addon bug."
L["UI_CONFIRM_NO_GUIDED"] = "this action has no instructions to give you, so it is not offered."

-- The "try the button" affordance: a family the game reserves to secure code ships
-- guided, and the player may ask the addon to try anyway, once; the warning says what a
-- failure looks like. `%s` is the caption of the press it brings back ("Enable Buy
-- next"); the plain words are for a press with none. Neither may read as the addon buying
-- or posting on its own.
L["UI_CONFIRM_TRY_BUTTON"] = "Use the addon's button"
L["UI_CONFIRM_TRY_ENABLE"] = "Enable %s"
L["UI_CONFIRM_TRY_WARNING"] = "The game may answer with a blocked-action message; nothing else happens if it does."
-- One armed action per task, across every copy of a list that is open.
L["UI_CONFIRM_TASK_HELD"] = "this task is already waiting for your press in"
    .. " another copy of this list."
-- The unknown latch. A client that never said what happened is not a client that
-- said nothing happened, and re-arming on that silence is how one purchase becomes
-- two.
L["UI_CONFIRM_UNKNOWN_LATCH"] = "The game never said whether that went through. Check your bags and mail before trying again."
L["UI_CONFIRM_DISARMED"] = "something changed just before your press."

-- The diff panel: the one surface that exists purely to say NO. Title, the two
-- answers it offers, and the thirteen reasons an action stops.
L["UI_DIFF_TITLE"] = "Something changed"
L["UI_DIFF_REVIEW"] = "Check the new numbers"
L["UI_DIFF_NEXT_LISTING"] = "Show the next listing"
L["UI_DIFF_SKIP"] = "Skip this task"
-- Between a changed field's old value and its new one on a diff row ("4g 1s 50c to 4g 4s
-- 50c"): one short word, the old value on its left. A lowercase connective, no stop.
L["UI_DIFF_WAS_TO_NOW"] = "to"
L["UI_DIFF_REASON_PRICE_CHANGED"] = "the price changed before this could be confirmed."
L["UI_DIFF_REASON_QTY_CHANGED"] = "the quantity changed before this could be confirmed."
L["UI_DIFF_REASON_LISTING_GONE"] = "that listing is no longer there."
L["UI_DIFF_REASON_IDENTITY_UNPROVABLE"] = "the game cannot say which listing that row is."
L["UI_DIFF_REASON_FUNDS_SHORT"] = "you no longer have the money for this."
L["UI_DIFF_REASON_CAP_EXCEEDED"] = "this would go over the max price you set."
L["UI_DIFF_REASON_REALM_CHANGED"] = "this task list was built for another realm."
L["UI_DIFF_REASON_ITEM_CHANGED"] = "that is not the item this task named."
L["UI_DIFF_REASON_PLAN_OUT_OF_DATE"] = "your task list is out of date; the next one from the"
    .. " desktop app can load on its own, or right away after a reload."
L["UI_DIFF_REASON_QUOTE_CHANGED"] = "the auction house quoted a different price."
L["UI_DIFF_REASON_REVALIDATION_RAISED"] = "the addon hit an error, so it did nothing."
L["UI_DIFF_REASON_BID_CHANGED"] = "a bid landed on that listing before this could be confirmed."
L["UI_DIFF_REASON_TIME_LEFT_CHANGED"] = "the time left on that listing changed before this could be confirmed."
-- A price the player typed in the auctioning editor that the money box cannot read:
-- the press stopped rather than post the figure it was armed over. No figure in it.
L["UI_DIFF_REASON_PRICE_UNREADABLE"] = "the price in the box could not be read, so nothing was posted."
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
-- The same stop's title (UI_DIFF_REASON_PRICE_UNREADABLE).
L["UI_DIFF_TITLE_PRICE_UNREADABLE"] = "Price not read"
-- The title of a sale to a vendor stopped because the item's auction price moved (the
-- merchant dock's list to sell): this stop has no sentence; its row names the price.
L["UI_DIFF_TITLE_AUCTION_PRICE"] = "Auction price changed"
-- A stop's title where the task's own time ran out under a task list that is still
-- current (UI_DIFF_TITLE_TASK_LIST is the list itself out of date); the Tasks list says
-- the same of the row.
L["UI_DIFF_TITLE_TASK_EXPIRED"] = "This task expired"
-- The sentence after that title (after a colon, so lowercase): the task's own time ran
-- out, and a reload does not bring it back; the next task list the desktop app fetches
-- replaces it (UI_DIFF_REASON_PLAN_OUT_OF_DATE is the list itself out of date).
L["UI_DIFF_REASON_TASK_EXPIRED"] = "this task's time ran out; a new task list replaces it."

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
L["DIFF_FIELD_SUBJECT"] = "Subject"
L["DIFF_FIELD_MESSAGE"] = "Message"
-- One unit's auction figure beside a sale to a vendor, never the price the sale pays.
L["DIFF_FIELD_AUCTION_UNIT"] = "Auction price, each"

-- Guided-manual: the shipped experience for every family whose call the game
-- reserves to secure code. The addon identifies, values, orders and tracks; the
-- player performs the click in Blizzard's own UI.
L["UI_GUIDED_VENDOR"] = "open the merchant and right-click this stack to sell it."
L["UI_GUIDED_DESTROY"] = "drag this item out of your bags and answer the game's warning."
L["UI_GUIDED_MAIL_SEND"] = "open the mailbox, attach this stack and send it yourself."
L["UI_GUIDED_GENERIC"] = "the game does not let addons do this; do it yourself and this list updates."
-- The auction families' own, per house: the tab named is the one each house's own
-- frame shows (legacy Browse / Bids / Auctions, modern Buy / Sell / Auctions).
L["UI_GUIDED_BUY_LEGACY"] = "buy it in the Browse tab, then check the count."
L["UI_GUIDED_BUY_MODERN"] = "buy it in the Buy tab, then check the count."
L["UI_GUIDED_POST_LEGACY"] = "post it in the Auctions tab and this list updates."
L["UI_GUIDED_POST_MODERN"] = "post it in the Sell tab and this list updates."
L["UI_GUIDED_CANCEL"] = "cancel it in the Auctions tab and this list updates."

-- A refusal the client attributed to US, by name, on a call this family makes.
-- `%s` is the caption of the press the game blocked ("Buy next"); the second line is
-- for a press with none. A refusal blamed on another addon never reaches these lines.
L["UI_REFUSED_TITLE"] = "The game refused that"
L["UI_REFUSED_BECAUSE"] = "the game blocked the addon's %s press."
L["UI_REFUSED_BECAUSE_PRESS"] = "the game blocked the addon's press."
L["UI_REFUSED_NEXT"] = "you can still do it yourself, and this list updates."
L["UI_REFUSED_NEXT_STEP"] = "You can still do it yourself, and this list updates."

-- Blizzard's own confirmation, standing in front of our pending action. We never
-- click it and never hide it; the only thing this addon does about it is wait, and
-- say that it is waiting.
L["UI_STATE_BLIZZARD_CONFIRM"] = "nothing goes ahead until you answer it."

-- ONE TITLE PER STATE on the action bar's state line, so an unknown purchase is never
-- titled "refused" (which invites buying it again by hand). Titles are headings: sentence
-- case, no trailing period. `review` takes the stop's own UI_DIFF_TITLE_* (else
-- UI_DIFF_TITLE) and `refused` UI_REFUSED_TITLE. `disarmed` promises nothing: it heads a
-- limit, a by-hand instruction and a stand-down alike. `combat` is every press greyed for
-- a fight.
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
L["UI_ACTION_COMBAT_BECAUSE"] = "this works again when the fight ends."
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

-- The closed reason set every action surface renders (Actions.lua), one sentence per
-- reason, declared once and read by id. Written to a player: "generation" is our word for
-- which auction house a realm runs, not theirs.
L["ACTION_REASON_OK"] = "ready"
L["ACTION_REASON_KILL_SWITCH_OFF"] = "this action is switched off"
-- The website's switch (BBB:ActionFamilyReleaseOffText): every surface it stands down
-- says this in place of its own switched-off line, so the player knows no setting of
-- theirs did it.
L["ACTION_REASON_RELEASE_OFF"] = "this is paused for now; do it in the game's own window meanwhile."
L["ACTION_REASON_API_ABSENT"] = "the game does not offer that action"
L["ACTION_REASON_GENERATION_MISMATCH"] = "this action does not work with this realm's auction house"
L["ACTION_REASON_FRAME_CLOSED"] = "open the window this action needs"
L["ACTION_REASON_PLAN_ABSENT"] = "no task list is loaded"
L["ACTION_REASON_PLAN_STALE"] = "your task list is out of date; the next one from the desktop app"
    .. " can load on its own, or right away after a reload"
-- An unverified client is a statement about EVIDENCE, never a refusal: the family still
-- runs, and nobody has yet confirmed it on this game version.
L["ACTION_REASON_UNVERIFIED_CLIENT"] = "this action has not been tested on this game version yet"
-- The two halves of one absence: the action has not loaded, or it registers lazily
-- (`not_registered`) and nobody has opened its surface yet, which is the next move:
-- opening the action's own section of the window sets it up.
L["ACTION_REASON_NOT_LOADED"] = "the addon has not loaded this action"
L["ACTION_REASON_NOT_REGISTERED"] = "open this action's section to set it up"
-- The guided-manual fallback, said out loud. A family the client refused once keeps
-- refusing, so the honest line names the split — the addon still finds, values and
-- orders the action, and the click is the player's.
L["ACTION_REASON_PLAYER_EXECUTES"] = "the game does not let addons do this; do it yourself and this list updates"

-- The other closed set (Actions.lua's ACTION_ARM_REFUSALS): why the click the player just
-- made did not happen. Each names the player's NEXT MOVE: press it again, leave the
-- fight, run /bbb verify, or do it in Blizzard's own window. `player_executes` belongs to
-- both sets and keeps its one key above.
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

-- The twelve sidebar rows and the four group headers above them, read by the nav builder
-- alone. Labels: no trailing period and no indent.
L["UI_NAV_DASHBOARD"] = "Dashboard"
L["UI_NAV_TASKS"] = "Tasks"
L["UI_NAV_SHOPPING"] = "Shopping"
L["UI_NAV_AUCTIONING"] = "Auctioning"
L["UI_NAV_CANCEL"] = "Cancel scan"
-- The Market browser's sidebar row and its section title: one word, the place every price
-- the addon holds for this realm can be browsed.
L["UI_NAV_MARKET"] = "Market"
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
-- What each section is for, one whole sentence on its nav row's hover, under the
-- row's word and above any badge's meaning, so a player learns the twelve sections
-- without opening each. Most also say where the section works. Name the
-- other sections by their nav words (UI_NAV_*) and the warehouse press by its caption
-- (WAREHOUSE_MOVE_ALL). UI_NAV_HINT_TASKS_STANDALONE replaces UI_NAV_HINT_TASKS on an
-- install the desktop app has never written to. The hover wraps, so length is free.
L["UI_NAV_HINT_DASHBOARD"] = "Your gold across characters, your daily net and your own auctions."
L["UI_NAV_HINT_TASKS"] = "Your task list from the desktop app, one confirmed step at a time."
L["UI_NAV_HINT_TASKS_STANDALONE"] = "Task lists come with the desktop app; your own lists are in Shopping, Auctioning and Crafting."
L["UI_NAV_HINT_SHOPPING"] = "Buy your shopping list at the auction house, one confirmed purchase at a time."
L["UI_NAV_HINT_AUCTIONING"] = "Post from your bags at the auction house,"
    .. " priced by your posting rules."
L["UI_NAV_HINT_CANCEL"] = "Checks your own auctions for undercuts while the auction house is open."
-- The Market row's hover: what the section is for. "From anywhere": it works away from
-- the auction house too, over the prices the addon already holds.
L["UI_NAV_HINT_MARKET"] = "Prices for every item at your auction house, to search, sort and compare from anywhere."
-- The Crafting row's, and under _LEARN the same row's on Retail and WoW Forever, whose page also lists
-- the recipes a character could learn.
L["UI_NAV_HINT_CRAFTING"] = "Your craft queue and the materials it needs."
L["UI_NAV_HINT_CRAFTING_LEARN"] = "Recipes to make or learn, and your queue."
L["UI_NAV_HINT_MAIL"] = "The mail you opened and sent, and items to send to your other characters at a mailbox."
L["UI_NAV_HINT_VENDOR"] = "What you sold to merchants, and what to sell or buy while one is open."
L["UI_NAV_HINT_WAREHOUSE"] = "Rules for what stays in your bags and what goes to the bank; Move all works at the bank."
L["UI_NAV_HINT_DESTROY"] = "Items to break down into materials, one at a time, by hand."
-- The same row's hover on Retail, then on WoW Forever, where the row is called Disenchant
-- (DESTROY_METHOD_DISENCHANT). "Greens" are uncommon items, as players say it.
L["UI_NAV_HINT_DESTROY_NEXT"] = "Items to break down into materials, one at a time."
L["UI_NAV_HINT_DISENCHANT"] = "What your greens bring, sold or disenchanted."
L["UI_NAV_HINT_LEDGER"] = "The sales, purchases and fees this character has recorded."
L["UI_NAV_HINT_SETTINGS"] = "What the addon shows in its window and in the game, scanning and sharing, and help."
-- The title bar's sidebar toggle, on its hover: what a press does now.
L["UI_SIDEBAR_COLLAPSE"] = "Collapse the sidebar"
L["UI_SIDEBAR_EXPAND"] = "Expand the sidebar"

-- ── The Settings section (UI/Window.lua) ────────────────────────────────────
--
-- Presentation preferences only. There is no price control here: in-game price display
-- is an entitlement, and its two display toggles are /bbb tooltip and /bbb bags.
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
L["UI_SETTINGS_COLOUR"] = "Color vision"
L["UI_SETTINGS_COLOUR_OFF"] = "Standard"
L["UI_SETTINGS_COLOUR_DEUTER"] = "Deuteranopia"
L["UI_SETTINGS_COLOUR_PROTAN"] = "Protanopia"
L["UI_SETTINGS_COLOUR_TRITAN"] = "Tritanopia"
-- Said out loud rather than implied: the palette switch is a preference, not the
-- thing that makes a state readable, because every state also carries a symbol.
L["UI_SETTINGS_ACCESS"] = "Status marks always show a symbol as well as a color."
-- The minimap row: its label in the label column, then its two switches' own words.
L["UI_SETTINGS_MINIMAP_LABEL"] = "Minimap"
L["UI_SETTINGS_MINIMAP"] = "Show the button"
-- The minimap row's second switch, after "Show the button": while ticked, dragging the
-- minimap button does not move it.
L["UI_SETTINGS_MINIMAP_LOCK"] = "Lock the button"
-- The label of the row that chooses where the auction-house lists stand, under the
-- heading "Auction house window" (PREF_GROUP_HOUSE): one short noun.
L["UI_SETTINGS_DOCK"] = "Place"
L["UI_SETTINGS_DOCK_AUTO"] = "Dock into the auction house"
L["UI_SETTINGS_DOCK_COMPANION"] = "Keep a separate window"
-- The press on the same row: it puts that separate window back beside the auction
-- house after the player dragged it somewhere else. Shown only while the lists have a
-- window of their own.
L["UI_SETTINGS_DOCK_PUT_BACK"] = "Put the separate window back"
-- The Settings help panel's title, over how to reach the window and what it
-- does; UI_SETTINGS_DIAG below heads only the lines about what this version of
-- WoW lacks, and shows only while one of them applies.
L["UI_SETTINGS_HELP"] = "Help"
L["UI_SETTINGS_DIAG"] = "What this version of WoW does without"
-- The help list's right-hand column: what each way in does, beside the command
-- itself (/bbb, /bbb help and the rest, typed the same in every language) or the
-- binding's own label. Short descriptions in a list, so no closing full stop.
L["UI_SETTINGS_SLASH"] = "Open or close this window"
L["UI_SETTINGS_SLASH_HELP"] = "List the commands"
-- The command rows after it, each shown only where its command answers: /bbb status,
-- the two display switches (/bbb tooltip, /bbb bags; no "price" word on this page,
-- which offers no price control) and the guild and group sharing (/bbb peers). The
-- bindings rows name both key bindings, each with its key or "not bound", and where
-- they are set. UI_SETTINGS_STATUS says what /bbb status answers, word for word as its
-- row in /bbb help does (CMD_HELP_MEANING_STATUS), capitalized here.
L["UI_SETTINGS_STATUS"] = "Whether this realm has prices yet, and anything switched off"
L["UI_SETTINGS_TOOLTIP"] = "Show or hide the BootyBayBroker line on item tooltips"
L["UI_SETTINGS_BAGS"] = "Show or hide the bag value line"
L["UI_SETTINGS_PEERS"] = "Share auction scans with your guild and group"
-- The automatic scan's command (/bbb autoscan on|off), offered where it answers: WHEN
-- the whole-house scan starts, `on` and `off` naming the two choices as typed. It never
-- says sharing: it does not stop what is uploaded.
L["UI_SETTINGS_AUTOSCAN"] = "Set on to scan the auction house when it opens, or off to scan only when you ask"
-- The same on Retail and WoW Forever (FirstOpen.lua), where the scan may wait for a pause: it
-- starts without the player asking, at a moment the line does not name.
L["UI_SETTINGS_AUTOSCAN_ITSELF"] = "Set on to scan the auction house by itself, or off to scan only when you ask"
-- The Vendor panel of Settings (titled with UI_NAV_VENDOR): the least profit, typed
-- as money, a carried item must promise before the panel beside a vendor names it
-- (VendorHistory.lua's setting). The note states the rule without the ratio, which
-- the vendor sentences state.
L["UI_SETTINGS_VENDOR_GAIN"] = "Minimum profit"
L["UI_SETTINGS_VENDOR_NOTE"] = "The panel beside a vendor names a carried item only when the auction house would pay at least this much more for it, after its cut."
-- A row of Settings' Auctioning group (Retail and WoW Forever): the items hidden from Post
-- from your bags with its Hide press (AUC_EDIT_HIDE), listed by name, and the press that
-- puts the one chosen back. _NONE is the list's own word while nothing is hidden. The label
-- stands in the label column: keep it as short as the English. _LEVEL names an entry by the
-- item's name (%s) and the item level (%d) it was hidden at, where the level is what tells
-- two entries of one item apart.
L["UI_SETTINGS_HIDDEN"] = "Hidden items"
L["UI_SETTINGS_HIDDEN_SHOW"] = "Show again"
L["UI_SETTINGS_HIDDEN_NONE"] = "None"
L["UI_SETTINGS_HIDDEN_LEVEL"] = "%s, item level %d"
-- The Bag highlight group of Settings, on the Auction house tab (Retail and WoW Forever):
-- the player's profiles for the marks on carried items (BAG_HIGHLIGHT_PROFILE_DEFAULT
-- above says what a profile is). _PROFILE labels the list of them, with the New and
-- Delete presses beside it; _NAME labels the box that renames the chosen one. _PRICE and
-- _GAIN label its two amounts, typed as money, in the label column, so keep all four as
-- short as the English; each _NOTE is that amount's hover. Use the words of
-- BAG_HIGHLIGHT_RULE, which is drawn under them.
L["UI_SETTINGS_HIGHLIGHT"] = "Bag highlight"
L["UI_SETTINGS_HIGHLIGHT_PROFILE"] = "Profile"
L["UI_SETTINGS_HIGHLIGHT_NEW"] = "New"
L["UI_SETTINGS_HIGHLIGHT_DELETE"] = "Delete"
L["UI_SETTINGS_HIGHLIGHT_NAME"] = "Name"
L["UI_SETTINGS_HIGHLIGHT_PRICE"] = "Minimum price"
L["UI_SETTINGS_HIGHLIGHT_PRICE_NOTE"] = "Items are marked only if the ones in your bags would sell for at least this much at auction, all together."
L["UI_SETTINGS_HIGHLIGHT_GAIN"] = "Minimum profit"
L["UI_SETTINGS_HIGHLIGHT_GAIN_NOTE"] = "Items are marked only if selling the ones in your bags at auction earns at least this much more than selling them to a vendor, after the auction house's cut."
-- Under the rule while the highlight's switch (PREF_BAGS_HIGHLIGHT) is off. "Bags" is
-- PREF_GROUP_BAGS and "In game" is UI_SETTINGS_TAB_GAME: use those translations.
L["UI_SETTINGS_HIGHLIGHT_OFF"] = "The highlight is off, so nothing is marked. Its switch is under Bags, on the In game tab."
-- The same line while the item tooltip's word shows (PREF_TOOLTIP_SELL): the rule is still
-- at work there. The quoted word is TOOLTIP_SELL_AUCTION, as translated.
L["UI_SETTINGS_HIGHLIGHT_OFF_WORD"] = "The highlight is off, so only the tooltip's \"Auction it\" follows this rule. The highlight's switch is under Bags, on the In game tab."
L["UI_SETTINGS_KEYBINDING_LABEL"] = "Key bindings"
-- The two key bindings by the names the game's Key Bindings menu shows for them
-- (BINDING_NAME_BBB_TOGGLE_WINDOW, BINDING_NAME_BBB_PRESS_AUCTION_BAR: use those
-- translations word for word), each followed by its key as the game names it ("CTRL-B")
-- or UI_SETTINGS_KEYBINDING_NONE. The window's comes first, the auction bar's second.
L["UI_SETTINGS_KEYBINDINGS"] = "Toggle the BootyBayBroker window: %s · Press the auction bar's button: %s"
-- In place of a key no one has bound; lowercase, it follows a colon.
L["UI_SETTINGS_KEYBINDING_NONE"] = "not bound"
-- A press under that row: it opens the game's own Key Bindings page at its AddOns part, where
-- the player chooses the keys. One or two words.
L["UI_SETTINGS_KEYBINDING_SET"] = "Set keys"
-- In place of that press where the client has no such page to open: where both are set, in
-- the game menu's own words.
L["UI_SETTINGS_KEYBINDING_WHERE"] = "Set them in the game menu: Key Bindings, then AddOns, then BootyBayBroker"
-- A CAPABILITY THIS VERSION OF WOW DOES WITHOUT, said out loud for the reason the
-- theme's two diagnostics are: a difference the player cannot see is a difference
-- they will report as a bug in this addon.
L["UI_SETTINGS_NO_ESC"] = "This version of WoW has no Escape list, so the Close button is the only"
    .. " way out."
-- Written for a client without the Minimap frame; it names what is left as well as what
-- is gone.
L["UI_SETTINGS_NO_MINIMAP"] = "This version of WoW has no minimap frame, so there is no minimap"
    .. " button. /bbb and a key binding still open the window."

-- ── The Settings page's tabs and its registry rows (UI/Window.lua, Preferences.lua) ──
--
-- The four tabs under the page's title, each one or two words.
L["UI_SETTINGS_TAB_GENERAL"] = "General"
L["UI_SETTINGS_TAB_GAME"] = "In game"
L["UI_SETTINGS_TAB_AUCTION"] = "Auction house"
L["UI_SETTINGS_TAB_HELP"] = "Help"
-- The press at the tab row's right end: it puts the settings of the tab on screen back
-- to what the addon ships with. The second line is its hover while there is nothing to
-- put back.
L["UI_SETTINGS_RESTORE"] = "Restore defaults"
-- What the same press says after it was pressed once: the next press restores the defaults.
-- No wider than the words above where the language allows it, since the tabs stand beside it.
L["UI_SETTINGS_RESTORE_AGAIN"] = "Press again"
L["UI_SETTINGS_RESTORE_NONE"] = "Everything on this page is already at its default."
-- The hover of a greyed switch that only means something while another switch is on. %s
-- is that other switch's own words ("Show prices on item tooltips"), which end the
-- line; keep the one conversion.
L["UI_SETTINGS_NEEDS"] = "Turn this on first: %s"
-- The last line of a switch's hover where a typed command sets the same thing. %s is the
-- command as typed ("/bbb tooltip").
L["UI_SETTINGS_ALSO"] = "The same switch as %s."
-- A line of a switch's hover where "Restore defaults" (UI_SETTINGS_RESTORE) never changes
-- the switch, because it is stored for the whole account.
L["UI_SETTINGS_ACCOUNT"] = "Restoring defaults leaves this switch as you set it."
-- The addon's page in the game's own options list (Esc, Options, AddOns): one sentence
-- saying where the settings are, and the press that opens them. Keep "/bbb settings" as
-- typed.
L["UI_SETTINGS_GAME_OPTIONS"] = "BootyBayBroker's settings are in its own window. Type /bbb settings, or right-click the minimap button."
L["UI_SETTINGS_GAME_OPTIONS_OPEN"] = "Open the settings"
-- A write the addon could not make (a setting this version of the game does not have).
L["PREF_REFUSED"] = "That setting could not be changed here."
-- The headings of the page's groups: each names the part of the game or of the addon
-- its rows are about.
L["PREF_GROUP_SOUND"] = "Sound"
L["PREF_GROUP_CHAT"] = "Chat"
L["PREF_GROUP_TOOLTIP"] = "Item tooltips"
L["PREF_GROUP_BAGS"] = "Bags"
L["PREF_GROUP_PROFESSIONS"] = "Profession window"
L["PREF_GROUP_PANELS"] = "Panels beside the game's windows"
L["PREF_GROUP_SCAN"] = "Scanning"
L["PREF_GROUP_SHARE"] = "Sharing"
L["PREF_GROUP_HOUSE"] = "Auction house window"
-- WoW Forever: the auction house's own Sell tab, where the game fills in a price for an
-- item put in its slot. "Sell" is the tab's name in your client.
L["PREF_GROUP_SELL"] = "Sell tab"
-- A ROW IS THREE STRINGS: `_LABEL`, one or two words in the label column; the key with
-- no suffix, the words beside the tick box, an instruction with no closing full stop;
-- and `_HINT`, whole sentences on the row's hover. Every switch only shows or hides
-- something: write "Show", never "Enable".
L["PREF_SOUND_LABEL"] = "Sounds"
L["PREF_SOUND"] = "Play sounds for presses, tabs and windows"
L["PREF_SOUND_HINT"] = "These are the game's own interface sounds, at the volume the game's sound settings give them."
-- The three chat switches. "automatic scan": the scan the addon starts by itself when
-- the auction house opens.
L["PREF_CHAT_SCAN_LABEL"] = "Scans"
L["PREF_CHAT_SCAN"] = "Say in chat when an automatic scan has finished"
L["PREF_CHAT_SCAN_HINT"] = "A scan you start yourself always reports in chat."
L["PREF_CHAT_PEERS_LABEL"] = "Shared scans"
L["PREF_CHAT_PEERS"] = "Say in chat when a scan is shared or arrives"
L["PREF_CHAT_VENDOR_LABEL"] = "Vendor"
L["PREF_CHAT_VENDOR"] = "Warn in chat when an item is worth more at auction"
L["PREF_CHAT_VENDOR_HINT"] = "Only while the panel beside the vendor is not on screen."
-- The item tooltip's rows. "min buyout" is the tooltip's "min buyout each" row and
-- "market value" its "market value each" row: use the words those rows use.
L["PREF_TOOLTIP_LABEL"] = "Prices"
L["PREF_TOOLTIP"] = "Show prices on item tooltips"
L["PREF_TOOLTIP_HINT"] = "Each figure says where it came from and how old it is."
-- The choice under Prices of when the price lines show (Retail and WoW Forever): always, or
-- only while one key is held. _LABEL stands in the tab's label column, which is as wide as
-- its widest label: keep it no longer than the tab's other labels. Name each key as the
-- client's own key bindings do, and keep the four choices on one line, as short as the
-- English.
L["PREF_TOOLTIP_KEY_LABEL"] = "Show"
L["PREF_TOOLTIP_KEY_ALWAYS"] = "Always"
L["PREF_TOOLTIP_KEY_SHIFT"] = "With Shift"
L["PREF_TOOLTIP_KEY_CTRL"] = "With Ctrl"
L["PREF_TOOLTIP_KEY_ALT"] = "With Alt"
-- The tick on the same line once a key is chosen: the min buyout stays on item tooltips while that key
-- is up, and the rest waits for it. _LABEL stands in the label column where the tick has a row of its
-- own: keep it no longer than the tab's other labels, or the choices move as a key is chosen.
L["PREF_TOOLTIP_KEEP_LABEL"] = "Key not held"
L["PREF_TOOLTIP_KEEP"] = "Keep the min buyout"
L["PREF_TOOLTIP_KEEP_HINT"] = "The min buyout and its age show without the key."
-- The min buyout row's switch (Retail and WoW Forever). The market value switch's text
-- (PREF_TOOLTIP_MARKET_SHOW) is drawn on the same row after it: keep both as short as the
-- English.
L["PREF_TOOLTIP_BUYOUT_LABEL"] = "Min buyout"
L["PREF_TOOLTIP_BUYOUT"] = "Show the min buyout"
L["PREF_TOOLTIP_STACK_LABEL"] = "Stack"
L["PREF_TOOLTIP_STACK"] = "Add the total for the whole stack"
L["PREF_TOOLTIP_MARKET_LABEL"] = "Market value"
L["PREF_TOOLTIP_MARKET"] = "Show the market value under the min buyout"
L["PREF_TOOLTIP_MARKET_SHOW"] = "Show the market value"
L["PREF_TOOLTIP_MARKET_HINT"] = "An item with no buyout to show still shows its market value."
-- WoW Forever: the switch for the tooltip's list of variants (TOOLTIP_VARIANT_*). Its text
-- is drawn on the Stack row after Stack's own text, so keep it as short as the English;
-- _HINT is its hover. "of the Bear" is an example variant: write it as your client names
-- that suffix, in your language's quotation marks.
L["PREF_TOOLTIP_VARIANTS_LABEL"] = "Variants"
L["PREF_TOOLTIP_VARIANTS"] = "List each variant's price"
L["PREF_TOOLTIP_VARIANTS_HINT"] = "Weapons and armor such as \"of the Bear\", each variant with its own price."
-- The tooltip's two delivered rows under the prices, a switch each: how many of the item
-- sell per day (an estimate with its range) and how far its price moved over one span the
-- player picks. _SOLD_RANGE's text is drawn on the sold per day row after that switch's own
-- text: the estimate's low and high ends beside it ("120 (80-200)"), off until asked for.
-- Keep both as short as the English. _SOLD_TIER_LABEL names the row under it, three switches
-- on one line (_SOLD_HIGH, _SOLD_MEDIUM, _SOLD_LOW): which estimates are drawn, by how sure
-- each is. One word each. The price change switch (PREF_TOOLTIP_PRICE_CHANGE) is a row of its
-- own, with Change over right under it; the three spans are that choice's members: keep them
-- as short as the English.
-- _CHANGE_LABEL reads on into the span picked ("Change over 3 days"); keep it no longer
-- than the page's other labels, since the widest one sets the column for the whole tab.
L["PREF_TOOLTIP_SOLD_LABEL"] = "Sold per day"
L["PREF_TOOLTIP_SOLD"] = "Show est. sold per day"
L["PREF_TOOLTIP_SOLD_HINT"] = "An estimate that comes with the prices the desktop app delivers."
L["PREF_TOOLTIP_PRICE_CHANGE_LABEL"] = "Price change"
L["PREF_TOOLTIP_PRICE_CHANGE"] = "Show the price change"
L["PREF_TOOLTIP_PRICE_CHANGE_HINT"] = "Comes with the prices the desktop app delivers."
-- The switch beside it for TOOLTIP_WHO_HOLDS' line: _WHO its words beside the box, _LABEL shows only
-- where it has a line of its own, _HINT is its hover, %s in it TOOLTIP_DETAIL_KEY. "This side" is the
-- player's region, ruleset and faction, whose characters can mail each other.
L["PREF_TOOLTIP_WHO_LABEL"] = "Who has it"
L["PREF_TOOLTIP_WHO"] = "Show who else has it"
L["PREF_TOOLTIP_WHO_HINT"] = "Your bank and your other characters on this side, as they last logged out. Hold %s to see where each one keeps it."
L["PREF_TOOLTIP_SOLD_TIER_LABEL"] = "Confidence"
L["PREF_TOOLTIP_SOLD_HIGH"] = "High"
L["PREF_TOOLTIP_SOLD_MEDIUM"] = "Medium"
L["PREF_TOOLTIP_SOLD_LOW"] = "Low"
L["PREF_TOOLTIP_SOLD_TIER_HINT"] = "How sure the estimate is."
L["PREF_TOOLTIP_SOLD_RANGE_LABEL"] = "Range"
L["PREF_TOOLTIP_SOLD_RANGE"] = "Show the range"
L["PREF_TOOLTIP_SOLD_RANGE_HINT"] = "The low and high ends of the estimate."
L["PREF_TOOLTIP_CHANGE_LABEL"] = "Change over"
L["PREF_TOOLTIP_CHANGE_1D"] = "24 hours"
L["PREF_TOOLTIP_CHANGE_3D"] = "3 days"
L["PREF_TOOLTIP_CHANGE_7D"] = "7 days"
-- The switch for the tooltip's auction count and its line over a stack in the bags
-- (TOOLTIP_AUCTIONS, TOOLTIP_SELL_*; Retail and WoW Forever). Its text is drawn on the
-- Prices line after PREF_TOOLTIP: keep it as short as the English. _LABEL shows only where
-- that line has no room for it, but is measured always: keep it no longer than the page's
-- other labels, since the widest one sets the column for the whole tab, and not the same
-- words as the text. _HINT is its hover, %s in it TOOLTIP_DETAIL_KEY: it quotes the two words as
-- TOOLTIP_SELL_AUCTION and TOOLTIP_SELL_VENDOR are translated, "Bag highlight" is
-- UI_SETTINGS_HIGHLIGHT and "Auction house" is UI_SETTINGS_TAB_AUCTION.
L["PREF_TOOLTIP_SELL_LABEL"] = "Where to sell"
L["PREF_TOOLTIP_SELL"] = "Show where to sell"
L["PREF_TOOLTIP_SELL_HINT"] = "Tooltips of items in your bags say \"Auction it\" or \"Vendor it\", and how many auctions are listed. \"Auction it\" uses your Bag highlight rule from the Auction house tab. Hold %s for the sums, the cost to make and what you paid."
L["PREF_BAGS_LABEL"] = "Value"
L["PREF_BAGS"] = "Show the bag value line"
L["PREF_BAGS_HINT"] = "One line on the bag window: what the items in your bags would sell for."
-- The switch for the marks on carried items (the tickbox beside the bag value sets the
-- same thing). "Marks" are the highlight drawn on an item's button in the bag window.
-- "Bag highlight" is UI_SETTINGS_HIGHLIGHT and "Auction house" is UI_SETTINGS_TAB_AUCTION:
-- use those translations.
L["PREF_BAGS_HIGHLIGHT_LABEL"] = "Highlight"
L["PREF_BAGS_HIGHLIGHT"] = "Mark items worth selling on the auction house"
L["PREF_BAGS_HIGHLIGHT_HINT"] = "The same switch as the tickbox beside the bag value. Choose what is marked under Bag highlight, on the Auction house tab."
-- Added to that hover where another addon draws the bags and shows none of the marks there
-- ("your bag addon" is whatever addon replaces the game's bag window).
L["BAG_HIGHLIGHT_NOT_REACHED"] = "Your bag addon shows no marks."
-- The game's profession window: the figure beside each recipe in its list, and the block
-- of figures under the recipe that is selected.
L["PREF_CRAFT_ROWS_LABEL"] = "Recipe list"
L["PREF_CRAFT_ROWS"] = "Show the profit beside each recipe"
L["PREF_CRAFT_DETAIL_LABEL"] = "Selected recipe"
L["PREF_CRAFT_DETAIL"] = "Show the cost and profit table"
-- The addon's panels that stand beside a vendor's window and the bank.
L["PREF_PANEL_VENDOR_LABEL"] = "Vendor"
L["PREF_PANEL_VENDOR"] = "Show the panel beside a vendor"
-- Retail and WoW Forever: the switch under the vendor's panel that chooses which of its two
-- tabs it opens on; "Worth more" is that tab's own word (VENDOR_DOCK_TAB_WORTH).
L["PREF_PANEL_VENDOR_LIST_LABEL"] = "Vendor list"
L["PREF_PANEL_VENDOR_OPEN_WORTH"] = "Open on Worth more"
L["PREF_PANEL_BANK_LABEL"] = "Bank"
L["PREF_PANEL_BANK"] = "Show the panel beside the bank"
-- "Scan now" is the press on the addon's auction-house panel (UI_DOCK_SCAN_NOW): use its
-- translation.
L["PREF_AUTOSCAN_LABEL"] = "Automatic scan"
L["PREF_AUTOSCAN"] = "Scan when the auction house opens"
-- The same check box on Retail and WoW Forever (FirstOpen.lua), where the scan may wait for a
-- pause: it starts without the player asking. No longer than the line above.
L["PREF_AUTOSCAN_ITSELF"] = "Scan the auction house by itself"
L["PREF_AUTOSCAN_HINT"] = "When this is off, the auction house is scanned only"
    .. " when you press Scan now."
-- How fast a paged scan reads the auction house: three choices on one segmented control,
-- one word each.
L["PREF_PACE_LABEL"] = "Scan pace"
L["PREF_PACE_BACKGROUND"] = "Background"
L["PREF_PACE_BALANCED"] = "Balanced"
L["PREF_PACE_FAST"] = "Fast"
L["PREF_PEERS_LABEL"] = "Guild and group"
L["PREF_PEERS"] = "Share auction scans with your guild and group"
L["PREF_PEERS_HINT"] = "Sends your newest scan to guildmates and party or raid members who ask for it, and you can use the scans they share. When this is off, scans are neither sent nor received."
-- WoW Forever (AHSellSlot.lua): the price the game fills in when a weapon or armor piece
-- goes in the auction house's own Sell slot. "min buyout" and "variant" are the tooltip's
-- words (TOOLTIP_LABEL, TOOLTIP_VARIANT_UNPRICED_LABEL): use the words your file uses
-- there. "Sell slot" is the slot on the Sell tab (PREF_GROUP_SELL). The hint names the switch's
-- second effect, the Sell tab's warning (SELL_SLOT_UNDER_VENDOR), which it also turns off.
L["PREF_SELL_SLOT_LABEL"] = "Sell price"
L["PREF_SELL_SLOT"] = "Price gear at its variant's min buyout"
L["PREF_SELL_SLOT_HINT"] = "In the auction house's own Sell tab. Also warns when any item's price nets less than a vendor pays. A price you type or pick is kept."
L["PREF_MONEY_COPPER_LABEL"] = "Price entry"
L["PREF_MONEY_COPPER"] = "One box, in copper"
-- The one line under that price box, in the brand's form the tooltip leads with. _OWN: the
-- box holds the min buyout of the variant in the slot; %s is how old that figure is, in
-- the one age form (UI_AGE_AGO, "just now"). _OTHER: no price of that variant is held, and
-- the price the game chose is another variant's listing. One line in a narrow band: keep
-- each as short as the English.
L["SELL_SLOT_OWN"] = "BootyBayBroker · this variant's min buyout · %s"
-- _OWN_WARNED: the same line after the vendor warning (SELL_SLOT_UNDER_VENDOR's clause),
-- the age (%s, as in _OWN) first and the brand left to the hover, so a narrow band cuts
-- the end of the words rather than the age.
L["SELL_SLOT_OWN_WARNED"] = "%s · this variant's min buyout"
L["SELL_SLOT_OTHER"] = "BootyBayBroker · that price is another variant's"
-- The same line, for any item in that Sell tab, while the price in the box would bring
-- less after the auction house's cut than a vendor pays for one; it stands in place of
-- _OTHER, and ahead of _OWN AUC_SOURCE_VENDOR_MORE or its _CUT form stands instead. The
-- first %s is what that price brings after the cut, the second what a vendor pays, both
-- money figures ("9s 50c"). "the cut" is the auction house's share of a sale. One line in
-- a narrow band: keep it as short as the English.
L["SELL_SLOT_UNDER_VENDOR"] = "Nets %s after the cut · a vendor pays %s"
-- Retail and WoW Forever (BaitListing.lua, AHSellBait.lua): a bait listing is a few cheap
-- units far under the next price, which holds many times as many. The setting, its hint
-- (Post is UI_CONFIRM_POST_NEXT's caption in this language, "Sell tab" PREF_GROUP_SELL),
-- and the caption of the percent choice beside it ("How far under" the next price).
L["PREF_SELL_BAIT_LABEL"] = "Bait listings"
L["PREF_SELL_BAIT"] = "Skip a few units far under the next price"
L["PREF_SELL_BAIT_HINT"] = "Where the next price holds ten times as many, the Sell tab and Post both price by it. A price you type or pick is kept."
L["PREF_SELL_BAIT_PERCENT_LABEL"] = "How far under"
-- The one line under the Sell tab's Create Auction button. _SKIPPED: the price box holds
-- the next price; the first %s is how many units were passed, the second how many percent
-- under the next price the cheapest of them is. _WARN: the price the player typed or
-- picked sits at or under those units' price. One line: keep each as short as the English.
L["SELL_BAIT_SKIPPED"] = "BootyBayBroker · skipped %s listed %s%% lower"
L["SELL_BAIT_WARN"] = "BootyBayBroker · %s listed %s%% under the next price"
-- That line's hover, two rows: how many units at the cheapest price, then how many at the
-- next price; each second %s is a price in coins.
L["SELL_BAIT_HOVER_LOW"] = "Cheapest: %s at %s"
L["SELL_BAIT_HOVER_NEXT"] = "Next price: %s at %s"

-- ── The minimap launcher's hover (UI/Window.lua) ────────────────────────────
--
-- Hints joined by line breaks into one tooltip body, one per gesture, each in the "Gesture:
-- what it does" shape: a capital first, no closing full stop. The drag's stands on the Classic
-- clients alone.
L["UI_LAUNCHER_HINT_OPEN"] = "Left-click: open or close the window"
-- The same line while the click opens the window on one page: the player stands at the auction
-- house, a profession or the bank with another addon's window over the game's, or at a mailbox
-- with a mail to send. %s is that page's name in the sidebar (UI_NAV_AUCTIONING): quote it
-- where that name is a verb in your language, or the line reads as two verbs in a row.
L["UI_LAUNCHER_HINT_OPEN_PAGE"] = "Left-click: open %s"
L["UI_LAUNCHER_HINT_MORE"] = "Right-click: open the settings"
L["UI_LAUNCHER_HINT_DRAG"] = "Drag: move this button around the minimap"

-- ── The five section state views (UI/Window.lua) ────────────────────────────
--
-- One TITLE, one BECAUSE and one NEXT per variant: what the player is looking at, why,
-- and what would change it. `unsupported` has no next step: this version of WoW cannot do
-- the thing at all. `refused` says what the action bar says (UI_REFUSED_TITLE), but its
-- reason (UI_STATE_REFUSED_BECAUSE) and next step (UI_REFUSED_NEXT_STEP) are sentences
-- on rows of their own, where the bar's are lower-case fragments after a colon.
L["UI_STATE_EMPTY_TITLE"] = "Nothing here yet"
L["UI_STATE_EMPTY_BECAUSE"] = "There is nothing on this list."
L["UI_STATE_LOADING_TITLE"] = "Reading"
-- No next step: the wait carries its own deadline, and a view that outlives it is
-- re-titled and says so (UI_STATE_TIMED_OUT_TITLE).
L["UI_STATE_LOADING_BECAUSE"] = "This takes a moment."
-- The title over a section (or a list or pane within one) whose content failed to read.
L["UI_STATE_ERROR_TITLE"] = "This section could not be read"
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
-- Where the dock holds the list. UI_STATE_HELD_TAB: our tab in the auction house's own
-- row, on the legacy house (%s is AH_TAB_LABEL) and on Retail and WoW Forever, where it
-- opens a pane inside the house (%s is UI_DOCK_IN_AH). UI_STATE_HELD_WINDOW: the list's
-- own tab in the separate window beside the house (%s is that tab's caption: Shopping,
-- Auctioning, Cancel scan), never that window's title. UI_STATE_HELD_SHOW brings that
-- window forward on the tab; UI_STATE_HELD_SHOW_AH puts this window away so the auction
-- house is in view, on our tab. UI_STATE_EMPTY_IN_AH is for a hand-off whose mount no
-- dock can name.
L["UI_STATE_HELD_TAB"] = "This list is open on the %s tab of the auction house."
L["UI_STATE_HELD_WINDOW"] = "This list is open on the %s tab beside the auction house."
L["UI_STATE_HELD_SHOW"] = "Show the list"
L["UI_STATE_HELD_SHOW_AH"] = "Show the auction house"

-- One empty-state sentence per section, each its own fact. A capital and a trailing
-- period: each is drawn as a sentence of its own under the title.
L["UI_SECTION_EMPTY_DASHBOARD"] = "Nothing has been recorded for this character yet."
L["UI_SECTION_EMPTY_TASKS"] = "No tasks are waiting."
L["UI_SECTION_EMPTY_SHOPPING"] = "Nothing is on your shopping list yet."
L["UI_SECTION_EMPTY_AUCTIONING"] = "Nothing is queued to post."
L["UI_SECTION_EMPTY_CANCEL"] = "You have nothing posted on this realm."
-- The Market with a price source open and no priced item in it.
L["UI_SECTION_EMPTY_MARKET"] = "No item has a price at this auction house yet."
L["UI_SECTION_EMPTY_CRAFTING"] = "Nothing is in the craft queue."
-- Under "Nothing to send": the task list holds no mail for this character to send.
L["UI_SECTION_EMPTY_MAIL"] = "Your task list has no mail to send."
L["UI_SECTION_EMPTY_VENDOR"] = "Nothing is queued for a vendor."
L["UI_SECTION_EMPTY_WAREHOUSE"] = "Nothing needs moving between your bags and banks."
L["UI_SECTION_EMPTY_DESTROY"] = "Nothing is queued to be destroyed."
L["UI_SECTION_EMPTY_LEDGER"] = "Nothing has been recorded on this character yet."
L["UI_SECTION_EMPTY_SETTINGS"] = "There is nothing to set here yet."
-- And one title per section over that sentence, naming what there is none of. Titles: a
-- capital, no closing full stop.
L["UI_SECTION_EMPTY_TITLE_DASHBOARD"] = "No history yet"
L["UI_SECTION_EMPTY_TITLE_TASKS"] = "All clear"
L["UI_SECTION_EMPTY_TITLE_SHOPPING"] = "Nothing to buy"
L["UI_SECTION_EMPTY_TITLE_AUCTIONING"] = "Nothing to post"
L["UI_SECTION_EMPTY_TITLE_CANCEL"] = "Nothing to cancel"
-- The title over UI_SECTION_EMPTY_MARKET.
L["UI_SECTION_EMPTY_TITLE_MARKET"] = "No prices yet"
L["UI_SECTION_EMPTY_TITLE_CRAFTING"] = "Nothing to craft"
L["UI_SECTION_EMPTY_TITLE_MAIL"] = "Nothing to send"
L["UI_SECTION_EMPTY_TITLE_VENDOR"] = "Nothing to trade"
L["UI_SECTION_EMPTY_TITLE_WAREHOUSE"] = "Nothing to move"
L["UI_SECTION_EMPTY_TITLE_DESTROY"] = "Nothing to destroy"
L["UI_SECTION_EMPTY_TITLE_LEDGER"] = "No records yet"
L["UI_SECTION_EMPTY_TITLE_SETTINGS"] = "Nothing to set"

-- ── The Tasks section (UI/ViewTasks.lua) ────────────────────────────────────
--
-- The plan's own task list in the window. A row's number and the hidden-row counts are
-- /bbb tasks's own (CMD_TASKS_*); the list states below are written for a window, in
-- sentence case. A task's kind reads as the nav word of the section that works it
-- (UI_NAV_*), a note as a note, and a row's state word is the shared UI_STATUS_* word.
L["UI_TASKS_KIND_NOTE"] = "Note"
-- The For column when a task names no character: a dash rather than a word, because
-- the column's own heading already says what the cell is about. The column shows only
-- while some task names a character.
L["UI_TASKS_FOR_ANYONE"] = "—"
L["UI_TASKS_PICK"] = "Select a task to see where to do it."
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
-- A list whose every row this addon version cannot show is not empty: the rows' own
-- count (CMD_TASKS_UNDISPLAYABLE, CMD_TASKS_BLOCKED) stands under this title.
L["UI_TASKS_TITLE_HIDDEN"] = "Nothing on your task list can be shown"
-- A standalone install waits on no delivery, so its title has no "yet".
L["UI_TASKS_TITLE_STANDALONE"] = "No task list"
-- The how-to the section shows with no task list, one step a line in order; the window
-- draws each step's number, so none carries one. UI_TASKS_STEP_INSTALL leads only on an
-- install no desktop app has written. The site makes notes to tick off and nothing else, so
-- UI_TASKS_STEP_MAKE says notes. "In-game tasks" and "Publish" are the website's own words for
-- its page and its press (the page as the site itself translates it, English where it does
-- not), and "Reload now" is UI_TASKS_RELOAD. A step longer than
-- the block's 440 units, less its number, folds under its own text.
L["UI_TASKS_STEP_INSTALL"] = "Install the desktop app from bootybaybroker.com."
L["UI_TASKS_STEP_MAKE"] = "Write notes under In-game tasks on bootybaybroker.com."
L["UI_TASKS_STEP_PUBLISH"] = "Press Publish there."
L["UI_TASKS_STEP_RELOAD"] = "With the desktop app running, press Reload now."
-- Each other state's reason. %s in UI_TASKS_EXPIRED_AT is a clock ("14:05") or a short
-- date and a clock ("Sep 03 14:05"); an expired list's next step is UI_TASKS_STEP_RELOAD.
L["UI_TASKS_NONE_NO_LANE"] = "Task lists are not available on this version of WoW."
L["UI_TASKS_EXPIRED"] = "It has expired."
L["UI_TASKS_EXPIRED_AT"] = "It expired at %s."
L["UI_TASKS_NO_CLOCK"] = "The game has not given a time yet, so the task list cannot be shown."
L["UI_TASKS_EMPTY"] = "Nothing on it is for this account right now."
-- The press that reloads the interface from the player's own click, and the short label
-- over the presses that open the player's own lists.
L["UI_TASKS_RELOAD"] = "Reload now"
L["UI_TASKS_WITHOUT_LIST"] = "You can use these without a task list:"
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
L["UI_TASKS_READY_BECAUSE"] = "you can do it now in the %s section."
L["UI_TASKS_QUEUED_AH"] = "you can do it once the auction house is open."
L["UI_TASKS_QUEUED_MAILBOX"] = "you can do it once a mailbox is open."
L["UI_TASKS_QUEUED_MERCHANT"] = "you can do it while you talk to a merchant."
L["UI_TASKS_QUEUED_BANK"] = "you can do it once your bank is open."
L["UI_TASKS_QUEUED_PROFESSION"] = "you can do it once the profession window is open."
L["UI_TASKS_QUEUED_BECAUSE"] = "you can do it once its window is open."
L["UI_TASKS_BLOCKED_BECAUSE"] = "this task cannot run here."
-- A done note's two sentences, by where the answer is: still on this device, where the
-- next reload or logout hands it to the desktop app, or already delivered by it.
L["UI_TASKS_DONE_BECAUSE"] = "acknowledged; reload or log out to sync it."
L["UI_TASKS_DONE_SYNCED_BECAUSE"] = "acknowledged; the desktop app has synced it."
-- The title row's count with the clock the task list is good until (%s is a clock,
-- "18:00", or a short date and a clock, "Sep 03 18:00"). A fixed time, never a countdown.
L["UI_TASKS_META_ONE_UNTIL"] = "%d task · until %s"
L["UI_TASKS_META_MANY_UNTIL"] = "%d tasks · until %s"
-- A task's own progress in its Details cell: how many of what it asks for are done
-- (units bought, crafted, moved or destroyed). Shown for a task part done or done.
L["UI_TASKS_DETAIL_PROGRESS"] = "%d of %d done"
-- The Details cell of a task for another character: %s is that character as the task
-- list names it.
L["UI_TASKS_DETAIL_FOR"] = "For %s"
-- The Details cell of a note where no acknowledgement can be kept: only reading is left.
L["UI_TASKS_DETAIL_READ"] = "Read it"
-- The Details cell of a task the game will not let the addon do here: the player does it
-- in the game's own window (the state word is UI_ACTION_TITLE_GUIDED).
L["UI_TASKS_DETAIL_BY_HAND"] = "Do it by hand"
-- The Details cell of a task whose kind this addon release has paused (its state line is
-- ACTION_REASON_RELEASE_OFF): one word, so no setting of the player's reads as the cause.
L["UI_TASKS_WHY_PAUSED"] = "Paused"
-- A note's state word, in the State column and the header's split: a note is read, not
-- worked, so it never shares "Waiting" with a task waiting on a window. A label: no full stop.
L["UI_TASKS_STATE_TO_READ"] = "To read"
-- A selected note's state line, and the greyed Acknowledge press's reason, while the
-- desktop app's task results setting is off (OFF) or the desktop app has not said it is on
-- (UNKNOWN). "Results of tasks you run in game" is that setting's own name in the desktop
-- app, which is in English: keep it as written so the player can find it there. OFF names
-- the fix: the note can be acknowledged once the player turns that setting on. UNKNOWN says
-- when it can be acknowledged, without claiming the player switched the setting off.
L["UI_TASKS_NOTE_SYNC_OFF"] = "a note on your task list; to acknowledge it, turn on \"Results of tasks you"
    .. " run in game\" in the desktop app."
L["UI_TASKS_NOTE_SYNC_UNKNOWN"] = "a note on your task list; you can acknowledge it when \"Results of tasks"
    .. " you run in game\" is on in the desktop app."
-- A done task's state line, after "Done:": everything it asks for is bought, crafted,
-- moved or destroyed. The task list itself drops it when the next one arrives.
L["UI_TASKS_COMPLETE_BECAUSE"] = "nothing is left to do on this task."
-- A part-done task's state line: how many are done, then (%s) the state's own lower-case
-- sentence, such as UI_TASKS_QUEUED_AH.
L["UI_TASKS_PROGRESS_BECAUSE"] = "%d of %d done; %s"
-- A gather task's state line, after "Ready:": a gather is a checklist with nothing to
-- press. The Crafting section and its Gather tab are UI_NAV_CRAFTING and CRAFT_TAB_GATHER.
L["UI_TASKS_READY_GATHER"] = "collect them anywhere; the Crafting section's Gather tab counts what you have."
-- A task past its own good-until time while the task list itself is still current (the
-- title row shows the list's "until" clock): its Details cell, then its state line after
-- "Blocked:". UI_TASKS_WHY_STALE and LOGISTICS_BLOCKED_PLAN_STALE are the whole list's.
L["UI_TASKS_WHY_TASK_EXPIRED"] = "This task expired"
L["UI_TASKS_TASK_EXPIRED_BECAUSE"] = "this task expired."

-- ── The dock (UI/AHDock.lua) ────────────────────────────────────────────────
--
-- Six tab captions, then the word on our tab in the auction house's own row, which opens
-- the pane inside the house on Retail and WoW Forever and toggles the separate window
-- elsewhere. Shopping, Auctioning and Cancel scan are read only while that surface has
-- registered no caption of its own (UI.RegisterDockSurface), and match the sidebar's nav
-- rows. Title Case: these are captions on a tab, not reasons under a title.
L["UI_DOCK_TAB_STATUS"] = "Status"
L["UI_DOCK_TAB_SCAN"] = "Scan"
-- The same tab while a scan reads the auction house's listings (Retail and WoW Forever): the
-- tab's own word, then how much of the house is read (%d%% is the number and the percent sign).
-- The tab is always as wide as this with 100 in it: add nothing.
L["UI_DOCK_TAB_SCAN_PERCENT"] = "Scan %d%%"
L["UI_DOCK_TAB_SHOPPING"] = "Shopping"
-- Watch's own tab, on WoW Forever only, between Shopping and Auctioning: the mode's name
-- (see the Watch section below). Use the shortest natural word for it, a verb where that
-- is shorter than the noun (German "Beobachten", not "Beobachtung"): the row holds five
-- tabs and has no room to spare.
L["UI_DOCK_TAB_WATCH"] = "Watch"
L["UI_DOCK_TAB_AUCTIONING"] = "Auctioning"
L["UI_DOCK_TAB_CANCEL"] = "Cancel scan"
-- Our tab in the auction house window's own tab row: on Retail and WoW Forever it opens a
-- pane inside the house, elsewhere a separate window beside it. It carries the ADDON'S
-- NAME because every neighbour in that row is a noun read as a place.
-- Untranslated: a product name is the same in every locale.
L["UI_DOCK_IN_AH"] = "BootyBayBroker"
-- The same tab under a merchant's window while our panel there is closed: how many carried
-- stacks that panel would sell. The name is untranslated.
L["UI_DOCK_IN_AH_COUNT"] = "BootyBayBroker (%d)"
-- The same toggle on the LEGACY auction house's row, where the player kept a separate
-- window: that row already ends in this addon's own "BootyBay" tab (AH_TAB_LABEL), so
-- this one is named for what its window holds (buying through the shopping lists,
-- selling through auctioning and the cancel scan). A noun the player reads as a place,
-- like its neighbours; a tab caption, so no full stop.
L["UI_DOCK_IN_AH_LEGACY"] = "Buying and selling"

-- ── The Forever scan section (the dock's own surface) ─────────────────
--
-- The dock tab whose content the dock draws itself, on the clients whose scan is the
-- modern house's whole-market replicate (WoW Forever, Retail, and MoP Classic on a realm
-- running the modern house): Scan now, the scan's state and the last-scan line.
--
-- Sentence case and no trailing period on the three status lines (readings under a
-- button); the hint and the tooltip carry one. Deliberately not shared with the AH_TAB_*
-- block: those describe a paged crawl, these one whole-market answer.
L["UI_DOCK_SCAN_TITLE"] = "WoW Forever auction house scan"
-- The same section on Retail and on MoP Classic's modern house, which are not Forever
-- and must not be titled as if they were.
L["UI_DOCK_SCAN_TITLE_CLASSIC"] = "Auction house scan"
L["UI_DOCK_SCAN_NOW"] = "Scan now"
L["UI_DOCK_SCAN_TIP"] = "Asks this auction house for every listing at once. Leave the"
    .. " window open until it finishes."
-- On Retail and WoW Forever, after that hover while Scan now is live: what a press spends.
-- The game allows one whole-market scan every 15 minutes for the whole account, on every
-- character (UI_DOCK_SCAN_WAIT_REASON is the same rule, said while the press is greyed).
L["UI_DOCK_SCAN_TIP_ALLOWANCE"] = "Your account can run one whole-market scan every 15 minutes."
-- The scan section's STATE LINE titles: a glyph in the state's tone, one of these in
-- the player's words, and the lane's own sentence (the keys below) under it. A title,
-- so no full stop. UNAVAILABLE is a limit of the game or the realm (muted), OFF and
-- SETUP a lane the player can reopen, NEUTRAL a goblin house that is not scanned. LOADED
-- stands over UI_DOCK_SCAN_IDLE_DELIVERED (Retail and WoW Forever): the desktop app's
-- prices for this auction house are in, so no scan is needed.
L["UI_DOCK_SCAN_STATE_READY"] = "Ready to scan"
L["UI_DOCK_SCAN_STATE_LOADED"] = "Prices loaded"
L["UI_DOCK_SCAN_STATE_RUNNING"] = "Scanning"
L["UI_DOCK_SCAN_STATE_WAITING"] = "Waiting to scan"
L["UI_DOCK_SCAN_STATE_PARTIAL"] = "Scan incomplete"
L["UI_DOCK_SCAN_STATE_STOPPED"] = "Scan stopped"
L["UI_DOCK_SCAN_STATE_UNAVAILABLE"] = "Scans are not available here"
L["UI_DOCK_SCAN_STATE_OFF"] = "Scans are off"
L["UI_DOCK_SCAN_STATE_SETUP"] = "Waiting for the desktop app"
L["UI_DOCK_SCAN_POLICY_UNWRITTEN"] = "The desktop app has not set up this install yet. Open it, let it sync, then press Reload."
L["UI_DOCK_SCAN_SHARING_OFF"] = "Open the BootyBayBroker desktop app, follow its prompts, then press Reload."
L["UI_DOCK_SCAN_STATE_NEUTRAL"] = "Neutral auction house"
-- The four live phases. READING carries the count the lane has banked and the total
-- the auction house advertised, with the noun on the total through the shared
-- ListingPhrase, so the grouping and the plural match chat's.
-- The idle line where no automatic scan will come, over Scan now, which names itself;
-- with the automatic scan on, the ready title and Scan now stand alone.
L["UI_DOCK_SCAN_IDLE_MANUAL"] = "The automatic scan is off."
-- In that prompt's place where the desktop app's prices already price this house, under the
-- title UI_DOCK_SCAN_STATE_LOADED ("Prices loaded"), which it agrees with: how old the newest
-- is, as an age ("6 m ago"). No source, cadence or plan.
L["UI_DOCK_SCAN_IDLE_DELIVERED"] = "Updated %s."
L["UI_DOCK_SCAN_WAITING"] = "The auction house has not allowed a scan yet."
L["UI_DOCK_SCAN_ASKED"] = "Waiting for the auction house to answer."
-- The dock's scan line while the request is out and nothing has come back yet, with the
-- bound the scan gives up at (SCANMSG_ANSWER_TIMEOUT says the same two minutes; on Retail
-- and WoW Forever the _LONG pair says five).
L["UI_DOCK_SCAN_ASKED_BOUND"] = "Waiting for the auction house to answer. It can take up to two minutes."
L["UI_DOCK_SCAN_ASKED_BOUND_LONG"] = "Waiting for the auction house to answer. It can take up to five minutes."
-- In its place once this house has been scanned from here: how many seconds the last scan took,
-- from the request to the prices (%d, then the unit's short form, as in SHOP_RUN_PACE).
L["UI_DOCK_SCAN_ASKED_TOOK"] = "Waiting for the auction house. Last time it took %d s."
-- Under the dock's "Scan complete" title, only where the sweep was kept and now prices
-- this realm (never over a scan a larger recent one was kept over): what the player got.
L["UI_DOCK_SCAN_PRICED"] = "Your item tooltips and bags now use this scan's prices."
-- The same with one of the two lines switched off (/bbb tooltip off, /bbb bags off): it
-- names only the line that draws. With both off the dock says nothing about prices, but
-- for a Retail scan's SCANMSG_CAPTURE_VARIANTS_UNPRICED.
L["UI_DOCK_SCAN_PRICED_TOOLTIPS"] = "Your item tooltips now use this scan's prices."
L["UI_DOCK_SCAN_PRICED_BAGS"] = "Your bags now use this scan's prices."
L["UI_DOCK_SCAN_READING"] = "Read %s of %s."
-- The same on Retail, where a scan is kept only once every listing is read and closing
-- the auction house can end the read, and on WoW Forever while more listings remain than
-- a close would still read: the count, then what to do until it is done.
L["UI_DOCK_SCAN_READING_KEEP_OPEN"] = "Read %s of %s. Keep the auction house open until the"
    .. " scan finishes."
-- The same while the auction house has handed over only part of its listings and all of that
-- is read (%s the shared count phrase, "1,024 listings"): how many more come is not known.
L["UI_DOCK_SCAN_READING_MORE"] = "Read %s so far. Keep the auction house open until the scan"
    .. " finishes."
-- The settled verdicts, one per stop reason the replicate lane can end on. A
-- reason this list does not know falls back to the ready title alone rather than being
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
-- Under "Scan stopped" on Retail, where a scan that did not read every listing keeps
-- nothing: a read cut short by a reload or logout, or one with listings the game could
-- not read; and on WoW Forever where a listing named no item. The earlier scan, if any,
-- still prices the realm. Chat prints the same sentence to a player who asked for the
-- scan, and it names no retry: the next whole-market scan waits for the allowance.
L["UI_DOCK_SCAN_NOTHING_PRICED"] = "The scan could not read every listing, so nothing was"
    .. " priced."
-- Under "Scan incomplete" where the scan read every listing and priced every item but a
-- few the game never loaded: %s is how many items (ITEM_COUNT). Those items keep no price
-- from this scan, since an unloaded listing may be their cheapest.
L["UI_DOCK_SCAN_ITEMS_UNREAD"] = "This scan priced everything except %s the game did not"
    .. " load."
-- After UI_DOCK_SCAN_PRICED under "Scan complete" on an install whose desktop app uploads
-- the scan, where the house holds more listings than one upload carries: the first %s is
-- how many the desktop app shares, the second every listing read (STATUS_LISTING_MANY).
-- The player's own prices cover the whole house all the same.
L["UI_DOCK_SCAN_SHARED_PART"] = "The desktop app shares %s of these %s: one upload holds no"
    .. " more."
-- Under "Scan stopped" where the auction house closed (or the game reloaded) before the
-- scan read every listing: the listings read, then the house's count (STATUS_LISTING_MANY).
-- A part of the house is no item's cheapest, so nothing was priced and the last scan's
-- prices stand; a house this large finishes only while it stays open.
L["UI_DOCK_SCAN_CUT_SHORT"] = "The auction house closed after %s of %s were read, so this"
    .. " scan priced nothing. Keep it open until the scan finishes."
-- The same on Retail and WoW Forever (FirstOpen.lua): the line stands until the next scan,
-- often after the house is open again, so its advice says it is for the next scan.
L["UI_DOCK_SCAN_CUT_SHORT_NEXT_TIME"] = "The auction house closed after %s of %s were read, so this scan priced nothing. Next time, keep it open."
-- A third reading under "Scan incomplete": the house answered with no listings at all
-- (empty, or not ready yet), so nothing was read. The allowance is spent all the same,
-- and the countdown on the row under it says when the next scan can run.
L["UI_DOCK_SCAN_EMPTY"] = "The auction house answered with no listings. It may not have been ready; scan again when the wait ends."
-- Under the dock's "Neutral auction house" title on WoW Forever, and as the greyed Scan
-- now's reason, where only the desktop app's support for a neutral house is missing: a
-- newer desktop app scans the house as a market of its own. Never on an install no
-- desktop app writes to, which keeps SCANMSG_NEUTRAL_HOUSE.
L["UI_DOCK_SCAN_NEUTRAL_UPDATE"] = "Update the BootyBayBroker desktop app to scan this house; until then, use your faction's auction house."
-- The Scan now button's reason while the account's whole-market allowance is spent
-- (ReplicateScan.lua's allowanceWait). The countdown itself is SCANMSG_REPLICATE_WAIT,
-- the lane's own sentence, on the line above the button; the hover says the rule.
L["UI_DOCK_SCAN_WAIT_REASON"] = "The auction house allows one whole-market scan every 15"
    .. " minutes."
-- The sweep this house last banked, a different question from the phase above, said
-- only where one finished. "Last scan", not the legacy panel's "Last saved scan": the
-- scan reaches disk at the next reload, which the press below (UI_DOCK_SCAN_SAVE) does.
L["UI_DOCK_SCAN_LAST"] = "Last scan: %s, %s"
-- The press shown only over a sweep this session reached and has not written out yet,
-- and its hover, which says what it does.
L["UI_DOCK_SCAN_SAVE"] = "Reload to save"
L["UI_DOCK_SCAN_SAVE_TIP"] = "Reloads your interface to save this scan now."
-- The same press on Retail and WoW Forever (FirstOpen.lua): it saves the scan now, and the
-- way it does so, a reload of the interface, in brackets. A button's caption, so short: it
-- must stay one line on the press beside Scan now.
L["UI_DOCK_SCAN_SAVE_NOW"] = "Save now (reload)"
-- The press's hover on Retail and WoW Forever where another state stands over it (a scan that
-- stopped and priced nothing, a wait, a later visit), so "your last scan" could be read as
-- that one: %s is how long ago the scan the press keeps was made, as the "Last scan" line
-- shows it (UI_AGE_AGO, "15 m ago", or STATUS_AGE_JUST_NOW). Said to the player: a reload or
-- a logout saves it.
L["UI_DOCK_SCAN_SAVE_TIP_AGO"] = "Reload or log out to save your scan from %s."
-- What a scan does for a Forever player, whose prices carry no expiry: the scan-fresh
-- source prices the tooltip and the bag line on this realm at once, the legacy panel's
-- AH_TAB_SCAN_REWARD in the same words. No window, no figure, and nothing that ties
-- delivered prices to a scan (they need none). The dock says it only until the house
-- has a finished scan.
L["UI_DOCK_SCAN_REWARD_FOREVER"] = "When a scan finishes, your item tooltips and bags show this"
    .. " realm's prices right away."
-- The scan section's line while a fight greys its reload press (Reload to save or Save now,
-- or the shut lane's Reload): the combat title (UI_ACTION_TITLE_COMBAT) and when a reload comes
-- back. It stands in a row the companion holds while that press shows, and must stay
-- one line: the dock does not grow in a fight.
L["UI_DOCK_SCAN_COMBAT"] = "In combat: reload once the fight ends."

-- ── /bbb verify, the action-capability readout (Verify.lua) ─────────────────
--
-- Held to the probe's contract: the tokens inside these templates (`yes`, `ok`,
-- `legacy`, `not_loaded`) are never translated, since runs are compared. The frame around
-- them is: the header, the noun that leads each block, and the two closing lines. Five
-- keys are one-slot wrappers over a packed run of `name=verdict` cells and one is a
-- two-slot row led by the family name; a wrapped line keeps its own noun.
L["VERIFY_HEADER"] = "Action verify: it reads this client and changes nothing."
L["VERIFY_IDENTITY"] = "identity: %s"
L["VERIFY_GENERATION"] = "auction generation: %s (evidence: %s)"
L["VERIFY_PLAN"] = "task list: %s"
L["VERIFY_LANES"] = "lanes: %s"
L["VERIFY_ADAPTER_ROW"] = "%s: %s"
L["VERIFY_REFUSAL_ROW"] = "refusals: %s"
-- The names and the actions are the evidence, not just the count: the client often
-- blames another addon for our own taint.
L["VERIFY_FOREIGN_REFUSAL_ROW"] = "other addons: %s"
-- Said once rather than as fourteen identical rows: none of the addon's actions loaded even
-- after the readout asked each one to, which happens only when the install is missing files,
-- so none of them can run. A wall of rows saying the same thing is exactly what a transcriber
-- cannot read off a chat frame.
L["VERIFY_NO_ADAPTERS"] = "None of the addon's actions loaded, so none of them can run. Reinstall"
    .. " the addon."
-- Saved data is written only on /reload, logout or quit, so the line names what has to
-- happen for the record to exist on disk.
L["VERIFY_RECORDED"] = "/reload or logging out saves the lines above to SavedVariables."
L["VERIFY_NOT_RECORDED"] = "Copy the lines above into the in-client checklist. This client could not store the record."

-- ── The auction-house coordinator (AHCoordinator.lua) ───────────────────────
--
-- One home for the refusals BBB:AHReady() answers, shared by shopping, auctioning and
-- the cancel scan so "you are in combat" is said one way. The yield line is ANONYMOUS:
-- the addon cannot know who holds the slot, so "another search is running" is the most
-- it may claim, in the scanner's own words.
L["AHC_NOT_READY_AH_CLOSED"] = "open the auction house first"
L["AHC_NOT_READY_COMBAT"] = "not while you are in combat"
L["AHC_NOT_READY_THROTTLED"] = "the auction house is throttling; waiting for a turn"
L["AHC_NOT_READY_GENERATION"] = "this addon does not recognise this auction house"
L["AHC_NOT_READY_DISABLED"] = "auction-house actions are switched off"
L["AHC_NOT_READY_UNSUPPORTED"] = "this version of WoW does not let an addon act at the auction house"

-- ── The targeted search adapters (AHSearch.lua) ─────────────────────────────
--
-- The three coverage lines read together. "checked all N listings" is the only one that
-- licenses the sold-out sentence beneath it; "checked N of M" needs a total the client
-- gave; "checked the first N listings" is the weakest claim, for when neither holds. The
-- bid-only variant of the sold-out line exists because a Classic item is often listed at
-- bid only.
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
-- A search that stopped before the end of the listing, where every listing it checked is
-- the player's own: other sellers may still be further down.
L["AH_SEARCH_OWN_ONLY_IN_SAMPLE"] = "the search stopped partway, and every listing it checked is your own"
L["AH_SEARCH_ITEM_PAGES_SPENT"] =
    "this item cannot be searched again on this visit; close and reopen the auction house"
L["AH_SEARCH_CLIENT_ERROR"] =
    "the game answered with numbers this addon cannot compare exactly"
L["AH_SEARCH_DISABLED"] = "auction-house searching is switched off"
L["AH_SEARCH_CHECKED_ALL"] = "checked all %d listings"
L["AH_SEARCH_CHECKED_OF"] = "checked %d of %d listings"
L["AH_SEARCH_CHECKED_SOME"] = "checked the first %d listings"
L["AH_SEARCH_CHECKED_ONLY_ONE"] = "checked the only listing"
L["AH_SEARCH_CHECKED_FIRST_ONE"] = "checked the first listing"
-- A search the house answered with no rows it calls complete (_NONE_SENT), or did not
-- answer at all (_NO_ANSWER): no claim about the market, only what came back.
L["AH_SEARCH_NONE_SENT"] = "the auction house sent no listings"
L["AH_SEARCH_NO_ANSWER"] = "the auction house did not answer"
L["AH_SEARCH_SOLD_OUT"] = "nothing at or below your max price right now"
L["AH_SEARCH_SOLD_OUT_BID_ONLY"] =
    "nothing at or below your max price (%d bid-only listings not shown; guided buying buys at"
    .. " buyout)"
L["AH_SEARCH_SOLD_OUT_BID_ONLY_ONE"] =
    "nothing at or below your max price (%d bid-only listing not shown; guided buying buys at"
    .. " buyout)"
-- The same three clauses for a search that carried no max price: nothing the player can
-- buy out is listed.
L["AH_SEARCH_NONE"] = "nothing to buy right now"
L["AH_SEARCH_NONE_BID_ONLY"] =
    "nothing to buy (%d bid-only listings not shown; guided buying buys at buyout)"
L["AH_SEARCH_NONE_BID_ONLY_ONE"] =
    "nothing to buy (%d bid-only listing not shown; guided buying buys at buyout)"
-- WoW Forever, a search for one variant of an item ("of the Bear"): it found listings but
-- could not tell whether any of them is that variant (not that they are another one), so it
-- does not claim the item is sold out. %d is how many listings; _ONE is the same clause for one.
L["AH_SEARCH_VARIANT_UNREAD"] = "could not tell if %d listings are this variant"
L["AH_SEARCH_VARIANT_UNREAD_ONE"] = "could not tell if 1 listing is this variant"

-- ── The post family's write half (AHPost.lua) ───────────────────────────────
--
-- One sentence per refusal the post adapter can reach (BBB.AH_POST_BLOCK_REASONS), each
-- what a row says INSTEAD of a price.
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
-- A version the game has named and no auction house here can be asked about.
L["AH_POST_BLOCK_VARIANT_UNADDRESSABLE"] =
    "this version of the item cannot be posted from here; post it by hand"
L["AH_POST_BLOCK_CURSOR_STUCK"] = "your cursor is holding something; drop it first"
L["AH_POST_BLOCK_STAGING_MISMATCH"] =
    "the auction house is holding something else; nothing was posted"
L["AH_POST_BLOCK_INSUFFICIENT_FUNDS"] = "you cannot cover this auction's deposit"
L["AH_POST_BLOCK_INSUFFICIENT_FUNDS_NAMED"] = "this auction's deposit is %s and you have %s"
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
-- Six waiting states, none a refusal: a deferred row prices itself (on focus, when stock
-- is released, when item data arrives, when the sweep finishes, or next visit). Keep
-- "wait" apart from "this cannot be posted".
L["AH_POST_DEFER_NOT_PRICED"] = "not priced yet"
L["AH_POST_DEFER_RESERVED"] = "another row in this queue is holding these"
L["AH_POST_DEFER_ITEM_DATA"] = "the game has not loaded this item yet"
L["AH_POST_DEFER_SCAN_RUNNING"] = "a market scan is running; your searches wait for it"
L["AH_POST_DEFER_BUDGET_SPENT"] =
    "no searches left this visit; close and reopen the auction house"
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
-- Said once after the game refused a press that set out to list several identical items:
-- for the rest of this visit at the auction house each press lists one.
L["AH_POST_ONE_A_PRESS"] = "posting one at a time for the rest of this visit"
L["AH_POST_OUTCOME_UNKNOWN"] = "the post could not be confirmed; check My auctions, then press Price all items to carry on"
-- The three differences a revalidation can find. Each is confirmed on its OWN
-- fresh click, so each carries the number that click is agreeing to.
L["AH_POST_DIFF_SHORTFALL"] = "post %d instead of %d"
L["AH_POST_DIFF_PRICE_MOVED"] = "the price moved to %s each"
L["AH_POST_DIFF_CAP_REDUCED"] = "this task's posting limit allows %d more"
-- A task list's price under what this client holds for the item, as two lines under
-- the bar's title AUC_TITLE_TYPED_LOW: the task list's price each, then what the
-- vendor pays, or the market value and its age. Confirmed on its own press
-- (AUC_ACCEPT_LOW).
L["AH_POST_DIFF_LOW_PRICE"] = "Your task list posts at %s each"
L["AH_POST_DIFF_VENDOR_PAYS"] = "The vendor pays %s each"
L["AH_POST_DIFF_MARKET_VALUE"] = "Market value %s · %s"
-- The plan choke's own words, rendered VERBATIM by the queue rather than folded
-- into one bucket. Only the ones neither the adapter's table nor the action
-- registry's already has a sentence for live here.
L["AH_POST_ROW_WRONG_REALM"] = "this post belongs to another realm and faction"
L["AH_POST_ROW_SCHEMA_UNSUPPORTED"] = "this task list is newer than this addon; update the addon"
L["AH_POST_ROW_REVALIDATION_DIFF"] = "something changed; check the difference before posting"
L["AH_POST_ROW_THROTTLED"] = "the auction house is busy; try again in a moment"
-- The bar after a press the game's message gate was shut for: nothing was sent, and the press comes back when the gate reopens.
L["AH_POST_ROW_CLIENT_BUSY"] = "Nothing posted: the auction house is busy with another request. Press again in a moment."
-- A press refused because the stack it would list is in the auction house's own Sell slot.
L["AH_POST_ROW_SELL_SLOT"] = "it is in the auction house's Sell slot; post it there or take it out"
-- The same press refused over a stack locked by anything else (a move in flight, a trade).
L["AH_POST_ROW_SLOT_LOCKED"] = "that stack is in use; try again in a moment"
L["AH_POST_ROW_TASK_LIMIT"] = "this task's posting limit for this item is already reached"
L["AH_POST_ROW_TASK_LISTED"] = "listed in full; nothing left to post"
-- ── The cancel-scan lane (AHCancel.lua) ─────────────────────────────────────
--
-- Verdicts and refusals are separate vocabularies: a verdict says what the lane found out
-- about one of YOUR listings, a refusal why it could not look. Verdicts are words, not
-- numbers: "top listed" says the player is the cheapest without naming what others ask.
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
    "no searches left this visit; close and reopen the auction house to scan the rest"
L["AHCANCEL_VISIT_QUERY"] =
    "still waiting for the auction house to send your listings"
L["AHCANCEL_RESCAN_REQUIRED"] =
    "your listings moved when that auction was cancelled; scan again for the rest"
-- The cancel bar after a re-read of one listing's price that did not go out or read
-- nothing, after the title "Not done". The scan itself is finished, so these end on the
-- one price, not on the rest of the scan. "press again" is the bar's own button.
L["AHCANCEL_RECHECK_BUDGET_SPENT"] =
    "no searches left this visit; close and reopen the auction house to re-check this price"
L["AHCANCEL_RECHECK_PAGES_SPENT"] =
    "this item cannot be searched again on this visit; close and reopen the auction house"
    .. " to re-check this price"
L["AHCANCEL_RECHECK_UNREAD"] = "the price could not be checked; press again to check it once more"
-- ── The cancel lane's write half (AHCancel.lua) ─────────────────────────────
--
-- Refusals and two cost sentences. The modern house publishes the cancel cost (non-zero
-- exactly when the auction has a bid), so its sentence carries a number; on the legacy
-- house the deposit is forfeited and not readable back, so its sentence carries none.
-- AH_CANCEL_BLOCK_INDEX_MISMATCH: a legacy cancel addresses a position in a list the
-- server rebuilds, so a list that moved since the scan would cancel the wrong stack.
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
    "there is no room to record this until the desktop app syncs; /reload, then try again"
L["AH_CANCEL_COST_FORFEIT"] = "cancelling forfeits the deposit"
L["AH_CANCEL_COST_WITH_BID"] = "cancelling costs %s: this auction has a bid"
L["AH_CANCEL_COST_WITH_BID_FORFEIT"] = "cancelling costs %s and forfeits the deposit: this auction has a bid"
-- ── The guided-buying core (AHBuy.lua) ──────────────────────────────────────
--
-- The refusals and outcomes of one purchase; the first failed check wins.
-- AH_BUY_WRONG_PAGE: the legacy browse frame holds one page and the winner may be on
-- another, which one press loads. AH_BUY_OVER_DELIVERY is a confirmation, not a refusal:
-- a legacy stack is indivisible. AH_BUY_UNCONFIRMED is the legacy lane's EXPECTED outcome
-- (the client publishes no success event), and its press (AH_BUY_TRY_AGAIN) neither
-- strands a failed purchase nor invites paying twice: a bought item goes to the mail, so
-- both name the mail check, and the press carries no purchase verb (it buys nothing).
L["AH_BUY_PLAN_STALE"] = "your task list is out of date; the next one from the desktop app can load on its own, or right away after a reload"
L["AH_BUY_NOT_AVAILABLE_HERE"] = "this task belongs to another realm or another character"
L["AH_BUY_NOT_AVAILABLE_CHARACTER_NAMED"] = "this task belongs to %s"
-- A plan auction task refused at a neutral (goblin) auction house: the player is on the
-- task's own realm, faction and character, and the house in front of them is the
-- neutral market, which no task is scoped to. Said on the post row, the auctioning bar
-- and the buy lane's refusal (WorkflowPlan.lua WorkflowNeutralHouseText).
L["AH_TASK_NEUTRAL_HOUSE"] = "this auction house is a neutral one;"
    .. " the task is for your faction's house"
L["AH_BUY_SWITCHED_OFF"] = "guided buying is switched off"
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
-- The kind of auction house (the old page-by-page one or the new one) the addon reads now is
-- not the kind this purchase was prepared for: it changed since the buy was offered, or it
-- cannot be read at all. Reopening the auction house reads its type again, and a new search
-- prepares the buy again. "it" is the auction house.
L["AH_BUY_WRONG_GENERATION"] =
    "the addon lost track of the auction house, so reopen it and search again"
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
-- The same refusal for a variant of an item ("of the Bear"): the final check found the
-- listing is another variant than the one bought, or could not read which one it is.
L["AH_BUY_OTHER_VARIANT"] = "that listing is another variant of this item"
L["AH_BUY_VARIANT_UNREAD"] = "that listing's variant could not be read"
L["AH_BUY_OWN_AUCTION"] = "that listing is your own"
L["AH_BUY_OVER_DELIVERY"] = "this buys %d; you asked for %d more"
L["AH_BUY_CAP_EXCEEDED"] = "that costs more than your max price allows"
L["AH_BUY_CAP_EXCEEDED_TOTAL"] = "this costs %s, more than the %s you set for the whole purchase"
L["AH_BUY_CAP_STALE"] = "your max price has not been refreshed lately; check it before you buy"
L["AH_BUY_CAP_OVER_HELD"] = "your max price is over %d times your in-game market value or min buyout for this item; check it before you buy"
-- The same refusal where the bound is a listing's own price (a Watch item with no max
-- price): the listing, not a max price, is what is far over the figure.
L["AH_BUY_OFFER_OVER_HELD"] = "this listing is over %d times your in-game market value or min"
    .. " buyout for this item; check it before you buy"
L["AH_BUY_CAP_UNHELD"] = "the addon has no price for this item, so your max price cannot be compared; check it before you buy"
L["AH_BUY_INSUFFICIENT_FUNDS"] = "you do not have enough gold for this"
L["AH_BUY_INSUFFICIENT_FUNDS_NAMED"] = "this costs %s and you have %s"
L["AH_BUY_COPPER_PRECISION"] = "the game accepts only whole silver for this purchase"
L["AH_BUY_THROTTLED"] = "the auction house is busy; try again in a moment"
L["AH_BUY_CLIENT_ERROR"] =
    "the game answered with numbers this addon cannot compare exactly"
L["AH_BUY_CONFIRMED"] = "bought"
L["AH_BUY_PROTECTION_REFUSED"] =
    "the game refused the action; it is not supported here"
L["AH_BUY_UNCONFIRMED"] = "the purchase could not be confirmed; if it went through, it waits in your mail: check it before trying again"
-- The player's own word on a press: "I" is the player, who has looked in their mail after
-- the unconfirmed purchase, whether or not the item arrived. The press buys nothing: it
-- drops the unconfirmed attempt and takes the bar back to its start, where Buy comes back
-- after a new search ("start over"; never a word for buying again).
L["AH_BUY_TRY_AGAIN"] = "I checked my mail, start over"
-- The same state where the attempt is ANOTHER character's at this market: the task
-- waits on it, but only that character's bags and mail can settle it, so no press
-- follows. %s is that character's name.
L["AH_BUY_UNCONFIRMED_ELSEWHERE"] = "waiting on a purchase by %s that could not be confirmed; check that character's bags and"
    .. " mail"
L["AH_BUY_UNCONFIRMED_ELSEWHERE_UNNAMED"] = "waiting on another character's purchase that could not be confirmed; check that"
    .. " character's bags and mail"
-- ── The modern house's own words (AHBuy.lua, the commodity two-stage) ───────
--
-- A commodity purchase is two clicks with a server round trip between them, and each
-- sentence below is something that can happen in that gap: the quantity solve refusing,
-- the quote's own life (no price, not ready, moved, aged out), and the player's two
-- presses arriving out of order. AH_BUY_QUOTE_CHANGED shows BOTH numbers and waits for a
-- fresh press: the addon never confirms at a figure the player has not seen.
L["AH_BUY_OVER_CAP_ONLY"] = "nothing at or below your max price right now"
L["AH_BUY_NOTHING_REMAINING"] = "you have already bought everything this task asked for"
L["AH_BUY_QUOTE_UNAVAILABLE"] = "the game did not quote a price for that quantity"
L["AH_BUY_THROTTLE_NOT_READY"] =
    "the auction house is still busy; try again in a moment"
L["AH_BUY_QUOTE_CHANGED"] = "the price moved from %s to %s; check it before you confirm"
L["AH_BUY_QUOTE_CHANGED_UNNAMED"] = "the price changed; check it before you confirm"
L["AH_BUY_QUOTE_EXPIRED"] = "that quote expired; start the purchase again"
L["AH_BUY_LISTING_RECHECKING"] =
    "the price is above what your search showed; checking the listings again"
L["AH_BUY_QUANTITY_CHANGED"] =
    "the quantity changed, so the purchase was cancelled; start it again"
L["AH_BUY_NO_PURCHASE_STARTED"] = "there is no purchase waiting to be confirmed"
L["AH_BUY_RECEIPT_QUEUE_FULL"] =
    "there is no room to record this until the desktop app syncs; /reload, then try again"
L["AH_BUY_AWAITING_CONFIRMATION"] =
    "the last purchase is still being confirmed; press again in a moment"
L["AH_BUY_PURCHASE_FAILED"] = "the auction house did not complete that purchase"
L["AH_BUY_SOLD_FIRST"] = "somebody else bought that listing first; search again"
L["AH_BUY_SUPERSEDED"] = "another buy window took over this purchase; search again"

-- ── The four logistics sections (Logistics.lua) ─────────────────────────────
--
-- Four groups, in the order the surface uses them. The LOGISTICS_BLOCKED_* keys match the
-- words of BBB.WORKFLOW_ACTION_BLOCK_REASONS and BBB.WORKFLOW_RULE_BLOCK_REASONS one for one
-- (the locale tests check both directions).

L["LOGISTICS_BLOCKED_PLAN_STALE"] = "your task list is out of date; the next one from the desktop"
    .. " app can load on its own, or right away after a reload."
L["LOGISTICS_BLOCKED_SCHEMA_UNSUPPORTED"] =
    "the addon does not understand that task yet; update the addon."
L["LOGISTICS_BLOCKED_VALIDATION_FAILED"] =
    "that task failed the addon's checks, so it is not offered."
L["LOGISTICS_BLOCKED_ADAPTER_DISABLED"] =
    "this action is switched off in the addon."
L["LOGISTICS_BLOCKED_ADAPTER_UNSUPPORTED"] =
    "this version of WoW does not offer what that action needs."
L["LOGISTICS_BLOCKED_WRONG_GENERATION"] =
    "this auction house is not the one that task was built for."
L["LOGISTICS_BLOCKED_WRONG_REALM"] = "that task belongs to another realm."
L["LOGISTICS_BLOCKED_WRONG_CHARACTER"] = "that task belongs to another character."
-- The same refusal where the task names its character: %s is that character's name
-- as the task list gives it (a WoW Forever name has a first and a last part). A
-- fragment after the bar's title, so lower case, with its full stop.
L["LOGISTICS_NAMED_WRONG_CHARACTER"] = "that task belongs to %s."
L["LOGISTICS_BLOCKED_HOUSE_CLOSED"] = "the window that action needs is not open."
L["LOGISTICS_BLOCKED_IN_COMBAT"] = "not while you are in combat."
L["LOGISTICS_BLOCKED_CLIENT_REFUSED"] = "the game refused this, so do it yourself."
L["LOGISTICS_BLOCKED_THROTTLED"] =
    "the auction house is busy with another sweep; try again shortly."
L["LOGISTICS_BLOCKED_ACTION_FORBIDDEN"] =
    "the game does not let addons do this; do it yourself and this list updates."
L["LOGISTICS_BLOCKED_ACTION_BLOCKED"] =
    "the game blocked this; do it yourself and this list updates."
L["LOGISTICS_FRAME_CLOSED_BANK"] = "Open your bank to work through this list."
L["LOGISTICS_FRAME_CLOSED_MAILBOX"] = "Open a mailbox to work through this list."
L["LOGISTICS_FRAME_CLOSED_MERCHANT"] = "Open a merchant to work through this list."
L["LOGISTICS_FRAME_CLOSED_GENERIC"] = "The window this list needs is not open."
L["LOGISTICS_TITLE_BANK_CLOSED"] = "Bank closed"
L["LOGISTICS_TITLE_MAILBOX_CLOSED"] = "Mailbox closed"
L["LOGISTICS_TITLE_MAIL_WINDOW_HIDDEN"] = "Mail window hidden"
L["LOGISTICS_TITLE_MERCHANT_CLOSED"] = "Merchant closed"
L["LOGISTICS_STATE_LOADING"] = "Your task list's rows for this section are still coming in."
L["LOGISTICS_STATE_EMPTY"] = "Your task list has nothing for this section."
L["LOGISTICS_STATE_PLAN_EXPIRED"] = "Your task list has expired."
L["LOGISTICS_STATE_NO_PLAN_THIS_COMPUTER"] = "No task list on this computer. Task lists come"
    .. " from the desktop app."
-- Plain words for a version of WoW with no character upload lane (plain Classic Era):
-- "character sync lane" is the addon's own term, not the player's.
L["LOGISTICS_NO_SYNC_LANE"] = "Task lists are not available on this version of WoW."
L["LOGISTICS_ADAPTER_DISABLED"] = "This action is switched off in the addon."
L["LOGISTICS_NOT_VERIFIED_ON_THIS_CLIENT"] = "Nobody has confirmed this action on this version of WoW yet."
L["LOGISTICS_STATE_READY"] = "Ready."
L["LOGISTICS_STATE_BLOCKED"] = "%d of %d cannot start right now."
-- One task stopped before it finished: the first %d is the items done, the second the
-- items the task asked for (0 done is possible).
L["LOGISTICS_STATE_INTERRUPTED"] = "A task stopped at %d of %d items."
L["LOGISTICS_STATE_IN_FLIGHT"] = "In progress: %d of %d."
L["LOGISTICS_DESTROY_NONE_TITLE"] = "Nothing to destroy"
L["LOGISTICS_RELOAD"] = "Reload"
L["LOGISTICS_MOVES_FOOTER_ONE"] = "%d move"
L["LOGISTICS_MOVES_FOOTER_MANY"] = "%d moves"
L["LOGISTICS_MAIL_FOOTER_ONE"] = "%d to send"
L["LOGISTICS_MAIL_FOOTER_MANY"] = "%d to send"
L["LOGISTICS_VENDOR_FOOTER_ONE"] = "%d vendor task"
L["LOGISTICS_VENDOR_FOOTER_MANY"] = "%d vendor tasks"
L["LOGISTICS_DESTROY_FOOTER_ONE"] = "%d to destroy"
L["LOGISTICS_DESTROY_FOOTER_MANY"] = "%d to destroy"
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
L["LOGISTICS_REASON_MAIL_WINDOW_HIDDEN"] = "mail window hidden"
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
L["LOGISTICS_SKIP_ALWAYS"] = "Skip this item in every task"
L["LOGISTICS_SKIP_UNDO"] = "Stop skipping this item"
-- The skip press's hover, under its caption: "it" is the item the caption names, and
-- "Stop skipping this item" is LOGISTICS_SKIP_UNDO's press (use its translation).
L["LOGISTICS_SKIP_ALWAYS_TIP"] = "Skips it on this realm and faction until you press Stop skipping this item. Your own Warehouse rules still move it."
L["LOGISTICS_SKIP_TASK"] = "Skip this task"
L["LOGISTICS_SKIP_TASK_UNDO"] = "Stop skipping this task"
L["LOGISTICS_SKIPPED_TASK"] = "you skipped this task; it is offered again after a reload or the next task list."
L["LOGISTICS_GUIDED_MAIL_SET"] = "open the mailbox, attach all %d items listed above and send it yourself."
L["LOGISTICS_MAIL_CUT"] = "this window is too small to show the whole mail; make it taller to send from here."
L["LOGISTICS_MAIL_CHANGED"] = "this mail changed since you read it; nothing was sent. Pick its row again to read it as it is now."
L["LOGISTICS_MAIL_ROW_CHANGED"] = "Changed; the mail above now shows its current contents"
L["LOGISTICS_MARK_DONE"] = "Mark as done"
-- Chat lines after a refused "Skip this item in every task". A skip list is kept per realm
-- and faction. FULL: this one holds the most items allowed (%d); <item> is what the player
-- types in, as the list shows it. MARKETS_FULL: %d is the most skip lists kept, one per realm
-- and faction, so it counts lists, never realms; the command, typed on a realm and faction
-- with a list, empties that list and frees its place.
L["LOGISTICS_SKIP_FULL"] = "Your skip list is full (%d items). Type /bbb logistics unskip <item>."
L["LOGISTICS_SKIP_MARKETS_FULL"] = "All %d skip lists are in use. On a realm with one, type /bbb logistics unskip all."
L["LOGISTICS_PICK_A_ROW"] = "pick a row in the list to work it."
L["LOGISTICS_TITLE_NOTHING_SELECTED"] = "Nothing selected"
L["LOGISTICS_PICK_A_MAIL_ROW"] = "pick a row in the task list above to send it."
L["LOGISTICS_DONE_THIS_SESSION"] = "you finished this one; pick the next row."
L["LOGISTICS_MARKED_DONE"] = "you marked this task done; it is offered again after a reload or the next task list."
L["LOGISTICS_OUTCOME_MOVED"] = "the stack landed."
L["LOGISTICS_OUTCOME_NOT_MOVED"] = "the stack did not move."
L["LOGISTICS_OUTCOME_BOUGHT"] = "bought; it is in your bags."
L["LOGISTICS_OUTCOME_BOUGHT_PART"] = "bought; %d of %d still to buy."
L["LOGISTICS_OUTCOME_NOT_DESTROYED"] = "nothing was destroyed."
L["LOGISTICS_OUTCOME_SOLD"] = "%d sold; this list moves on."
L["LOGISTICS_OUTCOME_SOLD_PART"] = "sold; %d of %d still to sell."
L["LOGISTICS_OUTCOME_NOT_SOLD"] =
    "nothing has left your bags yet; sell it at the merchant, then press again."

-- ── Guided buying's surface (UI/Shopping.lua) ───────────────────────────────
--
-- Four render states and one closed status vocabulary. SHOP_PICK_A_TASK and the empty
-- list's sentences (SHOP_EMPTY_*) carry no figure: with nothing selected there is no
-- task to attribute one to. SHOP_NOT_SEARCHED likewise shows a selected task's identity
-- and quantity and no price. SHOP_CAP_LABEL says "each" because the cap is a per-unit
-- number beside a listing band that shows both a unit and a total.
L["SHOP_PICK_TITLE"] = "Nothing selected"
L["SHOP_PICK_A_TASK"] = "Pick an item in the list to buy it."
L["SHOP_SEARCH"] = "Search this item"
L["SHOP_COL_EACH"] = "Unit price"
L["SHOP_COL_TOTAL"] = "Total"
-- Over the listing band Buy next commits from: what its rows are, and %s the reading's
-- age in the one age form ("just now", "3 m ago").
L["SHOP_BAND_TITLE"] = "Listings at or under your max price · read %s"
-- The same caption over the listings of a Watch item with no max price.
L["SHOP_BAND_TITLE_ANY"] = "Listings · read %s"
L["SHOP_CAP_LABEL"] = "Max price each"
L["SHOP_NOT_SEARCHED"] = "Not searched yet."
L["SHOP_QTY_PROGRESS"] = "%d of %d"
L["SHOP_LIST_QTY"] = "%d/%d"
L["SHOP_STOCK_HAVE"] = "%d in your bags and bank"
L["SHOP_STATUS_WAITING"] = "Not searched"
L["SHOP_STATUS_SEARCHED"] = "Searched"
L["SHOP_STATUS_UNCONFIRMED"] = "Not confirmed"

-- ── The list run, the column choice and the two stock presses ───────────────
--
-- The run's words and its closed status vocabulary. No status word carries a figure: a
-- run leaves at most one task in flight, so a number on any other row would have no
-- action to attribute it to. SHOP_RUN_PACE is a measured average; this screen promises
-- no total. SHOP_REDUCE_REMAINING carries no number (the count sits on SHOP_STOCK_HAVE
-- beside it): it subtracts that count from SHOP_REMAINING. SHOP_ALREADY_STOCKED closes the task as a SKIP, never as a completion; its
-- caption shares no word with the bar's Skip press (UI_BTN_SKIP), which only passes on to
-- the next line, and it is not offered on a task bought in full.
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
L["SHOP_RUN_PACE"] = "About %s s per search"
L["SHOP_RUN_THROTTLED"] = "The auction house is limiting searches; the run resumes in %d seconds."
L["SHOP_RUN_THROTTLED_VISIT"] = "No searches left this visit. Close and reopen the auction house to continue."
-- A run stopped with no countdown where no visit budget binds (Retail and WoW Forever):
-- another search held the house, and the run waits for the player's next press.
L["SHOP_RUN_THROTTLED_BUSY"] = "The auction house is busy. Run the list again in a moment."
L["SHOP_RUN_DONE"] = "Every item on the list has been searched."
L["SHOP_REMAINING"] = "%d still wanted"
L["SHOP_REDUCE_REMAINING"] = "Subtract what I already have"
L["SHOP_ALREADY_STOCKED"] = "I have enough"
L["SHOP_COL_SELLER"] = "Seller"
L["SHOP_COL_HEADROOM"] = "Under max"
L["SHOP_COL_STACKS"] = "Stacks"
L["SHOP_TIME_SHORT"] = "under 30 min"
L["SHOP_TIME_MEDIUM"] = "30 min – 2 h"
L["SHOP_TIME_LONG"] = "2 – 12 h"
L["SHOP_TIME_VERY_LONG"] = "over 12 h"

-- ── The two acknowledgements (AHBuy.lua) ────────────────────────────────────
--
-- QUESTIONS rather than stops: an indivisible stack larger than the remainder, a cap past
-- its declared max age but inside the hard limit, and a max price the player did not type
-- that is far over the item's own figure or that nothing here prices. Each pair is a
-- question and its answer: the _WHY sentences name the lane's own figures, and the
-- captions say what pressing DOES ("Buy the whole stack anyway"), never "Confirm": the
-- press is not the purchase. In the max price questions "in-game" names the figure as the
-- player's own, beside a max price whose source line says it came from the task list;
-- each _WHY line holds no money and ends where the figure starts, which the _FIGURE line
-- under it carries, so the question keeps to the bar's two lines and no line end splits a
-- figure's coins. The max price itself stands on the cap line above the question.
L["SHOP_ACK_OVER_DELIVERY"] = "Buy the whole stack anyway"
L["SHOP_ACK_OVER_DELIVERY_WHY"] = "this listing has %d and you need %d more; buying it gets you the extra too."
L["SHOP_ACK_CAP_STALE"] = "Use this older max price anyway"
L["SHOP_ACK_CAP_STALE_WHY"] = "your max price was last updated %s; this task"
    .. " allows one up to %s old."
L["SHOP_ACK_CAP_OVER_HELD"] = "Use this high max price anyway"
L["SHOP_ACK_CAP_OVER_MARKET_WHY"] = "your max price is over %d times your in-game market value:"
L["SHOP_ACK_CAP_OVER_BUYOUT_WHY"] = "your max price is over %d times your in-game min buyout:"
L["SHOP_ACK_CAP_HELD_FIGURE"] = "%s (%s)."
L["SHOP_ACK_CAP_UNHELD"] = "Use this max price anyway"
L["SHOP_ACK_CAP_UNHELD_WHY"] = "the addon has no price for this item to"
    .. " compare your max price with:"
L["SHOP_ACK_CAP_UNHELD_FIGURE"] = "%s each."
-- The same question about a Watch item with no max price, where the listing's own price
-- is what the purchase is held to: the listing is far over the item's own figure, which
-- SHOP_ACK_CAP_HELD_FIGURE carries on the next line. The caption's press is not the
-- purchase; Buy next after it is.
L["SHOP_ACK_OFFER_OVER_HELD"] = "Buy at this price anyway"
L["SHOP_ACK_OFFER_OVER_MARKET_WHY"] = "this listing is over %d times your in-game market value:"
L["SHOP_ACK_OFFER_OVER_BUYOUT_WHY"] = "this listing is over %d times your in-game min buyout:"
-- The same question about a line of the player's own list with no max price, whose
-- stackable item is bought as one fill over the cheapest listings (Retail and WoW
-- Forever). One short clause each: %s is the dearest unit in that fill, an amount of gold,
-- silver and copper ("1g 10s 00c"), and %d the multiple (3). The figure it is over is the
-- item's own in-game market value or min buyout (on the pane above it, with its source and
-- age), or, where the addon holds neither, the cheapest unit of the same fill.
L["SHOP_ACK_FILL_OVER_MARKET_WHY"] = "up to %s each, over %d times your in-game market value."
L["SHOP_ACK_FILL_OVER_BUYOUT_WHY"] = "up to %s each, over %d times your in-game min buyout."
L["SHOP_ACK_FILL_SPREAD_WHY"] = "up to %s each, over %d times the cheapest listed."
-- The same, where an earlier press this session bought the item's cheaper units and stopped
-- before dearer ones: the first %s is the dearest unit of this fill, %d the multiple (3), and
-- the second %s the unit price that buying started at (an amount of gold, silver and copper).
L["SHOP_ACK_FILL_SPREAD_FROM_WHY"] = "up to %s each, over %d times the %s you started buying it at."
-- On the action bar's context line, after the same fill's quantity and total, before the
-- first press, where the fill spans more than one price: %s is its dearest unit. A few
-- words, in lower case.
L["SHOP_FILL_UP_TO"] = "up to %s each"
-- In its place where the press buys only the line's cheaper units, the next listing costing
-- at least the player's bait percent more: %d is how many more the line would take past
-- them and %s the unit price those start from (the next press shows them). A few words, in
-- lower case.
L["SHOP_FILL_REST"] = "%d more from %s"
-- The commodity two-stage's own line: the modern house charges for a QUOTE the server
-- returns, so the player reads this line and its money before the second press.
-- "quoted" rather than "buying": nothing has been bought yet. Between the two presses the
-- lane holds only its own ESTIMATE until the server answers, so the estimate line says
-- "estimated" and never "quoted". The no-clock form is for a game version with no quote
-- deadline to read; the ran-out form names a quote past its deadline, whose total the
-- action bar still shows. Each _ONE form is the same line for a purchase of one unit.
L["SHOP_QUOTE_SERVER"] = "%d units · the auction house quoted %s · %d s left"
L["SHOP_QUOTE_SERVER_ONE"] = "%d unit · the auction house quoted %s · %d s left"
L["SHOP_QUOTE_ESTIMATE"] = "%d units · estimated %s · the auction house has not quoted yet"
L["SHOP_QUOTE_ESTIMATE_ONE"] = "%d unit · estimated %s · the auction house has not quoted yet"
L["SHOP_QUOTE_NO_CLOCK"] = "%d units · the auction house quoted %s · the game does not say for how long"
L["SHOP_QUOTE_NO_CLOCK_ONE"] = "%d unit · the auction house quoted %s · the game does not say for how long"
L["SHOP_QUOTE_RAN_OUT"] = "%d units · the auction house quoted %s · that quote ran out"
L["SHOP_QUOTE_RAN_OUT_ONE"] = "%d unit · the auction house quoted %s · that quote ran out"
L["SHOP_QUOTE_WAITING"] = "waiting for the auction house to price this"
-- The search in flight, on the action bar's state line, and the press a wrong-page
-- stop offers: the page the player sees, counted from one.
L["SHOP_SEARCHING"] = "searching the auction house…"
L["SHOP_LOAD_PAGE"] = "Load page %d"
-- ── The warehouse family's write half (MoveAdapter.lua) ─────────────────────
--
-- One sentence per refusal the move adapter can answer, plus the guided-manual
-- instruction the shipped fallback shows.
L["MOVE_REFUSAL_PLAN_OUT_OF_DATE"] = "your task list is out of date; the next one from the desktop"
    .. " app can load on its own, or right away after a reload."
L["MOVE_REFUSAL_SCHEMA_UNSUPPORTED"] = "the addon does not understand that move yet; update the addon."
L["MOVE_REFUSAL_VALIDATION_FAILED"] = "that move failed the addon's checks, so it is not offered."
-- PLAN_INCONSISTENT: the task list moves one item from A to B and from B to A, so every move
-- on it is refused; its mail, vendor and destroy tasks are not affected.
L["MOVE_REFUSAL_PLAN_INCONSISTENT"] = "your task list moves the same item back and forth, so none"
    .. " of its moves will be made."
L["MOVE_REFUSAL_WRONG_REALM"] = "that move belongs to another realm."
L["MOVE_REFUSAL_WRONG_CHARACTER"] = "that move belongs to another character."
L["MOVE_REFUSAL_ADAPTER_DISABLED"] = "moving is switched off."
L["MOVE_REFUSAL_ADAPTER_UNSUPPORTED"] = "the game does not offer the call this move needs."
L["MOVE_REFUSAL_IN_COMBAT"] = "not while you are in combat."
L["MOVE_REFUSAL_LOCALLY_IGNORED"] = "you asked this addon to skip this item."
L["MOVE_REFUSAL_VARIANT_MISMATCH"] = "that slot no longer holds the item this move named."
L["MOVE_REFUSAL_ITEM_ABSENT"] = "that item is not where this move expected it."
L["MOVE_REFUSAL_QTY_SHORT"] = "that stack is too small: moving this many would dip"
    .. " into the amount you keep."
L["MOVE_REFUSAL_SLOT_LOCKED"] = "the game is still moving that stack; wait for it to land."
L["MOVE_REFUSAL_DESTINATION_FULL"] = "there is no room for it where it is going."
L["MOVE_REFUSAL_DESTINATION_REJECTS_ITEM"] = "that bank will not take this item."
L["MOVE_REFUSAL_DESTINATION_UNSUPPORTED"] = "the game has nowhere of that kind to move it to."
L["MOVE_REFUSAL_HOUSE_CLOSED"] = "open your bank to work through this list."
L["MOVE_REFUSAL_ACTION_FORBIDDEN"] = "the game does not let addons do this; drag it yourself and this list updates."
L["MOVE_REFUSAL_ACTION_BLOCKED"] = "the game blocked this; drag it yourself and this list updates."
L["MOVE_REFUSAL_CLIENT_REFUSED"] = "the game did not pick that stack up."
L["MOVE_REFUSAL_CURSOR_BUSY"] = "your cursor is holding something; put it down, then press again."
L["MOVE_REFUSAL_CURSOR_STUCK"] = "something was left on your cursor; it has been put back."
L["MOVE_REFUSAL_REVALIDATION_DIFF"] = "something changed since this was checked; look at the difference first."
L["MOVE_GUIDED_DRAG"] = "drag the stack yourself and this list moves on once the"
    .. " stack is in place."
-- ── The mail send lane (MailAdapter.lua) ────────────────────────────────────
--
-- One sentence per refusal the send lane can reach, so no click does nothing silently.
L["MAIL_SEND_BLOCK_ADAPTER_DISABLED"] = "sending mail is switched off."
L["MAIL_SEND_BLOCK_ADAPTER_UNSUPPORTED"] = "the game does not let this addon send mail."
L["MAIL_SEND_BLOCK_MAILBOX_CLOSED"] = "open a mailbox first."
L["MAIL_SEND_BLOCK_WINDOW_HIDDEN"] = "the game's mail window is not on screen."
-- What holds a mail made in the game back: letters are still being taken out of the mailbox, or the
-- game's own Send tab holds a name, text or items of the player's, which the game would empty.
L["MAIL_SEND_BLOCK_INBOX_BUSY"] = "your mail is still being opened."
L["MAIL_SEND_BLOCK_LETTER_UNFINISHED"] = "the game's Send tab holds a letter you began; send or clear it first."
L["MAIL_SEND_BLOCK_IN_COMBAT"] = "not while you are in combat."
L["MAIL_SEND_BLOCK_VALIDATION_FAILED"] = "this task is not sendable."
L["MAIL_SEND_BLOCK_PLAN_OUT_OF_DATE"] = "your task list is out of date; the next one from the"
    .. " desktop app can load on its own, or right away after a reload."
L["MAIL_SEND_BLOCK_ITEM_IGNORED"] = "this mail holds an item you skip in every task, so nothing is sent."
-- The sender, not the recipient: another of the player's own characters is the one to send it.
L["MAIL_SEND_BLOCK_WRONG_CHARACTER"] = "another of your characters is meant to send this mail."
-- The same where the task names that character: %s is the character's name as the task list
-- gives it (a WoW Forever name has a first and a last part). Longer than the line above by the
-- name alone.
L["MAIL_SEND_BLOCK_WRONG_CHARACTER_NAMED"] = "%s is meant to send this mail."
L["MAIL_SEND_BLOCK_MONEY_UNSUPPORTED"] = "it carries gold or cash on delivery; send it from the mailbox."
L["MAIL_SEND_BLOCK_ATTACHMENTS_OVER_CAP"] =
    "this mail needs more attachment slots than the mailbox has."
L["MAIL_SEND_BLOCK_RECIPIENT_INCOMPATIBLE"] = "you cannot mail that character from here."
L["MAIL_SEND_BLOCK_RECIPIENT_UNVERIFIED"] =
    "this addon has never seen that character; allow the name with /bbb logistics allow <name>."
-- A recipient named on a realm the sender is not known to be on: a name alone allows a
-- character on the sender's own realm only, so the name is allowed with its realm. %s is
-- the recipient as the plan spells it, name and realm, so the command can be typed as printed.
L["MAIL_SEND_BLOCK_RECIPIENT_UNVERIFIED_REALM"] = "that character may be on another realm; allow"
    .. " the name and realm with /bbb logistics allow %s."
L["MAIL_SEND_BLOCK_COD_NOT_CLEARABLE"] =
    "the game would not clear the mail's payment fields."
L["MAIL_SEND_BLOCK_ITEM_ABSENT"] = "that item is not in your bags."
L["MAIL_SEND_BLOCK_QTY_SHORT"] = "your bags hold fewer than this mail needs."
L["MAIL_SEND_BLOCK_STACK_UNSPLIT"] = "your stacks do not add up to exactly what this mail needs, so split one."
L["MAIL_SEND_BLOCK_VARIANT_MISMATCH"] =
    "the stack in that slot is a different version of the item."
L["MAIL_SEND_BLOCK_VARIANT_UNRESOLVED"] =
    "the game has not said yet which version of that item this is."
L["MAIL_SEND_BLOCK_VARIANT_UNADDRESSABLE"] =
    "this version of the item cannot be mailed from here; attach it by hand."
L["MAIL_SEND_BLOCK_CURSOR_STUCK"] =
    "your cursor was holding something; nothing was attached."
L["MAIL_SEND_BLOCK_STAGING_REFUSED"] =
    "the game will not let the addon attach items; drag them in yourself."
L["MAIL_SEND_BLOCK_STAGING_MISMATCH"] = "the mail window holds other items, so nothing was sent."
L["MAIL_SEND_BLOCK_SEND_IN_FLIGHT"] = "a mail is already on its way; wait for it to finish."
L["MAIL_SEND_BLOCK_REVALIDATION_DIFF"] =
    "this mail changed since you read it; nothing was sent."
L["MAIL_SEND_BLOCK_SEND_FAILED"] = "the game refused this mail."
L["MAIL_SEND_BLOCK_CLIENT_REFUSED"] = "the game refused this mail."
L["MAIL_SEND_BLOCK_ACTION_BLOCKED"] =
    "the game blocked this action; it may not be allowed here."
L["MAIL_SEND_BLOCK_ACTION_FORBIDDEN"] = "the game makes you send this mail yourself."
L["MAIL_SEND_GUIDED"] = "attachments staged and checked; click Send on the mailbox"
L["MAIL_SEND_OUTCOME_CONFIRMED"] = "the mail was sent"
L["MAIL_SEND_OUTCOME_FAILED"] = "the mail was not sent"
L["MAIL_SEND_OUTCOME_CANCELLED"] = "you declined the game's confirmation; the mail was not sent"
L["MAIL_SEND_SECURE_CONFIRM"] = "the game is asking you to confirm this mail; answer its own dialog"
L["MAIL_SEND_OUTCOME_UNKNOWN"] =
    "the game never said whether the mail went; check your mailbox"
L["MAIL_SEND_TRY_AGAIN"] = "Try sending again"
-- ── The vendor family's two arms (VendorAdapter.lua) ────────────────────────
--
-- One sentence per refusal either arm can answer, plus the two guided-manual
-- instructions. The sell arm's guided form is the shipped shape, not an error: the
-- player makes the sale in Blizzard's own window.
L["VENDOR_REFUSAL_PLAN_OUT_OF_DATE"] = "your task list is out of date; the next one from the"
    .. " desktop app can load on its own, or right away after a reload."
L["VENDOR_REFUSAL_SCHEMA_UNSUPPORTED"] = "the addon does not understand that vendor row yet; update the addon."
L["VENDOR_REFUSAL_VALIDATION_FAILED"] = "that vendor task failed the addon's checks, so it is not offered."
L["VENDOR_REFUSAL_WRONG_REALM"] = "that row belongs to another realm."
L["VENDOR_REFUSAL_WRONG_CHARACTER"] = "that row belongs to another character."
L["VENDOR_REFUSAL_ADAPTER_DISABLED"] = "vendoring is switched off."
L["VENDOR_REFUSAL_ADAPTER_UNSUPPORTED"] = "the game does not offer the call this row needs."
L["VENDOR_REFUSAL_IN_COMBAT"] = "not while you are in combat."
L["VENDOR_REFUSAL_LOCALLY_IGNORED"] = "you asked this addon to skip this item."
L["VENDOR_REFUSAL_HOUSE_CLOSED"] = "open a merchant to work through this list."
-- The record queue is full: it frees once the desktop app has collected what is waiting
-- (read at a /reload or logout) and synced, not at the reload itself.
L["VENDOR_REFUSAL_THROTTLED"] = "there is no room to record this; /reload or log out, then try again once the desktop app has synced."
L["VENDOR_REFUSAL_ITEM_ABSENT"] = "that item is not where this row expected it."
L["VENDOR_REFUSAL_VARIANT_MISMATCH"] = "that slot no longer holds the item this row named."
L["VENDOR_REFUSAL_VARIANT_UNRESOLVED"] = "the game will not say which item that is."
L["VENDOR_REFUSAL_QTY_SHORT"] = "there is not that much of it here."
L["VENDOR_REFUSAL_SLOT_LOCKED"] = "the game is still moving that stack; wait for it to land."
L["VENDOR_REFUSAL_VALUE_CHANGED"] = "this item is now worth more than your task list's limit for vendoring it."
L["VENDOR_REFUSAL_QUOTE_UNAVAILABLE"] = "the game has not said what that is worth yet."
L["VENDOR_REFUSAL_EXTENDED_COST"] = "that one costs currency rather than gold."
L["VENDOR_REFUSAL_CAP_EXCEEDED"] = "that costs more than your max price."
L["VENDOR_REFUSAL_INSUFFICIENT_FUNDS"] = "you cannot afford that."
L["VENDOR_REFUSAL_ACTION_FORBIDDEN"] = "the game does not let addons do this; buy it yourself and this list updates."
L["VENDOR_REFUSAL_ACTION_BLOCKED"] = "the game blocked this; buy it yourself and this list updates."
L["VENDOR_REFUSAL_CLIENT_REFUSED"] = "the game did not make that purchase."
L["VENDOR_REFUSAL_CALL_REFUSED_UNATTRIBUTED"] = "the game did nothing and gave no reason; buy it yourself and this list updates."
L["VENDOR_REFUSAL_REVALIDATION_DIFF"] = "something changed since this was checked; look at the difference first."
L["VENDOR_GUIDED_BUY"] = "buy it from the merchant yourself; this list moves on once it is in your bags."
L["VENDOR_GUIDED_BUY_ONE"] = "buy %d from the merchant yourself; this list moves on once it is in your bags."
L["VENDOR_GUIDED_BUY_MANY"] = "buy %d from the merchant yourself; this list moves on once they are in your bags."
L["VENDOR_GUIDED_SELL"] = "sell it at the merchant yourself; this list moves on once it is sold."
L["VENDOR_REFUSAL_SALE_DISABLED"] = "selling is switched off."
L["VENDOR_REFUSAL_SALE_UNSUPPORTED"] = "not available here; right-click the item in your bags."
L["VENDOR_REFUSAL_SALE_HOUSE_CLOSED"] = "selling works only on the merchant's Merchant"
    .. " tab, with repair mode off."
-- After "Not done:" on the merchant dock's bar, when Sell or Sell all was pressed while the
-- game's merchant window showed its Buyback tab. "Merchant" and "Buyback" are the names of
-- that window's two tabs in the game. Nothing was sold; the press works again once the
-- player is back on the Merchant tab.
L["VENDOR_REFUSAL_SALE_BUYBACK_TAB"] = "the merchant window is on its Buyback tab."
    .. " Click its Merchant tab first."
-- The same line when the player's cursor was in the merchant's repair mode (the hammer).
-- Nothing was sold; the press works again once repair mode is off.
L["VENDOR_REFUSAL_SALE_REPAIR_MODE"] = "repair mode is on. Turn repair mode off first."
L["VENDOR_REFUSAL_SALE_OTHER_WINDOW"] = "close the other window first."
L["VENDOR_REFUSAL_SALE_CURSOR"] = "clear your cursor first."
L["VENDOR_REFUSAL_SALE_COUNT"] = "the stack size changed; check the difference."
L["VENDOR_REFUSAL_SALE_VALUE"] = "the merchant's price changed; check the difference."
L["VENDOR_REFUSAL_SALE_NOT_SOLD_HERE"] = "no longer on this list; check your bags."
L["VENDOR_REFUSAL_SALE_IN_FLIGHT"] = "wait for the last sale or purchase."
L["VENDOR_REFUSAL_SALE_BLOCKED"] = "the game blocked the addon's sale;"
    .. " right-click the item in your bags."
L["VENDOR_REFUSAL_SALE_SILENT"] = "the game did nothing; right-click the item in your bags."
-- After "Not done:" when the game took a pressed sale and did not make it: the stack named
-- on the bar's line is still in the bags, and a right-click there sells it by hand.
L["VENDOR_REFUSAL_SALE_FAILED"] = "the game did not sell this stack. Right-click it in your bags."
L["VENDOR_REFUSAL_SALE_UNKNOWN"] = "check your bags before pressing again."
L["VENDOR_GUIDED_SALE"] = "right-click it in your bags to sell it."
-- ── The crafting section (Crafting.lua) ─────────────────────────────────────
--
-- The section's heading and its three tabs, the queue states, the row words, and the
-- confirm pane's field labels plus the legend line every rendered figure carries. The
-- refusal sentences are the shared ones and are not repeated here.
L["CRAFT_HEADING"] = "Crafting"
L["CRAFT_HEADING_TAB"] = "Crafting · %s"
L["CRAFT_TAB_QUEUE"] = "Queue"
L["CRAFT_TAB_GATHER"] = "Gather"
L["CRAFT_TAB_MATERIALS"] = "Materials"
-- Crafting's tab for Merchant's Favor (WoW Forever): the Waylaid Crates by what each Favor costs,
-- and the Craftsman's Writs. One word, the currency's own short name.
L["CRAFT_TAB_FAVOR"] = "Favor"
L["CRAFT_STATE_NO_PLAN"] =
    "No task list is loaded. Reload once the desktop app has fetched one."
L["CRAFT_STATE_NO_TASKS"] = "Your task list has no crafts."
L["CRAFT_STATE_ADAPTER_OFF"] = "Crafting is switched off in the addon."
-- Printed by /bbb craft where no in-game check is recorded for this version of WoW; the
-- window never says it, since it switches nothing off.
L["CRAFT_STATE_NOT_VERIFIED"] = "Crafting is not confirmed on this version of WoW yet."
L["CRAFT_STATE_WINDOW_CLOSED"] = "Open a profession window to craft from this list."
-- CRAFT_STATE_WINDOW_CLOSED's twin while the Professions window is on screen with no
-- profession open (WoW Forever opens it on its overview), and the rows' Status word.
L["CRAFT_STATE_PICK_PROFESSION"] =
    "In the Professions window, click one of your professions to craft from this list."
L["CRAFT_STATUS_PICK_PROFESSION"] = "Pick a profession"
L["CRAFT_STATE_BLOCKED"] = "%d of %d cannot start yet."
L["CRAFT_STATE_BLOCKED_BECAUSE"] = "%d of %d cannot start yet: %s"
L["CRAFT_STATE_READY"] = "%s is open."
-- The Queue tab's title row: crafts queued (the Queued cells summed), then the crafts the
-- bags cover now, each material counted once, as CRAFT_QUEUE_READY and the nav badge count.
L["CRAFT_FOOTER"] = "%d queued · %d ready"
L["CRAFT_STATUS_READY"] = "Ready"
-- A queue row's Status cell: how many of the recipe's materials (kinds, not units) the
-- bags hold too few of. "Short N" on the other tabs counts units of one item, so this
-- names materials; CRAFT_STATUS_SHORT_ONE is the count of one.
L["CRAFT_STATUS_SHORT"] = "%d materials short"
-- The same cell where everything the recipe is short of is something the player makes first: the row
-- above it is that part's own ("15 Bolt of Mageweave"). "Parts" are the made materials a craft takes,
-- as bolts are of a shirt. As short as the English: a list cell.
L["CRAFT_STATUS_PARTS"] = "Make parts first"
L["CRAFT_STATUS_WRONG_PROFESSION"] = "Wrong profession"
L["CRAFT_STATUS_NO_WINDOW"] = "Window closed"
L["CRAFT_STATUS_BLOCKED"] = "Blocked"
L["CRAFT_STATUS_DONE"] = "Done"
L["CRAFT_STATUS_OTHER_CHARACTER"] = "Other character"
L["CRAFT_STATUS_OTHER_REALM"] = "Other realm"
L["CRAFT_STATUS_SWITCHED_OFF"] = "Switched off"
L["CRAFT_STATUS_BY_HAND"] = "Craft by hand"
L["CRAFT_STATUS_REFUSED"] = "Game refused"
L["CRAFT_STATUS_STALE"] = "List out of date"
L["CRAFT_STATUS_UNREADABLE"] = "Unreadable"
L["CRAFT_STATUS_IN_COMBAT"] = "In combat"
L["CRAFT_STATUS_NOT_LISTED"] = "Not listed"
L["CRAFT_BLOCKED_GENERIC"] = "this craft cannot start yet."
-- A plan task assigned to another of the player's characters, named (%s), in the queue's
-- pane: the row beside it names the character too.
L["CRAFT_BLOCKED_WRONG_CHARACTER_NAMED"] = "that task belongs to %s."
L["CRAFT_ITEM_PENDING"] = "loading…"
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
    "this recipe is made in the profession window; this list cannot craft it."

-- The Gather tab. Counters and words only: this tab renders no money in any
-- state, so nothing here formats one. The "no plan" sentence is deliberately
-- absent — the queue's already ships and the tab consumes it, rather than
-- offering a translator two spellings of one fact.
L["CRAFT_GATHER_NO_TASKS"] = "Your task list has nothing to gather."
L["CRAFT_GATHER_EMPTY_TITLE"] = "Nothing to gather"
-- The first %d is the gather tasks on the task list the addon cannot act on (another
-- realm's, switched off, not offered in this version of WoW), the second all gather tasks.
-- Selecting a blocked row shows its own reason under the list.
L["CRAFT_GATHER_BLOCKED"] = "%d of %d gather tasks are blocked. Select one to see why."
L["CRAFT_GATHER_PROGRESS"] = "%d of %d gathered."
L["CRAFT_GATHER_FOOTER"] = "%d to gather · %d done"
L["CRAFT_GATHER_STATUS_DONE"] = "Done"
L["CRAFT_GATHER_STATUS_SHORT"] = "Short %d"
L["CRAFT_GATHER_ITEM_UNKNOWN"] = "unreadable row"
L["CRAFT_GATHER_VIA_NONE"] = "no source given"
L["CRAFT_GATHER_MARK_DONE"] = "Mark as done"
L["CRAFT_GATHER_MARK_UNDONE"] = "Clear tick"
L["CRAFT_GATHER_NO_SELECTION"] = "Select a row to tick it off."

-- The Materials tab: the local bill of materials, counters, item names and locations
-- only, never money. The empty state is its own sentence: CRAFT_STATE_WINDOW_CLOSED is
-- about the window being shut now, this one about a game that has never shown the addon
-- a recipe.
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
L["CRAFT_BOM_FOOTER"] = "%d recipes · %d you can make"
L["CRAFT_BOM_FOOTER_ONE"] = "%d recipe · %d you can make"
-- Crafting, Recipes tab, Known view (Retail and WoW Forever): the row over the list. The profit
-- floor's words beside its money box (keep short) and the box's hover; the presses that put back
-- the recipes the floor leaves off and the ones the player hid (%d how many; "Show" and "Show
-- all" say what the press does); and the hidden press's hover head, over the recipes' names.
L["CRAFT_BOM_MIN_PROFIT"] = "Min profit"
L["CRAFT_BOM_MIN_PROFIT_HINT"] = "Recipes making less per craft leave the list."
L["CRAFT_BOM_UNDER"] = "%d under · Show"
L["CRAFT_BOM_HIDDEN"] = "%d hidden · Show all"
-- Recipes tab, a tick at the right end of the Min profit row: the list then keeps only the recipes the bags
-- cover now; %d how many those are. It shares its row with that box and two presses: keep it short.
L["CRAFT_BOM_MAKEABLE"] = "Only what I can make (%d)"
-- The same tick where the row is narrow; its hover then says the line above.
L["CRAFT_BOM_MAKEABLE_SHORT"] = "Can make (%d)"
L["CRAFT_BOM_HIDDEN_HEAD"] = "Hidden recipes"
-- Where the row cannot hold the two presses' whole clauses, each says its count alone; the
-- floor's press then says on hover what it does.
L["CRAFT_BOM_UNDER_SHORT"] = "%d under"
L["CRAFT_BOM_HIDDEN_SHORT"] = "%d hidden"
L["CRAFT_BOM_UNDER_HINT"] = "Clears the min profit."
-- The selected recipe's detail: the press at its heading's right end that takes the recipe off
-- the list, and the sentence a refused press leaves under the detail. Short.
L["CRAFT_BOM_HIDE"] = "Hide"
L["CRAFT_BOM_HIDE_FULL"] = "Your hidden list is full."
L["CRAFT_BOM_HIDE_UNREADABLE"] = "Your hidden recipes could not be read."
-- The Known list's title where the floor and the hidden recipes leave it no row.
L["CRAFT_BOM_FILTERED_TITLE"] = "Nothing left to show"
-- The selected recipe's detail: the line naming when its cooldown ends, "Ready" or "Ready in"
-- the time left (%s, "3 h 20 m" in the game's own units).
L["CRAFT_COOLDOWN"] = "Cooldown"
L["CRAFT_COOLDOWN_READY"] = "Ready"
L["CRAFT_COOLDOWN_IN"] = "Ready in %s"
-- Crafting, Queue tab (Retail and WoW Forever): the totals line's name for what the player's own
-- queued crafts bring, after the materials' "To buy"; "Loss" where they bring less than nothing.
L["CRAFT_QUEUE_TOTAL_PROFIT"] = "Profit"
L["CRAFT_QUEUE_TOTAL_LOSS"] = "Loss"
L["CRAFT_BOM_SHORT"] = "Short %s"
L["CRAFT_BOM_SHORT_ENTRY"] = "%d × %s"
L["CRAFT_BOM_MATS_UNREADABLE"] = "the game did not list what this takes."
L["CRAFT_BOM_NO_SELECTION"] = "Select a recipe to see its materials and costs."
L["CRAFT_BOM_SHOP"] = "Shop this"
-- The local craft lane: a quantity stepper and a Craft next button over the client's own
-- list. One confirmation performs one batch, so CRAFT_BOM_MAKE_CAPPED says when the
-- stepper asks for more than one press makes.
L["CRAFT_BOM_MAKE"] = "Make %d"
L["CRAFT_BOM_MAKE_CAPPED"] = "Make %d · each press makes %d"
L["CRAFT_BOM_CRAFT_NONE"] =
    "select a recipe the game listed the materials for."
-- The two prerequisite rows. `withdraw` is stock this character can walk to and
-- `retrieve` is stock only another character can reach, so the second names the
-- holder and the first deliberately does not.
L["CRAFT_BOM_WITHDRAW"] = "withdraw %d from your %s"
L["CRAFT_BOM_RETRIEVE"] = "retrieve %d from %s's %s"
-- The six locations a prerequisite row can name, the guild bank and the mailbox
-- included.
L["CRAFT_BOM_LOC_BAGS"] = "bags"
L["CRAFT_BOM_LOC_BANK"] = "bank"
L["CRAFT_BOM_LOC_REAGENT_BANK"] = "reagent bank"
L["CRAFT_BOM_LOC_WARBAND_BANK"] = "warband bank"
L["CRAFT_BOM_LOC_MAIL"] = "mailbox"
L["CRAFT_BOM_LOC_GUILD_BANK"] = "guild bank"

-- ── The craft adapter (CraftAdapter.lua) ────────────────────────────────────
--
-- The refusals this family owns: the codes the shared sentences do not cover, plus the
-- shared words whose sentence names another lane's fact, and the word for a cast the
-- game stopped. Each names what the player can do about it.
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
-- Three stops with a sentence of their own (BBB:CraftStopText): the game's list narrowed
-- by a search or a collapsed category, a recipe with a quality or optional slot this lane
-- cannot fill, and a material the bags hold too few of (count carried, the item, count
-- needed), or the bags and banks together where the craft draws on the banks.
L["CRAFT_BLOCKED_ROW_NOT_LISTED"] =
    "the profession window is not listing this recipe; clear its search or open its category."
L["CRAFT_BLOCKED_UNPINNED_SLOT"] = "this recipe has a material choice (a quality or an"
    .. " optional material); craft it in the profession window."
L["CRAFT_BLOCKED_MATERIAL_SHORT"] = "you carry %d %s; this craft needs %d."
L["CRAFT_BLOCKED_MATERIAL_SHORT_BANKS"] = "you have %d %s in your bags and banks; this craft needs %d."
-- The Recipes tab's press: it crafts the recipe on screen, so it is not "Craft next".
L["CRAFT_PRESS_CRAFT"] = "Craft"
-- The press that stands in a craft press's place while its profession window is not open
-- (the Recipes tab and the Leveling page; Retail and WoW Forever): its caption and hover,
-- each naming the profession. Then the Leveling page's Craft press, which always crafts the
-- route's current step whichever row is selected ("Craft next step"; the step banner's says
-- CRAFT_PRESS_CRAFT): its hover, the batch it makes (the first %s is "3 crafts of X", a side
-- craft's naming the step after it), the one clause the bar says where a batch it started was
-- stopped at the step's end, and (_BY_HAND) what the player does once the game refused the craft
-- to addons: a clause after the bar's "Your move", the step banner's whole line.
L["CRAFT_OPEN_PROFESSION"] = "Open %s"
L["CRAFT_OPEN_PROFESSION_HINT"] = "Opens your %s window."
L["CRAFT_LEVEL_CRAFT_NEXT"] = "Craft next step"
L["CRAFT_LEVEL_CRAFT_MAKES"] = "Makes %s now."
L["CRAFT_LEVEL_CRAFT_MAKES_FIRST"] = "Makes %s now, needed first for %s."
L["CRAFT_LEVEL_STOPPED_STEP"] = "Crafting stopped at %d, the step's last point."
L["CRAFT_LEVEL_STOPPED_RANK"] = "Crafting stopped at %d: train the next rank."
L["CRAFT_LEVEL_STOPPED_END"] = "Crafting stopped at %d, the route's end."
L["CRAFT_LEVEL_CRAFT_BY_HAND"] = "craft it in the profession window."
L["CRAFT_BLOCKED_THROTTLED"] =
    "wait for the last craft to finish, then press again; if this keeps showing, reload."
L["CRAFT_BLOCKED_HOUSE_CLOSED"] = "open the profession window this craft needs."
-- The window shows a linked, guild or crafting-order book: another player's recipes.
L["CRAFT_BLOCKED_FOREIGN_BOOK"] =
    "this is another player's recipe book; open your own profession window."
L["CRAFT_BLOCKED_CLIENT_REFUSED"] = "the game refused that craft call; nothing was made."
L["CRAFT_BLOCKED_CAST_FAILED"] =
    "the game stopped that craft, so nothing was made; its own message says why."
-- Enable is the guided row's press that lets the addon try its craft press again
-- (UI_CONFIRM_TRY_ENABLE's "Enable Craft next"); /bbb craft reset does the same.
L["CRAFT_BLOCKED_LATCHED"] = "the game refused a craft call this session; press Enable on the"
    .. " bar to try once more, or type /bbb craft reset."
-- CRAFT_BLOCKED_LATCHED where no Enable press is offered: after the game's refusal it stays
-- hidden until a reset, and /bbb craft prints this with no bar at all. The recipe can still
-- be crafted by hand in the game's profession window; /bbb craft reset (a command, never
-- translated) lets the addon try its craft call again without a reload.
L["CRAFT_BLOCKED_LATCHED_RELOAD"] = "the game refused a craft call this session; craft it in the"
    .. " profession window, or type /bbb craft reset to let the addon try again."
-- The `/bbb craft` ladder and its one action, `/bbb craft reset`. The latch is
-- session state a player clears deliberately, so both halves of clearing it are
-- said: what set it (the game refusing a craft call, never the refusal's token), and
-- that there was nothing to clear. The ladder states a standing latch in
-- CRAFT_BLOCKED_LATCHED's own words.
L["CRAFT_LATCH_CLEARED"] = "Crafting is allowed again; the game had refused a craft call"
    .. " this session."
L["CMD_CRAFT_LATCH_NONE"] = "Nothing to reset: the game has not refused a craft this session."
L["CRAFT_PROFESSION_NOT_OPEN"] = "Open a profession window first."
L["CRAFT_UNSUPPORTED_CLIENT"] = "this version of WoW has no crafting call the addon can make; craft it in the profession window."
L["CMD_CRAFT_UNAVAILABLE"] = "Crafting is not available here."
-- The batch the confirmation will make. It says the number even when it is one: the cast
-- ceiling is per game version.
L["CRAFT_BATCH_SIZE"] = "This press makes %d."
-- The `/bbb craft` ladder, where the window does not open: which game window recipes are
-- read from and crafts are made through (the Professions window of Retail and WoW
-- Forever, the trade skill window of Classic, the separate enchanting window of the
-- oldest clients), and whether crafting from the player's list is on. GUIDED: the game
-- refused the addon's craft this session, so the player crafts in the profession window.
L["CMD_CRAFT_READS_MODERN"] = "Recipes are read from the Professions window."
L["CMD_CRAFT_READS_LEGACY"] = "Recipes are read from the trade skill window."
L["CMD_CRAFT_READS_CRAFT"] = "Recipes are read from the enchanting window."
L["CMD_CRAFT_WRITES_MODERN"] = "Crafts are made through the Professions window."
L["CMD_CRAFT_WRITES_LEGACY"] = "Crafts are made through the trade skill window."
L["CMD_CRAFT_WRITES_CRAFT"] = "Crafts are made through the enchanting window."
L["CMD_CRAFT_STATE_ON"] = "Crafting from your list is on."
L["CMD_CRAFT_STATE_GUIDED"] = "Crafting from your list is off for this session. Craft in the"
    .. " profession window."
L["CMD_CRAFT_STATE_OFF"] = "Crafting from your list is switched off."

-- ── The two auctioning slash arms (Core.lua) ────────────────────────────────
--
-- The lines only chat has to give: a ready queue, a shut auction house, a sweep that
-- started, a read the addon could not make, and the line for a resolver that answered
-- nothing. The section states, the cancel lane's refusals and the shared reasons have
-- their own keys. The "could not be read" sentences never guess a state.
L["CMD_AUCTIONING_READY"] = "Your post queue is ready; open the auction house to work it."
L["CMD_AUCTIONING_UNAVAILABLE"] = "The post queue could not be read here."
L["CMD_CANCELSCAN_CLOSED"] = "Open the auction house first. The cancel scan reads the listings in front of you."
L["CMD_CANCELSCAN_STARTED"] = "Checking your own listings against the market."
L["CMD_CANCELSCAN_UNAVAILABLE"] = "The cancel scan did not start, and the reason could not be read."

-- ── The two record read-outs: /bbb ledger and /bbb dashboard (Core.lua) ─────
--
-- A chat vocabulary, shorter than the two sections' own (chat wraps a long line with no
-- hierarchy). The one string shared with the sections is the negative sign's word
-- (UI_LEDGER_NET_DOWN). Every figure here is the player's OWN money; none is market
-- data.
L["CMD_LEDGER_FIGURES"] =
    "everything kept — sales %s · purchases %s · fees %s · net %s"
-- The row count and the retention, each a whole counted phrase singular at one (Core.lua
-- BBB:ListingPhrase's rule): the first %s is CMD_LEDGER_ROW_ONE/_MANY, the last
-- CMD_LEDGER_DAY_ONE/_MANY, and the %d between them is the store's capacity, the most rows
-- it keeps (a limit, never a total the rows were kept from).
L["CMD_LEDGER_ROWS"] = "%s kept (limit %d), each for up to %s"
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
-- NO_CLOCK: invoices from the mail (sales and purchases) left out of the ledger, the
-- Ledger window's UI_LEDGER_FAULT_NO_CLOCK_MANY fact in chat.
L["CMD_LEDGER_FAULT_NO_CLOCK"] =
    "%d invoices went unrecorded because the server clock did not answer"
L["CMD_LEDGER_FAULT_NO_CLOCK_ONE"] =
    "%d invoice went unrecorded because the server clock did not answer"
L["CMD_LEDGER_FAULT_ARITY"] =
    "%d mails reported an invoice that cannot be read — /bbb probe has the detail"
L["CMD_LEDGER_FAULT_ARITY_ONE"] =
    "%d mail reported an invoice that cannot be read — /bbb probe has the detail"
-- FAULT_TEMP: the game's temporary "Sale Pending" mail, which comes when an auction sells
-- and before the mail that brings its gold. The sale is recorded once, from that later mail,
-- so the first is skipped on purpose. %d counts the times a mail pass met one this session
-- (the same mail again on every pass), not distinct mails. Name the mail as your client's
-- mail subject names it. The second sentence says no sale is lost by the skip: each is
-- still recorded when its gold arrives, in the later mail (UI_LEDGER_FAULT_TEMP_MANY's words).
L["CMD_LEDGER_FAULT_TEMP"] = "Sale Pending mails were skipped %d times this session. Sales are"
    .. " still recorded when the gold arrives."
L["CMD_LEDGER_FAULT_TEMP_ONE"] = "%d Sale Pending mail was skipped so its sale is not recorded twice"
-- Every time a mail pass read a sale invoice and the store refused it, whatever the cause
-- (no store to land in, a cell out of contract, an unreadable expiry, no free ordinal): a
-- sale the figures above leave out, so the clean line below never prints over one. A
-- refused invoice is never marked seen, so every later pass counts it again: the figure
-- is attempts, not invoices.
L["CMD_LEDGER_FAULT_REFUSED"] =
    "%d attempts to record a sale invoice failed this session"
L["CMD_LEDGER_FAULT_REFUSED_ONE"] =
    "%d attempt to record a sale invoice failed this session"
L["CMD_LEDGER_INVOICE_CLOSED"] =
    "The game does not report sale invoices, so no sale is booked from mail."
L["CMD_LEDGER_FAULTS_NONE"] = "Nothing the game reported went unrecorded."
L["CMD_LEDGER_FAULTS_UNREAD"] =
    "No mailbox has been read yet, so nothing is known about sale invoices."
-- THREE consent states, not two: a lane the desktop has never spoken about is not one
-- the player switched off, and neither may read "granted". The granted state names the
-- lane, not where its entries go.
-- "Your own sales and purchases" is the desktop app's own setting, under Settings >
-- Characters and gold; keep it in English as the app shows it.
L["CMD_LEDGER_SHARING_ON"] = "Your own sales and purchases is on in the desktop app."
L["CMD_LEDGER_SHARING_OFF"] = "These entries stay on this computer. Your own sales and"
    .. " purchases is off in the desktop app's Settings, under Characters and gold."
L["CMD_LEDGER_SHARING_UNKNOWN"] = "The desktop app has not said whether Your own sales and"
    .. " purchases is on, so nothing leaves this computer."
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
-- The Gold tile's "%d of %d characters" (UI_DASH_KPI_CHARS_OF) in chat: the figure sums
-- only the characters whose balance was read, of how many there are.
L["CMD_DASHBOARD_GOLD_OF"] = "gold: %s across %d of %d characters on this game version"
L["CMD_DASHBOARD_GOLD_NONE"] = "Gold: no character has been recorded on this computer yet."
-- The Dashboard's characters are known and none has a balance read yet (%d is how many:
-- all of them on this game version, or the one picked in the window). Chat prints no list.
L["CMD_DASHBOARD_GOLD_UNREAD_ONE"] = "Gold: no balance read yet for %d character on this game version."
L["CMD_DASHBOARD_GOLD_UNREAD"] = "Gold: no balance read yet for %d characters."
L["CMD_DASHBOARD_AUCTIONS"] = "your auctions: %d listed, %s asked in total"
-- Appended to it, in this order, as the mailbox cell's are: the clause for a reading that
-- may be short of the whole list (UI_DASH_AUC_PARTIAL), then the oldest reading's age
-- (%s, the shared age ladder, "2h ago").
L["CMD_DASHBOARD_AUCTIONS_PARTIAL"] = " (at least: the list may be longer)"
L["CMD_DASHBOARD_AUCTIONS_READ"] = ", read %s"
L["CMD_DASHBOARD_AUCTIONS_CLIENT"] = "Your auctions: not tracked here."
L["CMD_DASHBOARD_AUCTIONS_PENDING"] = "Your auctions: nothing has been read from your auction house yet. Open it once."
L["CMD_DASHBOARD_UNBUILT"] = "The dashboard could not be built here, so there is nothing to read."
-- The two closed states, beside the tooltip and bag pair above and answering the
-- same question about a different saved cell: a truthy non-table survives AceDB's
-- copyDefaults, both arms refuse it, and the addon must name the cell rather than
-- deny that a command it documents exists. The ledger's "settings" are its view's
-- own choices (the date range); its records are kept apart and are untouched.
L["CMD_CLOSED_LEDGER_UNREADABLE"] = "The ledger's settings are unreadable, so /bbb ledger cannot"
    .. " run. Its records are untouched."
L["CMD_CLOSED_DASHBOARD_UNREADABLE"] = "This install's saved dashboard view is unreadable, so the dashboard command is unavailable."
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

-- ── /bbb perf: what the addon costs the client (Core.lua slash.arms.perf) ────
-- A diagnostic the owner's in-client checklist pastes back, in the client's own figures:
-- one header, then one indented row per reading, each dropped where this client cannot
-- answer it. No price anywhere: the market row counts items and names, never a figure.
-- "live updates" are the desktop app's live-update copies of this addon
-- (BootyBayBroker_Live01 .. _Live72 at most). Frame time comes from the game's own add-on profiler; the
-- script profiler (`/console scriptProfile 1`) is the fallback, which the addon never
-- turns on itself.
L["CMD_HELP_MEANING_PERF"] = "what this addon costs the game right now: memory, frame time, frames and saved data"
L["CMD_PERF_HEADER"] = "BootyBayBroker v%s on %s:"
L["CMD_PERF_MEMORY"] = "memory: %s KB, live updates %s KB (%d loaded)"
L["CMD_PERF_MEMORY_UNREADABLE"] = "memory: this version of the game does not report it"
L["CMD_PERF_FRAME_TIME"] = "frame time: %s ms on average, %s ms lately, %s ms at most; %d frames over 5 ms, %d over 50 ms"
L["CMD_PERF_SCRIPT_TIME"] = "script time: %s ms since the last reload, %s ms a minute"
L["CMD_PERF_SCRIPT_OFF"] = "script time: not measured; /console scriptProfile 1 then /reload measures it, and slows the game a little while it is on"
L["CMD_PERF_FRAMES"] = "frames: %d, %d shown, %d running every frame"
L["CMD_PERF_FRAMES_UNREADABLE"] = "frames: this version of the game does not report them"
L["CMD_PERF_TIMERS"] = "timers waiting: %d (%d armed since the last reload)"
L["CMD_PERF_SAVED"] = "saved data: account file about %s KB, %d%% of what the game can safely load (counted in distinct saved values, not bytes; %d%% of the file is the scan export); this character's about %s KB, %d%%"
L["CMD_PERF_LAST_SCAN"] = "last scan: %s ms at most in one frame, %s ms to pack it"
L["CMD_PERF_PRICES_HERE"] = "price data: %d realms decoded in memory, this one included; %d waiting on disk"
L["CMD_PERF_PRICES"] = "price data: %d realms decoded in memory, not this one; %d waiting on disk"
-- The Market's row, ten grouped counts in this order: the items it lists, the item names
-- it knows and those still loading, its last build's milliseconds, the rows, sort orders
-- and names it holds, then how many prices a test draw drew and the memory that cost the
-- addon's own way and the plain way. Before its first build, the IDLE row.
L["CMD_PERF_MARKET"] = "market: %s items, %s names known and %s loading; last build %s ms; holds %s rows, %s sort orders and %s names; drawing %s prices costs %s KB (%s KB the plain way)"
L["CMD_PERF_MARKET_IDLE"] = "market: not built yet"

-- ── The Ledger section (UI/ViewLedger.lua) ──────────────────────────────────
--
-- The player's OWN transactions, in plain money language rather than accounting
-- language: "Sales", "Purchases", "Fees and deposits", "Net (observed)". "observed" is
-- the honest qualifier: the figure is what this client watched happen on this character.
-- Date and Type reuse the shared column heads (WHEN, KIND). The heading is the nav word;
-- the line under it says whose ledger this is.
L["UI_LEDGER_SCOPE"] = "This character's own record."
-- The same line while the range holds another character's rows, which a copied character
-- folder or an account rotation leaves in this character's file.
L["UI_LEDGER_SCOPE_SHARED"] = "This character's record, with some rows another character recorded."
-- The same line while one item is picked: the tiles under it still total every item in
-- the range, not only the picked one, unlike the item's own panel (UI_LEDGER_BREAKDOWN_ITEM).
L["UI_LEDGER_SCOPE_DRILLED"] = "The totals below still count every item in this range."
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
-- The buyer's own word for an auction purchase, as "Sold" is the seller's for an auction sale;
-- the vendor pair says the vendor. One word, so the Kind column holds it at the window's minimum.
L["UI_LEDGER_KIND_SALE_BUYER"] = "Bought"
-- Every purchase counted together (auction and vendor), on the Dashboard's Top items
-- hover. A guided buy's own row reads UI_LEDGER_KIND_SALE_BUYER, the buyer invoice's word.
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
L["UI_LEDGER_GROSS_TIP"] = "Money paid or received. Posts and cancels have none; hover the"
    .. " row for its listing price."
-- A row's own lines on its hover, each beside its figure: what the auction house took
-- from a sale, what a post put down, and the deposit a sale's mail or a cancel brought
-- back. None of the three has a column of its own. HOVER_LISTED stands beside a post's
-- or a cancel's asking total, the price it was listed at, which nobody paid.
L["UI_LEDGER_HOVER_CUT"] = "Auction house cut"
L["UI_LEDGER_HOVER_DEPOSIT"] = "Deposit"
L["UI_LEDGER_HOVER_DEPOSIT_BACK"] = "Deposit returned"
L["UI_LEDGER_HOVER_LISTED"] = "Listed at"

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
-- While one item is drilled: the header's filter chip (%s is the item's name, a close
-- mark after it) with its hover.
L["UI_LEDGER_FILTER_CHIP"] = "%s ×"
L["UI_LEDGER_FILTER_TIP"] = "Show every row again."
L["UI_LEDGER_ITEM_MOVED"] = "Bought and sold"
L["UI_LEDGER_ITEM_MOVED_VALUE"] = "%d bought, %d sold"
L["UI_LEDGER_ITEM_GROSS_IN"] = "Sales"
L["UI_LEDGER_ITEM_GROSS_OUT"] = "Purchases"
L["UI_LEDGER_ITEM_NET"] = "Net"
L["UI_LEDGER_ITEM_AVERAGE"] = "Your average auction sale price"
L["UI_LEDGER_ITEM_NO_SALES"] = "No sales in this range"
L["UI_LEDGER_ITEM_FALLBACK"] = "Item %d"
L["UI_LEDGER_WHO_MORE_ONE"] = "and %d more character"
L["UI_LEDGER_WHO_MORE_MANY"] = "and %d more characters"

-- The footer prints news only: how many rows are kept and for how long, rows removed to
-- make room, a lane the desktop app has not opened, and the three capability faults,
-- each in its own number. Nothing prints for what did not happen. The age clause
-- (RETENTION) is said only while the desktop app collects the rows; otherwise the count
-- alone (KEPT). In KEPT and RETENTION the first %d is the rows held now and the second the
-- most the ledger keeps (a limit, never a total the rows were kept from).
L["UI_LEDGER_FOOTER_KEPT_ONE"] = "%d row kept (limit %d)."
L["UI_LEDGER_FOOTER_KEPT_MANY"] = "%d rows kept (limit %d)."
L["UI_LEDGER_FOOTER_RETENTION_ONE"] = "%d row kept (limit %d). Rows the desktop app has read are"
    .. " removed after %d days."
L["UI_LEDGER_FOOTER_RETENTION_MANY"] = "%d rows kept (limit %d). Rows the desktop app collected are"
    .. " removed after %d days."
L["UI_LEDGER_FOOTER_DROPPED_ONE"] = "%d old row was removed to make room."
L["UI_LEDGER_FOOTER_DROPPED_MANY"] = "%d old rows were removed to make room."
L["UI_LEDGER_FOOTER_CONSENT_OFF"] = "Entries stay on this computer."
L["UI_LEDGER_FOOTER_LANE_OFF"] = "Recording is switched off in the addon, so nothing new is"
    .. " written."
-- The section's own state under that switch, titled for it: the shell's unsupported title
-- would say the feature is not on this version of WoW. FOOTER_LANE_OFF is its sentence.
L["UI_LEDGER_LANE_OFF_TITLE"] = "Recording switched off"
L["UI_LEDGER_FAULT_NO_CLOCK_ONE"] = "%d invoice could not be recorded: the game's server"
    .. " clock did not answer."
L["UI_LEDGER_FAULT_NO_CLOCK_MANY"] = "%d invoices could not be recorded: the game's server"
    .. " clock did not answer."
L["UI_LEDGER_FAULT_ARITY_ONE"] = "%d mail reported an invoice the addon cannot read."
L["UI_LEDGER_FAULT_ARITY_MANY"] = "%d mails reported an invoice the addon cannot read."
-- FAULT_TEMP: the game's temporary "Sale Pending" mail (CMD_LEDGER_FAULT_TEMP's note).
L["UI_LEDGER_FAULT_TEMP_ONE"] = "%d Sale Pending mail was skipped. Its sale is recorded when the"
    .. " gold arrives."
L["UI_LEDGER_FAULT_TEMP_MANY"] = "Sale Pending mails were skipped %d times. Sales are recorded when"
    .. " the gold arrives."
-- A sale invoice the mailbox pass read and the store refused, whatever refused it
-- (Mail.lua `MailInvoiceState().refused`): a sale the figures leave out. A refused invoice
-- is read again on every later pass, so the count is attempts, not invoices.
L["UI_LEDGER_FAULT_REFUSED_ONE"] = "%d attempt to record a sale invoice failed this"
    .. " session."
L["UI_LEDGER_FAULT_REFUSED_MANY"] = "%d attempts to record a sale invoice failed this"
    .. " session."
L["UI_LEDGER_STORE_UNREADABLE"] = "This character's ledger could not be read."

-- The list's empty view names WHICH emptiness it is: an empty store keeps the shell's own
-- title and sentence; these are the other two, plus the next step for an empty store. An
-- empty RANGE has a title and a press of its own (UI_LEDGER_EMPTY_RANGE_ACTION, which
-- turns to UI_LEDGER_RANGE_ALL). A search that matched nothing uses the list's own
-- UI_LIST_NO_MATCH_TITLE and UI_LIST_CLEAR_SEARCH.
L["UI_LEDGER_EMPTY_RANGE"] = "Nothing was recorded in this range. A longer range reaches"
    .. " older rows."
L["UI_LEDGER_EMPTY_RANGE_TITLE"] = "Nothing to show"
L["UI_LEDGER_EMPTY_RANGE_ACTION"] = "Show all"
L["UI_LEDGER_EMPTY_FILTER"] = "No row in this range matches the search."
-- The drilled item's panel, where its average auction sale price would be, when only
-- vendors bought it in the range: there is no auction price to average.
L["UI_LEDGER_ITEM_VENDOR_ONLY"] = "Sold to vendors only"
-- The Fees and deposits tile's sub-line while deposits came back in the range: the first
-- %s is the fee count (UI_LEDGER_SUB_FEES_ONE/MANY), the second the deposit money
-- returned (coins). The tile is the Fee column less that money, and this line says so.
-- Keep the money LAST and the line short: it shares a quarter of the window's width, and
-- a line too long for it folds before the amount.
L["UI_LEDGER_SUB_FEES_BACK"] = "%s · returned %s"
-- The title of every Ledger row's hover: the row's kind (UI_LEDGER_KIND_*, "Sold"), then
-- its date and time as the When column writes it ("Sep 3 15:33"). One line, in the
-- tooltip's gold, above the row's figures.
L["UI_LEDGER_HOVER_HEAD"] = "%s · %s"
-- The hover of the Ledger table's Net column head, shown only while the window is too
-- narrow for the Gross column (UI_LEDGER_COL_GROSS): each row's own hover then lists the
-- row's Gross. "Gross" is that column's head word.
L["UI_LEDGER_NET_TIP_GROSS_HIDDEN"] = "The Gross column does not fit at this width; each"
    .. " row's hover shows its Gross."

-- ── The Dashboard's ranges and dates (UI/ViewDashboard.lua) ─────────────────
--
-- The four range chips that drive the whole page. The page's other words are near the
-- end of this file.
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

-- ── The two auction-house execution surfaces (UI/Auctioning.lua and
--    UI/CancelScan.lua) ─────────────────────────────────────────────────────
--
-- AUCTIONING is the player's own listings above the post queue; the listings pane needs
-- only an open auction house and the owned read, so it shows with no posting operation.
-- CANCEL SCAN is the undercut sweep's proposals, ranked by what is at risk. The section
-- states are a closed set; the counters are whole format strings a translator can
-- reorder. Refusals the post, cancel and coordinator lanes already word are not repeated
-- here.
L["AUC_PANE_MY_AUCTIONS"] = "My auctions"
L["AUC_MY_AH_CLOSED"] = "Open the auction house to see your own listings."
L["AUC_STATE_READING"] = "Reading your auctions."
-- The post queue's own states.
L["AUC_STATE_AH_CLOSED"] = "open the auction house to work this list."
L["AUC_STATE_WRONG_SCOPE"] = "These posting tasks belong to another character or realm."
L["AUC_STATE_ADAPTER_DISABLED"] = "posting is switched off."
L["AUC_STATE_ADAPTER_UNSUPPORTED"] = "The game will not let an addon post for you. Post in the auction house's own window."
L["AUC_STATE_IN_COMBAT"] = "not while you are in combat."
L["AUC_STATE_SWEEP_RUNNING"] = "A market scan is running; posting waits until it finishes."
-- The same on Retail and WoW Forever (FirstOpen.lua): posting comes back once the house has
-- answered, long before the scan is read, so it names no end (AH_POST_DEFER_SCAN_RUNNING's words).
L["AUC_STATE_SWEEP_RUNNING_FOR_IT"] = "A market scan is running; posting waits for it."
L["AUC_STATE_PLAYER_RESULTS"] = "waiting: you or another addon is searching."
L["AUC_STATE_SEARCH_BUDGET"] = "no searches left this visit; close and reopen the auction house."
L["AUC_STATE_THROTTLED"] = "The auction house is throttling. Waiting for a turn."
L["AUC_STATE_BUILDING"] = "pricing the queue."
L["AUC_STATE_REPRICE"] = "re-checking the price."
L["AUC_STATE_DIFF"] = "Something changed. Check the difference."
-- The queue before its build: the lane builds only when the player presses for it,
-- so an empty queue beside a plan is one nobody has priced yet.
L["AUC_STATE_ALL_BLOCKED"] = "Nothing here can be posted right now. Each row says why."
-- The words one of the player's OWN listings carries. `undercut` and `lowest` come from
-- the current cancel-scan run or, on Retail and WoW Forever, from the prices the addon
-- holds (AUC_VERDICT_CLOSE below from the cancel-scan run alone); `expiring` is the
-- listing's own time-left band, which is the player's own fact rather than the market's.
L["AUC_OWNED_UNDERCUT"] = "Undercut"
-- The last line of such a row's hover on Retail and WoW Forever: a click opens the tab
-- UI_DOCK_TAB_UNDERCUTS (use that translation) with this auction picked. A full sentence.
L["AUC_OWNED_UNDERCUT_CLICK"] = "Click to open it on Undercuts."
L["AUC_OWNED_LOWEST"] = "Lowest"
-- A Lowest's status cell on Retail and WoW Forever where its column has room: the word, then
-- how long ago the price it was compared with was read. %s is that age as the game writes it
-- (UI_AGE_AGO, "25 m ago", or STATUS_AGE_JUST_NOW). A narrower column shows the word and the
-- age alone (AUC_STATUS_JOIN), or the word alone.
L["AUC_OWNED_LOWEST_UPDATED"] = "Lowest · updated %s"
L["AUC_OWNED_EXPIRING"] = "Expiring"
-- A listing nothing has compared with the market yet, neither a check nor a price the addon
-- holds. A status cell: the word on the Classic manifests, and on Retail and WoW Forever where
-- the Status column is too narrow for AUC_OWNED_NOT_CHECKED_YET.
L["AUC_OWNED_UNKNOWN"] = "Unchecked"
-- The same on Retail and WoW Forever, where the Status column holds it whole.
L["AUC_OWNED_NOT_CHECKED_YET"] = "Not checked yet"
-- A listing the addon holds no price for, for exactly that item or that version of it; on the Disenchant
-- page an item or its materials without one. A status cell: keep it as short as AUC_OWNED_UNKNOWN.
L["AUC_OWNED_NO_PRICE"] = "No price"
L["AUC_OWNED_SOLD"] = "Sold"
-- The queue's own row words, for the states the lane's own vocabularies do not
-- carry a sentence for.
L["AUC_ROW_READY"] = "Ready"
L["AUC_ROW_SKIPPED"] = "Skipped"
-- A row waiting its turn for a search, while a run of searches prices the list or a scan of
-- the house holds the searches.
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
-- The presses. "Post" and "Cancel next" are the shared confirmation catalog's
-- (UI/Confirm.lua) and "Rescan"/"Skip" the shared button catalog's; only the words
-- neither of them owns live here.
-- The client's own second press: an ACTION caption, because it lists the auction the
-- player already confirmed; the state line beside it says why it is needed.
L["AUC_CONFIRM_CLIENT"] = "Confirm the post"
L["AUC_ACCEPT_DIFF"] = "Post the difference"
L["AUC_CANCEL_START"] = "Scan my auctions"
L["AUC_CANCEL_STOP"] = "Stop"
-- The counters and the confirm bar's own two lines.
L["AUC_STATUS_POSTED_UNDERCUT"] = "%d posted · %d undercut"
L["AUC_STATUS_POSTED_UNCHECKED"] = "%d posted · %d unchecked"
L["AUC_STATUS_POSTED_UNDERCUT_UNCHECKED"] = "%d posted · %d undercut · %d unchecked"
-- The two counters above where the rows under them say AUC_OWNED_NOT_CHECKED_YET (Retail and
-- WoW Forever), counting those listings in that word: posted, not checked yet; and posted,
-- undercut, not checked yet.
L["AUC_STATUS_POSTED_NOT_CHECKED_YET"] = "%d posted · %d not checked yet"
L["AUC_STATUS_POSTED_UNDERCUT_NOT_CHECKED_YET"] = "%d posted · %d undercut · %d not checked yet"
-- The same counter where some listings are the min buyout of their item (AUC_OWNED_LOWEST): posted, undercut, lowest.
L["AUC_STATUS_POSTED_UNDERCUT_LOWEST"] = "%d posted · %d undercut · %d lowest"
-- The same with some listings nothing compared: posted, undercut, lowest, unchecked.
L["AUC_STATUS_POSTED_UNDERCUT_LOWEST_UNCHECKED"] = "%d posted · %d undercut · %d lowest · %d unchecked"
-- The same where its rows say AUC_OWNED_NOT_CHECKED_YET: posted, undercut, lowest, not checked
-- yet.
L["AUC_STATUS_POSTED_UNDERCUT_LOWEST_NOT_CHECKED_YET"] = "%d posted · %d undercut · %d lowest · %d not checked yet"
-- The two above with no listing undercut, whose count of none is left out: posted, lowest;
-- and posted, lowest, unchecked. The same words as theirs.
L["AUC_STATUS_POSTED_LOWEST"] = "%d posted · %d lowest"
L["AUC_STATUS_POSTED_LOWEST_UNCHECKED"] = "%d posted · %d lowest · %d unchecked"
-- The same where its rows say AUC_OWNED_NOT_CHECKED_YET: posted, lowest, not checked yet.
L["AUC_STATUS_POSTED_LOWEST_NOT_CHECKED_YET"] = "%d posted · %d lowest · %d not checked yet"
-- The listings with no price at all (AUC_OWNED_NO_PRICE), joined after the counts above
-- (AUC_STATUS_JOIN): their count.
L["AUC_STATUS_NO_PRICE"] = "%d no price"
L["AUC_STATUS_QUEUE"] = "%d ready · %d blocked"
-- The post queue's counter with no row blocked or unsearched, whose counts of none are
-- left out: ready. The same word as AUC_STATUS_QUEUE's.
L["AUC_STATUS_READY"] = "%d ready"
-- The post queue's counter where some rows are not searched yet and none is blocked: ready, unsearched. Keep it as short as the plain counter (AUC_STATUS_QUEUE): it stands beside the section's title.
L["AUC_STATUS_QUEUE_UNSEARCHED"] = "%d ready · %d unsearched"
-- The post queue's counter where some rows are not searched yet and some blocked: ready, unsearched, blocked.
L["AUC_STATUS_QUEUE_UNSEARCHED_BLOCKED"] = "%d ready · %d unsearched · %d blocked"
-- The post queue's counter goes on to count every other row once, by the word its State
-- column says, each joined after the counts above (AUC_STATUS_JOIN) where any row says it:
-- rows that need the player's price (AUC_ROW_NEEDS_PRICE), one and more than one;
L["AUC_STATUS_NEEDS_PRICE_ONE"] = "%d needs price"
L["AUC_STATUS_NEEDS_PRICE"] = "%d need price"
-- rows better sold to a vendor (AUC_ROW_VENDOR);
L["AUC_STATUS_TO_VENDOR"] = "%d to vendor"
-- rows waiting for the player to price them (AUC_ROW_PRICE_IT);
L["AUC_STATUS_TO_PRICE"] = "%d to price"
-- rows waiting their turn for a search (AUC_ROW_QUEUED);
L["AUC_STATUS_QUEUED"] = "%d queued"
-- rows whose search is out, or out again (AUC_ROW_CHECKING, AUC_ROW_REPRICE);
L["AUC_STATUS_CHECKING"] = "%d checking"
-- task-list rows passed over (AUC_ROW_SKIPPED);
L["AUC_STATUS_SKIPPED"] = "%d skipped"
-- task-list rows listed in full (AH_POST_OUTCOME_CONFIRMED);
L["AUC_STATUS_LISTED"] = "%d listed"
-- and rows whose posting is switched off for now (AUC_ROW_PAUSED).
L["AUC_STATUS_PAUSED"] = "%d paused"
L["AUC_STATUS_PRICED"] = "priced %d of %d"
-- The same place while the addon's own scan of the auction house runs and it holds no price
-- for this realm yet: what to do until the scan is over (_SHORT: its first half alone, where a
-- large text size leaves no room for both). They stand beside the section's title: keep them
-- short.
L["AUC_STATUS_SCANNING"] = "Scanning prices, keep the auction house open"
L["AUC_STATUS_SCANNING_SHORT"] = "Scanning prices"
L["AUC_STATUS_SCANNED"] = "scanned %d of %d"
L["AUC_STATUS_BUDGET_LEFT"] = "%d searches left"
L["AUC_STATUS_BUDGET_LEFT_ONE"] = "%d search left"
-- Two counters on one meta line; the halves are whole phrases a translator reorders
-- on their own.
L["AUC_STATUS_JOIN"] = "%s · %s"
L["AUC_DURATION_HOURS"] = "%d h"
L["AUC_QTY_STACKS"] = "%d (×%d)"
-- The focused row's detail line on a legacy house, before the post stages the stack:
-- the client prices a deposit only for what is in its sell slot. The press stages,
-- reads, posts and empties the slot in one click, so the figure is said on the
-- listing's own outcome line instead (AUC_OUTCOME_DEPOSIT). Say that the deposit is
-- charged when the item lists and returned if it sells.
L["AUC_DEPOSIT_AT_STAGING"] = "deposit charged when it lists; returned if it sells"
L["AUC_OUTCOME_DEPOSIT"] = "deposit %s"
L["AUC_LISTED_NAMED"] = "listed %s ×%d for %s"
-- A press that set out to list several identical items, of which the game listed fewer:
-- the item, how many listed, how many the press asked for, and for what.
L["AUC_LISTED_PART"] = "listed %s ×%d of %d for %s"
-- The same line once nothing in the list is left to post: how many items this visit's posts
-- listed (two or more) and for how much in all; their deposits follow (AUC_OUTCOME_DEPOSIT).
L["AUC_LISTED_RUN"] = "listed %d items for %s"
L["AUC_POSTED_ITEM_FALLBACK"] = "Item %d"
-- The cancel-scan section's own sentences.
L["AUC_CANCEL_TITLE"] = "Cancel scan"
L["AUC_CANCEL_NOTHING"] = "None of your listings is undercut."
L["AUC_CANCEL_WRONG_SCOPE"] = "these cancel tasks belong to another character or realm."
L["AUC_CANCEL_PICK"] = "pick a listing to cancel it."
L["AUC_CANCEL_PICK_FOR_LOWEST"] = "Pick this listing to read its lowest price."
L["AUC_CANCEL_BUDGET_TIP"] = "The addon looks up at most this many items on each visit to the auction house. Reopening the auction house starts a new count."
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
-- The same where the cancel cost a fee because the auction had a bid: %s at the end is
-- the fee, in coins.
L["AUC_CANCEL_DONE_NAMED_FEE"] = "Cancelled %s ×%d, which comes back to you in the mail. The cancel fee was %s."
-- The bar's line over a listing the player picked that is not on the list to cancel, after
-- its title (the listing's Reason word, such as "Lowest"): the item and its count. The gold
-- Cancel next press beside the line cancels that listing.
L["AUC_CANCEL_ANYWAY"] = "cancel %s ×%d anyway?"
-- The same line over a picked listing with a bid (its title is the Reason word, usually "Has a
-- bid"): the item, its count and the fee the game charges for cancelling it, in coins.
L["AUC_CANCEL_FEE_NAMED"] = "cancelling %s ×%d will cost %s."
L["AUC_CANCEL_ITEM_FALLBACK"] = "Item %d"
L["AUC_CANCEL_RESCAN_REFUSED_TITLE"] = "Rescan did not run"
-- A cancel the game never answered (its listing left the queue at the press; a Rescan
-- reads whether it went), and a refusal that left the listing up, in the lane's own
-- words (%s, AH_CANCEL_BLOCK_*) and the two ways on. Both follow the bar's title.
L["AUC_CANCEL_UNKNOWN"] = "The game never said whether that listing was cancelled. Press Rescan to read your listings again."
L["AUC_CANCEL_FAILED_NEXT"] = "%s. Skip it, or press Rescan to read your listings again."
-- The verdict column's words for the verdicts the AUC_OWNED_* words above do not
-- name; pane 1 draws AUC_VERDICT_CLOSE too, so a listing reads the same in both
-- sections.
L["AUC_VERDICT_CLOSE"] = "Near lowest"
L["AUC_VERDICT_AT_FLOOR"] = "At min price"
L["AUC_VERDICT_NOT_EXPIRING"] = "Not expiring"
L["AUC_VERDICT_UNCHECKED"] = "Unchecked"
-- An undercut listing that someone has bid on: it is not put up to cancel, since
-- cancelling costs a fee and the auction may still sell. A short word for a narrow column.
L["AUC_VERDICT_HAS_BID"] = "Has a bid"
-- A legacy row the owner list no longer accounts for, in the verdict column.
L["AUC_CANCEL_MOVED"] = "Moved"
-- The cancel-scan head's result when nothing is left to cancel, the state view's
-- titles and next steps for the states that show no rows (each a sentence of its
-- own), the count of cancel tasks a task list holds (a count, nothing else), the
-- bar's title while a sweep runs, and the cost of cancelling as a labelled figure:
-- COST_BID and COST_DEPOSIT follow the label on its line and keep their lower case.
L["AUC_CANCEL_HEAD_NONE"] = "Nothing to cancel"
-- The head's result when nothing is proposed and some listings could not be checked: their count.
L["AUC_CANCEL_HEAD_UNCHECKED"] = "%d unchecked"
L["AUC_CANCEL_TITLE_UNSCANNED"] = "Not checked yet"
L["AUC_CANCEL_TITLE_NO_LISTINGS"] = "Nothing listed"
-- The line under "Nothing listed": the read of the player's own auctions came back empty,
-- so they have none up (not a list still to fill), and posting is the way on. The scan
-- press beside it stands greyed until something is posted, so the line asks for no scan.
L["AUC_CANCEL_NO_LISTINGS_NEXT"] = "You have no auctions up. Post some on the Auctioning tab."
L["AUC_CANCEL_TITLE_WRONG_SCOPE"] = "Not for this character"
L["AUC_CANCEL_TITLE_OFF"] = "Switched off"
L["AUC_CANCEL_CLOSED_NEXT"] = "Scan your auctions at an auctioneer."
L["AUC_CANCEL_TASKS_WAITING"] = "%d cancel tasks on your task list are waiting."
L["AUC_CANCEL_TASKS_WAITING_ONE"] = "%d cancel task on your task list is waiting."
L["AUC_CANCEL_RESCAN_NEXT"] = "Press Rescan to check again."
L["AUC_CANCEL_BAR_SCANNING"] = "Scanning"
L["AUC_CANCEL_COST_LABEL"] = "Cancel fee"
L["AUC_CANCEL_COST_BID"] = "this auction has a bid"
L["AUC_CANCEL_COST_DEPOSIT"] = "your deposit"
L["AUC_CANCEL_COST_BID_DEPOSIT"] = "plus your deposit: this auction has a bid"
-- At the end of the line with the two prices, on Retail and WoW Forever, where the game keeps the
-- deposit of an auction that is cancelled; _OF names it where the addon booked the post (%s is an
-- amount of money, coin icons). Lower case: it follows the age on that line. Also Cancel next's hover.
L["AUC_CANCEL_LOSES_DEPOSIT"] = "cancelling loses the deposit"
L["AUC_CANCEL_LOSES_DEPOSIT_OF"] = "cancelling loses the %s deposit"

-- The Dashboard's cards that keep their earlier words (UI/ViewDashboard.lua). Two
-- absences, two sentences, never a zero: "not tracked in this version of WoW" is a client
-- with no owned-auction read; "visit an auctioneer" is a reading still to happen.
L["UI_DASH_AUCTIONS_TITLE"] = "Your auctions"
-- The sum of the player's own listings' buyouts: their own asking prices, which
-- nobody has paid, named in the auction house's own word.
L["UI_DASH_AUCTIONS_ASKED"] = "Total buyout"
L["UI_DASH_AUCTIONS_NO_CLIENT"] = "Auctions are not tracked in this version of WoW."
L["UI_DASH_AUCTIONS_PENDING"] = "Visit an auctioneer to count your listings."
L["UI_DASH_RECENT_TITLE"] = "Recent sales and purchases"
-- Two spellings of one line: where the client cannot format the deadline the list stands
-- on its own. Never the list's sequence number, which means nothing to a player.
L["UI_DASH_SYNC_PLAN"] = "Task list good until %s"
L["UI_DASH_SYNC_PLAN_PLAIN"] = "Task list active"

-- ── The destroy family's write half (DestroyAdapter.lua) ────────────────────
--
-- One sentence per refusal the destroy adapter can answer, the two guided-manual
-- instructions, and the value words the confirmation renders. The unknown word is its
-- own key rather than a formatted zero: a destroy with no yield data has an unknown
-- margin.
L["DESTROY_VALUE_UNKNOWN"] = "unknown"
L["DESTROY_CONFIRM_VALUE"] = "this stack is worth %s; the expected gain is %s"
L["DESTROY_PROGRESS"] = "%d of %d destroyed"
-- The same on WoW Forever, whose task lists break items down by Disenchant alone.
L["DISENCHANT_PROGRESS"] = "%d of %d disenchanted"
L["DESTROY_COMBINE_STACKS"] = "your largest stack has %d of the %d needed for one go; combine your stacks first."
L["DESTROY_GUIDED_PLAIN"] = "do it yourself from your bags; this list updates once it is done."
-- The first %s is the spell's name, the second the item's, which the player picks in
-- their bags after the cast.
L["DESTROY_GUIDED_SLOT"] = "cast %s yourself, then pick the %s in your bags; this list updates once it is done."
L["DESTROY_CAST_FIRST"] = "cast %s first"
L["DESTROY_REFUSAL_ADAPTER_DISABLED"] = "destroying is switched off in the addon."
-- The addon will not do this destroy (the game refused an earlier one this session, or this
-- game version lacks what it needs); the player can still do it by hand.
L["DESTROY_REFUSAL_ADAPTER_UNSUPPORTED"] = "the addon cannot do this, so do it yourself from your"
    .. " bags."
L["DESTROY_REFUSAL_IN_COMBAT"] = "not while you are in combat."
-- The record queue is full: it frees once the desktop app has collected what is waiting
-- (read at a /reload or logout) and synced, not at the reload itself.
L["DESTROY_REFUSAL_THROTTLED"] = "there is no room to record this; /reload or log out, then try again once the desktop app has synced."
L["DESTROY_REFUSAL_PLAN_OUT_OF_DATE"] = "your task list is out of date; the next one from the"
    .. " desktop app can load on its own, or right away after a reload."
L["DESTROY_REFUSAL_SCHEMA_UNSUPPORTED"] = "the addon does not understand that destroy yet; update the addon."
L["DESTROY_REFUSAL_VALIDATION_FAILED"] = "that destroy failed the addon's checks, so it is not offered."
L["DESTROY_REFUSAL_WRONG_REALM"] = "that destroy belongs to another realm."
L["DESTROY_REFUSAL_WRONG_CHARACTER"] = "that destroy belongs to another character."
L["DESTROY_REFUSAL_HOUSE_CLOSED"] = "open the window this destroy needs."
L["DESTROY_REFUSAL_CLIENT_REFUSED"] = "the game did not perform that destroy."
L["DESTROY_REFUSAL_MECHANIC_UNAVAILABLE"] = "no button can do this; do it yourself."
L["DESTROY_REFUSAL_NO_PENDING_CAST"] = "cast the spell first; nothing was touched."
L["DESTROY_REFUSAL_SPELL_UNKNOWN"] = "this character has not learned that spell."
L["DESTROY_REFUSAL_ITEM_ABSENT"] = "that item is not where this destroy expected it."
L["DESTROY_REFUSAL_VARIANT_MISMATCH"] = "that slot no longer holds the item this destroy named."
L["DESTROY_REFUSAL_MIN_STACK_SHORT"] = "not enough of this item for one go."
L["DESTROY_REFUSAL_LOCALLY_IGNORED"] = "you asked this addon to skip this item."
L["DESTROY_REFUSAL_NEGATIVE_MARGIN"] = "your task list expects that to lose money; it will not be offered."
L["DESTROY_REFUSAL_DESTROY_IN_FLIGHT"] = "the last one has not finished; wait for your bags to settle."
L["DESTROY_REFUSAL_REVALIDATION_DIFF"] = "something changed since this was checked; look at the difference first."
L["DESTROY_REFUSAL_ACTION_FORBIDDEN"] = "the game does not let addons do this; do it yourself and this list updates."
L["DESTROY_REFUSAL_ACTION_BLOCKED"] = "the game blocked this; do it yourself and this list updates."
L["DESTROY_REFUSAL_CALL_REFUSED_UNATTRIBUTED"] = "the game did nothing and gave no reason; do it yourself and this list updates."
-- Stacks short of one go in total, with the counts: how many the player has, and how
-- many one go needs.
L["DESTROY_REFUSAL_MIN_STACK_SHORT_COUNTS"] = "you have %d of this item; one go needs %d."

-- ── The Mail section's Opened and Sent lists (MailHistory.lua) ──────────────
--
-- A cash-on-delivery mail's word (its Gold figure is a charge, not gold), and the Gold
-- column head: each mail's own money. Labels: capitalised, no full stop.
L["LOGISTICS_COLLECT_ROW_COD"] = "On delivery"
L["LOGISTICS_COLLECT_COL_GOLD"] = "Gold"

-- ── The four logistics slash arms (Core.lua) ────────────────────────────────
--
-- `/bbb logistics [moves|mail|vendor|destroy]` opens the window at a section and prints
-- nothing; the arms that PRINT are here: the mail allowlist, the "skip always" list
-- (`/bbb logistics unskip <item|all>` says what it stopped skipping, then prints the
-- list; `i:2589` and `all` are typed, so they stay as they are), and the coverage
-- read-out. The read-out's own words (`open`, `shut`, `not delivered`, `(truncated)`)
-- are keys of their own so a translator can move them. Rows are indented by Core.lua.
L["CMD_LOGISTICS_ALLOW_ADDED"] = "%s may now be offered as a mail recipient."
L["CMD_LOGISTICS_ALLOW_REMOVED"] = "%s will not be offered as a mail recipient any more."
-- `allow` never toggles: a name already held is said to be held, so retyping the Mail
-- bar's remedy cannot take it off. `forget` of a name the list does not hold changes
-- nothing and says so.
L["CMD_LOGISTICS_ALLOW_ALREADY"] = "%s is already on this realm's mail list."
L["CMD_LOGISTICS_FORGET_ABSENT"] = "%s is not on this realm's mail list."
L["CMD_LOGISTICS_ALLOW_FULL"] = "That list already holds %d names; take one off with"
    .. " /bbb logistics forget <name> first."
-- A name refused because every mail list is in use: %d is the most mail lists kept, one per
-- realm and faction, so it counts lists, never realms. "Realm" in these lines is a realm
-- with the faction played on it (each faction of a realm keeps its own list); say "realm",
-- the one word the player knows. A list's place frees once every name on it is removed,
-- which is done while playing a character on that realm and faction.
L["CMD_LOGISTICS_ALLOW_MARKETS_FULL"] = "You can only keep %d mail lists. To make room, log in"
    .. " on a realm with one and remove every name from its list."
L["CMD_LOGISTICS_ALLOW_INVALID"] = "That is not a character name this addon can mail."
L["CMD_LOGISTICS_ALLOW_UNREADABLE"] = "That list could not be changed here."
L["CMD_LOGISTICS_ALLOW_HEADER"] = "Characters on the mail list for %s:"
L["CMD_LOGISTICS_ALLOW_EMPTY"] = "No characters are on this realm's mail list yet."
L["CMD_LOGISTICS_IGNORED_HEADER"] = "Items you asked this addon to skip on %s (%d of %d):"
L["CMD_LOGISTICS_IGNORED_EMPTY"] = "Nothing is skipped on this realm."
L["CMD_LOGISTICS_UNSKIP_REMOVED"] = "%s is no longer skipped on this realm."
L["CMD_LOGISTICS_UNSKIP_NOT_SKIPPED"] = "%s is not skipped on this realm."
L["CMD_LOGISTICS_UNSKIP_CLEARED"] = "Items cleared from this realm's skip list: %d."
L["CMD_LOGISTICS_UNSKIP_USAGE"] = "Name a skipped item as the list below shows it, or all, as in /bbb logistics unskip i:2589."
L["CMD_LOCATIONS_HEADER"] = "Where this character's stock was read from on %s:"
-- CMD_LOCATIONS_HEADER where only the own scan's key names the realm.
L["CMD_LOCATIONS_HEADER_HERE"] = "Where this character's stock was read from on this realm:"
L["CMD_LOCATIONS_STATE"] = "bank %s, mailbox %s, settings %s"
L["CMD_LOCATIONS_OPEN"] = "open"
L["CMD_LOCATIONS_SHUT"] = "shut"
L["CMD_LOCATIONS_NO_SETTINGS"] = "not delivered"
L["CMD_LOCATIONS_NONE"] = "No reading has been taken on this character yet."
L["CMD_LOCATIONS_BLOCK"] = "%s: %s, %d rows%s, read %s"
L["CMD_LOCATIONS_BLOCK_ONE"] = "%s: %s, %d row%s, read %s"
L["CMD_LOCATIONS_AMBIGUOUS"] = "%d ambiguous rows, %d keys%s"
L["CMD_LOCATIONS_TRUNCATED"] = " (truncated)"

-- ── The local-first foundation ──────────────────────────────────────────────
--
-- The refusals the player's own shopping lists answer with (ShoppingLists.lua), each a
-- sentence the player can act on in game and none sending anyone to the website; the two
-- sentences of the shared money box and item drop target (UI/Widgets.lua); and the two
-- phrases /bbb status and the login line use for a menu cache the logout safety net
-- dropped. `%d` is a count; the cap sentence's `%s` is an amount already written in the
-- client's own coin marks, and the money box's `%s` an example amount in the same form.
L["SHOP_LIST_REFUSE_STORE"] = "Your shopping lists could not be read, so nothing was changed. Type /reload, then try again."
L["SHOP_LIST_REFUSE_LISTS_FULL"] = "You have %d shopping lists, the most this addon keeps. Delete one to make another."
L["SHOP_LIST_REFUSE_LISTS_FULL_WATCH"] = "Your shopping lists and Watch's list together are the most this addon keeps. Delete one of your lists to make another."
L["SHOP_LIST_REFUSE_LIST_FULL"] = "This list holds %d items, the most one list keeps. Start another list for the rest."
L["SHOP_LIST_REFUSE_LINES_FULL"] = "Your lists hold %d items between them, the most this addon keeps. Remove some to add more."
L["SHOP_LIST_REFUSE_LINES_FULL_WATCH"] = "Your lists and Watch's list hold %d items between them, the most this addon keeps. Remove some to add more."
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

-- The player's own shopping lists, built and bought in game (UI/Shopping.lua, AHBuy.lua's
-- local lane). Every sentence says what to do IN GAME and none says a list goes anywhere.
-- `%s` is a list or item name, an amount already written in the client's coin marks, or
-- (SHOP_CAP_SET_AGE) a "3m ago" age; `%d` is a count, and SHOP_CAP_RATIO's `%d%%` a whole
-- percentage.
L["SHOP_BUY_LINE_DONE"] = "Everything on this line is bought. Raise the quantity or press Reset bought."
L["SHOP_BUY_LINE_REMOVED"] = "that item is no longer on your list, so nothing was bought"
L["SHOP_BUY_LINE_CHANGED"] = "you changed this line; check the new numbers, then press again"
L["SHOP_BUY_CAP_MISSING"] = "Set a max price for this line first."
L["SHOP_PICK_ALL_LISTS"] = "All lists"
L["SHOP_PICK_SYNCED"] = "Synced lists"
L["SHOP_PICK_ENTRY"] = "%s (%d items)"
L["SHOP_LIST_DEFAULT_NAME"] = "Shopping list"
L["SHOP_LIST_NAME_PLACEHOLDER"] = "Name the list"
L["SHOP_LIST_NAME_LABEL"] = "List name"
L["SHOP_LIST_DELETE_CONFIRM"] = "Delete %s and its %d items?"
L["SHOP_LIST_DELETE_CONFIRM_ONE"] = "Delete %s and its %d item?"
L["SHOP_LIST_MOVED"] = "%s is now list %d of %d."
L["SHOP_ITEM_ADDED"] = "Added %s to %s."
L["SHOP_ITEM_ADDED_SHORT"] = "Added %s."
-- An add of an item the list already holds: that line's quantity went up instead (item,
-- list name, the line's new quantity). One line in the header: keep it as short as the English.
L["SHOP_ITEM_RAISED"] = "Added more %s to %s, making %d."
L["SHOP_LIST_COPIED"] = "Copied %d items to your list %s."
L["SHOP_LIST_COPIED_ONE"] = "Copied %d item to your list %s."
L["SHOP_LIST_COPY_AT_HOUSE"] = "Open the auction house to copy these lists."
L["SHOP_LIST_COPY_NOTHING"] = "Nothing on these lists is left to buy."
L["SHOP_LINE_ON_LIST"] = "On your list: %s"
L["SHOP_LINE_ALSO_ON"] = "Also on %s"
L["SHOP_LINE_ALSO_ON_MORE"] = "Also on %s and %d more"
L["SHOP_EDIT_QTY"] = "Quantity"
L["SHOP_EDIT_CAP"] = "Max price each"
L["SHOP_EDIT_CAP_NONE"] = "None yet"
L["SHOP_EDIT_CAP_INVALID"] = "Type a price like %s, then press Enter."
L["SHOP_EDIT_CAP_TYPE"] = "Type a price like %s."
L["SHOP_EDIT_CAP_EMPTY"] = "Press Enter to save with no max price."
L["SHOP_MARKET_VALUE"] = "Market value"
L["SHOP_LOWEST_BUYOUT"] = "Min buyout"
L["SHOP_NO_MARKET_PRICE"] = "No market price for this item right now."
-- WoW Forever, an item on Watch's list that is one variant of a piece of gear ("of the
-- Bear") with no price held for that variant: _NO_VARIANT_PRICE says so, and
-- _ANY_VARIANT_MIN_BUYOUT labels the item's min buyout of any variant where one is held.
-- The label sits in the editor's label column: keep it as short as the English.
L["SHOP_ANY_VARIANT_MIN_BUYOUT"] = "Min buyout, any variant"
L["SHOP_NO_VARIANT_PRICE"] = "No price held for this variant"
L["SHOP_CAP_RATIO"] = "Your max price is %d%% of market value."
L["SHOP_CAP_BASIS_MANUAL"] = "your price"
L["SHOP_CAP_BASIS_MARKET"] = "from market value"
L["SHOP_CAP_BASIS_BUYOUT"] = "from min buyout"
L["SHOP_CAP_SET_AGE"] = "%s · set %s"
L["SHOP_EMPTY_LIST_NEXT"] = "Drag an item onto the list, or shift-click one into the box above it."
L["SHOP_PICK_A_LINE"] = "Pick an item to set its max price or buy it."
L["SHOP_STATUS_NO_CAP"] = "No max price"
L["SHOP_STATUS_BOUGHT"] = "Bought"
L["SHOP_LIST_NEW"] = "New list"
L["SHOP_LIST_RENAME"] = "Rename"
L["SHOP_LIST_DELETE"] = "Delete"
L["SHOP_LIST_MOVE_UP"] = "Move list up"
L["SHOP_LIST_MOVE_DOWN"] = "Move list down"
L["SHOP_LIST_SAVE"] = "Save"
L["SHOP_LIST_CANCEL"] = "Cancel"
L["SHOP_LIST_COPY"] = "Copy to my lists"
L["SHOP_USE_MARKET"] = "Use market value"
L["SHOP_USE_BUYOUT"] = "Use min buyout"
-- The list's press that gives every line without a max price one, and its hover: %d is a
-- percent, 125. The hover reads on from the press's words.
L["SHOP_SET_CAPS"] = "Set max prices"
L["SHOP_SET_CAPS_HINT"] = "To %d%% of market value, on lines with no max price."
-- The same press greyed: no line of the list lacks a max price (said on its hover).
L["SHOP_FILL_NONE"] = "Every line has a max price."
L["SHOP_FIND_PLACEHOLDER"] = "Find an item to buy"
L["SHOP_FIND_HINT"] = "Type part of a name or an item number, or shift-click or drag an item here."
L["SHOP_EVERY_LINE_BOUGHT"] = "Every line is bought."
-- The other end of a walk down a shopping list, in the same place: every line has been gone
-- through, and the auction house could not fill this many of them. %d is the count, over one;
-- _ONE is the single item's.
L["SHOP_LINES_SHORT"] = "%d items could not be bought in full."
L["SHOP_LINES_SHORT_ONE"] = "%d item could not be bought in full."
-- The same title where all the list has left is goods that merchants sell for less.
L["SHOP_LINES_MERCHANT"] = "Merchants sell the rest."
-- The shopping list's Cost column (Retail and WoW Forever; %s an amount in the game's coins):
-- the column's title; the mark before an amount worked out from the price held for an item
-- nobody has looked up yet; and, in place of an amount, that the auction house lists fewer
-- units than the line wants, at any price or at the player's max price (%d is how many). Each
-- is a word or two in a narrow column. SHOP_SUM_*: what the whole list costs, over the Run the
-- list press: ABOUT while some of it is worked out that way (the age of the price follows after
-- a dot: "About 14g 20s · 24 m ago"), UNPRICED where %d lines have no price at all, %s being
-- that figure or the ABOUT form of it ("About 14g 20s plus 2 with no price").
L["SHOP_COL_COST"] = "Cost"
L["SHOP_COST_ABOUT"] = "~%s"
L["SHOP_COST_ONLY_LISTED"] = "Only %d listed"
L["SHOP_COST_ONLY_AT_MAX"] = "%d under max"
-- The same cell where a merchant sells the line's goods for less than the auction house: %s is
-- what the line costs there ("12g 50s"). As short as the English.
L["SHOP_COST_MERCHANT"] = "Merchant %s"
L["SHOP_SUM_ABOUT"] = "About %s"
L["SHOP_SUM_UNPRICED"] = "%s plus %d with no price"
-- One short clause beside the amount and total on Shopping's bar, in the warning colour, where
-- "up to 8s 40c each" (SHOP_FILL_UP_TO) can stand: why this purchase takes a second press. DEAR:
-- its dearest unit is %d percent of the item's market value (or of its min buyout, where only
-- that is known). HALF_GOLD: it takes more than half of the gold the player carried in.
L["SHOP_FILL_DEAR_MARKET"] = "%d%% of market value"
L["SHOP_FILL_DEAR_BUYOUT"] = "%d%% of min buyout"
L["SHOP_FILL_HALF_GOLD"] = "over half your gold"
-- MERCHANT: in that same place where a merchant asks less, and on the row's hover: %s is his price
-- for one ("10c"). BUY_MERCHANT is the greyed Buy next's hover on such a line.
L["SHOP_FILL_MERCHANT"] = "%s each at a merchant"
L["SHOP_BUY_MERCHANT"] = "A merchant sells it for less."
L["SHOP_LIST_PICK_FIRST"] = "Pick a list or a line first."
L["SHOP_LIST_AT_TOP"] = "Already the first list."
L["SHOP_LIST_AT_BOTTOM"] = "Already the last list."
-- That press's hover after it left some lines without one, their items having no price to set
-- it from: %d is how many. _ONE for a count of one. As short as the English.
L["SHOP_SET_CAPS_LEFT"] = "%d lines have no price"
L["SHOP_SET_CAPS_LEFT_ONE"] = "%d line has no price"
L["SHOP_RESET_BOUGHT"] = "Reset bought"
L["SHOP_REMOVE_LINE"] = "Remove from list"
L["SHOP_LINE_HELD"] = "A purchase on this line is not confirmed yet; check your bags and mail first."
L["SHOP_LIST_HELD"] = "A purchase on this list is not confirmed yet; check your bags and mail first."
L["SHOP_LINE_WAITING"] = "not while this line's purchase waits for the game."
L["SHOP_SLASH_ADD_USAGE"] = "Usage: /bbb shop add <item link or id> [quantity] [max price each, like 12g 40s]"
L["SHOP_SLASH_ADDED"] = "Added %d of %s to your list '%s'."
L["SHOP_SLASH_ADDED_CAP"] = "Added %d of %s to your list '%s', at up to %s each."
L["SHOP_SLASH_BAD_PRICE"] = "That max price could not be read. Type it like %s."
L["SHOP_SLASH_ADD_VARIANT"] = "%s comes in versions a shopping list cannot tell apart, so it was not added."
L["SHOP_SLASH_ADD_NEEDS_VARIANT"] = "%s comes in variants: add one by its link."
L["SHOP_BUY_DRAFT"] = "Press Enter to save your changes first."
L["SHOP_BUY_CAP_REFUSED"] = "Fix the max price in the box first."
-- Why Buy next is greyed over a reading with nothing to buy, on the press's hover: a
-- sentence each. The status column's chips for the same two readings ("None at max",
-- "Partial") name a row's state in a word and do not say why a press is greyed. PARTIAL:
-- the search has ended, but the house sent or the addon could read only part of the
-- listings; another search may read more of them.
L["SHOP_BUY_NONE_AT_MAX"] = "Nothing is listed at your max price."
L["SHOP_BUY_PARTIAL"] = "The search read only part of the listings and found nothing to buy. Search"
    .. " again."
L["SHOP_CAP_BASIS_SYNCED"] = "from your synced list"
L["SHOP_LIST_COPIED_NO_CAP"] = "%d of them came without a max price; set one before Buy next."
L["SHOP_COL_MAX_PRICE"] = "Max price"
L["SHOP_ROW_SYNCED"] = "Synced"
L["SHOP_LIST_COPIED_LISTS"] = "Copied %d items into %d new lists of yours."
L["SHOP_FUNDS_SHORT_TITLE"] = "Not enough gold"
L["SHOP_CAP_TOTAL_LABEL"] = "Max total"
L["SHOP_OVER_CEILING"] = "no listing fits the %s you set for the whole purchase"
L["SHOP_OVER_CEILING_SAMPLE"] = "no listing checked so far fits the %s you set for the whole purchase"
-- A list row's status word while buying is switched off for this addon release: the
-- row is fine, nothing here buys for now (SHOP_RELEASE_OFF says why). A chip word.
L["SHOP_STATUS_PAUSED"] = "Paused"
-- Shopping's own sentence for the website's switch on buying for this addon release:
-- on the pane, and as the reason on Search this item, Buy next and Run the list. "The
-- auction house's own window" rather than a tab: the legacy house calls it Browse, the
-- modern one Buy.
L["SHOP_RELEASE_OFF"] = "Buying from lists is paused for now; buy in the auction house's own window meanwhile."
-- SHOP_PICK_ENTRY for a list holding exactly one item (the locale tables' _ONE rule).
L["SHOP_PICK_ENTRY_ONE"] = "%s (%d item)"
-- Why Run the list is greyed away from the auction house, on its hover (the shape of
-- SHOP_LIST_COPY_AT_HOUSE beside it).
L["SHOP_RUN_AT_HOUSE"] = "Open the auction house to run the list."
-- The bar's sentence under its Done title after the game confirmed a Buy next: %d the
-- units bought, %s the item's name, %s what was paid as coins. Lower case: it follows
-- the title on one line ("Done: bought 20 Linen Cloth for 2g 20s").
L["SHOP_BOUGHT"] = "bought %d %s for %s"
L["SHOP_BOUGHT_CHARGED"] = "bought %d %s for %s; the auction house quoted %s"
-- Why Buy next is greyed when the whole-purchase ceiling (Max total on the cap line)
-- rules out every stack, on the press's hover; the pane's SHOP_OVER_CEILING says the same
-- with the figure. _SAMPLE: only the listings read so far were checked.
L["SHOP_BUY_OVER_CEILING"] = "No listing fits your max total for the whole purchase."
L["SHOP_BUY_OVER_CEILING_SAMPLE"] = "No listing checked so far fits your max total for the whole purchase."
-- Why Buy next is greyed when the cheapest price of a stackable item also holds units of
-- another of the player's characters (the game does not say how many), on the press's
-- hover: Buy next never buys there, nor at any price above it.
L["SHOP_BUY_HELD_TIER"] = "Another of your characters is selling at the cheapest price; buy in the auction house's own window or cancel that listing."
-- The Shopping bar's title over a task this auction house refuses outright (a neutral
-- goblin house: the task is for the faction's house). A title, not a failure ("Not done"
-- read as an attempt that went wrong).
L["SHOP_TITLE_NOT_HERE"] = "Not at this house"
-- The bar's sentence under its "Waiting for the game" title while a Buy next the game
-- took is being observed: %d the seconds the addon waits for its answer (the press stays
-- greyed that long, and the addon buys nothing more). Buy next is UI_CONFIRM_BUY_NEXT's
-- caption. Lower case: it follows the title on one line.
L["SHOP_BUY_PENDING"] = "the game has up to %d seconds to confirm the purchase. Buy next waits until then."
-- Why the guided row's "Enable Buy next" press is greyed after the game refused the
-- addon's Buy next during this auction-house visit (it is offered again next visit).
-- Name the press as BUY_NEXT's caption reads in this language.
L["SHOP_TRY_REFUSED"] = "The game refused Buy next on this visit; buy in the auction house's own window."
-- The quiet press beside Complete purchase when the auction house's price moved under a
-- held purchase: declines it, nothing is bought, and the pane returns to the listings.
L["SHOP_DONT_BUY"] = "Don't buy"
-- The bar's sentence under "Price changed" when the auction house re-priced a held
-- purchase: the difference row beside it names both figures. Name the stage-two press as
-- its caption (UI_CONFIRM_COMPLETE_PURCHASE) reads in this language. Lower case: it
-- follows the title on one line.
L["SHOP_QUOTE_MOVED"] = "the auction house's price moved; nothing is bought until you press Complete purchase."
-- After "In combat:" on the Shopping bar: the press that works again, by name, as
-- AUC_COMBAT_BECAUSE names Post (UI_CONFIRM_POST_NEXT's caption in this language).
L["SHOP_COMBAT_BECAUSE"] = "Buy next works again when the fight ends."
L["AUC_PANE_POST_BAGS"] = "Post from your bags"
L["AUC_STATE_BAGS_EMPTY"] = "Nothing in your bags can be auctioned."
L["AUC_STATE_CHOOSE"] = "pick an item to price and post it, or price them all."
L["AUC_TITLE_CLOSED"] = "Auction house closed"
L["AUC_ROW_CHECKING"] = "Checking"
L["AUC_ROW_NEEDS_PRICE"] = "Needs price"
-- A bag row whose undercut would post under what a vendor pays: where it is worth more.
L["AUC_ROW_VENDOR"] = "Vendor it"
-- A post queue row nothing prices yet: not searched at the house this visit while no run of searches is pricing the list, or a row seen away from the house with no price; on the Classic clients also a priced row no search can reach until the house is reopened, the visit's searches being spent. Shopping says "Not searched" (SHOP_STATUS_WAITING); keep this no wider than AUC_ROW_REPRICE so the State column takes no width from the item names.
L["AUC_ROW_NOT_SEARCHED"] = "Unsearched"
-- A post queue row away from the auction house that a price the addon holds already prices:
-- the counterpart of AUC_ROW_NOT_SEARCHED, shown in the same State column. It claims no more
-- than that the row has a price; keep it no wider than AUC_ROW_REPRICE.
L["AUC_ROW_PRICED"] = "Priced"
-- The same row at the auction house, where no search has read it and none is under way: it
-- waits for the player, who prices it by picking the row (AUC_STATE_CHOOSE) or pressing
-- AUC_CHECK_PRICES; as AUC_ROW_VENDOR, a short instruction. A State cell: keep it no wider
-- than AUC_ROW_REPRICE.
L["AUC_ROW_PRICE_IT"] = "Price it"
-- The bags list's state filter: every row, whatever its state word (AUC_ROW_*).
L["AUC_FILTER_ALL"] = "All"
-- After the bags list's counters, where the filter hides some rows: how many it shows.
L["AUC_STATUS_SHOWN"] = "%d shown"
L["AUC_COL_HAVE"] = "In bags"
L["AUC_COL_SOURCE"] = "Price from"
L["AUC_COL_DURATION"] = "Duration"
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
-- A bag row's Price from cell where the price the market asks falls under the player's min
-- price. On Retail and WoW Forever it follows that figure's source and age ("min buyout ·
-- updated 2 h ago · under your min price"), and the row's Unit column shows the figure.
L["AUC_SOURCE_BELOW_FLOOR"] = "under your min price"
-- The same cell where it is too narrow for the age: the figure the Unit column shows is the
-- min buyout (before any search) or the lowest listing (once searched), and it is under the
-- player's min price. Keep "min buyout" and "min price" in the words this tab uses for them,
-- and keep it short: a cell too narrow for it says AUC_SOURCE_BELOW_FLOOR alone.
L["AUC_SOURCE_BUYOUT_UNDER_MIN"] = "min buyout under your min price"
L["AUC_SOURCE_LIVE_UNDER_MIN"] = "lowest listing under your min price"
L["AUC_SOURCE_OVER_MAX"] = "min price over your max"
L["AUC_SOURCE_VENDOR_MORE"] = "vendor pays more"
-- The same, where the figure shown beside it is at or over what the vendor pays and only the
-- auction house's cut ("the cut", its share of a sale) puts a post under that. As short as the English.
L["AUC_SOURCE_VENDOR_MORE_CUT"] = "vendor pays more after cut"
L["AUC_CHEAPER_WARNING"] = "a listing at %s each is cheaper"
L["AUC_EDIT_PRICE"] = "Price"
L["AUC_EDIT_PRICE_HINT"] = "type a price"
L["AUC_EDIT_STACK"] = "Stack"
L["AUC_EDIT_QUANTITY"] = "Quantity"
L["AUC_EDIT_STACKS"] = "Stacks"
L["AUC_EDIT_DURATION"] = "Duration"
L["AUC_EDIT_RESET"] = "Use suggested"
-- The bag row editor's press that takes the item off Post from your bags for good, and its
-- hover; Settings' Hidden items (UI_SETTINGS_HIDDEN) brings it back.
L["AUC_EDIT_HIDE"] = "Hide"
L["AUC_EDIT_HIDE_TIP"] = "Hides it from this list. Show it again in Settings."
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
-- Where the min price is also a share of the min buyout (Retail and WoW Forever): that
-- share's unit after the code's own "% ", and the caption of the share of value under it
-- ("Min price 95 % of min buyout", "At least 50 % of value"). Both stand in a narrow column.
L["AUC_RULES_OF_BUYOUT"] = "of min buyout"
L["AUC_RULES_AT_LEAST"] = "At least"
L["AUC_RULES_VENDOR"] = "Never post below the vendor price unless typed"
-- The same rule on Retail and WoW Forever, where it holds a post to what a vendor pays after the house's cut.
L["AUC_RULES_VENDOR_MORE"] = "Never post if a vendor pays more unless typed"
L["AUC_RULES_NOTE"] = "An item's value is its market value, else its min buyout, else what you last posted it at."
L["AUC_DEFAULT_REFUSED_INVALID"] = "That is not a value this setting takes. Nothing was changed."
L["AUC_DEFAULT_REFUSED_ORDER"] = "Your min price has to stay at or under your max price. Nothing was changed."
-- The same refusal where the share of value stands under the caption AUC_RULES_AT_LEAST.
L["AUC_DEFAULT_REFUSED_ORDER_AT_LEAST"] = "\"At least\" has to stay at or under your max price. Nothing was changed."
L["AUC_DEFAULT_REFUSED_UNREADABLE"] = "Your auctioning settings could not be read. Nothing was changed. Type /reload, then try again."
L["AUC_TERMS_REFUSED_NOT_LOCAL"] = "Only an item from your bags takes your own price."
L["AUC_TERMS_REFUSED_IN_FLIGHT"] = "A post of this item is still being confirmed. Wait for it first."
L["AUC_TERMS_REFUSED_TOO_LOW"] = "This auction house takes whole silver. Type at least 1 silver."
L["AUC_HIDE_REFUSED"] = "Only an item from your bags can be hidden."
L["AUC_HIDE_FULL"] = "The hidden list is full. Show one again in Settings first."
L["AUC_HIDE_UNREADABLE"] = "Your hidden items could not be read. Nothing was changed."
L["AH_POST_DEFER_NEEDS_PRICE"] = "No price for this item yet. Type the price you want."
L["AUC_NEEDS_PRICE_UNREAD"] = "No listings could be read for this item yet. Type the price you want."
L["AUC_SOURCE_CEILING"] = "your max price · %s"
L["AUC_SUB_HAVE"] = "%d in bags"
L["AUC_SUB_HAVE_TASK"] = "%d for this task"
L["AUC_SUB_STACKS_ONE"] = "stack of %d"
L["AUC_SUB_STACKS"] = "%d stacks of %d"
L["AUC_SUB_TO_POST"] = "%d to post"
L["AUC_SUB_LISTED"] = "%d of %d listed"
L["AUC_SUB_DURATION"] = "%d h listing"
L["AUC_SUB_NEUTRAL_HOUSE"] = "neutral auction house"
-- The focused row's line where nothing the player's rules measure prices the item: no
-- market value to compare the price box's offer with; then where it came from, and that
-- listing's age, bare ("3 m ago").
L["AUC_OFFER_LINE"] = "no market value to compare with · lowest listing %s, less your %s undercut · %s"
L["AUC_EDIT_ACCEPT"] = "Use this price"
L["AUC_EDIT_ACCEPT_FLOOR"] = "Use min price"
L["AUC_CANCEL_NO_LISTINGS"] = "You have nothing listed here. Post from your bags on the Auctioning tab, then scan."
L["AUC_CANCEL_UNSCANNED"] = "Press Scan my auctions to check your listings against the market."
-- Cancel scan's title over a press this auction house refuses outright (a neutral goblin
-- house and a task for the faction's house): the same words as SHOP_TITLE_NOT_HERE.
L["AUC_CANCEL_TITLE_NOT_HERE"] = "Not at this house"
-- Cancel scan's empty view after a press whose sweep gave its turn to another search (a
-- purchase, a post or the player's own) before it checked a listing. One sentence that
-- names the press; no line stands under it in this state.
L["AUC_CANCEL_YIELDED"] = "Another search interrupted your scan; press Scan my auctions again."
-- Cancel scan's list column heads over the player's own listing price and the lowest
-- found, both per item (a goblin compares stacks of 10 and 20). Short: each is a money
-- column's head, and a longer head widens the column at the item names' cost. The first
-- names whose price it is (the player's own), beside the lowest someone else asks; on a
-- row the player leads that second column says AUC_CANCEL_LOWEST_YOURS instead.
L["AUC_CANCEL_COL_PRICE_EACH"] = "Yours each"
L["AUC_CANCEL_COL_LOWEST_EACH"] = "Lowest each"
-- The narrow column beside them on Retail and WoW Forever: how many units other sellers ask less
-- for ("3", "500+"). One short word.
L["AUC_COL_CHEAPER"] = "Cheaper"
-- That column head's hover, one line: what its number counts.
L["AUC_COL_CHEAPER_TIP"] = "Units listed for less than yours."
-- Under "Lowest each" on a row whose Reason reads Lowest (AUC_OWNED_LOWEST): the lowest
-- price for one is the player's own. One short word in lower case, in the form that
-- stands for the column head's own word (the price).
L["AUC_CANCEL_LOWEST_YOURS"] = "yours"
-- The same cell where other sellers ask that very price as well: it is shared. One short word in
-- lower case, for the price (AUC_CANCEL_LOWEST_YOURS).
L["AUC_CANCEL_LOWEST_TIED"] = "tied"
-- That row's hover, beside the price the next seller asks for one: the lowest after the
-- player's own, so above it. A short label.
L["AUC_CANCEL_NEXT_LOWEST"] = "Next lowest"
-- The hover of a listing others match, beside how many units they list at exactly the player's
-- price ("Others at your price  12"). A short label.
L["AUC_CANCEL_OTHERS_SAME_PRICE"] = "Others at your price"
-- The bar line over a focused row whose price box offers a figure: the presses beside the box
-- that take one (AUC_EDIT_ACCEPT, AUC_STEPS_LEAD's steps) are what to pick from. Name none.
L["AUC_STATE_NEEDS_PRICE"] = "type a price or pick one."
L["AUC_STATE_NEEDS_PRICE_TYPED"] = "type a price above."
L["AUC_PRESS_STACK"] = "stack %d of %d"
-- A row of identical single items whose next press lists only part of what is left (its
-- cap, the game's own count or the deposit allows no more): how many of how many.
L["AUC_PRESS_LISTS"] = "lists %d of %d"
L["AUC_DETAIL_POST"] = "%d × %s each"
L["AUC_PLAN_TAG"] = "task list"
L["AUC_PLAN_TERMS"] = "set by your task list"
-- The fold press on Auctioning's My auctions head, beside its counts in the dock's narrow
-- column: one word each, as the head's title already names what it shows or hides.
L["AUC_MY_SHOW"] = "Show"
L["AUC_MY_HIDE"] = "Hide"
L["AUC_SETTINGS_NOTE"] = "How your items are posted: the undercut, the limits you accept and the duration."
L["AUC_SKIP_FIGURES"] = "lowest listing %s · your min price %s"
L["AUC_SKIP_FIGURES_AGED"] = "lowest listing %s · %s · your min price %s"
-- The same line where the price on offer passes the listings under the min price over: the listing it undercuts.
L["AUC_SKIP_NEXT"] = "lowest listing %s · your min price %s · next listing %s"
-- The min price in those lines where it is the posting rules' share of the min buyout
-- (Retail and WoW Forever, "Min price 95 % of min buyout" in Posting rules): the figure in
-- coins, then that share in percent. Keep "min buyout" in this tab's words for it.
L["AUC_MIN_OF_BUYOUT"] = "%s (%d%% of min buyout)"
-- A row its search has not priced yet, where the held min buyout already lands under
-- the min price: that figure, its age ("6 m ago") and the min price.
L["AUC_HELD_UNDER_MIN"] = "min buyout %s · %s · your min price %s"
L["AUC_STATE_BELOW_FLOOR"] = "use your min price or type a price to post anyway."
-- The same bar line on Retail and WoW Forever, naming the button where the min price is set:
-- "Posting rules" must read exactly as that button's caption (AUC_RULES_OPEN).
L["AUC_STATE_BELOW_FLOOR_RULES"] = "use your min price from Posting rules, or type a price to post anyway."
-- The same lines where the min price is what a vendor pays, named as that; AUC_STATE_VENDOR_MORE follows the bar's title (AUC_ROW_VENDOR) and its colon.
L["AUC_HELD_UNDER_VENDOR"] = "min buyout %s · %s · vendor price %s"
L["AUC_SKIP_VENDOR"] = "lowest listing %s · vendor price %s"
L["AUC_SKIP_VENDOR_AGED"] = "lowest listing %s · %s · vendor price %s"
L["AUC_STATE_VENDOR_MORE"] = "type a price to post anyway."
L["AUC_SKIP_OVER_MAX"] = "this house posts whole silver · your min price %s · your max price %s"
L["AUC_STATE_OVER_MAX"] = "use your min price or type a price."
-- Beside the auctioning price box while its text is not an amount it can read ("1.5g"):
-- a few words in the echo's place, with the warn mark. Keep it short (the dock's
-- column is narrow) and with no digit in it.
L["AUC_EDIT_PRICE_UNREADABLE"] = "Can't read this"
-- The detail line under that box: how a price is written. The three %s are this
-- client's own coin marks (gold, silver, copper), in that order.
L["AUC_EDIT_PRICE_HOW"] = "Type the price as whole numbers, each followed by %s, %s or %s."
-- The bar's title after a Post press that listed nothing and stands armed again;
-- the three values after it say why (two sentences each, after the title's colon).
L["AUC_TITLE_NOT_POSTED"] = "Not posted"
L["AUC_NOT_POSTED_UNREADABLE"] = "The price in the box could not be read. Fix it, or empty the box to use the suggested price."
-- The reading behind the press had aged, so the press re-checked the price instead.
L["AUC_NOT_POSTED_RECHECKED"] = "The price was checked again. Press Post to post at it."
-- The press set the price the player had typed (without Enter) instead of posting.
L["AUC_NOT_POSTED_TYPED"] = "Your price is set now. Press Post to post at it."
-- The bar while the price box holds a typed amount not set yet (after "Your move:").
L["AUC_PRICE_DRAFT"] = "press Enter to use the price you typed."
-- The bar over a post the game never confirmed, on Retail and WoW Forever (after "Not
-- confirmed:"), and the hover of the Post it holds: the way to post the item again, unless
-- the post shows among the player's listings (My auctions, AUC_PANE_MY_AUCTIONS), which
-- lets the item go by itself. "the post" is the one the bar names.
L["AUC_UNKNOWN_WAY_OUT"] = "if the post is not in My auctions, reopen the auction house to post again"
-- The title of a stop where the bags hold less than a row has left to post: each press
-- still lists what it always did, and the row ends short.
L["AUC_TITLE_SHORTFALL"] = "Fewer in your bags"
-- The stop's own press, naming how many its click lists (a press of about 150 units).
L["AUC_ACCEPT_POST_COUNT"] = "Post %d"
-- The stop's other press on the auctioning bar: it searches the item again.
L["AUC_DIFF_SEARCH_AGAIN"] = "Search again"
-- After "In combat:" on the auctioning bar: the press that comes back by name.
L["AUC_COMBAT_BECAUSE"] = "Post works again when the fight ends."
-- The same line on the Cancel scan bar: its press (UI_CONFIRM_CANCEL_NEXT's caption) by name.
L["AUC_CANCEL_COMBAT_BECAUSE"] = "Cancel next works again when the fight ends."
-- A price the player typed or picked that is under their own min price: the bar's title and
-- sentence before the press (it is still what posts).
L["AUC_TITLE_TYPED_LOW"] = "Low price"
L["AUC_TYPED_LOW_BAR"] = "Your price is under what your posting rules allow."
-- The bar's sentence where only what a vendor pays stands over the typed price (the detail
-- line names both figures). Post is UI_CONFIRM_POST_NEXT's caption.
L["AUC_TYPED_LOW_VENDOR_BAR"] = "A vendor pays more than your price nets after the cut. Post lists it as typed."
-- After "Low price:" (AUC_TITLE_TYPED_LOW) over a post that follows other sellers far down:
-- the min buyout the addon held for the item (an amount in coins) and how old that is.
L["AUC_LOW_FALLEN"] = "min buyout was %s · %s"
-- The detail line's figures for that price (each %s is an amount in coins).
L["AUC_TYPED_UNDER_BOTH"] = "under your min price %s and the vendor price %s"
L["AUC_TYPED_UNDER_MIN"] = "under your min price %s"
L["AUC_TYPED_UNDER_VENDOR"] = "under the vendor price %s"
-- The same line where the price is over what a vendor pays and only the auction house's
-- cut ("the cut", its share of a sale) puts it under: what the typed price brings after the
-- cut, then what a vendor pays for one (both in coins), as SELL_SLOT_UNDER_VENDOR says it.
L["AUC_TYPED_VENDOR_NETS"] = "nets %s after the cut · a vendor pays %s"
-- The bar while an earlier post is still being listed as several auctions: %s is that
-- post's item. Nothing posts by itself; the player presses again afterwards.
L["AUC_STILL_LISTING"] = "%s is still listing; you can post again when it finishes."
-- A short-bags stop on items posted one stack per press: what the bags hold, of how
-- many the row has left, and what this press lists (in that order).
L["AUC_DIFF_SHORT_BAGS"] = "your bags hold %d of the %d left to post; this press lists %d"
-- The offer line's two shorter forms: the lowest listing with no undercut taken off
-- (its figure, then its age), and, with no figure, when the listings were read.
L["AUC_OFFER_LINE_AT"] = "no market value to compare with · lowest listing %s · %s"
L["AUC_OFFER_LINE_AGE"] = "no market value to compare with · listings read %s"
-- The focused row's live figure on its detail line: the listing it undercuts, the
-- undercut taken off (both in coins) and the reading's age.
L["AUC_SOURCE_LIVE_UNDERCUT"] = "lowest listing %s, less your %s undercut · %s"
-- The same line where the reading passed a bait listing (SELL_BAIT_SKIPPED): the listing
-- the price undercuts, the undercut, how many units were passed and how many percent
-- lower they are listed, then when that listing was read ("just now", "5 m ago").
L["AUC_SOURCE_LIVE_UNDERCUT_BAIT"] = "next listing %s, less your %s undercut · skipped %s listed %s%% lower · read %s"
-- That line's middle clause alone, in the same words: added after a line that names a
-- reading's lowest listing (AUC_OFFER_LINE, AUC_SOURCE_LIVE_AT) where the reading passed a
-- bait listing, so the lowest it names is the first price past it.
L["AUC_BAIT_PASSED"] = "skipped %s listed %s%% lower"
-- The focused row's detail line where its max price decides: the listing its reading
-- found (its figure, then that reading's age); a figure held to the max price, and for
-- a bag row what that max price was measured off with its age; and, on a row asking
-- over its max price, that max price, what it was measured off and its source and age.
-- AUC_SOURCE_FLOOR_HELD: a figure the min price held up where the listing less the
-- undercut fell under it, on that line and, with the reading's age, in the row's cell.
-- AUC_SOURCE_ASKS is that row's cell in the list, AUC_STATE_ASKS the bar's line over
-- it, and AUC_ACCEPT_LOW the press that posts a task list's low price after its stop.
L["AUC_SOURCE_LIVE_AT"] = "lowest listing %s · %s"
-- Where the listing a post matches is the player's own (nobody else sells past a bait
-- listing): the row's cell with the reading's age, and the line with the price it matches.
-- The cell also names a waiting row's delivered min buyout that is the player's own listing,
-- with that figure's age ("updated 25 m ago"): such a row waits for its own search.
L["AUC_SOURCE_LIVE_OWN"] = "your listing · %s"
L["AUC_SOURCE_LIVE_OWN_AT"] = "your listing %s · %s"
L["AUC_SOURCE_CEILING_HELD"] = "capped at your max price"
L["AUC_SOURCE_CEILING_MARKET"] = "capped at your max price · from market value · %s"
L["AUC_SOURCE_FLOOR_HELD"] = "held to your min price"
L["AUC_SOURCE_MAX_BUYOUT"] = "your max price %s · from min buyout · %s"
L["AUC_SOURCE_MAX_MARKET"] = "your max price %s · from market value · %s"
L["AUC_SOURCE_MAX_LAST"] = "your max price %s · from your last post · %s"
L["AUC_SOURCE_ASKS"] = "over your max price"
-- The same words over a row whose reading stands over its max price.
L["AUC_STATE_ASKS"] = "type a price or pick one."
L["AUC_ACCEPT_LOW"] = "Post anyway"
-- Why a focused row waits for the player's price, on its detail line, while the bar
-- beside it asks for the price.
L["AUC_NEEDS_PRICE_UNREAD_WHY"] = "No listings could be read for this item yet."
L["AUC_NEEDS_PRICE_WHY"] = "No price for this item yet."
-- Beside a gear version ("of the Bear") that has no price of its own: the lowest buyout held
-- for the item in any version (coins; use the words of TOOLTIP_LABEL_ANY_VARIANT), and how old
-- that is. After the version's own listing (AUC_SOURCE_LIVE_AT), or alone where none is listed.
L["AUC_SOURCE_ANY_VARIANT"] = "any variant %s · %s"
-- Hovers: the searches-left counter, and the Price all items press.
L["AUC_BUDGET_TIP"] = "How many more items the addon may look up on this visit to the auction house, counted across Shopping, Auctioning and Cancel scan. Reopening the auction house starts a new count."
L["AUC_CHECK_PRICES_TIP"] = "Looks up every item in this list once, each using one of this visit's searches."
-- The Price all items hover once the visit's searches are spent: the press only re-reads the bags and auctions.
L["AUC_CHECK_PRICES_TIP_SPENT"] = "No searches are left on this visit, so this only reads your bags and your auctions again. Close and reopen the auction house to price the list."
-- The Price all items hover where no visit budget binds (Retail and WoW Forever).
L["AUC_CHECK_PRICES_TIP_PLAIN"] = "Checks up to %d of the items not checked in the last few minutes."
-- A task-list item with versions no search here can tell apart (an item level, a random
-- suffix): it is posted by hand in the house's own window, in its Sell tab (the modern
-- house) or its Auctions tab (the legacy one). %s is the item, then the task's count
-- and its stack size. Name the tab as the client does.
L["AUC_VARIANT_SELL_TAB"] = "This search can't tell the versions of %s apart. Post it yourself in the auction house's Sell tab: %d in stacks of %d."
L["AUC_VARIANT_AUCTIONS_TAB"] = "This search can't tell the versions of %s apart. Post it yourself in the auction house's Auctions tab: %d in stacks of %d."
-- A task-list row listed away from the auction house (a preview): what it waits for.
L["AUC_PREVIEW_TASK"] = "open the auction house to post this"
-- The In bags cell of a task-list row: its share of the item, of what the bags hold
-- ("24 of 40"). A narrow column: keep it this short.
L["AUC_HAVE_SHARE"] = "%d of %d"
-- A row's shortest second line in the dock's narrow column, where its whole reason is
-- cut (the focused row's line and the bar say it whole): posting switched off for
-- this addon release, and the visit's searches spent. A few words each.
L["AUC_SUB_POSTING_PAUSED"] = "posting paused"
L["AUC_SUB_NO_SEARCHES"] = "no searches left"
-- The bar's own short form of the AUC_VARIANT_* sentences above, after "Your move:".
L["AUC_VARIANT_BAR_SELL"] = "post it yourself in the auction house's Sell tab."
L["AUC_VARIANT_BAR_AUCTIONS"] = "post it yourself in the auction house's Auctions tab."
-- The bar after a Post press that set a stack size, stack count or duration the
-- player typed instead of posting (AUC_NOT_POSTED_TYPED is the same for a price).
L["AUC_NOT_POSTED_CHANGED"] = "Your change is set now. Press Post to post with it."
-- The press was over a task the task list then changed under the same revision (AHPost.lua
-- steps.checkChoke): nothing posted, and the row shows the task as it now stands.
L["AUC_NOT_POSTED_PLAN"] = "Your task list changed this task. Check what it shows now, then press Post."
-- The bar once the game's message gate reopened after a press it was shut for.
L["AUC_NOT_POSTED_BUSY"] = "The auction house was answering another request. Press Post to post now."
-- The detail line of a task-list row whose bags hold part of what it has left: the bags' count, then the task's remainder.
L["AUC_TASK_SHORT_BAGS"] = "%d of the %d left are in your bags"
-- Why the guided row's "Enable Post" press is greyed after the game refused the
-- addon's Post during this auction-house visit (it is offered again next visit).
-- Name the press as POST_NEXT's caption reads in this language.
L["AUC_TRY_REFUSED"] = "The game refused Post on this visit; post in the auction house's own window."
-- The same on the Cancel scan bar's guided row, greyed "Enable Cancel next" press: name
-- the press as UI_CONFIRM_CANCEL_NEXT's caption reads in this language.
L["AUC_CANCEL_TRY_REFUSED"] = "The game refused Cancel next on this visit; cancel in the auction house's own window."
-- The hover of that "Enable Cancel next" press while it is offered (Retail and WoW Forever),
-- under the press's own words: the press switches Cancel next on and cancels nothing itself;
-- Cancel next then cancels the listing highlighted in the list. The second sentence is what a
-- refusal by the game looks like. Name the press both times as UI_CONFIRM_CANCEL_NEXT's
-- caption reads in this language.
L["AUC_CANCEL_TRY_TIP"] = "This turns on Cancel next, which cancels the highlighted listing in one click. If the game blocks Cancel next, you get a blocked-action message and nothing is cancelled."
-- The Cancel scan bar's guided row while that press stands offered (Retail and WoW
-- Forever), after the title "Your move". The first %s is that press's caption ("Enable
-- Cancel next"), the second UI_CONFIRM_CANCEL_NEXT's ("Cancel next"), each as it reads in
-- this language and each in this language's quote marks, so neither reads as ordinary
-- words. The first press only turns Cancel next on; Cancel next then cancels the listing
-- the detail above names ("this listing"). The house's Auctions tab is not named beside
-- them. Lower case, as the fragment after the title.
L["AUC_CANCEL_GUIDED_TRY"] = "to cancel this listing, press \"%s\", then \"%s\"."
-- The Cancel scan bar's guided row ("your move: cancel it in the Auctions tab") over a
-- lowest price read too long ago to cancel on: the press that searches the item again
-- (about 150 units wide, where Cancel next stands), and the line after the title
-- "Numbers out of date" that names it.
L["AUC_CANCEL_CHECK_PRICE"] = "Check the price"
L["AUC_CANCEL_GUIDED_AGED"] = "press Check the price before you cancel this listing."
-- After the title "Left alone" (AUC_CANCEL_SKIPPED): a re-read found the player's listing
-- no longer needs cancelling. %s is the item's name. LOWEST: nobody sells it cheaper now;
-- LEFT: any other reason it left the listings to cancel.
L["AUC_CANCEL_RECHECK_LOWEST"] = "the price was checked again, and your %s is the lowest now."
L["AUC_CANCEL_RECHECK_LEFT"] = "the price was checked again, and your %s is no longer on the list to cancel."
-- My auctions folded to its head while a row is worked: what its hidden rows would have
-- said that cannot wait, the listings about to expire (AUC_OWNED_EXPIRING) and the sales
-- waiting in the mail (AUC_OWNED_SOLD), joined to the posted counts (AUC_STATUS_JOIN).
-- AUC_STATUS_POSTED is the posted count alone, where the head has no room for more. Open,
-- the head leads with AUC_STATUS_SOLD the same way: "1 sold · 3 posted" over four rows.
L["AUC_STATUS_EXPIRING_SOLD"] = "%d expiring · %d sold"
L["AUC_STATUS_EXPIRING"] = "%d expiring"
L["AUC_STATUS_SOLD"] = "%d sold"
L["AUC_STATUS_POSTED"] = "%d posted"
-- Posting switched off for this addon release (the website's switch): the row's state
-- word and the bar's title, in Shopping's word for the same switch (SHOP_STATUS_PAUSED),
-- since nothing was tried and nothing about the row is wrong.
L["AUC_ROW_PAUSED"] = "Paused"
-- Under the legacy auction house's Auctioning bar until the game has answered the
-- addon's Post once (its quiet "Enable Post" press tries it): what that
-- press changes and what a blocked try costs. "Auctions tab" is the game's own tab,
-- named as UI_GUIDED_POST_LEGACY names it.
L["AUC_TRY_POST_NOTE"] = "The addon lists each stack only when you press. If the game blocks it, nothing is posted and you can post in the Auctions tab."
-- Appended to AUC_RULES_NOTE on the posting rules where this game version has no
-- price pool (Classic Era): no market value or min buyout exists there, so an item is
-- priced from the auction house's current listings and the price the player last
-- posted it at. "version" is the game version.
L["AUC_RULES_ERA_NOTE"] = "On this version prices come from live listings and your last posted price."

-- The crafting menu working on its own in game (Crafting.lua, CraftQueue.lua): the
-- Recipes tab, the player's own queue, the Materials tab and the figures beside each.
-- Every figure names its source and age; no line says where data goes.
L["CRAFT_TAB_RECIPES"] = "Recipes"
-- One craft's profit and cost in the Queue and Recipes lists.
L["CRAFT_COL_PROFIT"] = "Profit each"
L["CRAFT_COL_COST"] = "Cost each"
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
L["CRAFT_RECIPE_SHOP_NONE"] = "select a recipe with missing materials."
L["CRAFT_QUEUED"] = "Queued: %s × %d. It is on the Queue tab."
L["CRAFT_QUEUE_EMPTY"] = "Pick a recipe on the Recipes tab, set how many, and press Queue."
L["CRAFT_QUEUE_EMPTY_TITLE"] = "Your queue is empty"
L["CRAFT_SHOW_RECIPES"] = "Show recipes"
-- The Queue banner while the profession window is open: `%s` the window's profession,
-- `%d` how many crafts the bags cover across the queue, each material counted once. It
-- counts crafts (casts), as CRAFT_FOOTER beside it and the nav badge do, and names the
-- unit; CRAFT_QUEUE_READY_ONE is its twin for exactly one craft.
L["CRAFT_QUEUE_READY"] = "%s is open · %d crafts ready."
L["CRAFT_QUEUE_READY_ONE"] = "%s is open · 1 craft ready."
L["CRAFT_QUEUE_NOT_LISTED"] = "Open %s once so the game lists this recipe."
L["CRAFT_QUEUE_OPEN_LINE"] = "Open %s to craft this."
-- What one press of the queue's Craft next makes, on its bar, in the words the next one opens with.
-- Beside its presses there is little room, and where the sentence does not fit it goes: keep it short.
L["CRAFT_QUEUE_PRESS_MAKES"] = "Each press makes %d."
-- The same note where the batch casts for a minute or more: the crafts one press makes, then how long
-- they take ("2 m", "1 h 5 m"; CRAFT_LEVEL_CASTING's words). It shares its row with four presses: keep it short.
L["CRAFT_QUEUE_PRESS_MAKES_TIME"] = "Each press makes %d · %s crafting"
L["CRAFT_QUEUE_REMOVE"] = "Remove"
L["CRAFT_QUEUE_REMOVE_NONE"] = "select a row of your own to remove it."
L["CRAFT_QUEUE_CLEAR"] = "Clear queue"
L["CRAFT_QUEUE_CLEAR_YES"] = "Yes, clear"
-- What the first Clear queue press asks, on the queue's bar beside the press that
-- answers it (CRAFT_QUEUE_CLEAR_YES): it shares one line with three presses, so it
-- stays short. `%d` is how many of the player's own recipes go.
L["CRAFT_QUEUE_CLEAR_CONFIRM"] = "Clear all %d recipes? Press again to confirm."
L["CRAFT_QUEUE_CLEAR_CONFIRM_ONE"] = "Clear this recipe? Press again to confirm."
L["CRAFT_QUEUE_QTY"] = "Queued"
L["CRAFT_QUEUE_REFUSE_STORE"] = "Your craft queue could not be read, so nothing was changed. Type /reload, then try again."
L["CRAFT_QUEUE_REFUSE_FULL"] = "Your craft queue holds %d recipes, the most it keeps. Remove one to add another."
L["CRAFT_QUEUE_REFUSE_QTY"] = "A queued recipe holds between 1 and %d crafts."
L["CRAFT_QUEUE_REFUSE_RECIPE"] = "That recipe cannot be queued: the game has not listed it for this character."
L["CRAFT_QUEUE_REFUSE_MISSING"] = "That recipe is not in your queue."
L["CRAFT_NO_PRICES"] = "No market prices here yet. Scan the auction house to see costs and profit."
-- The crafting panes' and the profession-window overlay's money is always ONE craft's,
-- so the cost and the window's verdict (_PROFIT_ONE, _LOSS_ONE) say "per craft" at every
-- quantity. The bare PROFIT and LOSS are the overlay's headline beside the addon's name.
L["CRAFT_FIGURE_COST"] = "Cost per craft"
L["CRAFT_FIGURE_COST_MISSING"] = "no price for %s"
L["CRAFT_FIGURE_VALUE"] = "Sells for"
L["CRAFT_FIGURE_CUT"] = "AH cut · %s%%"
L["CRAFT_FIGURE_PROFIT"] = "Profit"
L["CRAFT_FIGURE_LOSS"] = "Loss"
L["CRAFT_FIGURE_PROFIT_ONE"] = "Profit per craft"
L["CRAFT_FIGURE_LOSS_ONE"] = "Loss per craft"
L["CRAFT_FIGURE_EACH"] = "Each"
L["CRAFT_FIGURE_OLDEST"] = "oldest price: %s"
L["CRAFT_FIGURE_VENDOR"] = "vendor"
L["CRAFT_FIGURE_VENDOR_AGED"] = "vendor · seen %s"
-- The same where another of the player's own characters was asked the price, on the line of a
-- material or a recipe item and on its hover. `%s` is how long ago ("3 d ago", "just now") and may
-- stand anywhere in the phrase. The other character saw the price and is not the seller.
L["CRAFT_FIGURE_VENDOR_BY_OTHER"] = "vendor · seen by another character %s"
L["CRAFT_AGE_SCAN"] = "your scan · %s"
-- The one word before an age in a list cell on Retail and WoW Forever, for a price from the player's own
-- scan ("scan · 2 h ago"), as CRAFT_FIGURE_VENDOR and CRAFT_FIGURE_TRAINER stand before theirs. Lower case.
L["CRAFT_AGE_SCAN_WORD"] = "scan"
-- WoW Forever's delivered row in a list cell (TOOLTIP_FOREVER_ITEM_AGE shortened): a
-- delivery, not a scan, so it reads like CRAFT_AGE_UPDATED.
L["CRAFT_AGE_LAST_SCANNED"] = "updated %s"
L["CRAFT_AGE_VENDOR"] = "vendor · %s"
L["CRAFT_AGE_UPDATED"] = "updated %s"
-- A guildmate's or groupmate's scan in a list cell: whose scan it was, then the age
-- (TOOLTIP_PEER_AGED shortened the way CRAFT_AGE_SCAN shortens TOOLTIP_SCAN_AGED).
L["CRAFT_AGE_PEER"] = "%s's scan · %s"
-- Recipes tab: how a recipe's product stands at the auction house, in the narrow Sold/day cell where no
-- estimate of its sales does: nobody lists one now, or how many auctions of it there are (%s, digits grouped). The
-- first also ends the pane's Sells for line. Lower case; as short as the English.
L["CRAFT_NONE_LISTED"] = "none listed"
L["CRAFT_COUNT_LISTED"] = "%s listed"
L["CRAFT_SHOP_LIST_NAME"] = "Crafting materials"
L["CRAFT_SHOP_ADDED"] = "Added %d materials to your list '%s'."
L["CRAFT_SHOP_ADDED_ONE"] = "Added %d material to your list '%s'."
L["CRAFT_SHOP_ALREADY"] = "Your list '%s' already has every missing material."
-- The bar beside a greyed Shop missing, whose hover says it whole (CRAFT_SHOP_ALREADY): what is missing is on the
-- shopping list already. As short as the English: the bar has little room.
L["CRAFT_SHOP_ON_LIST"] = "Already on your list."
L["CRAFT_SHOP_FAILED"] = "Your shopping list could not be changed. Type /reload, then try again."
L["CRAFT_NEEDS_EMPTY"] = "Queue a recipe to see what it takes."
L["CRAFT_NEEDS_EMPTY_TITLE"] = "No materials yet"
L["CRAFT_NEEDS_FOOTER"] = "%d materials · %d short"
L["CRAFT_NEEDS_FOOTER_ONE"] = "%d material · %d short"
L["CRAFT_NEEDS_NO_SELECTION"] = "Select a material to see where else you hold it."
L["CRAFT_NEEDS_HELD_NOWHERE"] = "None in your banks, your mail or on your other characters."
-- The same place where character sync is off or no desktop app is in use: this list then
-- reads none of those places, so it says so rather than claim the player holds none.
L["CRAFT_NEEDS_NOT_COUNTED"] = "This list does not count your banks, mail or other characters."
L["CRAFT_NEEDS_SHOP"] = "Shop missing"
L["CRAFT_NEEDS_SHOP_NONE"] = "nothing on your queue is short."
L["CRAFT_NEEDS_UNPRICED"] = "plus %d with no price"
-- A recipe no press here can make (an enchant, a material choice, the separate
-- enchanting window): it is made in the game's own profession window.
L["CRAFT_STATUS_ELSEWHERE"] = "Profession window"
L["CRAFT_NO_PRICES_OFF"] = "Prices are switched off in the addon; counts and materials still work."
L["CRAFT_NO_PRICES_NO_POOL"] = "This realm has no market prices; counts and materials still work."
L["CRAFT_NO_PRICES_NO_SCAN"] = "No market prices yet; counts and materials still work."
L["CRAFT_FIGURE_EACH_SOURCE"] = "each · %s"
L["CRAFT_FIGURE_EACH_BARE"] = "each"
-- A material a recipe's cost takes as MADE from the character's own recipe instead of
-- bought (Retail and WoW Forever): "made" stands where a figure's source would, then the
-- source and age of the oldest price behind it. Where a material can be made or bought, the one
-- word stands on the Recipes pane with a small arrow after it, and a click turns it into the
-- other. Lower case: they stand among a line's words ("made · 16 m ago").
L["CRAFT_FIGURE_MADE"] = "made"
L["CRAFT_FIGURE_MADE_AGED"] = "made · %s"
L["CRAFT_FIGURE_BOUGHT"] = "bought"
-- The hover over a made-or-bought material line's words on the Recipes pane. "Shop this" is
-- the pane's press (CRAFT_BOM_SHOP), set off in quotes in its own words: for a made material
-- it lists what making it takes ("its materials": the materials of the material hovered).
L["CRAFT_MAKE_TIP_MADE"] = "Counted as made. \"Shop this\" lists its materials."
L["CRAFT_MAKE_TIP_DEARER"] = "The other way is cheaper."
-- A click on the words switches the material for the rest of the session: the other way's
-- price of one, then its source and age.
L["CRAFT_MAKE_TIP_TO_BUY"] = "Click to count it bought: %s each, %s."
L["CRAFT_MAKE_TIP_TO_MAKE"] = "Click to count it made: %s each, %s."
L["CRAFT_NEEDS_NOT_LISTED"] = "Open %s once so the game lists what your queue takes."
L["CRAFT_NEEDS_NOT_LISTED_ANY"] = "Open your profession windows once so the game lists what your queue takes."
L["CRAFT_COL_QUEUED"] = "Queued"
-- The Queue list's column: how many of the recipe's materials the bags hold enough of
-- for every queued craft, over how many it takes (its cells: CRAFT_QUEUE_MATS_ALL).
L["CRAFT_COL_MATS_ALL"] = "Materials"
L["CRAFT_STATUS_READY_PART"] = "Ready %d/%d"
L["CRAFT_STATUS_NEXT"] = "Next · %s"
L["CRAFT_COL_PROFESSION"] = "Profession"
L["CRAFT_PROFESSION_ALL"] = "All professions"
-- The Blizzard profession-window overlay (CraftOverlay.lua): figures drawn INSIDE the
-- game's own profession windows. CRAFT_OVERLAY_TITLE heads the detail block with the
-- addon's full name, never "BootyBay" alone (the neutral goblin auction house). The three
-- CELL_ forms are a recipe row's compact figure: a profit, a loss (the minus is the
-- loss's whole marker in a narrow cell) and, for a recipe that makes nothing to sell, its
-- cost; `%s` is the rounded amount with its coin. The detail's labels are the crafting
-- menu's (CRAFT_FIGURE_*); VALUE_MANY is "Sells for" where one craft makes several, `%d`
-- the count. The last five are the block's one-line notes: an enchant, a product or
-- material list the game did not name, and why no figure shows.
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
-- The Queue tab's banner while the profession window is open, some task on the list can
-- start, and nothing is selected: a task is crafted from its own detail, so Craft next
-- shows only once the player picks one. `%s` is the open profession's name.
L["CRAFT_QUEUE_SELECT_TASK"] = "%s is open · select a task to craft it."
-- CRAFT_STATUS_SHORT at a count of one.
L["CRAFT_STATUS_SHORT_ONE"] = "%d material short"
-- A material line in a detail pane the bags hold too few of: CRAFT_REAGENT_LINE's name,
-- count held and count needed, then how many more it takes. Drawn after a warn mark.
L["CRAFT_REAGENT_LINE_SHORT"] = "%s  %d / %d · short %d"
-- Why an enchant has no press in the crafting menu, on its bar: it goes on an item the
-- player picks after the cast, which only the profession window can do.
L["CRAFT_BLOCKED_ENCHANT_TARGET"] = "an enchant goes on an item you choose: cast it from the"
    .. " profession window, then click the item."
-- A task's Status cell while crafting is paused for this addon release (the banner says
-- the same with ACTION_REASON_RELEASE_OFF); CRAFT_STATUS_SWITCHED_OFF is the addon's
-- own switch.
L["CRAFT_STATUS_PAUSED"] = "Paused"
-- The Gather list's column: where the task list says to get the item.
L["CRAFT_COL_SOURCE"] = "Source"
-- The Recipes and Queue detail's verdict for the whole quantity on the stepper or in the
-- queue, under the per-craft one; `%d` is how many crafts (always more than one).
L["CRAFT_FIGURE_PROFIT_MANY"] = "Profit for %d"
L["CRAFT_FIGURE_LOSS_MANY"] = "Loss for %d"
-- The banner's sentence once the in-game prices this session showed have ended (the
-- tooltip's TOOLTIP_WINDOW_CLOSED says the same in chat): _LAPSED where a delivery brings
-- them back (every install the desktop app writes), _LAPSED_SCAN where only the player's
-- own scan does. Neither says "yet" nor implies prices can be bought; the overlay's
-- narrow block uses the first clause alone.
L["CRAFT_NO_PRICES_LAPSED"] = "Your prices have expired; the desktop app brings new ones. Counts"
    .. " and materials still work."
L["CRAFT_NO_PRICES_LAPSED_SCAN"] = "Your prices have expired. Scan the auction"
    .. " house again to refresh them."
L["CRAFT_OVERLAY_NO_PRICES_LAPSED"] = "Your prices have expired."
-- The Recipes banner while the profession chooser narrows the list: how many it shows
-- of every recipe seen, then the chosen profession's name (`%s`, the game's own), as a
-- sentence: the realm's price note follows it on the same line.
L["CRAFT_BOM_LISTING_NARROWED"] = "%d of %d recipes · %s."
-- The Recipes list cell for a recipe short of several materials: CRAFT_BOM_SHORT_ENTRY's
-- first material (`%s`, "3 × Mycobloom"), then how many other materials are short
-- (`%d`). The row's hover lists them all.
L["CRAFT_BOM_SHORT_MORE"] = "Short %s +%d more"
-- A note under the overlay block's and the crafting pane's cost, where the recipe has an
-- optional or finishing slot: the cost counts the required materials only.
L["CRAFT_OVERLAY_OPTIONAL_UNCOSTED"] = "Cost leaves out optional materials."
-- A queue row's detail where another row in the queue needs the same materials and the
-- bags hold enough for only one of them first; CRAFT_QUEUE_READY counts them once.
L["CRAFT_QUEUE_SHARES"] = "Another row in your queue uses the same materials: crafting one"
    .. " leaves less for the other."
-- The profession-window block's verdict with its age on one row, on the legacy window
-- whose fold can cut the line under it: CRAFT_FIGURE_PROFIT or _LOSS, then the age
-- ("updated 30 m ago"). Used only where it fits beside the addon's name and the money.
L["CRAFT_OVERLAY_HEADLINE_AGED"] = "%s · %s"
-- The profession window's materials and its basis switch (Retail and WoW Forever).
-- PART_EACH is the price of one of a material, beside the game's own row for it (`%s` the
-- money); PART_EACH_BY adds what priced it where that is a merchant (CRAFT_FIGURE_VENDOR)
-- or the basis the player did not pick (SHOP_LOWEST_BUYOUT, SHOP_MARKET_VALUE). PART is
-- the same material as a line of the block: how many one craft takes (`%d`), the item's
-- name, then the PART_EACH words for the price of one; PART_UNPRICED is one nothing
-- prices. BASIS leads the switch between those two bases and labels its Settings row.
-- CRAFT_FIGURE_BASIS_AGED leads a figure's source and age with its basis where that is
-- the one not picked.
L["CRAFT_OVERLAY_PART_EACH"] = "%s each"
L["CRAFT_OVERLAY_PART_EACH_BY"] = "%s each · %s"
L["CRAFT_OVERLAY_PART"] = "%d × %s · %s"
L["CRAFT_OVERLAY_PART_UNPRICED"] = "%d × %s"
L["CRAFT_OVERLAY_BASIS"] = "Priced by"
-- The Settings switch for the same choice, on the "Selected recipe" line: ticked is
-- market value, unticked min buyout. Its hover says what it changes.
L["PREF_CRAFT_MARKET"] = "By market value"
L["PREF_CRAFT_MARKET_HINT"] = "Prices the profession window and the Crafting menu by market value,"
    .. " where an item has one, instead of min buyout."
-- The profession window's best recipes (Retail and WoW Forever): BEST_TITLE heads the strip
-- under the selected recipe's table that names the craft that comes next, then, best first, up
-- to three known recipes with the most profit per craft, and labels its Settings switch where
-- that switch takes a row of its own: what is best to do now, not "most profitable", since the
-- first line may be a craft for the queue or for a skill point. PREF_CRAFT_BEST is that switch,
-- on the "Selected recipe" line; its hover says what it shows.
L["CRAFT_OVERLAY_BEST_TITLE"] = "Best now"
-- The strip's own lines. NEXT is the craft that comes next on the player's craft queue: the
-- recipe, then how many. ROUTE is the leveling route's current step: the skill the step ends at,
-- the recipe, how many crafts ("To 70: Linen Belt × 19"). ROUTE_NONE stands where the player has
-- no route yet, the way in to one: `%d` is the skill it would lead to. Each is a press that opens
-- this addon's window on that page. At their right end stands CRAFT_TAB_QUEUE, or for a queued
-- craft short of something CRAFT_STATUS_SHORT, and for a step still to be learned a Status word
-- (CRAFT_LEVEL_MARK_LEARN). The heading's right end holds CRAFT_LEARN_FOOTER.
L["CRAFT_OVERLAY_NEXT"] = "%s × %d"
L["CRAFT_OVERLAY_ROUTE"] = "To %d: %s × %d"
L["CRAFT_OVERLAY_ROUTE_NONE"] = "Cheapest route to %d"
-- The press under "Cost per craft" in the profession window. SHOP is its word until the recipe is
-- queued: it opens a small box for how many crafts, queues them and puts the missing materials on
-- the player's shopping list, with no other window opened (so never "go to Shopping"). Then it
-- says how many of the recipe's materials are still to buy (MANY, ONE), or NONE. HINT and QUEUED
-- are its hover before and after (in QUEUED `%d` is how many crafts are on the queue). COUNT stands
-- beside the open box: how often to make the recipe, never how many pieces, since a craft of some
-- recipes makes several (CRAFT_FIGURE_COST above the box is one craft's too).
L["CRAFT_OVERLAY_SHOP"] = "Shop this"
L["CRAFT_OVERLAY_SHOP_MANY"] = "%d materials to buy"
L["CRAFT_OVERLAY_SHOP_ONE"] = "1 material to buy"
L["CRAFT_OVERLAY_SHOP_NONE"] = "Nothing to buy"
L["CRAFT_OVERLAY_SHOP_HINT"] = "Queues it and puts the materials you lack on your shopping list."
L["CRAFT_OVERLAY_SHOP_COUNT"] = "How many crafts?"
L["CRAFT_OVERLAY_SHOP_QUEUED"] = "%d on your queue. Click to change it; 0 takes it off."
-- The hover of a recipe's row in the game's profession window while a craft can still win a skill
-- point: how likely one is, and what one point costs in materials; _VENDORED where what a vendor
-- pays for the product is taken off it (CRAFT_LEVEL_EXPECTED's "after vendoring").
L["CRAFT_OVERLAY_POINT_CHANCE"] = "Chance of a skill point"
L["CRAFT_OVERLAY_POINT_COST"] = "Cost per skill point"
L["CRAFT_OVERLAY_POINT_COST_VENDORED"] = "Cost per skill point after vendoring"
L["PREF_CRAFT_BEST"] = "Best recipes"
L["PREF_CRAFT_BEST_HINT"] = "What to craft next and which recipes pay most, under the selected"
    .. " recipe's table."
L["CRAFT_FIGURE_BASIS_AGED"] = "%s · %s"
-- A Queue row's Materials cell: how many of the recipe's materials (`%d`) the bags hold
-- enough of for every queued craft of the row, over how many it takes (`%d`). "for all"
-- names that scope beside the Status cell, which counts crafts ("Ready 2/5").
L["CRAFT_QUEUE_MATS_ALL"] = "%d/%d for all"
-- A Recipes list Status cell for a recipe the bags hold enough for: its status word (`%s`,
-- CRAFT_STATUS_READY or CRAFT_STATUS_ELSEWHERE), then how many casts the bags make (`%d`),
-- so the count stays on screen where the narrow list gives up its Make column.
L["CRAFT_BOM_STATUS_MAKES"] = "%s · %d"

-- The vendor and warehouse menus' own strings (VendorHistory.lua, Warehouse.lua,
-- MoveAdapter.lua's two local refusals, Logistics.lua's warehouse banners, and the
-- merchant and bank docks in UI/AHDock.lua). VENDOR_* is the vendor History tab, its
-- merchant dock and the chat lines before and after a sale worth far more at auction;
-- WAREHOUSE_* is the Rules tab, the one-press move list and the bank dock. In the
-- money sentences a `%s` is an amount already written in the client's coin marks, the
-- `%s` inside parentheses is a price's source and age (BBB:PriceAgeText), and an
-- item's `%s` is its link or name; `%d` is a count, except in VENDOR_DOCK_NOTHING_WORTH,
-- where it is how many times the vendor price the auction house must bring (2). The policy phrases
-- (WAREHOUSE_POLICY_*_N and *_TEXT) and the lowercase run and refusal sentences follow
-- an item name and a colon, so they start lowercase and carry no final stop of their
-- own where the English has none.
L["VENDOR_ITEM_FALLBACK"] = "Item %d"
-- The chat lines, said only while the panel beside the merchant is not on screen, and with
-- no figure: before a sale the carried stacks worth far more at auction, after one the
-- stacks just sold. `%s` is the first stack's name, `%d` how many others. Keep each to one
-- chat row.
L["VENDOR_WARN_CHAT_ONE"] = "%s is worth more at auction."
L["VENDOR_WARN_CHAT_MANY"] = "%s and %d more are worth more at auction."
L["VENDOR_WARN_SOLD"] = "Buy back %s: worth more at auction."
L["VENDOR_WARN_SOLD_MANY"] = "Buy back %s and %d more: worth more at auction."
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
L["VENDOR_EMPTY_RANGE"] = "Nothing was sold to a merchant in this range."
L["VENDOR_EMPTY_RANGE_TITLE"] = "Nothing in this range"
L["VENDOR_HISTORY_OFF"] = "The vendor history is switched off in the addon."
L["VENDOR_VALUES_CLOSED"] = "No market prices here yet. Scan the auction house to see what these would fetch."
L["VENDOR_BOUGHT_BACK"] = "Bought back"
L["VENDOR_BOUND"] = "Bound"
L["VENDOR_COL_NOTE"] = "Note"
L["VENDOR_BUYBACK_POINTER"] = "It is still in this session's buyback list: buy it back on the merchant's Buyback tab."
L["VENDOR_CLEAR_OLDER"] = "Clear %d older sales"
L["VENDOR_CLEAR_OLDER_ONE"] = "Clear 1 older sale"
L["VENDOR_CLEAR_ALL"] = "Clear all %d sales"
L["VENDOR_CLEAR_ALL_ONE"] = "Clear the 1 sale"
L["VENDOR_CLEAR_AGAIN_ONE"] = "Press again to clear 1 sale"
L["VENDOR_CLEAR_AGAIN_MANY"] = "Press again to clear %d sales"
L["VENDOR_CLEAR_TIP"] = "Clears the sales older than the range chosen above and keeps the ones listed. With All chosen, it clears them all."
L["VENDOR_OPEN_HISTORY"] = "Open history"
L["VENDOR_OPEN_TASKS"] = "Open task list"
L["VENDOR_DOCK_TAB"] = "Vendor"
L["VENDOR_DOCK_WORTH_MORE"] = "Worth more on the auction house"
L["VENDOR_DOCK_NOTHING_WORTH"] = "Nothing here would bring %d× its vendor price and %s more at auction, after its cut."
L["VENDOR_DOCK_NO_PRICES"] = "No market prices here yet. Scan the auction house to check these before you sell."
-- Retail and WoW Forever's words for the list of items worth more when it is empty while
-- auction prices are open: nothing carried is worth far more at auction than a vendor pays.
L["VENDOR_DOCK_WORTH_NONE"] = "Nothing you carry is worth far more at auction."
L["VENDOR_DOCK_NO_PRICES_SHORT"] = "No auction prices yet: scan the auction house."
-- The merchant dock's list of what to sell (Retail and WoW Forever): the words of an empty
-- list, and the muted line under a list that has no auction prices to judge by. Grey items and
-- soulbound gear need no price and stand on it all the same: "other items" are what it leaves out.
L["VENDOR_DOCK_SELL_EMPTY"] = "Nothing to sell here."
L["VENDOR_DOCK_SELL_NO_PRICES"] = "No auction prices now, so other items are not listed."
-- In the line's place where only the player's own scan of the auction house brings prices and
-- none was made yet.
L["VENDOR_DOCK_SELL_NO_SCAN"] = "Other items are listed after your first scan."
L["VENDOR_DOCK_SELL_NO_POOL"] = "This realm has no auction prices, so other items are not listed."
-- Under the list to sell while the vendor history is switched off: Sell is the press
-- (VENDOR_DOCK_SELL_PRESS) that is then not offered. The panel's only line about it.
L["VENDOR_DOCK_SELL_NO_HISTORY"] = "Sell needs the vendor history, which is off."
-- The merchant dock (Retail and WoW Forever): its two tabs, the list to sell and the carried
-- stacks the auction house pays far more for, each counting its list's rows (a count, never
-- a figure; no count at zero), keep short so both fit one row in every language; the hover
-- of the press at the tabs' end, naming what it opens in Settings, a tab or a group of one
-- (UI_SETTINGS_TAB_SECTIONS, PREF_GROUP_BAGS);
-- the Sell press, and the bar's whole line while no row is selected.
L["VENDOR_DOCK_TAB_SELL"] = "To sell"
L["VENDOR_DOCK_TAB_SELL_COUNT"] = "To sell (%d)"
L["VENDOR_DOCK_TAB_WORTH"] = "Worth more"
L["VENDOR_DOCK_TAB_WORTH_COUNT"] = "Worth more (%d)"
L["VENDOR_DOCK_SETTINGS_TIP"] = "Opens Settings: %s"
L["VENDOR_DOCK_SELL_PRESS"] = "Sell"
-- The bar's count beside the item's name with a row selected whose item is in four or more
-- stacks: one press of Sell sells one stack, so this names that stack's count (first) of
-- the row's whole count (second), e.g. "×20 of 87" under a row reading "Linen Cloth ×87".
-- Keep the "×" and keep it short.
L["VENDOR_DOCK_STACK_OF"] = "×%d of %d"
L["VENDOR_DOCK_PICK"] = "Select an item to sell."
-- The bar's whole line with no row selected once the game refused the addon's Sell.
L["VENDOR_DOCK_PICK_GUIDED"] = "Right-click a listed item in your bags to sell it."
L["VENDOR_DOCK_TRY_REFUSED"] = "The game refused Sell here; right-click the item in your bags."
L["VENDOR_DETAIL_SOLD"] = "%s ×%d sold for %s (%s each)."
L["VENDOR_DETAIL_SOLD_AT"] = "%s ×%d sold to %s for %s (%s each)."
L["VENDOR_DETAIL_BOUND"] = "It was bound, so it could not have been listed on the auction house."
L["VENDOR_DETAIL_AUCTION"] = "On the auction house now: %s (%s each; %s)."
L["VENDOR_VALUES_SOURCE"] = "Auction now: min buyout or market value · %s"
L["VENDOR_VALUES_OLDEST"] = "Auction now: min buyout or market value · oldest price: %s"
L["VENDOR_TOTALS"] = "Total: %d sales, %d items"
L["VENDOR_TOTALS_ONE"] = "Total: 1 sale"
L["VENDOR_TOTALS_PRICED"] = "%d of %d priced"
L["VENDOR_TOTALS_BACK"] = "%d bought back, not counted"
L["VENDOR_TOTALS_JOIN"] = "%s · %s"
L["VENDOR_KEPT_OLDER"] = "%d sales kept on this character, %d of them older than this range."
L["VENDOR_REFUSED"] = "%d more were not recorded because the history is full; clear the older sales below to record again."
L["VENDOR_REFUSED_ONE"] = "1 more was not recorded because the history is full; clear the older sales below to record again."
L["VENDOR_SALES_ONE"] = "%d sale"
L["VENDOR_SALES_MANY"] = "%d sales"
-- The same count while a search narrows the Vendor History list: the sales the list shows,
-- then all the sales in the chosen range ("1 of 4 sales"), as the Ledger's head counts a
-- search. The first is for a range of one sale.
L["VENDOR_SALES_OF_ONE"] = "%d of %d sale"
L["VENDOR_SALES_OF_MANY"] = "%d of %d sales"
L["VENDOR_COL_VENDOR_PAYS"] = "Vendor"
L["VENDOR_COL_AUCTION_DOCK"] = "Auction"
L["VENDOR_DOCK_ITEM_COUNT"] = "%s ×%d"
-- A row of the merchant panel's To sell list whose item is in two or three bag stacks: the
-- item's name, its whole count (%d), then each stack's count joined by " + " in bag order
-- (%s), e.g. "Silk Cloth ×27 (20 + 7)". Keep the "×" and the brackets.
L["VENDOR_DOCK_ITEM_STACKS"] = "%s ×%d (%s)"
L["VENDOR_DOCK_VISIT"] = "This visit: sold %d items in %d sales for %s."
L["VENDOR_DOCK_VISIT_ONE"] = "This visit: sold %s ×%d for %s."
L["VENDOR_DOCK_VISIT_NONE"] = "Nothing sold at this merchant yet; your sales are recorded as you make them."
L["VENDOR_DOCK_VISIT_ALL_BACK"] = "This visit: you bought back everything you sold."
L["VENDOR_BOUGHT_BACK_NOT_COUNTED"] = "Bought back, not counted: %d."
L["VENDOR_DOCK_SOURCE"] = "Auction values: min buyout or market value · %s"
L["VENDOR_DOCK_SOURCE_OLDEST"] = "Auction values: min buyout or market value · oldest price: %s"
-- Retail and WoW Forever's one-line source line under the dock's list: %s is the age, "2 m ago"
-- (BBB:PriceAgeText); the two lines above are its hover there. Also under the notice of a stack
-- just sold that was worth more at auction, for that stack's price.
L["VENDOR_DOCK_SOURCE_CUT"] = "Auction prices: %s"
L["VENDOR_DOCK_SOURCE_OLDEST_CUT"] = "Auction prices, oldest: %s"
-- The same line under either list (To sell, Worth more), whose Auction figures are each stack
-- after the auction house's cut ("the cut", its share of a sale): %s is the age, the oldest
-- price's where they differ. The second is the shorter form drawn where the first does not fit
-- on the line; it must keep the cut and say it is the auction house's ("AH cut", as in
-- "vendor price plus AH cut"), since the line stands beside a merchant.
L["VENDOR_DOCK_SOURCE_NET_CUT"] = "Auction prices after the cut: %s"
L["VENDOR_DOCK_SOURCE_NET_SHORT"] = "Prices after AH cut: %s"
L["VENDOR_WARN_WORTH"] = "%s ×%d is worth %s on the auction house"
L["VENDOR_WARN_NEXT"] = "Buy it back on the merchant's Buyback tab."
-- Retail and WoW Forever's sold-stack warning: its title per item and its next step.
L["VENDOR_WARN_WORTH_AUCTION"] = "%s ×%d is worth %s at auction"
L["VENDOR_WARN_NEXT_BUYBACK"] = "Buy it back on the Buyback tab."
-- WoW Forever: a piece of gear whose variant ("of the Bear") has no price of its own, warned
-- of on the min buyout that variant was last seen at. The callout's title has the piece's
-- name, the count (%d), that min buyout (coin marks, for one) and that sighting's age as
-- UI_AGE_AGO writes it ("3 d ago", "just now"), and no vendor figure.
-- "min buyout" is the term of the tooltip's rows. The two unpriced lines count the variants
-- of gear the player carries that nothing here prices; "no price" is TOOLTIP_VARIANT_UNPRICED's
-- meaning: none is held, and nothing is said about whether one is listed. Keep them one line.
L["VENDOR_WARN_SEEN_AUCTION"] = "%s ×%d: last-seen min buyout %s, %s"
L["VENDOR_UNPRICED_VARIANTS_ONE"] = "No price for 1 variant you carry."
L["VENDOR_UNPRICED_VARIANTS"] = "No price for %d variants you carry."
-- The worth-more list's Auction cell for such a piece named on its last sighting: a muted
-- label in place of a figure (the row's hover, the piece's own tooltip, says that min buyout
-- and its age). It must fit the money column on one line: keep it two short words at most.
L["VENDOR_DOCK_SEEN_CELL"] = "Last seen"
-- One item's state, the participle of BAG_SPACE_KEEP: the merchant dock's list to sell draws
-- it in a kept row's Vendor cell in place of its figure, muted, and a sale refused for a kept
-- stack says it alone. One short word: it must fit the money column.
L["VENDOR_DOCK_KEPT"] = "Kept"
-- The merchant dock's press over a picked kept row of its list to sell: it takes the item off
-- the kept list and sells nothing, so it must never read as selling or offering the item.
-- At most about 18 characters: the bar's slot at text scale 1.3.
L["VENDOR_DOCK_STOP_KEEPING"] = "Stop keeping"
L["VENDOR_SETTINGS_UNREADABLE"] = "Your vendor settings could not be read. Nothing was changed. Type /reload, then try again."
L["VENDOR_DOCK_UNRECORDED_ONE"] = "Your vendor history is full, so this sale was not recorded; clear older sales in the Vendor section's History tab."
L["VENDOR_DOCK_UNRECORDED"] = "Your vendor history is full, so %d sales at this visit were not recorded; clear older sales in the Vendor section's History tab."
-- Retail and WoW Forever's visit line, drawn only once the visit has a sale or a
-- buy-back to state, and the line under it while a full history keeps a sale out
-- (the Classic dock keeps VENDOR_DOCK_VISIT* and VENDOR_DOCK_UNRECORDED*).
L["VENDOR_DOCK_SOLD_ONE"] = "Sold %s ×%d for %s"
L["VENDOR_DOCK_SOLD"] = "Sold %d items in %d sales for %s"
L["VENDOR_DOCK_ALL_BACK"] = "Bought back everything you sold."
L["VENDOR_DOCK_FULL_ONE"] = "History full: 1 sale not recorded; clear older sales."
L["VENDOR_DOCK_FULL"] = "History full: %d sales not recorded; clear older sales."
-- A full history whose range on screen already shows every sale kept, so the clear
-- press below has nothing to take: the sentence names the range that frees room. %s is
-- one of the range chips' own words (VENDOR_RANGE_7D, VENDOR_RANGE_ALL ...), as the chip
-- shows it; the _RANGE form's %d counts the sales not recorded.
L["VENDOR_REFUSED_RANGE_ONE"] = "1 more was not recorded because the history is full. Choose %s above, then clear the older sales to record again."
L["VENDOR_REFUSED_RANGE"] = "%d more were not recorded because the history is full. Choose %s above, then clear the older sales to record again."
-- What the clear press did, said under the list until the history changes again. The
-- _FULL forms follow a clear that made room in a full history.
L["VENDOR_CLEARED_ONE"] = "Cleared 1 sale."
L["VENDOR_CLEARED"] = "Cleared %d sales."
L["VENDOR_CLEARED_FULL_ONE"] = "Cleared 1 sale; new sales are kept again."
L["VENDOR_CLEARED_FULL"] = "Cleared %d sales; new sales are kept again."
-- The Vendor section's Task list tab with the count of rows it lists; keep it short.
L["VENDOR_TAB_TASKS_COUNT"] = "Task list (%d)"
-- The merchant dock's pointer at the task list's vendor rows, which the window's Vendor
-- section lists and works. %d counts them.
L["VENDOR_DOCK_TASKS_ONE"] = "Your task list has 1 vendor task, in the Vendor section."
L["VENDOR_DOCK_TASKS"] = "Your task list has %d vendor tasks, in the Vendor section."
L["WAREHOUSE_ITEM_FALLBACK"] = "Item %d"
L["WAREHOUSE_REFUSE_STORE"] = "Your warehouse rules could not be read, so nothing was changed. Type /reload, then try again."
L["WAREHOUSE_REFUSE_FULL"] = "You have %d rules, the most the warehouse keeps. Remove one to add another."
L["WAREHOUSE_REFUSE_ITEM"] = "Choose an item first."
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
L["WAREHOUSE_NEW_RULE_HEADING"] = "New rule: %s"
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
L["WAREHOUSE_MOVE_ALL_UNVERIFIED"] = "Move all is untested on this version of WoW. If the game blocks a move, drag the stacks yourself."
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
L["WAREHOUSE_EMPTY_BECAUSE"] = "A rule keeps a set number of an item in your bags."
L["WAREHOUSE_FIND_PLACEHOLDER"] = "Type a name or shift-click an item"
L["WAREHOUSE_FIND_HINT"] = "Type part of a name or an item number, or shift-click or drag an item here."
L["WAREHOUSE_ADD_NEEDS_ITEM"] = "Choose an item first."
L["WAREHOUSE_VALUES_CLOSED"] = "No market prices here yet. Scan the auction house to see what these would fetch."
L["WAREHOUSE_BANK_SHUT"] = "Bank counts show while your bank is open."
L["WAREHOUSE_DOCK_TAB"] = "Warehouse"
L["WAREHOUSE_EDIT_RULES"] = "Edit rules"
L["WAREHOUSE_DOCK_NO_RULES"] = "No rules yet."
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
L["WAREHOUSE_PREVIEW_OTHER"] = "%s: %s. This rule is for another character, so nothing moves here."
L["WAREHOUSE_VALUES_SOURCE"] = "Value of what you hold: min buyout or market value · %s"
L["WAREHOUSE_VALUES_OLDEST"] = "Value of what you hold: min buyout or market value · oldest price: %s"
L["WAREHOUSE_RULES_ONE"] = "%d rule"
L["WAREHOUSE_RULES_MANY"] = "%d rules"
L["WAREHOUSE_RUN_DONE"] = "moved %d items in %d stacks."
L["WAREHOUSE_RUN_DONE_ONE"] = "moved one stack of %d."
L["WAREHOUSE_RUN_STOPPED"] = "stopped as you asked, after %d stacks."
L["WAREHOUSE_RUN_STOPPED_ONE"] = "stopped as you asked, after one stack."
-- Move all stopped because one item's count changed under it: the two figures are how many
-- the run still had left to move and how many the rule wants moved now, never how many the
-- player holds. In _NAMED the first %s is the item's name.
L["WAREHOUSE_RUN_CHANGED"] = "the amount to move changed from %s to %s. Press Move all to"
    .. " continue."
L["WAREHOUSE_RUN_CHANGED_ITEM"] = "your bags changed during the moves; press Move all to continue."
L["WAREHOUSE_RUN_CHANGED_NAMED"] = "the amount of %s to move changed from %s to %s. Press Move all"
    .. " to continue."
L["WAREHOUSE_RUN_UNKNOWN"] = "a stack did not land where it was sent, so the list stopped; check your bags and bank."
L["WAREHOUSE_RUN_PROGRESS"] = "%d of about %d stacks moved."
L["WAREHOUSE_RUN_PROGRESS_ONE"] = "moving 1 stack."
L["WAREHOUSE_RUN_SUMMARY_ONE"] = "1 move, %d items in about %d stacks"
L["WAREHOUSE_RUN_SUMMARY_ONE_STACK"] = "1 move, one stack of %d"
L["WAREHOUSE_RUN_SUMMARY_MANY"] = "%d moves, %d items in about %d stacks"
L["WAREHOUSE_DOCK_HEAD"] = "%d moves to make at this bank, from %d rules."
L["WAREHOUSE_DOCK_HEAD_ONE"] = "1 move to make at this bank."
L["WAREHOUSE_DOCK_HEAD_ONE_RULE"] = "%d moves to make at this bank, from 1 rule."
-- The Moves tab's press while the player has no rule yet.
L["WAREHOUSE_ADD_FIRST_RULE"] = "Add a rule"
-- The hover on Move up and Move down: what the order of rules is for.
L["WAREHOUSE_RULE_ORDER_TIP"] = "Moves the selected rule in this list. Move all makes your rules' moves in this order."
-- Remove's caption after its first press; a second press removes the rule.
L["WAREHOUSE_REMOVE_AGAIN"] = "Press again to remove"
-- Why Remove, Move up, Move down and Turn off are greyed while no rule is selected; a
-- fragment the hover opens on a capital.
L["WAREHOUSE_PICK_RULE"] = "pick a rule in the list first."
-- Why Move up is greyed on the first rule and Move down on the last: the press would
-- do nothing. Fragments, as above.
L["WAREHOUSE_RULE_FIRST"] = "this rule is already first."
L["WAREHOUSE_RULE_LAST"] = "this rule is already last."
-- The editor's locked box over another character's rule. %s is that character's name.
L["WAREHOUSE_SCOPE_OTHER_ONLY"] = "%s only"
-- Why that locked box is greyed: the rule's count and policy can change here, who it
-- is for only on that character. A fragment the hover opens on a capital.
L["WAREHOUSE_SCOPE_LOCKED"] = "this rule is for another character; change who it is for while playing that character."
-- A Move all run a fight ended, after "In combat:" on the bar: nothing resumes it, so the
-- line names the press. Lower case, a fragment after the title.
L["WAREHOUSE_RUN_COMBAT_ONE"] = "the move list stopped after one stack; press Move all once the fight ends."
L["WAREHOUSE_RUN_COMBAT"] = "the move list stopped after %d stacks; press Move all once the fight ends."
L["WAREHOUSE_RUN_COMBAT_NONE"] = "the move list stopped before moving anything; press Move all once the fight ends."
-- The same stop once the fight is over: it still stands until the next run, under the
-- plain stand-down title. How far the run got, and the press that finishes it.
L["WAREHOUSE_RUN_COMBAT_OVER_ONE"] = "the move list stopped for the fight after one stack;"
    .. " press Move all to finish."
L["WAREHOUSE_RUN_COMBAT_OVER"] = "the move list stopped for the fight after %d stacks; press"
    .. " Move all to finish."
L["WAREHOUSE_RUN_COMBAT_OVER_NONE"] = "the move list stopped for the fight before moving"
    .. " anything; press Move all to start."
-- The bank dock's empty list while the task list still has moves the dock does not run,
-- and its pointer at them (the window's Warehouse section runs them). %d counts them.
L["WAREHOUSE_DOCK_RULES_MET"] = "Nothing here to move for your rules."
L["WAREHOUSE_DOCK_TASKS_ONE"] = "Your task list has 1 more move, in the Warehouse section."
L["WAREHOUSE_DOCK_TASKS"] = "Your task list has %d more moves, in the Warehouse section."
-- The editor's sentence under another character's rule, naming that character as the
-- rule's row and the box do: the item, the rule, then the character's name (keep the
-- three in this order).
L["WAREHOUSE_PREVIEW_OTHER_NAMED"] = "%s: %s. This rule is for %s, so nothing moves here."
L["MOVE_REFUSAL_RULE_SATISFIED"] = "your bags already hold what this rule asks for."
L["MOVE_REFUSAL_RUN_ACTIVE"] = "the move list is still working; let it finish or press Stop."
L["LOGISTICS_WAREHOUSE_OPEN_BANK"] = "Nothing goes to the bank right now; open your bank to see what your rules would bring to your bags."
L["LOGISTICS_WAREHOUSE_NO_RULES"] = "Tell the warehouse what to keep in your bags: open the Rules tab and add a rule."
L["LOGISTICS_WAREHOUSE_OPEN_BANK_ONE"] = "Open your bank to make this move."
L["LOGISTICS_WAREHOUSE_OPEN_BANK_MOVES"] = "Open your bank to make these %d moves."
L["LOGISTICS_WAREHOUSE_RUNNING"] = "Moving stacks. Stop ends it after the current stack."
L["LOGISTICS_NOTE_COVERED_ONE"] = "%d task-list move is skipped: your own rule for that item wins."
L["LOGISTICS_NOTE_COVERED_MANY"] = "%d task-list moves are skipped: your own"
    .. " rules for those items win."
-- No task list on screen, by why. _NONE: a desktop app install that has never been
-- delivered one, so nothing asks for a sync or a reload. The DESTROY_ forms are the
-- Destroy section's own, which has no list of the player's: where a list comes from,
-- and on a standalone install what to do without one. _STANDALONE is an
-- install with no desktop app, _NO_SYNC_LANE a version of WoW with no task lists.
L["LOGISTICS_STATE_NO_PLAN_NONE"] = "Rows from a task list appear here once the desktop app delivers one."
L["LOGISTICS_DESTROY_NO_PLAN"] = "A task list from the desktop app fills this."
L["LOGISTICS_DESTROY_STANDALONE"] = "Task lists from the desktop app fill this. On your own, cast from your spellbook."
L["LOGISTICS_DESTROY_NO_SYNC_LANE"] = "Task lists, which put stacks to destroy here, are not available on this version of WoW. Cast the spell from your spellbook instead."
-- Joined after the Destroy section's no-list sentence while a fight greys its Reload press.
L["LOGISTICS_RELOAD_AFTER_FIGHT"] = "In combat: reload once the fight ends."
-- The note under the Warehouse list naming the item whose task-list moves the player's
-- own rule for it takes over (the rule wins). %s is the item's name; the _ITEM form's %d
-- counts the moves.
L["LOGISTICS_NOTE_COVERED_ITEM_ONE"] = "The task list's move of %s is skipped:"
    .. " your own rule for it wins."
L["LOGISTICS_NOTE_COVERED_ITEM"] = "%d task-list moves of %s are skipped:"
    .. " your own rule for it wins."
-- A section the website paused for this version of the addon: said once, in the section's
-- banner. Each names what is paused and what to use meanwhile. "for now": the website can
-- lift it with no update, so never promise one. _VENDOR_SELL and _VENDOR_BUY name one of
-- the Vendor section's two arms. LOGISTICS_PAUSED_ROW is the row's own fragment under
-- that banner, and LOGISTICS_ROW_PAUSED the row's own state word in its list, in
-- Auctioning's word for the same switch (AUC_ROW_PAUSED).
L["LOGISTICS_PAUSED_WAREHOUSE"] = "Moving stacks between your bags and bank is paused for now. Drag them yourself meanwhile."
L["LOGISTICS_PAUSED_MAIL"] = "Sending mail from this list is paused for now. Use the mailbox's own window meanwhile."
L["LOGISTICS_PAUSED_VENDOR"] = "Selling and buying from this list is paused for now. Use the merchant's own window meanwhile."
L["LOGISTICS_PAUSED_VENDOR_SELL"] = "Selling from this list is paused for now. Use the merchant's own window meanwhile."
L["LOGISTICS_PAUSED_VENDOR_BUY"] = "Buying from this list is paused for now. Use the merchant's own window meanwhile."
L["LOGISTICS_PAUSED_DESTROY"] = "Destroying from this list is paused for now. Cast the spell from your spellbook meanwhile."
-- The same on WoW Forever, whose task lists break items down by Disenchant alone.
L["LOGISTICS_PAUSED_DISENCHANT"] = "Disenchanting from this list is paused for now. Cast the spell from your spellbook meanwhile."
L["LOGISTICS_PAUSED_ROW"] = "this is paused for now."
L["LOGISTICS_ROW_PAUSED"] = "Paused"
-- Row fragments after the state word, lower case: a Warehouse move that came from the task
-- list (beside the player's own rules' moves), and a destroy row whose stacks the player
-- combines first ("Your move · combine stacks").
L["LOGISTICS_REASON_TASK_LIST"] = "task list"
L["LOGISTICS_REASON_COMBINE"] = "combine stacks"
-- The Mail section's own record of the mail this character opened and sent
-- (MailHistory.lua): the two chips, the two lists, their empty states, the kind of an
-- opened letter, and the cap said once.
L["MAIL_HISTORY_CHIP_OPENED"] = "Opened"
L["MAIL_HISTORY_CHIP_SENT"] = "Sent"
L["MAIL_HISTORY_HEADING_OPENED"] = "Opened mail"
L["MAIL_HISTORY_HEADING_SENT"] = "Sent mail"
L["MAIL_HISTORY_EMPTY_OPENED_TITLE"] = "No opened mail yet"
L["MAIL_HISTORY_EMPTY_SENT_TITLE"] = "No sent mail yet"
L["MAIL_HISTORY_COL_ITEMS"] = "Items"
L["MAIL_HISTORY_COL_NOTE"] = "Note"
L["MAIL_HISTORY_KIND_SALE"] = "Auction sale"
L["MAIL_HISTORY_KIND_WON"] = "Auction won"
L["MAIL_HISTORY_KIND_RETURNED"] = "Returned"
L["MAIL_HISTORY_KIND_PLAYER"] = "Player"
L["MAIL_HISTORY_KIND_SYSTEM"] = "System"
L["MAIL_HISTORY_TIP_COD_PAID"] = "Paid on delivery"
L["MAIL_HISTORY_TIP_COD_ASKED"] = "Asked on delivery"
L["MAIL_HISTORY_KEEPS"] = "This character keeps its last %d letters here; older ones drop off."
L["MAIL_HISTORY_REFUSED_ONE"] = "1 more letter this session was not kept: the history is full of this session's mail."
L["MAIL_HISTORY_REFUSED"] = "%d more letters this session were not kept: the history is full of this session's mail."
-- What one mailbox visit brought in (MailNotices.lua; Retail and WoW Forever), one chat line and
-- the line under the Mail page's Opened list. The parts that apply are joined with commas and end in
-- a full stop: "84g 20s from 17 sales, 3 bought, 8 returned." `%s` is the gold the letters of the
-- auctions sold held, which is not what they sold for: the house took its cut and gave the deposit
-- back. The others are auctions won and goods that came back. MAIL_VISIT_FULL follows where no bag slot
-- is free: how many letters are still in the mailbox. MAIL_VISIT_LAST's `%s` is that sum on the page.
L["MAIL_VISIT_SOLD"] = "%s from %d sales"
L["MAIL_VISIT_SOLD_ONE"] = "%s from 1 sale"
L["MAIL_VISIT_BOUGHT"] = "%d bought"
L["MAIL_VISIT_BOUGHT_ONE"] = "1 bought"
L["MAIL_VISIT_RETURNED"] = "%d returned"
L["MAIL_VISIT_RETURNED_ONE"] = "1 returned"
L["MAIL_VISIT_FULL"] = "Bags full, %d letters left."
L["MAIL_VISIT_FULL_ONE"] = "Bags full, 1 letter left."
L["MAIL_VISIT_LAST"] = "Last visit: %s"
-- The Mail section's To send list (MailLocal.lua, UI/MailLocalFrame.lua; Retail and WoW Forever):
-- the crafting materials this character carries, one row a kind, and which of the player's characters
-- each goes to. MAIL_LOCAL_CHIP stands before the Opened and Sent chips; MAIL_LOCAL_AUCTION is the
-- one row of goods to auction. In the To column MAIL_LOCAL_CHOOSE asks for a character and
-- MAIL_LOCAL_SEVERAL stands for more than one. EVERY_KIND and SELLS_TOO are ticks in that column's
-- menu: the character picked next also takes every kind without one, and the goods for auction;
-- NOBODY takes the auction row away. PICK and TICKS follow "Your move:" on the bar, and PICK names the
-- To column (UI_COL_TO) as it is titled. GUIDED's `%s` is the character's name: the stacks are attached,
-- and the player sends the mail on the Send tab of the game's own window, which stands on its Inbox.
-- SENT follows "Done:", `%s` the character a mail just went to.
L["MAIL_LOCAL_CHIP"] = "To send"
L["MAIL_LOCAL_HEADING"] = "Mail to send"
L["MAIL_LOCAL_AUCTION"] = "For auction"
-- The row of greens another of the player's characters can break down, whose name stands under To.
L["MAIL_LOCAL_DISENCHANT"] = "To disenchant"
L["MAIL_LOCAL_CHOOSE"] = "Choose"
L["MAIL_LOCAL_SEVERAL"] = "Several"
L["MAIL_LOCAL_EVERY_KIND"] = "Every kind without a character"
L["MAIL_LOCAL_SELLS_TOO"] = "Goods for auction too"
L["MAIL_LOCAL_NOBODY"] = "Nobody"
L["MAIL_LOCAL_PICK"] = "choose a character under To."
L["MAIL_LOCAL_TICKS"] = "tick what to send."
L["MAIL_LOCAL_STACKS"] = "%d stacks"
L["MAIL_LOCAL_STACKS_ONE"] = "1 stack"
L["MAIL_LOCAL_GUIDED"] = "Attached. On the Send tab, type %s, then Send."
L["MAIL_LOCAL_SENT"] = "%d stacks sent to %s."
L["MAIL_LOCAL_SENT_ONE"] = "1 stack sent to %s."
-- The bar after a press the game stopped at an item, which then leaves the list: "Not done: the
-- game would not attach Wool Cloth." %s is the item's name.
L["MAIL_LOCAL_NOT_ATTACHED"] = "the game would not attach %s."
-- The bar after the game refused a mail, and that row's hover: "Not done: the mail to Bankalt was not
-- sent. Cannot find mail recipient.", the last sentence the game's own. %s is the character's name.
L["MAIL_LOCAL_REFUSED"] = "the mail to %s was not sent."
L["MAIL_HISTORY_ITEM_FALLBACK"] = "Item %d"
L["MAIL_HISTORY_ITEM_QTY"] = "%s ×%d"
L["MAIL_ITEM_VERSION"] = "%s (version %d)"
L["MAIL_HISTORY_ITEMS_ONE"] = "1 item"
L["MAIL_HISTORY_ITEMS"] = "%d items"
L["MAIL_HISTORY_ITEMS_MORE"] = "%s +%d"
-- The Destroy section on a desktop app install that has no task list yet, over its Reload
-- press: where a list comes from. The press beside it says the reload.
L["LOGISTICS_DESTROY_NO_PLAN_RELOAD"] = "A task list from the desktop app fills this."

-- The Dashboard (UI/ViewDashboard.lua and the chat read-out in Core.lua). Short words:
-- most sit in a KPI tile, a card title or a table head.
--
-- UI_DASH_KPI_SINCE is "<percent> since <date>" under the gold change ("+8.0% since Sep
-- 18"); the first %s is already a signed percentage. UI_DASH_KPI_TRADES counts the
-- range's sales and purchases. The item-value words name WHY no figure stands: the kill
-- switch is off, or no price source is open for this realm. The four "part" words head
-- the item value's breakdown: where the items are. CMD_DASHBOARD_RANGE_NET is one chat line:
-- the range's chip word, then the gold change, the net (UI_DASH_KPI_PROFIT's word), and
-- the three sums it is made of; _NET_ONLY drops the gold change clause.
L["UI_DASH_SCOPE_ALL"] = "All characters"
-- The gold held now: the Gold tile and the gold card count the mailbox's gold in it, the
-- Characters table's Gold column does not (Mail is its own column beside it).
L["UI_DASH_GOLD"] = "Gold"
-- Change tile: how much that gold rose or fell over the chosen range, signed.
L["UI_DASH_KPI_CHANGE"] = "Change"
-- Net tile: the range's sales less its purchases and fees, signed; not a profit figure.
L["UI_DASH_KPI_PROFIT"] = "Net"
-- Item value tile: what the items held in bags, bank, auctions and mail are worth.
L["UI_DASH_KPI_VALUE"] = "Item value"
L["UI_DASH_KPI_CHARS_ONE"] = "%d character"
L["UI_DASH_KPI_CHARS_MANY"] = "%d characters"
-- The Gold tile's line under a total that sums only the characters whose balance was
-- read: how many it sums, of how many there are.
L["UI_DASH_KPI_CHARS_OF"] = "%d of %d characters"
L["UI_DASH_KPI_SINCE"] = "%s since %s"
L["UI_DASH_KPI_SINCE_PLAIN"] = "since %s"
-- The decimal mark in the gold change's percentage ("+1.4%"), read only where the
-- client publishes no DECIMAL_SEPERATOR of its own, so it is that client's own mark.
L["UI_DASH_DECIMAL_MARK"] = "."
L["UI_DASH_KPI_NO_HISTORY"] = "No history yet"
-- The Dashboard's Change tile, under a dash, where the gold chart is empty because
-- every balance in the range was read longer ago than %d days.
L["UI_DASH_KPI_PAST_HORIZON"] = "Balance over %d days old"
L["UI_DASH_KPI_TRADES"] = "%d sold · %d bought"
L["UI_DASH_KPI_UNPRICED"] = "%d without a price"
L["UI_DASH_KPI_MAIL"] = "incl. %s in mail"
L["UI_DASH_VALUE_OFF"] = "Prices are switched off in the addon"
-- The Dashboard's Item value tile on an install the desktop app writes, on every
-- edition: no price is open now, and the desktop app is what delivers them, scan or none.
-- _SCAN is the same tile where the player's own scan is the one source.
L["UI_DASH_VALUE_CLOSED"] = "No prices right now: they arrive from the desktop app"
L["UI_DASH_VALUE_CLOSED_SCAN"] = "No prices right now: scan the auction house"
L["UI_DASH_VALUE_EMPTY"] = "Nothing counted yet"
L["UI_DASH_VALUE_TOP"] = "Largest holdings"
L["UI_DASH_ITEM_FALLBACK"] = "Item %d"
L["UI_DASH_PART_BAGS"] = "Bags"
L["UI_DASH_PART_BANK"] = "Bank"
L["UI_DASH_PART_AUCTIONS"] = "Auctions"
L["UI_DASH_PART_MAIL"] = "Mailbox"
-- Under the Dashboard's gold chart: the chart adds up each character's newest balance
-- for at most the first %d days after it was read, then leaves that character out.
-- UI_DASH_GOLD_LEFT_OUT_* follows it, naming who its newest point leaves out.
L["UI_DASH_GOLD_CARRY"] = "Each character's last known gold counts for up to %d days."
-- In the Dashboard's gold card, in place of the chart, where the chart is empty because
-- every balance in the range was read longer ago than %d days.
L["UI_DASH_GOLD_PAST_HORIZON"] = "The chart leaves out balances older than %d days."
L["UI_DASH_FLOW_TITLE"] = "Sales and purchases"
-- The flow card's three labels sit in narrow columns: a translation may name the fees
-- figure with a shorter word for the same sum ("auction costs"), as long as the Ledger's
-- tile (UI_LEDGER_SUM_FEES) uses that same word.
-- The gold the range's sales brought in.
L["UI_DASH_SOLD"] = "Sales"
-- The gold the range's purchases cost.
L["UI_DASH_SPENT"] = "Purchases"
L["UI_DASH_FEES"] = "Fees and deposits"
L["UI_DASH_SPENT_FEES"] = "Purchases and fees"
L["UI_DASH_TOP_TITLE"] = "Top items"
L["UI_DASH_TOP_NONE"] = "The items you sell and buy are ranked here."
-- Under Top items where another character's saved summary was cut short before the range's
-- start: some of its oldest sales and purchases are not ranked (the totals still count them).
L["UI_DASH_TOP_PARTIAL"] = "Some of the oldest sales and purchases are not in this list."
L["UI_DASH_START_TITLE"] = "Start here"
-- The first step where the player's own scan is the one price source (an install running
-- without the desktop app, or a realm no delivery reaches): the automatic scan on
-- (_OPENS: the house is scanned as it opens) or off (_PRESS: the player presses "Scan now",
-- AH_TAB_SCAN / UI_DOCK_SCAN_NOW, the press's own words). It shares a narrow column with
-- a press beside it: four lines at most in a translated client.
L["UI_DASH_START_SCAN_OPENS"] = "Visit an auctioneer: the house is scanned when it opens, and"
    .. " tooltips then show prices."
-- _OPENS on Retail and WoW Forever (FirstOpen.lua): the player waits there until the scan is
-- over (LOGIN_NOTE_SCAN_WAIT's words).
L["UI_DASH_START_SCAN_WAIT"] = "Visit an auctioneer and wait for the scan: tooltips then show prices."
L["UI_DASH_START_SCAN_PRESS"] = "Visit an auctioneer and press Scan now: tooltips then show prices."
-- The same first step on an install the desktop app writes, on every edition: its prices
-- are delivered, scan or none, so the first thing to try is a tooltip. Never on an
-- install without the app.
L["UI_DASH_START_HOVER"] = "Hover over any item: its tooltip shows the price the desktop app"
    .. " delivered."
-- The first step on Retail and WoW Forever (FirstOpen.lua) wherever prices are in, whichever
-- source brought them: the desktop app, BootyBayBroker Data or a scan.
L["UI_DASH_START_HOVER_PRICE"] = "Hover over any item to see its price."
L["UI_DASH_START_VISIT"] = "Visit an auctioneer to count the auctions you have listed."
L["UI_DASH_START_LISTS"] = "Make a shopping list of the items you want to buy."
L["UI_DASH_START_RULES"] = "Set warehouse rules for what stays in your bags and what goes to"
    .. " the bank."
-- Retail and WoW Forever (BBB.FIRST_OPEN) read this last step in place of UI_DASH_START_RULES:
-- where a player sells, beside the press that opens Auctioning (UI_NAV_AUCTIONING). That page
-- opens anywhere and prices the bags' items there; posting them waits for the auction house.
-- Never the site's name. Four lines at most in a translated client, as the steps above.
L["UI_DASH_START_SELL"] = "Price your bag items anywhere, then post them at the auction house."
L["UI_DASH_OPEN_LEDGER"] = "Open ledger"
-- The same press while the page shows more than the character playing (all characters,
-- or another one): the Ledger holds only the playing character's own record, so the
-- press names them (%s, the character playing; on WoW Forever a first and last name).
-- A button caption: keep it short.
L["UI_DASH_OPEN_LEDGER_OF"] = "Open %s's ledger"
L["UI_DASH_AUC_LISTED"] = "Listed"
L["UI_DASH_AUC_SOLD"] = "Sold in range"
L["UI_DASH_AUC_SHORT"] = "Ending soon"
L["UI_DASH_TODO_TITLE"] = "To do"
L["UI_DASH_STATUS_TITLE"] = "Prices and sync"
L["UI_DASH_STATUS_PRICES"] = "Price data"
-- The player's OWN latest auction-house scan, beside the price data's line whose age
-- is the prices' own ("updated 3 d ago" on WoW Forever): "Price data" over "Your
-- own scan" keeps the two from reading as one fact that contradicts itself.
L["UI_DASH_STATUS_SCAN"] = "Your own scan"
L["UI_DASH_STATUS_APP"] = "Desktop app"
L["UI_DASH_STATUS_NONE_OPEN"] = "None right now"
L["UI_DASH_STATUS_OFF"] = "Switched off"
L["UI_DASH_STATUS_NO_APP"] = "Not connected"
L["UI_DASH_STATUS_TASKS_EXPIRED"] = "Task list expired"
L["UI_DASH_CHARS_TITLE"] = "Characters"
L["UI_DASH_CHARS_TOTAL"] = "Total"
L["UI_DASH_COL_CHARACTER"] = "Character"
L["UI_DASH_COL_MAIL"] = "Mail"
L["UI_DASH_COL_ITEMS"] = "Items"
L["UI_DASH_COL_SEEN"] = "Last seen"
L["UI_DASH_COL_SOLD_BOUGHT"] = "Sold / bought"
L["CMD_DASHBOARD_RANGE_NET"] = "%s: change %s · net %s (sold %s, spent %s, fees %s)"
L["CMD_DASHBOARD_RANGE_NET_ONLY"] = "%s: net %s (sold %s, spent %s, fees %s)"
L["CMD_DASHBOARD_ITEMS"] = "items: %s (%s)"
-- The addon's own price switch is off in this build: UI_DASH_VALUE_OFF's words, and no
-- player setting turns it back on.
L["CMD_DASHBOARD_ITEMS_OFF"] = "Items: prices are switched off in the addon."
L["CMD_DASHBOARD_ITEMS_CLOSED"] = "Items: no prices right now."
L["CMD_DASHBOARD_ITEMS_NONE"] = "Items: nothing counted yet."
L["CMD_DASHBOARD_TODO"] = "to do: %s"
L["CMD_DASHBOARD_TODO_NONE"] = "To do: nothing is waiting."
-- The Desktop app line's value where the app has written this install and named no
-- version: set up for it, which says nothing about whether it is running now.
L["UI_DASH_STATUS_APP_ON"] = "Set up"
-- The Desktop app line's value where the app named its version: the version alone,
-- since the line's own name already says whose it is.
L["UI_DASH_STATUS_APP_VERSION"] = "v%s"
L["UI_DASH_AUC_READ"] = "read %s"
L["UI_DASH_TODO_MORE"] = "… and %d more"
-- The ledger's three reasons the net shows no figure (no desktop app has connected,
-- recording switched off, a character known only from before this build).
-- UI_DASH_VALUE_OLDEST / _MIXED wrap a price's own age sentence ("updated 3h ago").
-- UI_DASH_COL_SEEN heads the column of when each character was last played or read,
-- balance or not.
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
L["CMD_DASHBOARD_PROFIT_UNRECORDED"] = "Profit: sales and purchases are recorded once the desktop app is connected."
L["CMD_DASHBOARD_PROFIT_UNPLAYED"] = "Profit: shown after you next play this character."
L["CMD_DASHBOARD_ITEMS_NO_POOL"] = "Items: there are no prices for this realm."
L["CMD_DASHBOARD_ITEMS_NOT_HERE"] = "Items: not priced at this auction house."
L["CMD_DASHBOARD_ITEMS_UNREADABLE"] = "Items: could not be read."
L["CMD_DASHBOARD_GOLD_UNREADABLE"] = "Gold: could not be read."

-- Standalone mode (ledger, dashboard)
--
-- An install no desktop app has ever written runs on its own: its ledger records into a
-- store on this computer that nothing uploads, so the Dashboard shows the profit it
-- recorded. "the desktop app" is the BootyBayBroker desktop app, as everywhere in this
-- file, and none of these says where data goes or sends the player anywhere.
--
-- The Ledger footer in standalone mode, lowercase like its other sentences: the rows kept
-- against the store's cap and the days a row is kept (nothing is removed to make room: a
-- row leaves after that many days, or when the player clears it); how many more a full
-- store could not keep; the line saying the addon runs on its own and shares nothing;
-- and, once a desktop app is connected, how many earlier rows are still kept. Each count
-- reads in its own number.
L["UI_LEDGER_FOOTER_LOCAL_RETAINED_ONE"] = "%d row of %d kept on this computer. Rows older than"
    .. " %d days are removed."
L["UI_LEDGER_FOOTER_LOCAL_RETAINED_MANY"] = "%d rows of %d kept on this computer. Rows older"
    .. " than %d days are removed."
L["UI_LEDGER_FOOTER_LOCAL_FULL_ONE"] = "%d more row could not be recorded because the"
    .. " ledger on this computer is full."
L["UI_LEDGER_FOOTER_LOCAL_FULL_MANY"] = "%d more rows could not be recorded because the"
    .. " ledger on this computer is full."
L["UI_LEDGER_FOOTER_STANDALONE"] = "Running without the desktop app: nothing is shared."
L["UI_LEDGER_FOOTER_LOCAL_HISTORY_ONE"] = "%d row recorded before the desktop app was"
    .. " connected stays on this computer."
L["UI_LEDGER_FOOTER_LOCAL_HISTORY_MANY"] = "%d rows recorded before the desktop app was"
    .. " connected stay on this computer."
-- Their mirror in a session with no generation in force (an addon manager's placeholder over
-- the desktop app's floor), beside the local store's count in the footer, /bbb ledger and
-- /bbb tasks receipts: how many rows the desktop app's own store holds, which the Ledger also
-- lists and sums. %d at the end, so one sentence reads for every count.
L["UI_LEDGER_FOOTER_APP_HISTORY"] = "Rows recorded while the desktop app was connected also stay"
    .. " on this computer: %d."
-- The Dashboard's "Prices and sync" card: the value beside its "Desktop app" line name
-- (UI_DASH_STATUS_APP) where the addon runs on its own. Lowercase, like "not connected",
-- and about as short: it shares one line with its name.
L["UI_DASH_STATUS_STANDALONE"] = "Not in use"
-- The Ledger section's clear press, the local store's one action, like the Vendor
-- history's (VENDOR_CLEAR_*): it forgets the rows from before the chosen range, or every
-- row under "All" (UI_LEDGER_RANGE_ALL). Its caption names that scope and the count
-- (UI_LEDGER_LOCAL_CLEAR_BEFORE, below, names the range's first day); the second press
-- names the count and the rows again (_ONE for one row, as VENDOR_CLEAR_AGAIN_ONE for one
-- sale); greyed, it says why. Title Case, as a button; "row" is the footer's word for one
-- recorded transaction.
L["UI_LEDGER_LOCAL_CLEAR_ALL_ONE"] = "Clear the 1 row"
L["UI_LEDGER_LOCAL_CLEAR_ALL"] = "Clear all %d rows"
L["UI_LEDGER_LOCAL_CLEAR_AGAIN_ONE"] = "Press again to clear 1 row"
L["UI_LEDGER_LOCAL_CLEAR_AGAIN_MANY"] = "Press again to clear %d rows"
-- The armed press while its scope is the rows from before a day: the count and that day
-- (%s, UI.ShortDate's form), so the second press names exactly what it clears.
L["UI_LEDGER_LOCAL_CLEAR_AGAIN_BEFORE_ONE"] = "Press again to clear 1 row from before %s"
L["UI_LEDGER_LOCAL_CLEAR_AGAIN_BEFORE"] = "Press again to clear %d rows from before %s"
L["UI_LEDGER_LOCAL_CLEAR_NONE_OLDER"] = "No older rows"
L["UI_LEDGER_LOCAL_CLEAR_NONE_WHY"] = "Every row kept is inside this range. Choose a"
    .. " shorter range to clear the older ones."
L["UI_LEDGER_LOCAL_CLEAR_TIP"] = "Clears the rows older than the range chosen above and"
    .. " keeps the ones listed. With All chosen, it clears them all."
-- The clear press over a range: how many rows it forgets, and the range's first day
-- (%s, a short date such as "Oct 2", from UI_DASH_DATE_*); the rows from before that day
-- go. Title Case, as a button.
L["UI_LEDGER_LOCAL_CLEAR_BEFORE"] = "Clear %d rows from before %s"
L["UI_LEDGER_LOCAL_CLEAR_BEFORE_ONE"] = "Clear 1 row from before %s"
-- Beside the clear press: turns the range to All, so the rows the press would forget
-- are listed. A short button caption.
L["UI_LEDGER_LOCAL_CLEAR_SHOW"] = "Show them"
-- The Ledger's banner once the local store holds 80% of its cap, before any row is
-- refused: how full (%d%% is the number and the percent sign), the rows kept and the
-- cap; that once full it records no new row (it never removes one to make room) until the
-- player clears old rows or rows pass the age the footer names, in the words of
-- UI_LEDGER_FOOTER_LOCAL_RETAINED_*; the last %d is those days. "it" is the ledger.
L["UI_LEDGER_LOCAL_NEARLY_FULL"] = "The ledger on this computer is %d%% full (%d of %d rows). Once"
    .. " full, it records no new rows until you clear old ones or rows older than %d days are"
    .. " removed."
-- The Dashboard's Profit tile, after its "%d sold · %d bought" (UI_DASH_KPI_TRADES)
-- and joined to it with " · ", when the character playing runs standalone and its
-- full local ledger has refused rows: the figure stands, and leaves out this many
-- transactions. Lowercase, like the trades text; it shares the tile's three small lines.
L["UI_DASH_LEDGER_FULL_ONE"] = "%d trade not recorded: the ledger is full"
L["UI_DASH_LEDGER_FULL_MANY"] = "%d trades not recorded: the ledger is full"
-- The same place, before any row is refused: the character's local ledger holds 80% or
-- more of its cap (%d%% is the number and the percent sign). Lowercase, a clause.
L["UI_DASH_LEDGER_NEARLY_FULL"] = "the ledger is %d%% full"
-- After UI_DASH_GOLD_CARRY under the gold chart: the character (%s, a name) whose
-- balance is older than that limit, so the chart's newest point leaves them out; _MANY
-- adds how many more. A full sentence.
L["UI_DASH_GOLD_LEFT_OUT_ONE"] = "%s's gold is too old to count."
L["UI_DASH_GOLD_LEFT_OUT_MANY"] = "%s and %d more have gold too old to count."
-- The gold chart's hover, beside the date and balance it reads, where the total steps
-- because a character (%s, a name) comes into it (a first balance, or one read again
-- after it was left out) or leaves it (the balance grew too old). No gold was earned or
-- lost there: the character "joined the total", as UI_DASH_GOLD_RULES's "joins" says (never a
-- word for money arriving), and the step down is too old to count, in the words of
-- UI_DASH_GOLD_LEFT_OUT_* under the chart, so it keeps its reason. No full stop: a clause in the
-- card's title row, beside the readout, so keep it no longer than these. _MANY adds how many more.
L["UI_DASH_GOLD_JOINS_ONE"] = "%s joined the total"
L["UI_DASH_GOLD_JOINS_MANY"] = "%s and %d more joined the total"
L["UI_DASH_GOLD_LEAVES_ONE"] = "%s's gold is too old to count"
L["UI_DASH_GOLD_LEAVES_MANY"] = "%s and %d more have gold too old to count"
-- The hover of another character's row in the Dashboard's Recent table, under the
-- row naming that character: clicking it opens nothing, because the Ledger section
-- shows only the character playing's record. %s is that other character's name.
L["UI_DASH_RECENT_OTHER"] = "Shown in the Ledger when you play %s."
-- A heading in the Item value tile's hover, over the items no price reaches (each by
-- name and count, no figure): what the tile's "%d without a price" counts.
L["UI_DASH_VALUE_UNPRICED_HEAD"] = "Without a price"
-- The last line of the Dashboard's Gold tile hover on "All characters" (UI_DASH_SCOPE_ALL):
-- the total covers only the characters of the game version being played. A full sentence.
L["UI_DASH_SCOPE_NOTE"] = "All characters on this game version."
-- The last line of a Characters table row's hover: clicking the row narrows the page to
-- that character (%s, a name). A full sentence.
L["UI_DASH_SCOPE_HINT"] = "Click to show only %s."
-- The same line where the row also answers a right-click: that opens a menu headed by the
-- character's name with one press, UI_DASH_FORGET, which reads UI_DASH_FORGET_AGAIN until it is
-- pressed a second time. The addon then leaves the character (a deleted one) out of every list
-- and total; nothing in the game changes.
L["UI_DASH_SCOPE_FORGET_HINT"] = "Click to show only %s, right-click to forget."
L["UI_DASH_FORGET"] = "Forget"
L["UI_DASH_FORGET_AGAIN"] = "Press again to forget"
-- Which of the player's sides a WoW Forever character is on, after its name in a list that spans
-- more than one ("Bankalt · RP Alliance"): the realm type as players of this language shorten it,
-- then the faction (%s: FARMS_FACTION_ALLIANCE or _HORDE). _RPPVP is a type of its own, role
-- playing and PvP at once.
L["OWN_SIDE_PVE"] = "PvE %s"
L["OWN_SIDE_PVP"] = "PvP %s"
L["OWN_SIDE_RP"] = "RP %s"
L["OWN_SIDE_RPPVP"] = "RP PvP %s"
-- The first step on an install the desktop app delivers, before any price has reached
-- the game: what brings one, then the same try as UI_DASH_START_HOVER. Four lines at most.
L["UI_DASH_START_HOVER_LATER"] = "Once the desktop app delivers prices, hover over any item to"
    .. " see its price."
-- The first step where no price can be shown: the auction house visit that counts the
-- player's listings, then why no price follows: the addon's price switch is off (_OFF), or
-- the realm has no market prices at all, as on Classic Era in China (_NO_POOL). Four lines
-- at most.
L["UI_DASH_START_VISIT_OFF"] = "Visit an auctioneer to count your auctions. Prices are switched"
    .. " off in the addon."
L["UI_DASH_START_VISIT_NO_POOL"] = "Visit an auctioneer to count your auctions. This realm has no"
    .. " market prices."
-- Under the gold chart wherever it draws a thin vertical line: the line marks the hour a
-- character's balance comes into the total or leaves it (no money moved there): the
-- character joins or leaves the total. A full sentence; it follows the carry rule on the same
-- line when both show.
L["UI_DASH_GOLD_RULES"] = "A vertical line marks where a character joins or leaves the total."
-- Standalone mode (scanning, status)
--
-- An install the desktop app has never written to runs on its own (BBB:IsStandalone): it
-- scans for the player's own prices and uploads nothing. None of these says where a
-- player's data would go or sends them to the website.
--
-- STATUS_STANDALONE* is the green verdict /bbb status and the auction panel render in
-- place of "collection is on for this realm", one per what the client can do: its own
-- sweeps and its guild's (scans guildmates share in game) price it, Retail (its own
-- scans price it and go to no one, the guild included, so "nothing is shared"), or no
-- scan lane at all. "Uploaded" is what the desktop app does with scans; scans shared
-- with the guild travel in game and are not uploads. STATUS_STANDALONE_PACKAGED is the
-- first one where BootyBayBroker Data's WoW Forever prices also price the realm.
-- CMD_CHAR_STANDALONE_GOLD and CMD_BMAH_STANDALONE replace the unwritten-settings wait on
-- /bbb characters and /bbb bmah. The first scopes the /bbb characters list: gold for each
-- character, and bags and auctions only while the app is in use (the Dashboard keeps
-- them on this computer either way). Black Market data is RECORDED only when the app is
-- in use, never "shared with" the app: a standalone install captures none of it.
L["STATUS_STANDALONE"] = "Running without the desktop app: prices come from your scans and your guild's, and nothing is uploaded"
L["STATUS_STANDALONE_PACKAGED"] = "Running without the desktop app: prices come from BootyBayBroker Data, your scans and your guild's, and nothing is uploaded"
L["STATUS_STANDALONE_RETAIL"] = "Running without the desktop app: prices come from your own scans, and nothing is shared"
L["STATUS_STANDALONE_NO_SCAN"] = "Running without the desktop app: nothing is shared"
L["CMD_CHAR_STANDALONE_GOLD"] = "This list keeps each character's gold on this computer;"
    .. " bags and auctions join it only while the desktop app is in use."
L["CMD_BMAH_STANDALONE"] = "Black Market data is recorded only when the desktop app is in use, and this install runs without it."
-- For an install with no app to wait on. CMD_TASKS_NONE_STANDALONE_HERE replaces
-- CMD_TASKS_NONE_HERE on /bbb tasks, /bbb tasks ack and the Tasks section (lowercase, no
-- closing stop, like its twin), naming the player's own lists by their nav words
-- (UI_NAV_SHOPPING, UI_NAV_AUCTIONING, UI_NAV_CRAFTING). The section's reason row holds
-- two lines at the smallest window, so keep it about as short as the English.
-- UI_STATE_ERROR_NEXT_STANDALONE replaces UI_STATE_ERROR_NEXT, whose next step names a
-- sync; the Reload press (UI_STATE_RELOAD) sits under it.
L["CMD_TASKS_NONE_STANDALONE_HERE"] = "No task list is on this computer. The desktop app"
    .. " delivers them; your own lists are in Shopping, Auctioning and Crafting."
L["UI_STATE_ERROR_NEXT_STANDALONE"] = "Reload to read it again."
-- SCANMSG_SYNC_HINT's twin where nothing syncs (an install without the desktop app, or a
-- market whose sweeps stay here): the same flush rule and no upload, "it" what was just
-- read. A whole sentence with its period, like its twin.
L["SCANMSG_SAVE_HINT_STANDALONE"] = "/reload or log out to keep it."
-- The same on Retail and WoW Forever (FirstOpen.lua), the last chat line under a readout of
-- several (/bbb characters, /bbb bmah): the readings that command just took are saved at a
-- /reload or a logout. Never that anything is lost or sent.
L["SCANMSG_SAVE_HINT_JUST_READ"] = "/reload or log out to save."

-- ── Peer prices (lane B) ────────────────────────────────────────────────────
--
-- PeerPrices.lua: a guildmate's or groupmate's own scan, carried over addon messages.
-- `/bbb peers` prints PEER_STATUS or PEER_STATUS_OFF (also the confirmation of
-- `/bbb peers on|off`) and, while a peer scan prices this auction house,
-- PEER_STATUS_HOLDING with TOOLTIP_PEER_AGED inside it. `/bbb peers ask` answers
-- PEER_ASKED, PEER_ASK_WAIT (the minutes left), PEER_ASK_NOBODY or PEER_NO_OFFERS. A
-- transfer the player took ends in PEER_RECEIVED (whose scan, how many items; its
-- singular twin PEER_RECEIVED_ONE for one), PEER_REFUSED, PEER_TIMED_OUT (no new part for
-- a while) or PEER_TOO_SLOW (past the deadline its part count set); the three failures
-- are said only after `/bbb peers ask`, and a round the addon started by itself that
-- comes to nothing says nothing. `/bbb peers` where the lane cannot run says why:
-- PEER_UNAVAILABLE_OFF under the in-game price switch, PEER_UNAVAILABLE_NO_POOL on a game
-- version or region with no in-game prices (plain Classic Era, worded as
-- STATUS_SCAN_UNSUPPORTED), else PEER_UNAVAILABLE_HERE (a client that cannot take part).
-- TOOLTIP_PEER_AGED is the tooltip's source-and-age row
-- for a peer figure, "Name's scan · updated 12 m ago" (%s the name, then the age in
-- /bbb status's own form), the shape of TOOLTIP_SCAN_AGED with the guildmate's name.
-- No sentence here names the website: the lane never reaches it.
L["PEER_STATUS"] = "Sharing auction scans with your guild and group is on."
L["PEER_STATUS_OFF"] = "Sharing auction scans with your guild and group is off."
L["PEER_STATUS_HOLDING"] = "In use here: %s"
L["PEER_ASKED"] = "Asked your guild and group for a newer scan of this auction house."
L["PEER_ASK_WAIT"] = "You asked a moment ago; ask again in %s."
L["PEER_ASK_NOBODY"] = "Join a guild or a group to ask for a scan."
L["PEER_NO_OFFERS"] = "No newer scan in your guild or group."
L["PEER_RECEIVED"] = "Got %s's scan: %s items."
L["PEER_RECEIVED_ONE"] = "Got %s's scan: 1 item."
L["PEER_REFUSED"] = "%s's scan was not used: it did not check out."
L["PEER_TIMED_OUT"] = "%s's scan stopped arriving."
L["PEER_TOO_SLOW"] = "%s's scan took too long."
L["PEER_UNAVAILABLE_HERE"] = "Sharing auction scans is not available in this version of WoW."
-- Said only by an addon release built with its in-game prices off: no setting turns them on.
L["PEER_UNAVAILABLE_OFF"] = "This addon version shows no prices, so auction scans are not shared."
L["PEER_UNAVAILABLE_NO_POOL"] = "Sharing auction scans is not available for this game version or region."
L["TOOLTIP_PEER_AGED"] = "%s's scan · updated %s"
L["CMD_HELP_MEANING_PEERS"] = "share auction scans with your guild and group; /bbb peers on, off or ask"
-- Chat, once a session: the first time this client starts sending the player's own
-- scan of this auction house to a guildmate or groupmate whose addon asked for it. %s
-- is that player's name. Sharing is on unless the player turned it off, so the line
-- names the command that stops it; keep "/bbb peers off" exactly as typed.
L["PEER_SENDING"] = "Sharing your scan with %s. /bbb peers off stops it."
-- Chat, after `/bbb peers ask`, when a guildmate's or groupmate's scan starts arriving
-- and will take a while: whose scan it is (%s, a name) and about how long the transfer
-- takes (%s, a time: "40 s" or "3 m"). PEER_RECEIVED or a failure line follows when it ends.
L["PEER_GETTING"] = "Getting %s's scan, which takes about %s."
-- `/bbb peers` and `/bbb peers ask` on a WoW Forever trial or Veteran account, which the
-- game does not let send addon messages, so the lane cannot ask, offer or take.
L["PEER_TRIAL_ACCOUNT"] =
    "The game does not let this account send addon messages, so it cannot share or receive scans."
-- ── Live slots and paste (lanes A and C) ────────────────────────────────────
--
-- LiveSlots.lua's two once-per-session chat lines, each a whole sentence, also the
-- /bbb status row in those two states: slots the desktop app created after this session
-- loaded are known after the next /reload, and a session loads each of its slots once.
L["LIVE_RELOAD_NEEDED"] = "Live updates from the desktop app begin after your next /reload."
L["LIVE_SLOTS_EXHAUSTED"] = "Live updates are used up for this session; /reload resets them."
-- `/bbb status`'s slot row, a fragment of a " · " report. An update loads on its own
-- timer, so the row names when the next one loads. LIVE_STATUS: how long ago the newest
-- one loaded (a STATUS_AGE form, "12 m ago"), how many the session has left (%d), and
-- how long until the next loads ("3 m"), in that order. LIVE_STATUS_WAITING is the same
-- row before any has loaded (the count, then the wait).
L["LIVE_STATUS"] = "live updates: last loaded %s, %d left this session; the next in %s"
L["LIVE_STATUS_WAITING"] = "live updates: none loaded yet, %d left this session; the first in %s"
-- `/bbb sync`'s line when it loaded a slot, printed before the reload's own line.
L["LIVE_SYNC_LOADED"] = "Loaded the desktop app's newest data."
-- LIVE_STATUS and LIVE_STATUS_WAITING on a client that runs no timer: an update loads
-- only when the player opens either one. The first: how long ago the newest loaded, then
-- how many are left; the second: how many are left. Keep "/bbb" and the window's name as
-- written.
L["LIVE_STATUS_DUE"] = "live updates: last loaded %s, %d left this session; the next loads when you open the auction house or the BootyBayBroker window (/bbb)"
L["LIVE_STATUS_WAITING_DUE"] = "live updates: none loaded yet, %d left this session; the first loads when you open the auction house or the BootyBayBroker window (/bbb)"
-- The paste window (PasteImport.lua): its title, the one instruction under it (the
-- desktop app's button is named in English and in quotes, as that app shows it; "Import"
-- is this window's own press, PASTE_IMPORT), and the press.
L["PASTE_TITLE"] = "Paste prices"
L["PASTE_HELP"] = "In the desktop app, press \"Copy prices for /bbb paste\". Paste here, then press Import."
L["PASTE_IMPORT"] = "Import"
-- The outcome, under the box (in chat where the window is not on screen): refused (any
-- other reason), a scan pasted where prices go, text another install of the desktop app
-- copied (or any paste where no desktop app writes this install), a paste holding only
-- other realms' prices, one older than the prices this realm already has (copying again
-- would bring the same), and imported (only this realm's prices can change here, so one
-- realm, and the delivery's age, a STATUS_AGE form).
L["PASTE_REFUSED"] = "Those prices could not be imported; copy them again from the desktop app."
L["PASTE_WRONG_KIND"] = "That text carries a scan rather than the desktop app's prices, so nothing was imported."
L["PASTE_WRONG_INSTALL"] = "That text was copied for another install of the desktop app, so nothing was imported."
L["PASTE_IMPORTED_NONE_HERE"] = "Those prices are for other realms; nothing changed for this one."
L["PASTE_OLDER"] = "Those prices are older than the ones this realm already has; nothing changed."
L["PASTE_IMPORTED_ONE"] = "Prices imported for 1 realm, updated %s."
-- `/bbb help`'s rows: `sync` where the desktop app offers live slots (it replaces
-- CMD_HELP_MEANING_SYNC there), and `paste`.
L["CMD_HELP_MEANING_SYNC_LIVE"] = "load the desktop app's newest data if a live update is due, then write"
    .. " your collected data to disk; the UI reloads"
L["CMD_HELP_MEANING_PASTE"] = "paste the prices the desktop app copied for this game, without a reload"
-- `/bbb paste` where the in-game price kill switch is thrown.
L["CMD_CLOSED_PASTE_OFF"] = "Prices are switched off in the addon, so there is nothing to paste."
-- /bbb paste on an install the desktop app has never written to: a paste carries
-- the app's copy, so there is nothing that install can paste. A whole sentence, like
-- CMD_CHAR_STANDALONE_GOLD.
L["CMD_CLOSED_PASTE_STANDALONE"] = "Paste needs prices copied from the desktop app, which this install does not use."


-- ── The Market browser (UI/MarketFrames.lua) ───────────────────────────────
--
-- Every item a price source the addon holds prices for this realm, in one table to
-- search, sort and filter, with the selected item's figures in a band under it. Every
-- figure names its own source and age in the tooltip's words; these strings frame them.
--
-- The table's column titles: the min buyout, the market value, the number of auctions
-- the delivered row counted, the age of each row's leading figure, and (in a narrow room)
-- the one price a row leads with. Short: each heads a column.
L["MARKET_COL_BUYOUT"] = "Min buyout"
L["MARKET_COL_MARKET"] = "Market value"
L["MARKET_COL_AUCTIONS"] = "Auctions"
L["MARKET_COL_UPDATED"] = "Updated"
L["MARKET_COL_PRICE"] = "Price"
-- The toolbar's count of priced items (%s a grouped number), filtered as "312 of 4,179";
-- joined by " · " to the age of the newest prices and, while a search waits on them, to how
-- many item names the game has still to send. Each `_ONE` key here and below is its count's
-- form at one; the filtered one's is the total's ("0 of 1 item").
L["MARKET_META_COUNT"] = "%s items"
L["MARKET_META_COUNT_ONE"] = "%s item"
L["MARKET_META_FILTERED"] = "%s of %s items"
L["MARKET_META_FILTERED_ONE"] = "%s of %s item"
L["MARKET_META_NAMES"] = "%s names loading"
L["MARKET_META_NAMES_ONE"] = "%s name loading"
-- The count's hover: its head; the sources follow, each on its own line with its count
-- and its age, then the items no source can price.
L["MARKET_STAMP_HEAD"] = "Where these prices come from"
-- The hover's source names, each heading its own line with that source's count beside it
-- and its age under it: the prices the desktop app delivered, BootyBayBroker Data's WoW
-- Forever prices (where the desktop app holds no current prices for the realm; the addon's name,
-- never translated), the player's own scan, and a guildmate's scan (%s the guildmate's
-- name). Labels, so each opens on a capital.
L["MARKET_SOURCE_DELIVERED"] = "Delivered"
L["MARKET_SOURCE_PACKAGED"] = "BootyBayBroker Data"
L["MARKET_SOURCE_SCAN"] = "Your scan"
L["MARKET_SOURCE_PEER"] = "%s's scan"
-- The age under a source whose items each carry their own (WoW Forever's): its newest and
-- its oldest item's, each %s an age with no verb ("2 m ago", "just now"). Lower case, like
-- every age line under a figure.
L["MARKET_STAMP_SPAN"] = "newest %s, oldest %s"
L["MARKET_UNPRICED"] = "%s items have no price to show."
L["MARKET_UNPRICED_ONE"] = "%s item has no price to show."
-- The Category list: its first row, and a subclass under its class (the game's own words
-- for both, "Trade Goods: Cloth"). The second also joins a section of the game's key page to the
-- rows in it ("AddOns: Press the auction bar's button").
L["MARKET_CATEGORY_ALL"] = "All categories"
L["MARKET_CATEGORY_SUB"] = "%s: %s"
-- The table's states. The title while the first reading of every price runs, with its bar,
-- and under it the bar's share in words: how many items are read of how many (%s grouped
-- counts), as the dock's scan says it (UI_DOCK_SCAN_READING).
L["MARKET_READING_TITLE"] = "Reading prices"
L["MARKET_READING_COUNT"] = "Read %s of %s."
-- In-game prices are switched off in this build of the addon.
L["MARKET_STATE_OFF_TITLE"] = "No prices to show"
L["MARKET_STATE_OFF"] = "Prices are switched off in the addon."
-- A realm no price reaches and where no scan is taken.
L["MARKET_STATE_NO_POOL_TITLE"] = "No prices for this realm"
L["MARKET_STATE_NO_POOL"] = "No price source covers this realm, so there is nothing to browse."
-- No price is open right now: the title, then why and what opens one, by install. An install
-- the desktop app writes waits for it (and, where the auction house is scanned, for the
-- player's own scan too); one that runs alone is priced by its own scan, on Retail as
-- elsewhere.
--
-- The app's two next steps where the addon can tell how its prices will load: on their
-- own while the desktop app runs and this session can still take a live update (as /bbb
-- status says it), else on the player's next /reload, which the player types as written.
L["MARKET_STATE_CLOSED_TITLE"] = "No prices right now"
L["MARKET_STATE_CLOSED_APP"] = "Prices arrive from the desktop app."
L["MARKET_STATE_CLOSED_APP_SCAN_NEXT"] = "They show here as they arrive, or after your next scan."
-- The next step for a TBC, MoP Classic or Season of Discovery realm the desktop app has not
-- planned yet (CMD_STATUS_PRICES_NONE_AFTER_FLUSH's rung): no time is promised.
L["MARKET_STATE_CLOSED_APP_SCAN_FLUSH"] = "They arrive after a /reload or logout, or with your next scan."
L["MARKET_STATE_CLOSED_APP_NEXT_LIVE"] = "They show here within minutes while it is running."
L["MARKET_STATE_CLOSED_APP_NEXT_RELOAD"] = "Type /reload once it has written them."
L["MARKET_STATE_CLOSED_SCAN"] = "Prices here come from your own scan of the auction house."
L["MARKET_STATE_CLOSED_SCAN_NEXT"] = "Scan it at an auctioneer."
-- A search or a category that leaves no row, said by what emptied it: a search nothing
-- matches, anywhere or in one category. Each %s in an `_IN` key is a category in the game's
-- words. While item names are still arriving, how many (a grouped count) and when to look
-- again. The press: Show all clears every filter.
L["MARKET_NO_MATCH"] = "No item with a price matches your search."
L["MARKET_NO_MATCH_IN"] = "No item in %s matches your search."
-- A category picked with no search, and no priced item in it (%s the category,
-- in the game's own words, as MARKET_NO_MATCH_IN names it).
L["MARKET_NO_MATCH_CATEGORY_EMPTY"] = "No item in %s has a price at this auction house."
L["MARKET_NO_MATCH_LOADING"] = "No item name matches yet: %s names are still loading."
L["MARKET_NO_MATCH_LOADING_ONE"] = "No item name matches yet: %s name is still loading."
L["MARKET_NO_MATCH_LOADING_NEXT"] = "Matches appear here as the names arrive."
L["MARKET_SHOW_ALL"] = "Show all"
-- The band under the table: what it says with nothing selected, naming the press it offers,
-- and for a selected item no source prices any more.
L["MARKET_PICK"] = "Select an item to see its prices and how many you have, or add it to a shopping list."
L["MARKET_GONE"] = "No price for this item right now."
-- The band's row labels: the buyout last seen on an item the newest scan did not list, how
-- many the player carries, and the min buyout as a share of the market value (%% is the
-- percent sign; "market value" in MARKET_COL_MARKET's words).
L["MARKET_LABEL_LAST_SEEN"] = "Last seen"
L["MARKET_LABEL_HAVE"] = "You have"
L["MARKET_LABEL_PERCENT"] = "%% of market value"
-- The band's values: a share as a whole percent, and the player's own count where some is
-- in the bank as well as the bags (AUC_SUB_HAVE is the bags alone).
L["MARKET_PERCENT"] = "%d%%"
L["MARKET_HAVE_BOTH"] = "%d in bags, %d in the bank"
-- Beside the item's name: the player's own shopping list holding it (%s the list's name, as
-- the player typed it), in Shopping's own words (SHOP_LINE_ON_LIST), or how many of the
-- lists do. Before the press, where the player keeps more than one list: the list Add to
-- shopping list fills (%s its name, as typed).
L["MARKET_ON_LIST"] = "On your list: %s"
L["MARKET_ON_LISTS"] = "On %d of your lists"
L["MARKET_ADDS_TO"] = "Adds to '%s'"
-- The band's presses: put the item on the player's shopping list (the Market stays open),
-- then, once it is on one, go to it; and go to Auctioning while the player carries some.
-- Shopping and Auctioning are the sidebar rows' own names.
L["MARKET_ADD"] = "Add to shopping list"
L["MARKET_SHOW_SHOPPING"] = "Show in Shopping"
L["MARKET_SHOW_AUCTIONING"] = "Show in Auctioning"
-- The right-click menu on a Market row, where the player keeps more than one shopping list:
-- the add press naming the list it fills (%s the list's name, as the player typed it, as
-- MARKET_ADDS_TO names it). With one list or none the menu says MARKET_ADD.
L["MARKET_MENU_ADD_TO"] = "Add to '%s'"
-- /bbb market categories: the Market's category list held to the one the auction house
-- builds while its own window is loaded. The words are the same, %s the number of
-- categories compared; else the house must be opened before its list can be read; else
-- the two could not be compared (the Market lists its own classes on this game version,
-- or the house's list is not in the shape it reads).
L["MARKET_CATEGORIES_MATCH"] = "The Market's %s categories match the auction house's."
L["MARKET_CATEGORIES_UNREAD"] = "Open the auction house first: its categories are read there."
L["MARKET_CATEGORIES_UNCOMPARED"] = "The Market's categories could not be compared with the auction house's here."
-- The Market's filters: the running client's own auction-house filters over the held rows,
-- each control in the client's own words where it publishes them (FILTER, FILTERS,
-- LEVEL_RANGE, RARITY, USABLE_ITEMS, ALL, RESET and the AUCTION_HOUSE_FILTER_* names), these
-- the words where it does not: the modern house's Filter press, the legacy house's Filters
-- press where its pane has no room for them, the level range's caption, the rarity's, the
-- legacy house's Usable Items and its All, the modern house's four filters, the press that
-- sets every filter back, and the legacy Browse pane's Reset (the search, the category and
-- every filter let go together).
L["MARKET_FILTER_BUTTON"] = "Filter"
L["MARKET_FILTERS"] = "Filters"
L["MARKET_FILTER_LEVEL_RANGE"] = "Level Range"
L["MARKET_FILTER_RARITY"] = "Rarity"
L["MARKET_FILTER_USABLE_ITEMS"] = "Usable Items"
L["MARKET_FILTER_ALL"] = "All"
L["MARKET_FILTER_UNCOLLECTED"] = "Uncollected Only"
L["MARKET_FILTER_USABLE"] = "Usable Only"
L["MARKET_FILTER_EXPANSION"] = "Current Expansion Only"
L["MARKET_FILTER_UPGRADES"] = "Upgrades Only"
L["MARKET_FILTER_CLEAR"] = "Clear filters"
L["MARKET_FILTER_RESET"] = "Reset"
-- The filters leave no row: with no search typed, said by the filters (one alone named in
-- its control's words, %s; in a picked category, the category's words first, as
-- MARKET_NO_MATCH_IN names it). While a filter's facts are read for the rows (whether an
-- item is usable, collected or an upgrade, read from its tooltip): the table's title with
-- how many items are left (a grouped count), and the line the stamp's hover adds.
L["MARKET_NO_MATCH_FILTERS"] = "No item matches these filters."
L["MARKET_NO_MATCH_FILTERS_IN"] = "No item in %s matches these filters."
L["MARKET_NO_MATCH_FILTER"] = "No item matches the filter %s."
L["MARKET_NO_MATCH_FILTER_IN"] = "No item in %s matches the filter %s."
L["MARKET_FILTER_READING"] = "Checking %s items for you…"
L["MARKET_FILTER_READING_ONE"] = "Checking %s item for you…"
L["MARKET_FILTER_PENDING"] = "%s items still being checked"
L["MARKET_FILTER_PENDING_ONE"] = "%s item still being checked"

-- ── Retail and WoW Forever: a first-time player's words (FirstOpen.lua) ─────
--
-- These clients read the next keys IN PLACE OF the shared key each names.
-- UI_SETTINGS_VENDOR_NOTE's twin, true whichever list the panel beside a vendor shows: an
-- item is in the "worth more" list only when its auction sale, after the house's cut, beats
-- what the vendor pays by at least the amount in the box.
L["UI_SETTINGS_VENDOR_NOTE_WORTH_MORE"] = "An item is worth more at auction if it sells for at least this much above the vendor price, after the cut."
-- The section that checks the player's own auctions against the market and cancels the
-- undercut ones, named for what it lists, where "Cancel scan" beside "Scan" read as "stop
-- the scan": UI_NAV_CANCEL's, UI_DOCK_TAB_CANCEL's, AUC_CANCEL_TITLE's and
-- AUC_BUDGET_TIP's twins. A tab and a nav label: short.
L["UI_NAV_UNDERCUTS"] = "Undercuts"
L["UI_DOCK_TAB_UNDERCUTS"] = "Undercuts"
-- The same tab with how many of the player's auctions are undercut (UI_DOCK_TAB_UNDERCUTS: use
-- that translation).
L["UI_DOCK_TAB_UNDERCUTS_COUNT"] = "Undercuts (%d)"
L["AUC_UNDERCUTS_TITLE"] = "Undercuts"
L["AUC_BUDGET_TIP_UNDERCUTS"] = "How many more items the addon may look up on this visit to"
    .. " the auction house, counted across Shopping, Auctioning and Undercuts. Reopening the"
    .. " auction house starts a new count."
-- AHCANCEL_DISABLED's, CMD_CANCELSCAN_CLOSED's and CMD_CANCELSCAN_UNAVAILABLE's twins, naming
-- the check by its tab (UI_DOCK_TAB_UNDERCUTS: use that translation). The first is a
-- clause after a press's name, lower case; the /bbb cancelscan command keeps its name.
L["AHCANCEL_DISABLED_UNDERCUTS"] = "the Undercuts check is switched off"
L["CMD_CANCELSCAN_CLOSED_UNDERCUTS"] = "Open the auction house first. Undercuts checks the"
    .. " listings in front of you."
L["CMD_CANCELSCAN_UNAVAILABLE_UNDERCUTS"] = "The Undercuts check did not start, and the reason"
    .. " could not be read."
-- UI_DASH_STATUS_APP_ON's twin, beside "Desktop app" on the Dashboard: the desktop app
-- has written this install, the opposite of "Not connected". A state, never an instruction.
L["UI_DASH_STATUS_APP_CONNECTED"] = "Connected"
-- The one chat line at an account's first login on Retail and WoW Forever where prices are in,
-- whichever source brought them, said once: where to see one (UI_DASH_START_HOVER_PRICE's
-- words), and that typing /bbb opens the addon's window. One chat line: 100 characters at most.
L["LOGIN_NOTE_PRICED"] = "Hover over any item to see its price. /bbb opens the window."
-- The same line on an install the desktop app writes where no price has arrived yet: they load
-- with no step of the player's while the app runs, else at the next /reload; /bbb opens the
-- window either way.
L["LOGIN_NOTE_APP_LIVE"] = "Prices load within minutes while the desktop app runs. /bbb opens the window."
L["LOGIN_NOTE_APP_RELOAD"] = "Prices load at your next /reload. /bbb opens the window."
-- /bbb status's first line, the answer to "is it working":
-- the realm (%s) and how old its newest price is (%s, "3 m ago"); the second form where that
-- age is unknown; the third with TOOLTIP_DELIVERY_FETCHED_AGED's words, as the login line's.
L["CMD_STATUS_VERDICT_PRICED"] = "Prices for %s are loaded, newest %s."
L["CMD_STATUS_VERDICT_PRICED_NO_AGE"] = "Prices for %s are loaded."
L["CMD_STATUS_VERDICT_PRICED_DELIVERED"] = "Prices for %s are loaded, %s."
-- The same line where no price draws, each a whole sentence or two (%s the realm): the
-- addon's own switch is off; nothing draws and no step is named; a scan here prices the
-- realm, the house scanned on opening (_SCAN) or, with the automatic scan off, on the press
-- (_SCAN_PRESS, which quotes the button's caption, UI_DOCK_SCAN_NOW, in your language's
-- quotation marks); the desktop app's delivery loads by itself (or at once on /reload), at the next
-- /reload, or after the next /reload or logout (within the hour where the app must first
-- see this login); WoW Forever outside the Americas and Europe, its hardcore realms, a
-- ruleset the client does not say; a realm no delivery reaches.
L["CMD_STATUS_VERDICT_OFF"] = "Prices are switched off in this version of the addon, so none"
    .. " show in the game."
L["CMD_STATUS_VERDICT_NONE"] = "No prices for %s right now."
L["CMD_STATUS_VERDICT_SCAN"] = "No prices for %s yet. A scan of the auction house here prices"
    .. " it at once."
L["CMD_STATUS_VERDICT_SCAN_PRESS"] = "No prices for %s yet. Visit an auctioneer and press \"Scan now\"."
L["CMD_STATUS_VERDICT_LIVE"] = "No prices for %s yet. They load on their own within minutes"
    .. " while the desktop app is running, or at once on /reload."
L["CMD_STATUS_VERDICT_RELOAD"] = "No prices for %s yet. They load at your next /reload once the"
    .. " desktop app has written them."
L["CMD_STATUS_VERDICT_AFTER_RELOAD"] = "No prices for %s yet. The desktop app delivers them"
    .. " within the hour after your next /reload or logout."
L["CMD_STATUS_VERDICT_AFTER_FLUSH"] = "No prices for %s yet. The desktop app delivers them after"
    .. " your next /reload or logout."
L["CMD_STATUS_VERDICT_FOREVER_REGION"] = "No prices for %s yet. WoW Forever prices are"
    .. " delivered in the Americas and Europe, so here they come only from your own scans."
L["CMD_STATUS_VERDICT_FOREVER_HARDCORE"] = "WoW Forever hardcore realms have no prices yet."
L["CMD_STATUS_VERDICT_RULESET"] = "The game does not say whether this WoW Forever realm is"
    .. " hardcore, so no prices load here."
L["CMD_STATUS_VERDICT_NO_LANE"] = "Prices are not delivered to %s. They reach supported Retail,"
    .. " TBC, MoP Classic, Season of Discovery and WoW Forever realms."
-- The help row of /bbb help where it lists only the everyday commands; "/bbb help all" is
-- typed as written.
L["CMD_HELP_MEANING_HELP_SHORT"] = "these commands; /bbb help all lists every one"
-- The Market with no price yet on an install the desktop app writes, over a Reload press
-- (UI_STATE_RELOAD, named here by its caption): the first where no scan can price the
-- realm, the second where one can.
L["MARKET_STATE_CLOSED_APP_NEXT_PRESS"] = "Press Reload once it has written them."
L["MARKET_STATE_CLOSED_APP_SCAN_PRESS"] = "Reload once it has written them, or scan the auction house."
-- The hover over the Market's price column titles: what the figure in each is, for one of
-- the item. One sentence each.
L["MARKET_COL_BUYOUT_HINT"] = "The cheapest buyout listed for one, when the auction house was"
    .. " last read."
L["MARKET_COL_MARKET_HINT"] = "A typical price for one, steadier than any single listing."
L["MARKET_COL_PRICE_HINT"] = "The min buyout for one, or the market value where none is"
    .. " listed."

-- ── Watch (AHWatch.lua and the Watch tab; WoW Forever only) ─────────────────
--
-- Watch is a mode with its own tab in the auction house dock (UI_DOCK_TAB_WATCH). The
-- player adds up to 10 items to Watch's own list, each with a max price they typed or with
-- none, and presses Start watching at an open auction house; the addon then searches
-- those items one at a time by itself and opens a listing at or under the max price (any
-- listing, for an item with none) on the Watch tab (a "hit"). It never buys: every purchase is the player's own press on Buy next
-- (UI_CONFIRM_BUY_NEXT, named by its caption). No sentence here may say or suggest that
-- the addon buys on its own. Watch's list is its own, apart from the shopping lists:
-- each entry on it is one "item", never a "line".
--
-- "Watch" is the mode's NAME. Translate it once, as one word, and use that same word for
-- the mode in every string below; where the English uses "watch" as a plain verb ("Start
-- watching", "Can't watch"), use that word's verb. Name the presses by their captions in
-- this language: Buy next, Enable Buy next (UI_CONFIRM_TRY_ENABLE over Buy next), Start
-- watching, Reset bought (SHOP_RESET_BOUGHT), Run the list (SHOP_RUN_START); the Shopping
-- tab is UI_DOCK_TAB_SHOPPING's word.
--
-- The name Watch's own list is saved under. This version never shows it; only an older
-- version of the addon, which reads it as one more shopping list, does. The mode's name.
L["SHOP_WATCH_LIST_NAME"] = "Watch"
-- Finding an item to add, in the box at the top of the Watch tab. The box takes a name
-- (matched as the player types, against the names the addon already knows), an item
-- number, or an item shift-clicked or dragged into it: _HINT says so on the box's hover.
-- Any part of a name matches, such as a gear variant's "of the Bear": write that example
-- as your client names the suffix, in your language's quotation marks. Its matches show
-- as rows in the list's place, each row an item's icon and name and one short word at its
-- right: _ADD, _LISTED (the item is already on Watch's list), _FULL (the list holds 10
-- items), SHOP_STATUS_WATCH_CANNOT, or _VARIANTS on a row that stands for every matching
-- variant of one item (%d is how many, up to 41); keep those five short. A variant is a
-- piece of gear's suffix form: use the one word the tooltip's "any variant" rows use for
-- it. _LOADING, _NONE and _NO_ID stand where the rows would, _NONE_NEXT
-- under _NONE in smaller type saying what to do instead (shift-click the item anywhere in
-- the game); _MORE_LOADING and _MORE are one line under the box while rows show. Every one
-- of these is a few words: keep each as short as the English.
L["SHOP_WATCH_FIND_PLACEHOLDER"] = "Find an item to watch"
L["SHOP_WATCH_FIND_HINT"] = "Type any part of a name, such as \"of the Bear\", or an item"
    .. " number, or shift-click or drag an item here."
L["SHOP_WATCH_FIND_LOADING"] = "Reading item names…"
L["SHOP_WATCH_FIND_MORE_LOADING"] = "Reading more names…"
L["SHOP_WATCH_FIND_NONE"] = "No match."
L["SHOP_WATCH_FIND_NONE_NEXT"] = "Shift-click the item or type its item number."
L["SHOP_WATCH_FIND_NO_ID"] = "No item has that number."
L["SHOP_WATCH_FIND_MORE"] = "More matches: type more of the name."
L["SHOP_WATCH_FIND_ADD"] = "Add"
L["SHOP_WATCH_FIND_LISTED"] = "On the list"
L["SHOP_WATCH_FIND_FULL"] = "List full"
L["SHOP_WATCH_FIND_VARIANTS"] = "%d variants"
-- Watch's list with nothing on it: one short line. "The box above" is the box the _FIND_
-- strings above belong to.
L["SHOP_WATCH_EMPTY"] = "Add an item with the box above."
-- A selected item's editor on the Watch tab: the one small hint line under its max price,
-- and the reasons Watch gives when it refuses an item, a change or a press, each one short
-- clause. Before Start the hint says why the item is not watched (_NEEDS_TYPED,
-- _AMBIGUOUS, _DUPLICATE, SHOP_WATCH_LINE_UNCONFIRMED) and nothing when it would be;
-- while Watch runs it says one of the two SHOP_WATCH_LINE_ sentences. _DONE stands in
-- the bar under the editor. SHOP_WATCH_ANY_PRICE is what the empty max price box shows:
-- no max price is needed, and an item with none is watched at any price. _FULL answers an item added past the tenth,
-- and _FIXED a change while Watch runs. _AMBIGUOUS states a rule about a kind of item
-- (pets), not a fault of this one. On WoW Forever a piece of gear is watched as one
-- variant ("of the Bear"; the word the tooltip's "any variant" rows use): _NEEDS_VARIANT
-- is the hint of a gear item added with no variant ("it" is that item), _VARIANT_UNKNOWN
-- a variant this addon's data does not have, _VARIANTS_MANY a link that names several.
L["SHOP_WATCH_ANY_PRICE"] = "Any price"
L["SHOP_WATCH_MARK_NEEDS_TYPED"] = "Type your own max price to watch this item."
L["SHOP_WATCH_MARK_DONE"] = "Nothing left to buy: raise its quantity or press Reset bought."
L["SHOP_WATCH_MARK_AMBIGUOUS"] = "Pets cannot be watched because Watch cannot tell them apart."
L["SHOP_WATCH_MARK_NEEDS_VARIANT"] = "Remove it and add a variant."
L["SHOP_WATCH_VARIANT_UNKNOWN"] = "This addon does not know that variant."
L["SHOP_WATCH_VARIANTS_MANY"] = "That link names more than one variant."
L["SHOP_WATCH_MARK_FULL"] = "Watch takes at most 10 items. Remove one to add another."
L["SHOP_WATCH_MARK_FIXED"] = "Stop Watch to change its list."
L["SHOP_WATCH_MARK_DUPLICATE"] = "This item is on the list twice; only the first is watched."
L["SHOP_WATCH_LINE_CHANGED"] = "You changed this item, so Watch stopped watching it."
L["SHOP_WATCH_LINE_UNCONFIRMED"] = "Watch skips this item until your last purchase of it is"
    .. " confirmed."
-- The shopping list's own words for a line's purchase on its way, a purchase not yet
-- confirmed and a line changed under Buy next (SHOP_LINE_WAITING, SHOP_LINE_HELD,
-- SHOP_BUY_LINE_CHANGED), said of an item on the Watch tab.
L["SHOP_WATCH_ITEM_CHANGED"] = "you changed this item; check the new numbers, then press again"
L["SHOP_WATCH_ITEM_HELD"] = "A purchase of this item is not confirmed yet; check your bags and mail first."
L["SHOP_WATCH_ITEM_WAITING"] = "not while this item's purchase waits for the game."
-- The status column of Watch's list, beside the words it shares with the shopping list
-- (SHOP_STATUS_BOUGHT, _UNCONFIRMED, _PAUSED, _NO_CAP). Each is one or two short words
-- drawn in a narrow column (test_locales holds each to the column's width): _READY, the
-- item is watched at the next Start; _WATCHING, Watch is searching for it now; _FOUND,
-- Watch opened a listing of it; _CANNOT, Watch cannot watch it (also a word on the
-- finder's rows); _OUT, Watch stopped watching it since Start.
L["SHOP_STATUS_WATCH_READY"] = "Ready"
L["SHOP_STATUS_WATCHING"] = "Watching"
L["SHOP_STATUS_WATCH_FOUND"] = "Found"
L["SHOP_STATUS_WATCH_CANNOT"] = "Can't watch"
L["SHOP_STATUS_WATCH_OUT"] = "Not watched"
-- _NONE_LISTED: the item's latest search found no listing of it at any price.
L["SHOP_STATUS_NONE_LISTED"] = "Nothing listed"
-- Ready: the idle pane before Start. The title names how many items (%d; _ONE for one).
-- SHOP_WATCH_SPEND's %s is an amount of gold, silver and copper ("4g 20s 00c"): the most
-- the items could cost in all. It is a bound the player set, not a price the addon found,
-- and it is drawn only while every watched item has a max price.
-- _SPEND_HINT, on that line's hover, says what that total is: everything still to buy,
-- each at its own max price.
L["SHOP_WATCH_READY_TITLE"] = "Watch %d items"
L["SHOP_WATCH_READY_TITLE_ONE"] = "Watch 1 item"
L["SHOP_WATCH_SPEND"] = "Max spend: %s"
L["SHOP_WATCH_SPEND_HINT"] = "What it costs to buy everything still on this list at its max price."
L["SHOP_WATCH_START"] = "Start watching"
L["SHOP_WATCH_STOP"] = "Stop watching"
-- Why Start watching is greyed, on its hover and in the pane. "List run": the run of
-- searches Run the list (SHOP_RUN_START) starts. _BARRED holds until a /reload or the
-- next login, never a game start.
L["SHOP_WATCH_NEEDS_HOUSE"] = "Open the auction house to start Watch."
L["SHOP_WATCH_NONE_MARKED"] = "Add an item above to start Watch."
L["SHOP_WATCH_AFTER_RUN"] = "Watch can start once Run the list on the Shopping tab ends."
-- The ready pane's one line, and Start watching's reason, when Watch's list holds items
-- but each is refused for its own reason; selecting an item shows that reason under its
-- max price. _BARRED stands under the stop's own reason (SHOP_WATCH_STOPPED_REFUSED_BUY).
L["SHOP_WATCH_NONE_WATCHABLE"] = "No item can be watched yet: select one to see why."
L["SHOP_WATCH_BARRED"] = "Watch stays off until you type /reload or log in again."
-- Running: the pane's title while Watch searches.
L["SHOP_WATCH_RUNNING_TITLE"] = "Watching %d items"
L["SHOP_WATCH_RUNNING_TITLE_ONE"] = "Watching 1 item"
-- The strip while Watch waits for the auction house to accept its next search.
L["SHOP_WATCH_GATE"] = "Waiting for the auction house."
-- Holds: Watch pauses its searches (and goes on by itself) while one of these is true.
-- Each is one short clause, said under the pane's title or in the strip, and after
-- "Waiting:" in /bbb watch (CMD_WATCH_HELD); _HIDDEN is also a chat line of its own.
-- "Settled": the game said whether the purchase went through. _PAGE: the auction house's
-- own Browse (or Buy) page. _FOREIGN: a search, purchase, post or cancel the player or
-- another addon made.
L["SHOP_WATCH_HELD_HIDDEN"] = "Watch waits while its tab is out of sight."
L["SHOP_WATCH_HELD_SELECTED"] = "Watch waits while an item is selected."
L["SHOP_WATCH_HELD_TYPING"] = "Watch waits while you type."
L["SHOP_WATCH_HELD_OURS"] = "Watch waits for another search of yours to finish."
L["SHOP_WATCH_HELD_BUY"] = "Watch waits until your purchase is settled."
L["SHOP_WATCH_HELD_POST"] = "Watch waits while a post or a cancel is under way."
L["SHOP_WATCH_HELD_PAGE"] = "Watch waits until it can see the auction house's browse page."
L["SHOP_WATCH_HELD_SCAN"] = "Watch waits while the scan reads the auction house."
L["SHOP_WATCH_HELD_OWNED"] = "Watch waits while your own auctions are read."
L["SHOP_WATCH_HELD_FOREIGN"] = "Watch waits a few seconds after you or an addon uses the auction"
    .. " house."
-- A hit: the listing Watch opened in the pane, with Buy next armed over it. The pane's
-- outcome line says nothing over an ordinary one, and one of two things otherwise.
-- _FAR_BELOW is a caution, not a verdict: the listing is far below the market price the
-- addon holds, and the player should look before pressing. _HIT_NO_MARKET, one short
-- clause: the addon holds no market value (SHOP_MARKET_VALUE's words) to compare the
-- listing with. _DISMISS is the quiet press that passes over this listing ("this one" is
-- the listing). _CHAT_HIT: %s is the item's link, in chat when the player's chat switch
-- is on; it carries no price.
L["SHOP_WATCH_FAR_BELOW"] = "Far below the market price the addon holds for this item. Check the"
    .. " listing before you buy."
L["SHOP_WATCH_HIT_NO_MARKET"] = "No market value held to compare."
L["SHOP_WATCH_DISMISS"] = "Not this one"
L["SHOP_WATCH_CHAT_HIT"] = "Watch found %s."
-- One chat line, said once for a listing, when the key bound to the auction bar's press
-- buys nothing because the mouse wheel is bound to the same press (any of its keys): "keys
-- bound with the mouse wheel" are the keys of the binding BINDING_NAME_BBB_PRESS_AUCTION_BAR
-- ("Press the auction bar's button") while the wheel is one of them, and none of them buys,
-- so a scroll of the wheel never buys. "Buy next" is the press's own caption.
L["SHOP_WATCH_WHEEL_KEY"] = "Keys bound with the mouse wheel won't buy, so a scroll can't. Click"
    .. " Buy next."
-- Stopped: the pane's title, then why Watch stopped: the REASON ALONE, one short sentence
-- that never says "Watch stopped" again, since it stands under that title (and after
-- "Last stop:" in /bbb watch). "It" is Watch. _PLAYER is the one whole sentence: it is
-- said in chat after /bbb watch stop, and the pane says nothing under its title for it.
-- The numbers are the exact limits. _BUY_OFF: buying is switched off for this release of
-- the addon. _KILL: the addon's own switch for auction-house actions. _AFK: the game's
-- away flag. _UNANSWERED: a hit stood a minute with no press. _TIME and _SEARCHES: the
-- most one Start runs. _SLOW: the auction house kept asking it to search less often.
-- _GATE: "it" in "close and reopen it" is the auction house. _KEY: the key bound to the
-- auction bar's press was pressed while nothing could be bought. _NOT_SENT: the game held
-- back the searches.
L["SHOP_WATCH_STOPPED_TITLE"] = "Watch stopped"
L["SHOP_WATCH_STOPPED_PLAYER"] = "You stopped Watch."
L["SHOP_WATCH_STOPPED_CLOSED"] = "The auction house closed."
L["SHOP_WATCH_STOPPED_COMBAT"] = "You entered combat."
L["SHOP_WATCH_STOPPED_BUY_OFF"] = "Buying is paused."
L["SHOP_WATCH_STOPPED_KILL"] = "Auction-house actions are switched off."
L["SHOP_WATCH_STOPPED_AFK"] = "The game marked you away."
L["SHOP_WATCH_STOPPED_IDLE"] = "No mouse or character movement for 5 minutes."
L["SHOP_WATCH_STOPPED_UNANSWERED"] = "You did not buy or skip a found listing for a minute."
L["SHOP_WATCH_STOPPED_TIME"] = "It reached its 30-minute limit."
L["SHOP_WATCH_STOPPED_SEARCHES"] = "It reached its limit of 1,800 searches."
L["SHOP_WATCH_STOPPED_REFUSALS"] = "The auction house refused its searches three times in 5"
    .. " minutes."
L["SHOP_WATCH_STOPPED_SLOW"] = "The auction house kept slowing it down."
L["SHOP_WATCH_STOPPED_GATE"] = "The auction house took no search for a minute: close and reopen"
    .. " it."
L["SHOP_WATCH_STOPPED_KEY"] = "The buy key was pressed with nothing to buy."
L["SHOP_WATCH_STOPPED_REFUSED_BUY"] = "The auction house refused a purchase."
L["SHOP_WATCH_STOPPED_NOTHING"] = "Nothing is left to buy."
L["SHOP_WATCH_STOPPED_NOT_SENT"] = "The game did not send its searches."
L["SHOP_WATCH_STOPPED_ERROR"] = "The addon hit an error."
-- The in-game Settings page: Watch's row under Sound and its row under Chat. Each _LABEL
-- is the row's short name (the mode's name alone); the sentence beside it is the switch.
L["PREF_WATCH_SOUND_LABEL"] = "Watch"
L["PREF_WATCH_SOUND"] = "Play a sound when Watch finds a listing"
L["PREF_WATCH_SOUND_HINT"] = "Watch also flashes the game's icon when it finds a listing."
L["PREF_CHAT_WATCH_LABEL"] = "Watch"
L["PREF_CHAT_WATCH"] = "Say in chat when Watch finds a listing"
-- The switch of the line said after an update (NOTICE_UPDATED), under Chat at the end of the
-- Vendor line, where two or three short words have room: what the chat then tells of, updates
-- of this addon. In a narrow window it stands on a line of its own after the label, the first
-- string. The last string is its hover.
L["PREF_CHAT_NEWS_LABEL"] = "Updates"
L["PREF_CHAT_NEWS"] = "Addon updates"
L["PREF_CHAT_NEWS_HINT"] = "One line in chat after an update."
-- The Watch tab shows the same two switches under its pane, each under a short word of
-- its own (_SWITCH_SOUND, _SWITCH_CHAT: one or two words) with the Settings page's caption
-- above on its hover. Why its sound switch is greyed: the Settings page's Sounds switch
-- (PREF_SOUND_LABEL) is off. Name both as this language's Settings page (UI_NAV_SETTINGS)
-- and Sounds row name it.
L["SHOP_WATCH_SWITCH_SOUND"] = "Sound"
L["SHOP_WATCH_SWITCH_CHAT"] = "Chat line"
L["SHOP_WATCH_SOUND_NEEDS"] = "Turn on Sounds on the Settings page first."
-- /bbb watch. The help row's meaning after "  watch — ", in lower case like every help
-- meaning; "/bbb watch stop" is typed exactly as written.
L["CMD_HELP_MEANING_WATCH"] = "what Watch is doing and how fast the auction house answers it;"
    .. " /bbb watch stop ends it"
-- The read-out /bbb watch prints, one chat line each. No line carries a price. The
-- figures are counts, milliseconds (ms) and seconds (s) of this Start: "Given up after 3
-- seconds": searches Watch stopped waiting for, and in brackets how many of those reached
-- the auction house (it confirmed the search) though its results had not arrived when the 3
-- seconds ran out (not an empty answer); "Answered" counts the searches whose results came
-- back. CMD_WATCH_LEFT: Watch
-- stops itself after so many minutes or searches, whichever comes first. "The game's
-- memory" (CMD_WATCH_MEMORY_HITS) means the results the game already held, which the addon
-- read through the game's own functions. CMD_WATCH_TRAFFIC's first figure counts the
-- auction house requests the game sent in the last minute (the player's own clicks, this
-- addon and every other addon); the other two count since this Start, again every sender's
-- requests: those the game dropped, and those the auction house refused as busy. %s in
-- CMD_WATCH_OUT_*
-- is an item's name; in CMD_WATCH_LAST_STOP and CMD_WATCH_HELD a whole sentence from the
-- stopped or the hold families above. On WoW Forever, where Watch watches a piece of gear as
-- one variant ("of the Bear", the tooltip's word): _OTHER_VARIANTS and _UNREAD_VARIANTS
-- count the listings it passed over as another variant or because their variant could not
-- be read; _OUT_AMBIGUOUS is an item whose variants the search cannot tell apart; and
-- _DATA_BUILD says the addon's gear data was made from another game build: the first %s
-- is that build, the second this game's ("1.60.1.70938").
L["CMD_WATCH_OFF"] = "Watch is not running."
L["CMD_WATCH_LAST_STOP"] = "Last stop: %s"
L["CMD_WATCH_RUNNING"] = "Watching %d items."
L["CMD_WATCH_RUNNING_ONE"] = "Watching 1 item."
L["CMD_WATCH_COUNTS"] = "Searches: %d. Answered: %d. Given up after 3 seconds: %d (%d of them"
    .. " reached the auction house but had no results yet). Not sent by the game: %d."
L["CMD_WATCH_PACE"] = "Spacing: %d ms measured, %d ms allowed. Slowest answer: %d ms. Auction"
    .. " house busy: %d s in all."
L["CMD_WATCH_MEMORY_HITS"] = "Listings found from the game's memory, shown without a sound: %d."
L["CMD_WATCH_TRAFFIC"] = "Auction house requests from your clicks and every addon: %d in the last"
    .. " minute. Since Watch started, the game dropped %d and the auction house refused %d"
    .. " because it was busy."
L["CMD_WATCH_LEFT"] = "Watch stops in %d min or after %d more searches."
L["CMD_WATCH_OTHER_VARIANTS"] = "Listings set aside as another variant: %d."
L["CMD_WATCH_UNREAD_VARIANTS"] = "Listings set aside as an unknown variant: %d."
L["CMD_WATCH_OUT_CHANGED"] = "No longer watched: %s. You changed it."
L["CMD_WATCH_OUT_NOT_SENT"] = "No longer watched: %s. The game did not send its searches three"
    .. " times in a row."
L["CMD_WATCH_OUT_AMBIGUOUS"] = "No longer watched: %s. The search cannot tell its variants apart."
L["CMD_WATCH_OUT_VARIANT_UNKNOWN"] = "No longer watched: %s. The game cannot search for that"
    .. " variant."
L["CMD_WATCH_HELD"] = "Waiting: %s"
L["CMD_WATCH_DATA_BUILD"] = "Gear data is from game build %s; this game is %s."
-- ── The Leveling section (WoW Forever) ────────────────────────────────────

-- WoW Forever's Leveling section, the sidebar row under Crafting (LevelingView.lua): the
-- cheapest route found from a character's profession skill to the skill the player
-- chooses (the cap until they choose), with the time its crafts take counted against
-- what they save. "Route" is the one word for it. The row's word and the section's
-- heading, then the row's hover.
L["UI_NAV_LEVELING"] = "Leveling"
L["UI_NAV_HINT_LEVELING"] = "The cheapest route to the skill you choose, counting your crafting time, at your prices."

-- The title row's counts ("9 steps · about 214 crafts · 11 m crafting": _CASTING is the
-- time the crafts take to cast, %s a span in the age's own units such as "11 m" or
-- "3 h 4 m") and the detail head's parts, joined with " · "; the crafts are an expected
-- count, so "about". Fragments.
L["CRAFT_LEVEL_STEPS"] = "%s steps"
L["CRAFT_LEVEL_STEPS_ONE"] = "1 step"
L["CRAFT_LEVEL_CRAFTS"] = "about %s crafts"
L["CRAFT_LEVEL_CRAFTS_ONE"] = "about 1 craft"
L["CRAFT_LEVEL_CASTING"] = "%s crafting"

-- The card at the top of the section: the skill beside its bar ("147 / 300" at the cap;
-- "147 /" before the target's box, which the player types or steps, and its hover), and before
-- it the rank's ceiling while the route goes past the rank trained (a fragment), or, where it
-- ends there, the small press that takes it to the next rank's end ("to 150") and its hover.
-- Then the two money lines. "To buy" is the gold to bring: what Shop missing buys, merchants'
-- goods and trainers' fees. The expected cost is net of selling what the route makes to a
-- vendor, and says so. The rest stand on the card's hover, each before its figure: the three
-- parts of To buy; the part of it only an unlucky run uses ("Spares for bad luck"); "From your
-- bags", what the materials already carried are worth; what a vendor pays; "Cost if unlucky",
-- the figure the cost stays under in nine runs out of ten; and the gold the player carries,
-- where it is less than To buy. The note counts trainer fees not yet seen.
L["CRAFT_LEVEL_SKILL"] = "%s / %s"
L["CRAFT_LEVEL_SKILL_TO"] = "%s /"
L["CRAFT_LEVEL_TARGET_HINT"] = "The skill the route ends at."
L["CRAFT_LEVEL_TRAINED_TO"] = "trained to %d"
L["CRAFT_LEVEL_TO_RANK"] = "to %d"
L["CRAFT_LEVEL_TO_RANK_HINT"] = "Extends the route to the end of the next rank."
L["CRAFT_LEVEL_EXPECTED"] = "Expected cost after vendoring"
L["CRAFT_LEVEL_NINETY"] = "Cost if unlucky"
L["CRAFT_LEVEL_TO_BUY"] = "To buy"
L["CRAFT_LEVEL_FROM_AUCTION"] = "From the auction house"
L["CRAFT_LEVEL_FROM_MERCHANTS"] = "From merchants"
L["CRAFT_LEVEL_FROM_TRAINERS"] = "Trainer fees"
L["CRAFT_LEVEL_SPARES"] = "Spares for bad luck"
L["CRAFT_LEVEL_FROM_BAGS"] = "From your bags"
L["CRAFT_LEVEL_ONE_OFF_UNSEEN"] = "plus %d trainer fees not known yet"
L["CRAFT_LEVEL_ONE_OFF_UNSEEN_ONE"] = "plus 1 trainer fee not known yet"
-- The same where a book that teaches the next rank, with no price known, is among them.
L["CRAFT_LEVEL_ONE_OFF_UNSEEN_BOOK"] = "plus %d costs not known yet"
L["CRAFT_LEVEL_ONE_OFF_UNSEEN_BOOK_ONE"] = "plus 1 cost not known yet"
L["CRAFT_LEVEL_BACK"] = "What a vendor pays for what you make"
L["CRAFT_LEVEL_YOU_CARRY"] = "You carry"
L["CRAFT_LEVEL_TOTALS_HOVER"] = "Where the cost goes"
L["CRAFT_LEVEL_CHOOSER_HINT"] = "Choose which profession's route to show."
-- The chooser's heading over the professions not learned yet, the overview's column for the
-- end each route runs to, and the banner's clause on a preview of one not learned.
L["CRAFT_LEVEL_NOT_LEARNED"] = "Not learned"
L["CRAFT_LEVEL_COL_ENDS"] = "Ends at"
L["CRAFT_LEVEL_PREVIEW"] = "A preview: you have not learned this profession."

-- This character's own crafts of the profession against what the skill-up odds
-- expected: on the card's hover, or on the card as a warning when points come slow. The
-- counts are the two fragments below.
L["CRAFT_LEVEL_TALLY"] = "So far: %s gave %s (%s expected)."
L["CRAFT_LEVEL_TALLY_SLOW"] = "Points are coming slower than expected: %s gave %s, not %s."
L["CRAFT_LEVEL_N_CRAFTS"] = "%s crafts"
L["CRAFT_LEVEL_N_CRAFTS_ONE"] = "1 craft"
L["CRAFT_LEVEL_N_POINTS"] = "%s points"
L["CRAFT_LEVEL_N_POINTS_ONE"] = "1 point"

-- The section's line under the heading, drawn only to warn, at most two clauses: why the
-- route is kept with no prices (with the no-prices clause below), the rank's ceiling,
-- the first gap, recipes left out for a missing price. NAMES join two or three item names.
L["CRAFT_LEVEL_BANNER_NO_FIGURES"] = "Route kept from your last prices."
L["CRAFT_LEVEL_RANK_CEILING"] = "Train the next rank to pass %d."
-- The same where no trainer teaches the profession's next rank (First Aid, Cooking and Fishing past 150):
-- %s is the book that does, in the client's own name and in your language's quotes, %d the skill the
-- present rank stops at. The second stands in until the game has named the book, the third where a
-- quest gives the rank. Lower-case clauses with a full stop: they stand alone with a capital the addon
-- puts on, and the last two after a colon in CRAFT_LEVEL_CHAT_STOPS.
L["CRAFT_LEVEL_RANK_BOOK"] = "read \"%s\" to pass %d."
L["CRAFT_LEVEL_RANK_BOOK_UNNAMED"] = "a book gives the next rank."
L["CRAFT_LEVEL_RANK_QUEST"] = "a quest gives the next rank."
L["CRAFT_LEVEL_GAP_VEINS"] = "Points %d to %d come from mining veins."
L["CRAFT_LEVEL_GAP_NONE"] = "No recipe gives points %d to %d."
L["CRAFT_LEVEL_GAP_UNPRICED"] = "No recipe with a price gives points %d to %d."
L["CRAFT_LEVEL_LEFT_OUT"] = "%s recipes left out: no price for %s."
L["CRAFT_LEVEL_LEFT_OUT_ONE"] = "1 recipe left out: no price for %s."
-- Recipes no item teaches, or that a trainer's whole list left out: on the card's hover.
-- They join the route once the player opens a trainer's window that lists them.
L["CRAFT_LEVEL_LEFT_OUT_TRAINER"] = "%s recipes are left out until you see them at a trainer."
L["CRAFT_LEVEL_LEFT_OUT_TRAINER_ONE"] = "1 recipe is left out until you see it at a trainer."
L["CRAFT_LEVEL_NAMES_TWO"] = "%s and %s"
L["CRAFT_LEVEL_NAMES_THREE"] = "%s, %s and %s"

-- The list's own state where there is no route to show: a title, and a clause only
-- where the title does not say what keeps the route away.
L["CRAFT_LEVEL_NONE_TITLE"] = "Nothing to level by crafting"
L["CRAFT_LEVEL_UNREAD_TITLE"] = "Open %s once"
-- Under it once the press that opens that window opened none: %s is the profession.
L["CRAFT_LEVEL_UNREAD_BY_HAND"] = "In the Professions window, click %s."
L["CRAFT_LEVEL_NO_PRICES_TITLE"] = "No prices for a route yet"
-- The no-prices clause, by what keeps the prices away.
L["CRAFT_LEVEL_NO_PRICES_SCAN"] = "Scan the auction house."
L["CRAFT_LEVEL_NO_PRICES_DELIVERY"] = "Prices arrive from the desktop app."
L["CRAFT_LEVEL_NO_PRICES_ENDED"] = "Your prices expired; the desktop app brings new ones."
L["CRAFT_LEVEL_NO_PRICES_ENDED_SCAN"] = "Your prices expired; scan the auction house again."
L["CRAFT_LEVEL_NO_PRICES_OFF"] = "Prices are switched off in the addon."
L["CRAFT_LEVEL_NO_PRICES_NO_POOL"] = "This realm has no market prices."
L["CRAFT_LEVEL_GAP_TITLE"] = "Nothing to craft from %d"
L["CRAFT_LEVEL_AT_CAP_TITLE"] = "Nothing left to level"
L["CRAFT_LEVEL_NOTHING_TITLE"] = "No route yet"
L["CRAFT_LEVEL_NOTHING"] = "No price yet for %s."
L["CRAFT_LEVEL_NOTHING_BARE"] = "No recipe from %d has a price for every material yet."

-- The route's list: its column titles, a step's skill span and its chance of a point
-- at its first and last skill, the Status words, and a gap row's words.
L["CRAFT_LEVEL_COL_SKILL"] = "Skill"
L["CRAFT_LEVEL_COL_CRAFTS"] = "Crafts"
L["CRAFT_LEVEL_COL_CHANCE"] = "Chance"
L["CRAFT_LEVEL_COL_COST"] = "Cost"
L["CRAFT_LEVEL_SPAN"] = "%d – %d"
L["CRAFT_LEVEL_CHANCE"] = "%d%%"
L["CRAFT_LEVEL_CHANCE_RANGE"] = "%d – %d%%"
L["CRAFT_LEVEL_MARK_KNOWN"] = "Known"
L["CRAFT_LEVEL_MARK_LEARN"] = "Learn"
-- The Learn mark of a recipe a trainer has shown to teach only from a profession skill still
-- ahead (%d): as short as "Learn" allows, the column is narrow.
L["CRAFT_LEVEL_MARK_LEARN_AT"] = "Learn at %d"
L["CRAFT_LEVEL_MARK_RECIPE"] = "Buy recipe"
L["CRAFT_LEVEL_MARK_STATION"] = "Place station"
L["CRAFT_LEVEL_MARK_RANK"] = "Train rank"
-- The same mark where no trainer teaches the profession's next rank: a book does, or a quest.
L["CRAFT_LEVEL_MARK_RANK_BOOK"] = "Read book"
L["CRAFT_LEVEL_MARK_RANK_QUEST"] = "Do quest"
L["CRAFT_LEVEL_GAP_ROW_VEINS"] = "Mining veins: nothing to craft"
L["CRAFT_LEVEL_GAP_ROW"] = "No recipe gives these points"
L["CRAFT_LEVEL_GAP_ROW_UNPRICED"] = "No recipe with a price gives these points"

-- The quiet row under the card: a cheaper route on offer (with Switch), a quicker one
-- that costs more (_QUICKER: the casting time it saves, as a span like "12 m", then what
-- it costs more; its changed steps are on the hover alone), or why the route the player
-- was following was replaced. OFFER_STEP is one changed step on the row's hover: the
-- points, the new recipe, the one it replaces.
L["CRAFT_LEVEL_OFFER"] = "A cheaper route saves %s; %s steps change."
L["CRAFT_LEVEL_OFFER_ONE"] = "A cheaper route saves %s; 1 step changes."
L["CRAFT_LEVEL_OFFER_QUICKER"] = "A quicker route saves %s of crafting for %s more."
L["CRAFT_LEVEL_OFFER_QUICKER_CHEAPER"] = "A quicker route saves %s of crafting and %s."
L["CRAFT_LEVEL_OFFER_QUICKER_SAME"] = "A quicker route saves %s of crafting at the same cost."
L["CRAFT_LEVEL_OFFER_STEP"] = "%s: %s instead of %s"
L["CRAFT_LEVEL_SWITCH"] = "Switch"
L["CRAFT_LEVEL_SWITCH_HINT"] = "Takes that route; your queue and lists stay as they are."
L["CRAFT_LEVEL_HOVER_TIME"] = "Crafting time"
L["CRAFT_LEVEL_HELD_COVERS"] = "You hold enough for %s crafts"
L["CRAFT_LEVEL_HELD_COVERS_ONE"] = "You hold enough for 1 craft"
-- The current step's crafts made since the line's last point (on its hover); a tool the
-- route makes at an earlier step, with that step's place in the list; Shop missing's hover
-- where it only lowers the lines it wrote, and the lines it removed (_MORE follows a
-- sentence that already says what it added or lowered).
L["CRAFT_LEVEL_MADE_SINCE"] = "%s made since the last point"
L["CRAFT_LEVEL_MADE_SINCE_ONE"] = "1 made since the last point"
L["CRAFT_LEVEL_TOOL_MADE_AT"] = "%s: made at step %d"
L["CRAFT_LEVEL_SHOP_HINT_LOWER"] = "Lowers the lines it added to your list '%s' to what is still needed."
L["CRAFT_LEVEL_SHOP_REMOVED_ONE"] = "Removed 1 material from your list '%s'."
L["CRAFT_LEVEL_SHOP_REMOVED"] = "Removed %d materials from your list '%s'."
L["CRAFT_LEVEL_SHOP_REMOVED_MORE"] = "%s removed."
L["CRAFT_LEVEL_COST_UP"] = "Your route now costs %s more."
L["CRAFT_LEVEL_COST_DOWN"] = "Your route now costs %s less."
L["CRAFT_LEVEL_COST_WAS"] = "When you last looked"
L["CRAFT_LEVEL_DECLINE_HINT"] = "Keep your route. This offer stays away this session unless prices or the route change."
L["CRAFT_LEVEL_AUCTION_MORE"] = "What you make brings %s more at auction"
L["CRAFT_LEVEL_REPLACED_NO_PRICE"] = "Your route changed: %s has no price now."
L["CRAFT_LEVEL_REPLACED_GREY"] = "Your route changed: %s no longer gives points."
L["CRAFT_LEVEL_REPLACED_TRAINER"] = "Your route changed: a trainer teaches %s only from %d."
-- The route had been planned on guesses, and a trainer the player just visited showed the real fees.
L["CRAFT_LEVEL_REPLACED_SHOWN"] = "Your route changed: the trainer's fees are known now."
L["CRAFT_LEVEL_REPLACED_OTHER"] = "Your route changed: a step could no longer be followed."
-- On the replaced route's hover, while the profession's list exists.
L["CRAFT_LEVEL_REPLACED_LIST"] = "Your shopping list still holds the old route's materials."

-- The selected step's card: a figure line's name, then its source (a lower-case
-- fragment after the figure; LEARN_UNSEEN follows LEARN_TRAINER after " · " for a recipe
-- no trainer has shown yet). A slow step is one whose last point takes four
-- crafts or more on average.
L["CRAFT_LEVEL_GAP_HEAD"] = "Points %d – %d"
L["CRAFT_LEVEL_LONG_SHOT"] = "Slow step: near %d, each point takes about %d crafts."
L["CRAFT_LEVEL_LEARN_TRAINER"] = "Learn at a trainer from skill %d"
L["CRAFT_LEVEL_SEEN_AT_TRAINER"] = "seen at a trainer · %s"
L["CRAFT_LEVEL_LEARN_UNSEEN"] = "no trainer has shown it yet"
L["CRAFT_LEVEL_BUY_RECIPE"] = "Buy %s"
L["CRAFT_LEVEL_BOUND_RECIPE"] = "binds when picked up: no auction price"
L["CRAFT_LEVEL_PLACE_STATION"] = "Place %s"
L["CRAFT_LEVEL_MARK_TOOL"] = "Needs tool"
L["CRAFT_LEVEL_NEEDS_TOOL"] = "Needs: %s"
L["CRAFT_LEVEL_TOOL_UNPRICED_ONE"] = "1 step needs a tool: no price for %s."
L["CRAFT_LEVEL_TOOL_UNPRICED"] = "%s steps need a tool: no price for %s."
L["CRAFT_LEVEL_REFUSE_QUEUE_TOOL"] = "Get %s first."
L["CRAFT_LEVEL_QUEUE_TOOL_FIRST"] = "get %s first."
L["CRAFT_LEVEL_HELD_UNPRICED"] = "no price · you hold enough"
L["CRAFT_LEVEL_MAKES"] = "Makes about %d"
L["CRAFT_LEVEL_MAKES_ONE"] = "Makes 1"
L["CRAFT_LEVEL_SOLD_BACK"] = "a vendor pays this for %d"
L["CRAFT_LEVEL_SOLD_BACK_ONE"] = "a vendor pays this for 1"
-- After the figure on the Makes line, where later steps use part of what the step makes:
-- the figure is what selling the first %d to a vendor brings in all, and the second %d is
-- how many later steps use. The two add up to the Makes count.
L["CRAFT_LEVEL_SOLD_BACK_USED"] = "selling %d to a vendor, %d for later steps"
L["CRAFT_LEVEL_NEXT_BEST"] = "Next best: %s"
L["CRAFT_LEVEL_NEXT_BEST_MORE"] = "more for these points"
L["CRAFT_LEVEL_NEXT_BEST_SAME"] = "costs the same for these points"
L["CRAFT_LEVEL_NEXT_BEST_LESS"] = "less for these points, but slower"
-- The selected step's runner-up once the model has walked it in the step's place over the
-- whole route: the difference's lead after its figure, then, joined with " · ", one reason.
L["CRAFT_LEVEL_EXACT_MORE"] = "more in all"
L["CRAFT_LEVEL_EXACT_LESS"] = "less in all"
L["CRAFT_LEVEL_EXACT_SAME"] = "costs the same in all"
L["CRAFT_LEVEL_WHY_MATERIALS"] = "its materials cost more"
L["CRAFT_LEVEL_WHY_BACK"] = "a vendor pays less for what it makes"
L["CRAFT_LEVEL_WHY_FEE"] = "it has a fee or recipe to buy"
L["CRAFT_LEVEL_WHY_CRAFTS"] = "%s crafts against %s"
L["CRAFT_LEVEL_WHY_SLOWER"] = "slower"
-- A holding the route draws none of, on the card's hover: how many, the item, the recipe that
-- would use it, and what the route would cost with it (or save, and how much longer it casts).
L["CRAFT_LEVEL_UNUSED_MORE"] = "Using your %s %s on %s would cost %s more."
L["CRAFT_LEVEL_UNUSED_LESS"] = "Using your %s %s on %s would cost %s less."
L["CRAFT_LEVEL_UNUSED_SLOWER"] = "Using your %s %s on %s would save %s but take %s longer."
-- A leftover put first, offered in the notice row: the recipe, how many, the item and the
-- saving; its hover names the points.
L["CRAFT_LEVEL_LEFTOVER"] = "Crafting %s first with your %s %s saves %s."
L["CRAFT_LEVEL_LEFTOVER_STEP"] = "%s: %s first, then your route"

-- A step's row hover: the Crafts figure (a fragment), where the player's gold ends on it what the
-- route takes up to that step's end beside the gold carried (GOLD_ENDS, two money figures), and one
-- sentence per thing the step needs; FEE labels a trainer's fee.
L["CRAFT_LEVEL_HOVER_CRAFTS"] = "about %s; up to %s if unlucky"
L["CRAFT_LEVEL_GOLD_ENDS"] = "You need %s by the end of this step and carry %s."
L["CRAFT_LEVEL_HOW_TRAINER"] = "Learn it from a %s trainer from skill %d."
L["CRAFT_LEVEL_FEE"] = "Fee"
L["CRAFT_LEVEL_HOW_UNSEEN"] = "No trainer has shown you this yet: skill %d is a guess and"
    .. " its fee is not counted."
L["CRAFT_LEVEL_HOW_RECIPE"] = "Learn it from %s."
L["CRAFT_LEVEL_HOW_BOUND"] = "%s binds when picked up: no auction price."
L["CRAFT_LEVEL_HOW_REPUTATION"] = "%s needs a reputation with its seller."
L["CRAFT_LEVEL_HOW_LEVEL"] = "%s needs character level %d."
L["CRAFT_LEVEL_HOW_STATION"] = "Crafted at a station: place %s first."
L["CRAFT_LEVEL_HOW_RANK"] = "Train the next rank to pass %d."

-- The route's materials, under the steps while no step is selected: MATERIALS_TITLE heads
-- them, and BASIS_CHANGED follows it after " · " (%s a count) while some items are priced by
-- the other figure than the rest. The columns: HAVE_NEED ("0 / 210": how many the bags hold
-- of how many the route takes, the one cell), SPARE (the extra bought for unlucky
-- skill-ups, its cell "+31"), PRICED_BY (which figure prices the item: market value, min
-- buyout or a vendor's price). SPARE_HOVER is a row's hover line for that extra (%s the
-- count), sized so the material lasts 9 times out of 10; HOVER_VENDOR labels a merchant's
-- price for one beside it. ALL_MATERIALS is the press on a selected step's head that goes
-- back to this list.
L["CRAFT_LEVEL_MATERIALS_TITLE"] = "Materials"
L["CRAFT_LEVEL_BASIS_CHANGED"] = "%s changed"
L["CRAFT_LEVEL_ALL_MATERIALS"] = "All materials"
L["CRAFT_LEVEL_COL_HAVE_NEED"] = "Have / Need"
L["CRAFT_LEVEL_COL_SPARE"] = "Spare"
L["CRAFT_LEVEL_COL_PRICED_BY"] = "Priced by"
L["CRAFT_LEVEL_HAVE_NEED"] = "%s / %s"
L["CRAFT_LEVEL_SPARE_CELL"] = "+%s"
L["CRAFT_LEVEL_SPARE_HOVER"] = "%s spare for bad luck, enough 9 times out of 10."
L["CRAFT_LEVEL_HOVER_VENDOR"] = "Vendor"
-- The switch's two chips (MARKET_COL_MARKET, MARKET_COL_BUYOUT) price every material, or the
-- selected one: their hovers say which (HINT_ITEM's %s is the item). A greyed chip's reason
-- is a lower-case clause: the item has one price whichever figure is chosen, a merchant
-- sells it cheaper than either, or nothing prices it.
L["CRAFT_LEVEL_BASIS_HINT_ALL"] = "Prices every material by this figure."
L["CRAFT_LEVEL_BASIS_HINT_ITEM"] = "For %s only; click its row again for every material."
L["CRAFT_LEVEL_BASIS_SAME"] = "it has the same price either way."
L["CRAFT_LEVEL_BASIS_MERCHANT"] = "a merchant sells it for less."
L["CRAFT_LEVEL_BASIS_UNPRICED"] = "nothing prices it yet."
-- A chip press refused once this many materials (%d) are already priced by the other figure
-- than the rest (Market value or Min buyout, whichever the rest are not priced by: "changed",
-- as the materials head counts them), then the way out: set one of them back to the rest's
-- figure. Said where the bar's presses say theirs.
L["CRAFT_LEVEL_BASIS_CAP"] = "Only %d materials can be changed. Change one back first."

-- The bar: Shop missing (CRAFT_NEEDS_SHOP) writes the profession's own shopping list,
-- named by SHOP_LIST ("Tailoring route"), its hover saying it adds spares for bad luck
-- (the Spare column's extra, a quantity, never a price markup). A greyed press's reason is a
-- lower-case clause: Shop missing's here, the Craft press's further down.
L["CRAFT_LEVEL_SHOP_HINT"] = "Adds what the route still needs to your list '%s', plus spares for"
    .. " bad luck."
L["CRAFT_LEVEL_SHOP_LIST"] = "%s route"
L["CRAFT_LEVEL_SHOP_NONE"] = "you hold everything the route needs."
L["CRAFT_LEVEL_SHOP_NO_ROUTE"] = "there is no route to shop for yet."
-- Both presses wait for prices: which items the route buys is chosen at prices.
-- A merchant's goods go on the list only where he never runs out of them. MERCHANT_MORE follows
-- what a press said: so many other materials (kinds, not units) that merchants sell were not
-- put on the list, so the player buys them there.
L["CRAFT_LEVEL_NEEDS_PRICES"] = "the route needs prices first."
L["CRAFT_LEVEL_SHOP_MERCHANT"] = "the %s materials still short are sold by a merchant."
L["CRAFT_LEVEL_SHOP_MERCHANT_ONE"] = "the 1 material still short is sold by a merchant."
L["CRAFT_LEVEL_SHOP_MERCHANT_MORE"] = "Buy %s other materials from merchants."
L["CRAFT_LEVEL_SHOP_MERCHANT_MORE_ONE"] = "Buy 1 more material from a merchant."
L["CRAFT_LEVEL_SHOP_ALREADY"] = "Your list '%s' already has it all."
-- How far Shop missing buys (the Route options menu's title and its three words), what was
-- bought and is still in the mail (a material row's count, the banner's clause, the
-- Shopping section's stock line), the bar's note and hover over part of the route, the
-- selected current step's own Shop step, and what a press that lowered its own lines says.
L["CRAFT_LEVEL_OPT_SHOP"] = "Shop missing buys"
L["CRAFT_LEVEL_OPT_SHOP_ROUTE"] = "Whole route"
L["CRAFT_LEVEL_OPT_SHOP_RANK"] = "To the next rank"
L["CRAFT_LEVEL_OPT_SHOP_STEP"] = "This step"
L["CRAFT_LEVEL_IN_MAIL"] = "%s in the mail"
L["CRAFT_LEVEL_COLLECT_MAIL"] = "Collect your mail."
L["CRAFT_LEVEL_SHOP_HINT_STEP"] = "Adds what this step still needs to your list '%s', plus spares for bad luck."
L["CRAFT_LEVEL_SHOP_STEP"] = "Shop step"
L["CRAFT_LEVEL_SHOP_HINT_RANK"] = "Adds to your list '%s' what the route still needs up to the next rank, plus spares for bad luck."
L["CRAFT_LEVEL_SHOP_NOTE_STEP"] = "to buy for this step, with a margin"
L["CRAFT_LEVEL_SHOP_NOTE_STEP_MERCHANT_ONE"] = "to buy for this step, with a margin; 1 of them from a merchant"
L["CRAFT_LEVEL_SHOP_NOTE_STEP_MERCHANT"] = "to buy for this step, with a margin; %s of them from a merchant"
L["CRAFT_LEVEL_SHOP_NOTE_RANK"] = "to buy up to the next rank, incl. spares"
L["CRAFT_LEVEL_SHOP_NOTE_RANK_MERCHANT_ONE"] = "to buy up to the next rank, incl. spares; 1 material from a merchant"
L["CRAFT_LEVEL_SHOP_NOTE_RANK_MERCHANT"] = "to buy up to the next rank, incl. spares; %s materials from a merchant"
L["CRAFT_LEVEL_SHOP_LOWERED_ONE"] = "Lowered 1 material on your list '%s'."
L["CRAFT_LEVEL_SHOP_LOWERED"] = "Lowered %d materials on your list '%s'."
L["CRAFT_LEVEL_SHOP_ADDED_LOWERED"] = "Added %d and lowered %d materials on your list '%s'."
L["SHOP_IN_MAIL"] = "%d in the mail"
-- Why the Craft press is greyed.
L["CRAFT_LEVEL_QUEUE_LEARN_FIRST"] = "learn %s first."
L["CRAFT_LEVEL_QUEUE_RANK_FIRST"] = "train the next rank to pass %d."
L["CRAFT_LEVEL_QUEUE_GAP"] = "nothing to craft for these points."
L["CRAFT_LEVEL_QUEUE_NO_ROUTE"] = "there is no route yet."
-- A detail line's name for a recipe item the bags already hold (the route charges
-- nothing for it). The card's hover where the expected cost is the simulated mean
-- rather than the steps' sum: a pair label before the sum, then why the two differ.
L["CRAFT_LEVEL_USE_RECIPE"] = "Use %s from your bags"
L["CRAFT_LEVEL_STEPS_SUM"] = "The steps add up to"
L["CRAFT_LEVEL_HELD_BINDS"] = "Expected cost is higher because unlucky skill-ups can use up your"
    .. " materials and make you buy more."
-- What the two presses say when the route refuses one: whole sentences on the bar's
-- note, where the greyed press's reasons above are lower-case clauses.
L["CRAFT_LEVEL_REFUSE_NO_ROUTE"] = "There is no route to shop for yet."
L["CRAFT_LEVEL_REFUSE_SHOP_NONE"] = "You hold everything the route needs."
L["CRAFT_LEVEL_REFUSE_NEEDS_PRICES"] = "The route needs prices first."
L["CRAFT_LEVEL_REFUSE_SHOP_MERCHANT"] = "Nothing to add: the %d materials still short are sold by"
    .. " a merchant."
L["CRAFT_LEVEL_REFUSE_SHOP_MERCHANT_ONE"] = "Nothing to add: the 1 material still short is sold by"
    .. " a merchant."
L["CRAFT_LEVEL_REFUSE_NO_LISTS"] = "Your shopping lists cannot be changed right now. Type /reload,"
    .. " then try again."
L["CRAFT_LEVEL_REFUSE_QUEUE_NO_ROUTE"] = "There is no route yet."
L["CRAFT_LEVEL_REFUSE_QUEUE_GAP"] = "Nothing can be crafted for these points."
L["CRAFT_LEVEL_REFUSE_QUEUE_RANK"] = "Train the next rank to pass %d."
L["CRAFT_LEVEL_REFUSE_QUEUE_LEARN"] = "Learn %s first."
-- A first solve shows in the list's working state, its bar the work done against the cap:
-- a title, and a clause while combat pauses the solve.
L["CRAFT_LEVEL_SOLVING_TITLE"] = "Working out your route"
L["CRAFT_LEVEL_SOLVING_COMBAT"] = "Paused in combat."
-- A step that needs a material the route makes first: the detail line's name, and its
-- source ("about 12 crafts", then why the queue leaves it out). QUEUED_SIDE is one recipe's
-- crafts inside the Craft press's hover (CRAFT_LEVEL_CRAFT_MAKES).
L["CRAFT_LEVEL_MAKE_FIRST"] = "Make %s first"
L["CRAFT_LEVEL_MAKE_FIRST_LEARN"] = "%s · learn it first"
L["CRAFT_LEVEL_MAKE_LEFT"] = "%s · %d left over"
L["CRAFT_LEVEL_MAKE_WITH"] = "%s · with %s"
L["CRAFT_LEVEL_MAKE_FROM"] = "from %s %s"
L["CRAFT_LEVEL_QUEUED_SIDE"] = "%s crafts of %s"
L["CRAFT_LEVEL_QUEUED_SIDE_ONE"] = "1 craft of %s"
-- The route's options (LevelingView.lua's Route options press and its menu): the press on
-- a step's row that leaves its recipe out, the menu's titles and the lines that put a
-- recipe back or let the route make an item again, the leave-out column's head that puts
-- every one back (its hover names them), a side craft's Buy it and a bought
-- material's Make it with their hovers, a gap only left-out recipes would fill, and the two
-- caps LevelingObserve.lua refuses past.
L["CRAFT_LEVEL_ROUTE_OPTIONS"] = "Route options"
L["CRAFT_LEVEL_LEAVE_OUT"] = "Leave out"
L["CRAFT_LEVEL_LEFT_OUT_COUNT"] = "Left out: %d"
L["CRAFT_LEVEL_PUT_BACK"] = "Put back %s"
L["CRAFT_LEVEL_PUT_BACK_ALL"] = "Put back all"
L["CRAFT_LEVEL_PUT_BACK_COUNT"] = "Put back %d recipes"
L["CRAFT_LEVEL_BOUGHT_COUNT"] = "Bought ready-made: %d"
L["CRAFT_LEVEL_MAKE_AGAIN"] = "Make %s"
L["CRAFT_LEVEL_BUY_IT"] = "Buy it"
L["CRAFT_LEVEL_MAKE_IT"] = "Make it"
L["CRAFT_LEVEL_BUY_IT_HINT"] = "The route buys it ready-made instead."
L["CRAFT_LEVEL_MAKE_IT_HINT"] = "The route may make it again."
L["CRAFT_LEVEL_GAP_LEFT_OUT"] = "Points %d to %d need a recipe you left out."
L["CRAFT_LEVEL_GAP_ROW_LEFT_OUT"] = "Needs a recipe you left out"
L["CRAFT_LEVEL_STRUCK_CAP"] = "At most %d recipes can be left out."
L["CRAFT_LEVEL_BUY_READY_CAP"] = "At most %d items can be bought ready-made."
-- The route's pace and the green rule (LevelingView.lua's V.ROUTE_OPTIONS): the menu's
-- title and its three words, the chosen pace's hover against Balanced (its money, then its
-- crafting time, each signed, or the same), and the green rule's check with its hover's count.
L["CRAFT_LEVEL_OPT_PACE"] = "Pace"
L["CRAFT_LEVEL_PACE_CHEAPEST"] = "Cheapest"
L["CRAFT_LEVEL_PACE_BALANCED"] = "Balanced"
L["CRAFT_LEVEL_PACE_FEWEST"] = "Fewest crafts"
L["CRAFT_LEVEL_PACE_VS"] = "Against Balanced: %s, %s"
L["CRAFT_LEVEL_PACE_SAME"] = "The same route as Balanced"
L["CRAFT_LEVEL_PACE_SAME_COST"] = "same cost"
L["CRAFT_LEVEL_PACE_SAME_TIME"] = "same crafting time"
L["CRAFT_LEVEL_OPT_NO_GREEN"] = "No green recipes"
L["CRAFT_LEVEL_GREEN_POINTS"] = "Green points on the route: %s"
-- Recipes behind a standing, a side or Merchant's Favor, and the ranks' fees (Leveling.lua,
-- LevelingView.lua, CraftLearn.lua): the route option that lets the route learn a recipe a
-- merchant sells for Merchant's Favor; what a reputation asks (the client's standing word,
-- then its faction name) on a gap row, a gap's sentence and a recipe item's hover, with the
-- bare forms where the client named neither; a count of Merchant's Favor and the card's
-- hover line for the route's Favor recipes; the next rank's character level; and the To
-- learn hover's Favor and side clauses.
L["CRAFT_LEVEL_OPT_FAVOR"] = "Use Merchant's Favor recipes"
L["CRAFT_LEVEL_NEEDS_STANDING"] = "Needs %s with %s"
L["CRAFT_LEVEL_NEEDS_REPUTATION"] = "Needs more reputation"
L["CRAFT_LEVEL_GAP_STANDING"] = "Points %d to %d need %s with %s."
L["CRAFT_LEVEL_GAP_REPUTATION"] = "Points %d to %d need more reputation."
L["CRAFT_LEVEL_HOW_STANDING"] = "%s needs %s with %s."
L["CRAFT_LEVEL_FAVOR_COST"] = "%s Merchant's Favor"
L["CRAFT_LEVEL_FAVOR_RECIPES"] = "Recipes for Merchant's Favor"
L["CRAFT_LEVEL_RANK_LEVEL"] = "The next rank needs character level %d."
L["CRAFT_LEARN_FAVOR"] = "Sold for %s Merchant's Favor"
L["CRAFT_LEARN_FAVOR_REFUSED"] = "Sold for %s Merchant's Favor; not to you yet"
-- Crafting, To learn, the learn cost of a recipe a merchant sells for Merchant's Favor alone: the
-- count and the currency in one short word, for a narrow cell ("240 Favor").
L["CRAFT_LEARN_FAVOR_CELL"] = "%s Favor"
-- The same cost with what it comes to in gold on its right, in the detail under the list and on
-- the recipe's tooltip: %s is the count with the currency's whole name ("240 Merchant's Favor,
-- about", then "9g 20s").
L["CRAFT_LEARN_FAVOR_ABOUT"] = "%s, about"
L["CRAFT_LEARN_SIDE_ALLIANCE"] = "Only the Alliance can learn it."
L["CRAFT_LEARN_SIDE_HORDE"] = "Only the Horde can learn it."

-- ── Bag space (UI/BagSpaceFrame.lua; Retail and WoW Forever) ─────────────────
-- The small window a full-bags error brings up while looting, and /bbb space. It lists
-- what the player carries that costs least to give up; one press deletes the one stack
-- they picked. Whenever a Delete can be pressed the line under the list says deleting is
-- permanent; no sentence promises that anything can be brought back. Short words: the
-- rows show the item, its count, its figure and its source. "Bag space" is the window's
-- name, as written.
-- The window's title, the press captions, the second press and the kept list's press.
-- BAG_SPACE_KEEP also stands in the merchant dock's bar over a picked row of its list to
-- sell, where it keeps the item.
L["BAG_SPACE_TITLE"] = "Bag space"
L["BAG_SPACE_DELETE"] = "Delete"
L["BAG_SPACE_COMBINE"] = "Combine"
L["BAG_SPACE_KEEP"] = "Keep"
L["BAG_SPACE_OFFER_AGAIN"] = "Offer again"
L["BAG_SPACE_KEPT_VIEW"] = "Kept (%d)"
L["BAG_SPACE_COL_LOSS"] = "You give up"
-- Spliced fragments: a figure's source in brackets after a vendor figure, the stand-in
-- for an item the game has not named yet, and what follows a row's source words after
-- " · ": that giving the stack up loses at least what the waiting loot is worth, that
-- it sits in the reagent bag, or why it stands last: food, a potion, a bandage or the like
-- the character still uses, arrows or shot, or a reagent its class's spells take (not a
-- crafting reagent: players mix it up with the reagent bag, so keep "class" in it).
L["BAG_SPACE_VENDOR_PRICE"] = "vendor price"
L["BAG_SPACE_AN_ITEM"] = "an item"
L["BAG_SPACE_OVER_LOOT"] = "not worth dropping"
L["BAG_SPACE_REAGENT_ROW"] = "reagent bag"
L["BAG_SPACE_SUPPLY_CONSUMABLE"] = "consumable"
L["BAG_SPACE_SUPPLY_AMMUNITION"] = "ammunition"
L["BAG_SPACE_SUPPLY_REAGENT"] = "class reagent"
-- A reagent-bag row's hover.
L["BAG_SPACE_REAGENT_HOVER"] = "Frees room for reagents only."
-- The line under the title: the free slots, or the loot still waiting. In WORTH_MORE and
-- LEAVE_IT the first %s is the item, the second its value, the third where that value comes
-- from (its age words); the _VENDOR forms name a vendor's exact pay themselves. LEAVE_IT's
-- "slot" is a bag slot: none is free, and nothing that could go for the item is worth less.
-- VERDICT_COMBINE is said of two part stacks of one item that fit in one. NO_AUCTION follows
-- where the addon holds no auction price for this realm at all, FIRST_SCAN in its place where the
-- player's own scan of the auction house would bring them.
L["BAG_SPACE_VERDICT_NONE"] = "Free: %d of %d"
L["BAG_SPACE_VERDICT_NONE_REAGENT"] = "Free: %d of %d · reagent bag %d of %d"
L["BAG_SPACE_VERDICT_QUEST"] = "Quest item waiting: %s"
L["BAG_SPACE_VERDICT_COMBINE"] = "Frees a slot, nothing lost"
L["BAG_SPACE_VERDICT_WORTH_MORE"] = "Still to loot: %s, about %s (%s)"
L["BAG_SPACE_VERDICT_WORTH_MORE_VENDOR"] = "Still to loot: %s, %s (vendor price)"
L["BAG_SPACE_VERDICT_LEAVE_IT"] = "Still to loot: %s, about %s (%s). Not worth a slot."
L["BAG_SPACE_VERDICT_LEAVE_IT_VENDOR"] = "Still to loot: %s, %s (vendor price). Not worth a slot."
L["BAG_SPACE_VERDICT_UNKNOWN"] = "Still to loot: %s, no price"
L["BAG_SPACE_WAITING_PLAIN"] = "Still to loot: %s"
L["BAG_SPACE_NO_AUCTION"] = "No auction prices here, so only junk is listed"
L["BAG_SPACE_FIRST_SCAN"] = "Only junk is listed until your first scan"
-- The line over the press: with the combine picked, the two stacks' counts and the item;
-- with a delete row picked, that deleting is permanent.
L["BAG_SPACE_COMBINE_ROW"] = "Combine %d + %d %s"
L["BAG_SPACE_PERMANENT"] = "Deleting is permanent."
-- The kept view's empty list.
L["BAG_SPACE_KEPT_EMPTY"] = "Nothing kept"
-- After a press: what happened.
L["BAG_SPACE_DONE_LOOT"] = "A slot is free."
L["BAG_SPACE_DONE"] = "Deleted %d %s."
L["BAG_SPACE_COMBINED"] = "Combined."
L["BAG_SPACE_FAILED"] = "Not deleted: it is still in your bags."
L["BAG_SPACE_COMBINE_FAILED"] = "Not combined."
L["BAG_SPACE_UNKNOWN"] = "The game has not confirmed the delete. Check your bags."
L["BAG_SPACE_COMBINE_UNKNOWN"] = "The game has not confirmed the combine. Check your bags."
-- The sentence that stands in place of the press while something stops it; NO_CANDIDATES in an
-- empty list only where the bags hold nothing at all (LEFT_OUT and its counts say it otherwise).
L["BAG_SPACE_MERCHANT"] = "Merchant open: sell it instead."
L["BAG_SPACE_MERCHANT_NO_BUYER"] = "No merchant buys this. Close the merchant to delete it."
L["BAG_SPACE_MERCHANT_COMBINE"] = "Close the merchant to combine."
L["BAG_SPACE_NO_CANDIDATES"] = "Nothing to rank"
L["BAG_SPACE_LOADING"] = "Reading bags"
L["BAG_SPACE_LATCHED"] = "The game refused. Drag the stack out of your bags to delete it."
L["BAG_SPACE_LATCHED_COMBINE"] = "The game refused. Combine them in your bags."
L["BAG_SPACE_OFF"] = "Deleting is switched off."
L["BAG_SPACE_COMBINE_OFF"] = "Combining is switched off."
L["BAG_SPACE_PAUSED"] = "Deleting is paused for now."
L["BAG_SPACE_COMBAT"] = "In combat. Press again after."
L["BAG_SPACE_IN_FLIGHT"] = "Waiting for the game."
-- Why a press did nothing, and why a picked row was let go.
L["BAG_SPACE_FAIL_CURSOR_BUSY"] = "Your cursor is holding something."
L["BAG_SPACE_FAIL_CURSOR"] = "Nothing changed: the cursor did not hold that stack."
L["BAG_SPACE_FAIL_MOVED"] = "That stack changed. Pick it again."
L["BAG_SPACE_FAIL_LATE"] = "The game did not take the press. Press again."
L["BAG_SPACE_CLEARED"] = "That stack changed, so nothing is picked."
L["BAG_SPACE_CLEARED_PRICE"] = "Its price changed. Pick it again."
-- These two also say, in the merchant dock's bar, why its Keep or Offer again did nothing;
-- the first is also the greyed Keep's hover there.
L["BAG_SPACE_KEPT_FULL"] = "Kept list is full (%d)."
L["BAG_SPACE_KEEP_FAILED"] = "Could not save that."
-- The foot: how many stacks the list does not offer, a number and its words as a sentence has them;
-- its hover lists the reasons, one count each. Each count opens on its number, one or many. The
-- merchant panel's empty To sell list reads the same words with nothing else beside them, its hover
-- naming the items under each reason; there a count is mostly one.
L["BAG_SPACE_LEFT_OUT"] = "%d left out"
L["BAG_SPACE_OUT_QUEST_ONE"] = "%d quest item"
L["BAG_SPACE_OUT_QUEST"] = "%d quest items"
L["BAG_SPACE_OUT_TOOL_ONE"] = "%d tool"
L["BAG_SPACE_OUT_TOOL"] = "%d tools"
L["BAG_SPACE_OUT_BOUND_ONE"] = "%d bound"
L["BAG_SPACE_OUT_BOUND"] = "%d bound"
L["BAG_SPACE_OUT_KEPT"] = "%d kept"
L["BAG_SPACE_OUT_UNPRICED"] = "%d with no price to judge by"
L["BAG_SPACE_OUT_NO_VALUE"] = "%d with no sale value"
L["BAG_SPACE_OUT_OPENS"] = "%d to open"
L["BAG_SPACE_OUT_QUALITY"] = "%d rare or better"
L["BAG_SPACE_OUT_REFUNDABLE_ONE"] = "%d refundable"
L["BAG_SPACE_OUT_REFUNDABLE"] = "%d refundable"
L["BAG_SPACE_OUT_SET"] = "%d in an equipment set"
L["BAG_SPACE_OUT_LOCKED"] = "%d in use"
L["BAG_SPACE_OUT_LOADING"] = "%d still loading"
L["BAG_SPACE_OUT_UNREADABLE"] = "%d the game cannot read"
-- More of these reasons, on the merchant panel's own hover alone: what its To sell list left in
-- the bags. The auction house or its materials bring more for it; better than what the character
-- wears; soulbound and no outgrown gear, in place of "bound" while the same list sells outgrown
-- soulbound gear; under full durability; carrying an enchant or a gem; bought back at this visit;
-- poor-quality items in a bag whose menu the player told to sit out the game's junk sale.
L["VENDOR_OUT_WORTH"] = "%d worth more at auction"
L["VENDOR_OUT_DISENCHANT"] = "%d worth more disenchanted"
L["VENDOR_OUT_UPGRADE_ONE"] = "%d upgrade for you"
L["VENDOR_OUT_UPGRADE"] = "%d upgrades for you"
L["VENDOR_OUT_BOUND_ONE"] = "%d bound you may still want"
L["VENDOR_OUT_BOUND"] = "%d bound you may still want"
L["VENDOR_OUT_DAMAGED"] = "%d damaged"
L["VENDOR_OUT_ENCHANTED"] = "%d enchanted"
L["VENDOR_OUT_BOUGHT_BACK"] = "%d you bought back"
L["VENDOR_OUT_JUNK_BAG"] = "%d in a bag whose junk you keep"
-- The help row of /bbb space, after "  space — "; lower case like the other meanings.
L["CMD_HELP_MEANING_SPACE"] = "what costs least to give up when your bags are full"
-- Settings, In game tab, Bags group: the switch for the window a full-bags error brings up.
L["PREF_BAGS_SPACE_LABEL"] = "Bag space"
L["PREF_BAGS_SPACE"] = "Bags full: show what to give up"
L["PREF_BAGS_SPACE_HINT"] = "Lists what costs least to give up. Nothing is deleted unless you press Delete."
-- Settings, Help tab: the label of the row whose press opens the address of the website's
-- form for reporting a problem, ready to copy.
L["UI_SETTINGS_REPORT"] = "Report a problem"
-- Shopping: a synced task's greyed Buy next, and the buy lane's refusal, once "Reduce remaining
-- to what I have" leaves none still wanted. One short clause.
L["SHOP_BUY_STOCK_COVERS"] = "You already have enough."
-- An Auctioning bag row's source line where its figure is the min buyout itself, nothing taken
-- off: AUC_SOURCE_BUYOUT's form for an undercut of 0.
L["AUC_SOURCE_BUYOUT_MATCH"] = "min buyout · %s"
-- The hover of the Posting rules' Undercut box (AUC_RULES_UNDERCUT) on Retail and WoW Forever:
-- an undercut of 0 posts at the price of the lowest listing.
L["AUC_RULES_UNDERCUT_TIP"] = "0 matches the lowest listing's price."
-- The merchant dock's Sell all (Retail and WoW Forever): with no row picked in the list to
-- sell, one press sells up to twelve of its stacks, each re-checked. The press's caption,
-- with nothing to count and with the stacks it sells.
L["VENDOR_DOCK_SELL_ALL"] = "Sell all"
L["VENDOR_DOCK_SELL_ALL_N"] = "Sell all (%d)"
-- The press beside Sell all while soulbound gear the character has outgrown is listed, which
-- Sell all never takes: its caption with nothing to count and with the pieces it sells, as short
-- as Sell all's; then the last line of its hover, under the pieces' names: what a merchant pays
-- for them all (%s, money).
L["VENDOR_DOCK_SELL_GEAR"] = "Sell gear"
L["VENDOR_DOCK_SELL_GEAR_N"] = "Sell gear (%d)"
L["VENDOR_DOCK_GEAR_TOTAL"] = "%s in total"
-- The bar's line before the vendor's total for those stacks: how many it sells, and of how
-- many listed where it takes fewer.
L["VENDOR_BATCH_STACK_ONE"] = "1 stack"
L["VENDOR_BATCH_STACKS"] = "%d stacks"
L["VENDOR_BATCH_STACKS_OF"] = "%d of %d stacks"
-- The press's hover, its last line, where it takes fewer stacks than are listed: one press
-- sells only as many as the merchant's Buyback tab holds, so the rest wait for the next press.
L["VENDOR_BATCH_TIP_ROOM"] = "One press sells only what fits on the Buyback tab."
-- The bar's sentence after a press that stopped partway, lower case after the bar's state
-- title: how many sold of how many the press named, then why it stopped. The first names
-- the item whose stack changed; the second is followed by one of the sale's own clauses
-- (the merchant's tab, another window, the cursor, a fight, the game's refusal).
L["VENDOR_BATCH_STOPPED_ITEM"] = "sold %d of %d; %s changed."
L["VENDOR_BATCH_STOPPED"] = "sold %d of %d; %s"
-- The same press, where the game sold fewer stacks than it was handed: how many sold of how
-- many, and that the rest are still in the bags.
L["VENDOR_BATCH_PARTIAL"] = "%d of %d sold; the rest are still in your bags."
-- ── The crate and writ block on item tooltips (WoW Forever) ───────────────────
-- On a Waylaid Crate's tooltip where the game's own list of what fills it cannot carry our prices:
-- over our rows, one for each thing that fills it, each the game's own words ("20 Tin Ore") with
-- what it costs.
L["WAYLAID_FILL_LEAD"] = "BootyBayBroker · fill with"
-- A bundle row's words, the cheapest of the bundles priced.
L["WAYLAID_CHEAPEST"] = "%s · cheapest"
-- A row's words whose figure is the market value rather than a min buyout.
L["WAYLAID_BASIS_MARKET"] = "%s · market value"
-- A row's words whose figure is what a merchant charged this character.
L["WAYLAID_BASIS_VENDOR"] = "%s · vendor"
-- The currency a filled crate pays, where the game cannot name it.
L["WAYLAID_FAVOR"] = "Merchant's Favor"
-- Under a crate's price block: the Favor the crate pays and the currency's name, with what one
-- Favor costs on its right ("5 Merchant's Favor, each", then "3s 82c"). Short, as a price label
-- reads: what follows is the price of one, not of all five.
L["WAYLAID_FAVOR_EACH"] = "%d %s, each"
-- The same row (%s) where the crate itself has no price, so the cost is what fills it alone.
L["WAYLAID_FILL_ONLY"] = "%s · fill only"
-- Stands where the price would, where nobody has the item listed at the auction house, no
-- merchant sells it and the character cannot make it. Two or three words.
L["WAYLAID_NONE_LISTED"] = "None listed"
-- At the end of the crate's age row: the coins it pays when handed in, beside the Favor
-- ("2s 50c back"). They are not taken off the cost above.
L["WAYLAID_COINS_BACK"] = "%s back"
-- The same on a writ's tooltip: the most its reward can hold ("up to 1g back"). "Up to" must
-- stay: it is a maximum and no promise.
L["WAYLAID_COINS_UP_TO"] = "up to %s back"
-- On a Craftsman's Writ's tooltip: the lead row, the ordered item's price on its right.
L["WAYLAID_WRIT_LEAD"] = "BootyBayBroker · ordered item"
-- The item and the writ's own price over the reputation the writ pays (%d), the cost of one
-- point on its right.
L["WAYLAID_PER_REP"] = "per reputation (%d)"
-- The same where the writ itself has no price: the item alone.
L["WAYLAID_PER_REP_ITEM"] = "per reputation (%d), item only"
-- The one line on a writ this character has already handed in: each counts once a character.
L["WAYLAID_WRIT_DONE"] = "Already done"
-- On a sealed crate's tooltip and in the Favor tab: where it is handed in, the place and its
-- zone in the client's own words ("Hand in at Three Corners, Redridge Mountains").
L["WAYLAID_HAND_IN"] = "Hand in at %s"
-- The same where the camp stands beside the place named, not in it.
L["WAYLAID_HAND_IN_NEAR"] = "Hand in near %s"
-- ── Crafting's Favor tab (WoW Forever) ─────────────────────────────────────
-- The two chips over the tab's list: the Waylaid Crates, and the Craftsman's Writs this character
-- has not handed in. The nouns the client's own item names use.
L["CRAFT_FAVOR_CRATES"] = "Crates"
L["CRAFT_FAVOR_WRITS"] = "Writs"
-- One of them: the head over the list's names, the crate's or writ's own line in the detail under
-- it, and what a row is short of ("Short 1 × Crate").
L["CRAFT_FAVOR_CRATE"] = "Crate"
L["CRAFT_FAVOR_WRIT"] = "Writ"
-- The first words of the lines under the crate's or writ's own, each before one item's name as the
-- client gives it, unchanged: "with Copper Ore", then "or Tin Ore" for each other thing that
-- fills it. Lower case; a language that must bend the name after "with" says "and".
L["CRAFT_FAVOR_WITH"] = "with"
L["CRAFT_FAVOR_OR"] = "or"
-- Head of the writ list's column of ranks, and the three ranks as the client words them on a
-- writ ("Journeyman").
L["CRAFT_FAVOR_RANK"] = "Rank"
L["CRAFT_FAVOR_RANK_1"] = "Journeyman"
L["CRAFT_FAVOR_RANK_2"] = "Expert"
L["CRAFT_FAVOR_RANK_3"] = "Artisan"
-- Heads of the last column, a price: what each Merchant's Favor costs with that crate and the
-- cheapest way to fill it, and what each point of reputation costs with that writ. Not "please".
L["CRAFT_FAVOR_EACH"] = "Per Favor"
L["CRAFT_FAVOR_POINT"] = "Per reputation"
-- A row's status: the bags hold the crate and what fills it, or the writ and its item. A count may
-- follow after a dot ("Ready · 2").
L["CRAFT_FAVOR_READY"] = "Ready"
-- A crate's status where the game's own text no longer lists what the addon's table does, and why
-- Shop this is then refused; the third says the same press waits for the game to load that text.
L["CRAFT_FAVOR_CHANGED"] = "Changed"
L["CRAFT_FAVOR_CHANGED_WHY"] = "The game changed what fills this crate."
L["CRAFT_FAVOR_UNREAD"] = "The game has not shown what fills this crate yet."
-- Why Shop this is refused where nothing is left to buy for the picked row.
L["CRAFT_FAVOR_SHOP_HELD"] = "You hold everything it takes."
-- Beside Shop this after the press, %s the player's shopping list the crate and its goods are on.
L["CRAFT_FAVOR_ON_LIST"] = "On your list '%s'."
-- On the title row over the writs: how many of them this character has handed in.
L["CRAFT_FAVOR_DONE"] = "%d of %d done"
-- A writ's status where another of the player's own characters, %s, has handed it in: each character
-- can do a writ once.
L["CRAFT_FAVOR_DONE_BY"] = "Done by %s"
-- One rank's pay, under what a writ takes, each rank's joined by the client's separator: the rank,
-- its reputation and the most coins its reward holds ("Expert: 225 reputation, up to 2g 50s").
L["CRAFT_FAVOR_RANK_PAYS"] = "%s: %d reputation, up to %s"
-- What the crates in the number box pay, in the detail under the list: the Favor (%s, always a
-- multiple of five), and with the coins ("Pays 5 Merchant's Favor and 2s 50c"). The other two add
-- where they are handed in, the place and its zone in the client's own words, to either: at it, or
-- beside it ("Pays 5 Merchant's Favor and 2s 50c at Three Corners, Redridge Mountains").
L["CRAFT_FAVOR_PAYS"] = "Pays %s Merchant's Favor"
L["CRAFT_FAVOR_PAYS_COINS"] = "Pays %s Merchant's Favor and %s"
L["CRAFT_FAVOR_PAYS_AT"] = "%s at %s"
L["CRAFT_FAVOR_PAYS_NEAR"] = "%s near %s"
-- The writ list where this character has handed in every one: a title, then the reason and what
-- still pays.
L["CRAFT_FAVOR_NONE_TITLE"] = "No writs left"
L["CRAFT_FAVOR_NONE"] = "This character has done them all. Crates still pay Merchant's Favor."
-- Settings, In game tab, Item tooltips group: the switch for the crate and writ rows, a row of
-- its own.
L["PREF_TOOLTIP_CRATES_LABEL"] = "Crates"
L["PREF_TOOLTIP_CRATES"] = "Crates and writs"
L["PREF_TOOLTIP_CRATES_HINT"] = "On a Waylaid Crate: what each bundle that fills it costs, the cheapest marked, and the cost per Merchant's Favor. On a Craftsman's Writ: the ordered item and the cost per reputation point."
-- A Recipes row's learn cost when a trainer listed the recipe: the figure's source and,
-- with %s the client's short age of that visit ("2 h ago"), when this character saw it.
-- Lower case, as CRAFT_FIGURE_VENDOR and CRAFT_FIGURE_VENDOR_AGED beside it.
L["CRAFT_FIGURE_TRAINER"] = "trainer"
L["CRAFT_FIGURE_TRAINER_AGED"] = "trainer · seen %s"
-- How many crafts a recipe to learn takes to pay for itself, in a list cell: %s a whole
-- number of two or more, digits grouped; _NEVER where a craft earns nothing. Keep them short.
L["CRAFT_LEARN_PAYBACK_ONE"] = "1 craft"
L["CRAFT_LEARN_PAYBACK"] = "%s crafts"
L["CRAFT_LEARN_PAYBACK_NEVER"] = "Never"
-- WoW Forever, a recipe item's tooltip, under its own price rows and in their lower case:
-- the profit (or loss) of one craft of what it teaches, then how many crafts pay for the
-- recipe (%s a whole number of two or more, digits grouped).
L["TOOLTIP_RECIPE_PROFIT"] = "profit per craft"
L["TOOLTIP_RECIPE_LOSS"] = "loss per craft"
-- The next of those rows, for a craft made at a camp station the player has none of: %s its item ("Loom"),
-- its price at the row's end. The crafts below it pay for one of them too.
L["TOOLTIP_RECIPE_STATION"] = "needs %s"
-- In their place where the product binds when picked up, so it earns nothing: what one costs.
L["TOOLTIP_RECIPE_COST"] = "cost per craft"
L["TOOLTIP_RECIPE_PAYBACK_ONE"] = "pays for itself on the first craft"
L["TOOLTIP_RECIPE_PAYBACK"] = "pays for itself in %s crafts"
-- WoW Forever, on a recipe item: what the player's other characters with that profession make of it,
-- two of them on one line joined by " · ", then "+2": "Brenna can learn it · Cora needs skill 185".
-- %s is the character's name, %d the skill the recipe asks. _KNOWS: the character knows it already.
L["TOOLTIP_RECIPE_CAN_LEARN"] = "%s can learn it"
L["TOOLTIP_RECIPE_NEEDS_SKILL"] = "%s needs skill %d"
L["TOOLTIP_RECIPE_KNOWS"] = "%s knows it"
-- WoW Forever, a profession trainer's own window (CraftOverlayTrainer.lua, TrainerPress.lua). On a
-- recipe's row, under its price: what one craft earns, %s an amount with its coin. Never the bare
-- amount, which would read as a second price. Then the row's hover: the skill points the leveling
-- route needs the lesson for (the route is the profession's, not a character level's), the skill the
-- next rank lets it pass, and a camp station still to buy counted in TOOLTIP_RECIPE_PAYBACK (the
-- first %s that sentence, the second the station's name).
L["TRAINER_ROW_PROFIT"] = "Profit %s"
L["TRAINER_HOVER_ROUTE"] = "Your route needs it from %d to %d."
L["TRAINER_HOVER_ROUTE_RANK"] = "Your route needs it to pass %d."
L["TRAINER_HOVER_WITH_STATION"] = "%s, %s included"
-- What the press that learns the next lesson says where it learned nothing: the trainer no longer
-- lists it for this character, the route no longer needs it, its price changed (%s, with coins), or
-- the game does not let addons press it (the first %s is the lesson to pick in the trainer's window,
-- the second that window's own button, in its own word: it teaches whatever is picked there).
L["TRAINER_LEARN_GONE"] = "The trainer does not offer it now."
L["TRAINER_LEARN_ROUTE"] = "Your route no longer needs it."
L["TRAINER_LEARN_FEE"] = "It costs %s now."
L["TRAINER_LEARN_REFUSED"] = "The game blocked this. Pick %s in the trainer's window, then press %s."
-- Settings, In game tab, Item tooltips group: the switch for those tooltip rows, a row of its
-- own, its label in the tab's label column. Keep both short.
L["PREF_TOOLTIP_RECIPE_LABEL"] = "Recipe items"
L["PREF_TOOLTIP_RECIPE"] = "On recipe items"
L["PREF_TOOLTIP_RECIPE_HINT"] = "Shows the profit per craft and how many crafts pay for the recipe, also at a trainer, and which of your characters can learn it."
-- An Auctioning bag row's last subline fragment in the dock's narrow column on Retail and WoW
-- Forever: %s is the row's delivered sold per day estimate as a list cell draws it ("~2",
-- "<1", "~1,234"; the "~" marks it as an estimate), followed by UI_COL_SOLD's short form in
-- lower case. The first fragment a narrow row gives up; keep it as short as the English.
L["AUC_SUB_SOLD"] = "%s sold/day"
-- The head of a list column (the Recipes and Auctioning rows) holding the estimate
-- TOOLTIP_SOLD_PER_DAY names, whose full words the head's hover says. A short form of those
-- words: keep it as short as the English, which is about as wide as the column's figures.
L["UI_COL_SOLD"] = "Sold/day"
-- The loot session window (Retail and WoW Forever): a small readout of what the character
-- looted since logging in or pressing Reset. _TITLE is its heading. _TIME, _ITEMS, _COIN and
-- _PER_HOUR label its rows, a figure at the right of each: _ITEMS is what the looted items
-- are worth, _COIN the money picked up from corpses and chests (not a currency), _PER_HOUR
-- both together per hour of play. Keep the four as short as the English. _RESET is its one
-- press, which starts the count over.
L["LOOT_SESSION_TITLE"] = "Loot session"
L["LOOT_SESSION_TIME"] = "Time"
L["LOOT_SESSION_ITEMS"] = "Items"
L["LOOT_SESSION_COIN"] = "Coin"
L["LOOT_SESSION_PER_HOUR"] = "Per hour"
L["LOOT_SESSION_RESET"] = "Reset"
-- Hover notes under an item's figure: it is what the item brings after the auction house's
-- share of the sale; and, for a WoW Forever version of a piece of gear, that it was priced
-- by any version of the item because this version has no price of its own.
L["LOOT_SESSION_AFTER_CUT"] = "After the auction house's cut"
L["LOOT_SESSION_ANY_VARIANT"] = "Any variant: this one has no price of its own"
-- The Items row's hover, when the window already holds the most kinds of item it keeps:
-- %d is how many more items were looted and not counted.
L["LOOT_SESSION_REFUSED"] = "Not counted: %d more (the list is full)"
-- The Time row's hover: when the time starts, and when it stands still.
L["LOOT_SESSION_TIME_HINT"] = "From your first loot; stops while you are away or at a merchant, mailbox, bank, trade or the auction house"
-- The help row of /bbb loot, after "  loot — "; lower case like the other meanings.
L["CMD_HELP_MEANING_LOOT"] = "what you looted this session, its worth and gold per hour"
-- Settings, In game tab, Bags group: the switch for the loot session window, on the line of
-- the bag space switch (PREF_BAGS_SPACE) where it has room, its label then standing down;
-- its label in the label column otherwise, its words beside the box, its hover. Keep the
-- words as short as the English.
L["PREF_LOOT_SESSION_LABEL"] = "Loot session"
L["PREF_LOOT_SESSION"] = "Loot session window"
L["PREF_LOOT_SESSION_HINT"] = "Adds up the value of your loot and coin since you logged in."
-- Settings, In game tab, Bags group: the switch for the gold coin the addon puts on one reward of
-- the game's own quest pages, where a quest lets the player pick one of several items: the one
-- that sells for the most. It stands on the bag value switch's line (PREF_BAGS) where that has
-- room, its label then standing down; its label in the label column otherwise, its words beside
-- the box, its hover. The words have half a line, shorter in most languages than the English
-- needs: keep the verb, and where "quest" does not fit beside it ("Mark the most valuable
-- reward"), say it in the hover. Keep the label one short word: even unseen it counts for the
-- width of the tab's label column.
L["PREF_QUEST_COIN_LABEL"] = "Quests"
L["PREF_QUEST_COIN"] = "Mark the quest reward worth the most"
L["PREF_QUEST_COIN_HINT"] = "Puts a gold coin on the reward that brings the most, from a vendor or at auction after the cut."
-- The Settings switch, on Retail and WoW Forever, that lets the merchant dock's list to sell
-- offer soulbound weapons and armor the character has outgrown, at what a vendor pays: the
-- check's words, and its hover.
L["PREF_PANEL_VENDOR_BOUND"] = "Offer bound gear"
L["PREF_PANEL_VENDOR_BOUND_HINT"] = "Lists soulbound white and green weapons and armor below the"
    .. " item level you wear in that slot, at vendor price. Never lists gear with a Use effect,"
    .. " gear in an equipment set, or profession tools."
-- Crafting, Recipes tab: the two chips beside the tabs that switch the list between the
-- recipes the character knows and the ones it could learn (Retail and WoW Forever). Short.
L["CRAFT_LEARN_KNOWN"] = "Known"
L["CRAFT_LEARN_TO_LEARN"] = "To learn"
-- Recipes tab, To learn view: the column captions for what learning a recipe costs and the
-- crafts that pay it back (its cells are CRAFT_LEARN_PAYBACK's). Keep them short.
L["CRAFT_COL_LEARN"] = "Learn cost"
L["CRAFT_COL_PAYBACK"] = "Pays back"
-- To learn view, the selected recipe's detail: the cost line's name for a trainer's fee,
-- and its source where no trainer has shown this character the fee yet (lower case).
L["CRAFT_LEARN_TRAINER_FEE"] = "Trainer fee"
L["CRAFT_LEARN_UNSEEN"] = "not seen yet"
-- A To learn row's hover, said only where the list's Pays back column gave way: %s a whole
-- number of two or more, digits grouped.
L["CRAFT_LEARN_SAID_ONE"] = "Pays for itself on the first craft."
L["CRAFT_LEARN_SAID"] = "Pays for itself in %s crafts."
-- The same hover for a recipe made at a camp station the player has none of (%s its item: "Loom"), whose
-- price stands at the line's end: the Pays back figure (CRAFT_COL_PAYBACK, that column's own words) counts
-- one of it on top of the recipe.
L["CRAFT_LEARN_STATION"] = "Pays back includes %s"
-- A To learn row's hover: where the recipe is learned (%d the skill a trainer teaches it
-- at; %s the name of the item that teaches it), then, where no cost is known, why.
L["CRAFT_LEARN_FROM_TRAINER"] = "Trainer at %d"
L["CRAFT_LEARN_FROM_ITEM"] = "Taught by %s"
L["CRAFT_LEARN_NO_FEE"] = "Fee not seen yet"
L["CRAFT_LEARN_NO_PRICE"] = "No price for it"
-- The To learn view's count on the title row.
L["CRAFT_LEARN_FOOTER_ONE"] = "1 to learn"
L["CRAFT_LEARN_FOOTER"] = "%d to learn"
-- An empty To learn view: its title, then one line (at most 100 characters). _UNREAD: WoW
-- Forever, a profession whose recipes were never read; _RETAIL: no profession window opened
-- this session; _EMPTY: nothing left to learn at the character's skill.
L["CRAFT_LEARN_EMPTY_UNREAD_TITLE"] = "Nothing to list yet"
L["CRAFT_LEARN_EMPTY_UNREAD"] = "Open each profession once to list what you can learn."
L["CRAFT_LEARN_EMPTY_RETAIL"] = "Open a profession window to list its recipes."
L["CRAFT_LEARN_EMPTY_TITLE"] = "Nothing to learn"
L["CRAFT_LEARN_EMPTY"] = "Every recipe your skill reaches is learned."
-- A Craftsman's Writ whose quest asks for more than one of its item: the lead row, with the
-- count asked for and the whole order's price on its right.
L["WAYLAID_WRIT_LEAD_COUNT"] = "BootyBayBroker · ordered items (%d)"
-- A Waylaid Crate's bundle row where the character carries some of the bundle's item, in its
-- bags or reagent bag: the game's words ("20 Copper Ore"), then how many it carries out of
-- the bundle's quantity ("20 Copper Ore · 12/20"). The row's price is for the rest alone.
L["WAYLAID_HAVE"] = "%s · %d/%d"
-- Stands where the price would on a bundle row when the character carries the whole bundle:
-- nothing is left to buy. One word.
L["WAYLAID_CARRIED"] = "Carried"
-- A Waylaid Crate's bundle row priced at what making the bundle costs, by a recipe the
-- character knows, because that is less than buying it: the game's words, then "made".
L["WAYLAID_BASIS_MADE"] = "%s · made"
-- A To learn row's hover, Recipes tab, and its learn cost's source: the recipe item that
-- teaches it is already in the character's bags, so learning it costs nothing. One clause.
L["CRAFT_LEARN_HELD"] = "In your bags"
-- Crafting, Recipes tab, WoW Forever: the third chip beside Known and To learn, listing every
-- recipe of each profession's book. Short.
L["CRAFT_LEARN_ALL"] = "All"
-- The All view's Status cell: where a recipe stands for this character. _SKILL's %d is the
-- skill it is learned at; _GATED a recipe item whose own requirement the character does not
-- meet; _NONE a recipe nothing in the game teaches any more. Keep them short: a list cell.
L["CRAFT_LEARN_STATE_KNOWN"] = "Known"
L["CRAFT_LEARN_STATE_NOW"] = "Can learn now"
L["CRAFT_LEARN_STATE_ITEM"] = "Needs recipe item"
L["CRAFT_LEARN_STATE_SKILL"] = "Needs skill %d"
L["CRAFT_LEARN_STATE_GATED"] = "Can't learn yet"
L["CRAFT_LEARN_STATE_NONE"] = "No source"
-- The All view's row hover: why a recipe cannot be had, one clause each.
L["CRAFT_LEARN_NONE_ITEM"] = "No recipe item for it is left in the game."
L["CRAFT_LEARN_NONE_TRAINER"] = "Your trainer's list leaves it out."
L["CRAFT_LEARN_GATED"] = "Its recipe item has a requirement you do not meet."
-- The All view's row hover: the skill at which the recipe turns yellow, then grey.
L["CRAFT_LEARN_BAND"] = "Yellow at %d · grey at %d"
-- The All view's count on the title row: _KNOWN where one profession is in view (%d the
-- recipes known, then the profession's total); else how many recipes the list holds.
L["CRAFT_LEARN_FOOTER_KNOWN"] = "Known %d of %d"
L["CRAFT_LEARN_FOOTER_ALL_ONE"] = "1 recipe"
L["CRAFT_LEARN_FOOTER_ALL"] = "%d recipes"
-- An empty To learn view whose every row the filters below hide: its title.
L["CRAFT_LEARN_EMPTY_FILTERED_TITLE"] = "Hidden by your filters"
-- WoW Forever, the To learn view's filters over its list: three chips for how a recipe is
-- taught (any way, by a trainer, by a recipe item), then a check that hides recipes whose
-- product binds when picked up, with its hover; _HIDDEN at the row's end counts the rows they
-- hide. Keep them short.
L["CRAFT_LEARN_FILTER_ANY"] = "Any source"
L["CRAFT_LEARN_FILTER_TRAINER"] = "Trainer"
L["CRAFT_LEARN_FILTER_ITEM"] = "Recipe item"
L["CRAFT_LEARN_FILTER_BOUND"] = "Hide bind on pickup"
L["CRAFT_LEARN_FILTER_BOUND_TIP"] = "Hides recipes whose product binds when picked up, and recipe items that bind and have no price."
L["CRAFT_LEARN_HIDDEN"] = "%d hidden"
-- A To learn row taught by a recipe item: the press under its cost line that puts the item on
-- the crafting shopping list (CRAFT_SHOP_LIST_NAME) and opens it, then what the press did:
-- %s the item's name and the list's name, in the order each sentence names them.
L["CRAFT_LEARN_SHOP"] = "Shop recipe"
-- In that press's place where the recipe is sold for Merchant's Favor alone: it opens the Favor tab on
-- the crate that pays it cheapest, at as many as the recipe still takes.
L["CRAFT_LEARN_GET_FAVOR"] = "Get Favor"
L["CRAFT_LEARN_SHOP_ADDED"] = "Added %s to your list '%s'."
L["CRAFT_LEARN_SHOP_ALREADY"] = "Your list '%s' already has %s."
-- Crafting, Recipes tab (Retail and WoW Forever): a price the player typed for one recipe, where
-- a figure's source stands ("each · typed"); the press over the figure that opens the box,
-- its hover, and the press that clears every typed price of the recipe; the refusals at the
-- store's caps.
L["CRAFT_FIGURE_TYPED"] = "typed"
L["CRAFT_TYPED_HINT"] = "Click to type your own price for one."
L["CRAFT_TYPED_CLEAR"] = "Clear typed prices"
L["CRAFT_TYPED_REFUSE_STORE"] = "Your typed prices could not be read, so nothing changed."
L["CRAFT_TYPED_REFUSE_RECIPES"] = "Typed prices are kept for %d recipes at most."
L["CRAFT_TYPED_REFUSE_PRICES"] = "A recipe keeps %d typed prices at most."
-- A product a vendor pays more for than its auction figure after the cut: where its source
-- stands on the pane and in the profession window's block, after the oldest price of the rest
-- on a list's Age cell, before it on a hover, and after the recipe item tooltip's profit words.
L["CRAFT_FIGURE_TO_VENDOR"] = "to a vendor"
-- The Recipes pane's profit hover: one craft's profit by each way to sell what it makes, the
-- one the figures count marked (_COUNTED); on WoW Forever the profit an hour of crafting.
L["CRAFT_OUTLET_AUCTION"] = "At auction after the cut: %s"
L["CRAFT_OUTLET_VENDOR"] = "To a vendor: %s"
L["CRAFT_OUTLET_FACE"] = "Face to face, no cut: %s"
L["CRAFT_OUTLET_COUNTED"] = "%s · counted"
L["CRAFT_OUTLET_PER_HOUR"] = "About %s an hour of crafting"
-- The Recipes bar, beside the stepper: how many of the recipe's product the bags hold.
L["CRAFT_BOM_CARRIED"] = "%d in bags"
-- WoW Forever, a To learn row taught by a recipe item: the press that puts the item on Watch's
-- own list (UI_DOCK_TAB_WATCH's tab), then what it did; %s the item's name.
L["CRAFT_LEARN_WATCH"] = "Watch"
L["CRAFT_LEARN_WATCH_ADDED"] = "Added %s to Watch's list."
L["CRAFT_LEARN_WATCH_ALREADY"] = "Watch's list already has %s."
-- The source and age of the listing the player last looked at in the auction house this session, on
-- a price alert (Retail and WoW Forever): %s is how long ago the house showed it (UI_AGE_AGO, "2 m
-- ago", or STATUS_AGE_JUST_NOW). "auction house" is the house the player stood at. The item
-- tooltip says the same in TOOLTIP_YOU_SAW_AGED's words.
L["TOOLTIP_SEEN"] = "seen at the auction house · %s"
-- Settings, In game tab, Item tooltips group: the switch for that price on item tooltips, a line of
-- its own after Change over: its label in the label column, its words beside the box, its hover.
-- Keep the words as short as the English; a short form players use for the auction house is fine.
L["PREF_TOOLTIP_SEEN_LABEL"] = "Seen prices"
L["PREF_TOOLTIP_SEEN"] = "Seen at the house"
L["PREF_TOOLTIP_SEEN_HINT"] = "Listings you looked at in the auction house this session, and your page-by-page scans. Never uploaded."
-- The switch beside it for TOOLTIP_MERCHANT's row: its words beside the box are that row's, _LABEL
-- shows only where it has a line of its own, _HINT is its hover.
L["PREF_TOOLTIP_MERCHANT_LABEL"] = "Merchants"
L["PREF_TOOLTIP_MERCHANT"] = "Show a merchant's price"
L["PREF_TOOLTIP_MERCHANT_HINT"] = "Shown where a merchant asks less than the min buyout."
-- The item tooltip's row for a page-by-page scan's figure (Retail and WoW Forever), under the
-- price rows with a per-unit price at its right: %s is how long ago that page was read
-- (UI_AGE_AGO, "2 m ago", or STATUS_AGE_JUST_NOW). "page scan" is the player's own reading of
-- the auction house made page by page (SCANMSG_START_PAGED's words). Keep it short: the
-- tooltip is narrow.
L["TOOLTIP_PAGE_SCAN"] = "your page scan · %s"
-- Item counts (BBB:ItemCountPhrase): %s a whole number, digits grouped. Items, not listings.
L["ITEM_COUNT_ONE"] = "%s item"
L["ITEM_COUNT"] = "%s items"
-- The Scan tab over a spent whole-market allowance (Retail and WoW Forever), where Scan now
-- reads the auction house page by page instead: the countdown row under the "Ready to scan"
-- title, first what the press does now, then the wait (%d whole minutes until Scan now may
-- ask for the whole market again; nothing starts by itself then; "Scan now" is
-- UI_DOCK_SCAN_NOW's caption, in quotes so it reads as the press). Then the press's hover: what it reads; that it pauses while
-- any other tab is in view (this addon's or the auction house's) and reads on back on Scan;
-- that the item tooltip adds each min buyout only for an item that already has a price and
-- replaces none of them (a whole-market scan replaces them); and that a new search (the Buy
-- tab's search box or favourites, Watch's Deals, another addon) ends it and keeps nothing.
L["UI_DOCK_SCAN_WAIT_WALK"] = "\"Scan now\" reads page by page. A whole-market scan is available in %d min."
L["UI_DOCK_SCAN_TIP_WALK"] = "Reads every item's min buyout page by page, pausing on other tabs. Tooltips add the min buyout only for items already priced. A new search ends the scan and keeps nothing."
-- The Scan tab while and after it reads page by page: the title of a read that reached the
-- end, then the line under the title (%s ITEM_COUNT's phrase). _READING: the count so far,
-- still growing; _HELD: paused for the auction house's own work; _HELD_WATCH: paused for
-- Watch (UI_DOCK_TAB_WATCH); _DONE: read to the end; _STOPPED: ended early with what it read
-- kept. Their second sentence: the item tooltip shows a read item's min buyout only beside a
-- price the item already has. _STOPPED_NONE: ended early with nothing of this read kept (the
-- player's other prices stand); _STOPPED_SEARCH: the same, ended by a new search.
L["UI_DOCK_SCAN_STATE_WALKED"] = "Read page by page"
L["UI_DOCK_SCAN_WALK_READING"] = "Read %s so far."
L["UI_DOCK_SCAN_WALK_HELD"] = "Paused while the auction house is busy."
L["UI_DOCK_SCAN_WALK_HELD_WATCH"] = "Paused while Watch searches."
L["UI_DOCK_SCAN_WALK_DONE"] = "Read %s. Your tooltips show their min buyout beside the prices you already have."
L["UI_DOCK_SCAN_WALK_STOPPED"] = "Stopped after %s. Your tooltips show their min buyout beside the prices you already have."
L["UI_DOCK_SCAN_WALK_STOPPED_NONE"] = "Stopped early; nothing was kept."
L["UI_DOCK_SCAN_WALK_STOPPED_SEARCH"] = "Stopped by a new search. Nothing from this scan was kept."
-- The Scan tab after another addon's whole-market scan was read here, after the line that
-- says what it priced.
L["UI_DOCK_SCAN_FOREIGN"] = "Read from another addon's whole-market scan."

-- Why Buy next over a deal of Watch's Deals mode (WoW Forever) bought nothing, read inside
-- the press: _UNPRICED, what a vendor (the game's merchant) pays for one of the item cannot
-- be read; _SHORT, a vendor no longer pays the player's Minimum profit more than the listing
-- costs. One short clause in lower case, like the other reasons a purchase is refused
-- (AH_BUY_OWN_AUCTION).
L["AH_BUY_DEAL_UNPRICED"] = "the vendor's price for this item is not known yet"
L["AH_BUY_DEAL_SHORT"] = "this listing no longer makes your minimum profit at a vendor"
-- Settings, Auction house tab, WoW Forever: the group for Watch's Deals mode, which shows an
-- auction a vendor (the game's merchant) pays more for than it costs. _HEADING is the group's
-- title; _GAIN its one row, the least that difference must be, typed as money (the same term
-- as UI_SETTINGS_VENDOR_GAIN); _NOTE the box's hover, saying what the amount decides.
L["UI_SETTINGS_DEALS_HEADING"] = "Watch deals"
L["UI_SETTINGS_DEALS_GAIN"] = "Minimum profit"
L["UI_SETTINGS_DEALS_NOTE"] = "A listing is a deal if a vendor pays at least this much more than it costs."

-- Watch's two holds shared by its list and its Deals mode (WoW Forever): it sends nothing
-- while a Post, Buy next or Cancel next press of the addon's stands ready anywhere on screen
-- (_PRESS; the three press names as the bar captions them), or while an item of a Shopping
-- list is selected on a Shopping list on screen (_SHOPPING). One sentence each, under the
-- Watch tab's running title and on /bbb watch.
L["SHOP_WATCH_HELD_PRESS"] = "Watch waits while a Post, Buy next or Cancel next is ready."
L["SHOP_WATCH_HELD_SHOPPING"] = "Watch waits while an item is selected in Shopping."
-- Watch's Deals mode (WoW Forever), on the Watch tab inside the auction house's own window.
-- Deals reads the auction house's Weapons and Armor categories for listings a vendor (the
-- game's merchant, never a data source) pays more for than they cost. _MODE_LIST and
-- _MODE_DEALS: the two chips that choose what Watch does ("My list" is the player's own Watch
-- list); _MODE_HINT: the Deals chip's hover. _FIXED: the hover on the chips, the category
-- ticks and the box while Watch runs. _PROFIT: the words before the minimum profit box (the
-- vendor and bag settings' own term); _PROFIT_HINT: its hover.
L["SHOP_DEALS_MODE_LIST"] = "My list"
L["SHOP_DEALS_MODE_DEALS"] = "Deals"
L["SHOP_DEALS_MODE_HINT"] = "Listings a vendor pays more for than they cost."
L["SHOP_DEALS_FIXED"] = "Stop Watch to change this."
L["SHOP_DEALS_PROFIT"] = "Minimum profit"
L["SHOP_DEALS_PROFIT_HINT"] = "What a vendor pays, less the listing's price."
-- The pane's states in Deals: _READY_TITLE before a Start, _RUNNING_TITLE while it reads;
-- _NONE_TICKED when no category is ticked (also the greyed Start's hover); _STOPPED_PANE, why
-- Deals stopped when the auction lists left the auction house's window for a separate one;
-- _UNREADABLE, Start refused because the saved Watch settings cannot be read.
L["SHOP_DEALS_READY_TITLE"] = "Watch for deals"
L["SHOP_DEALS_RUNNING_TITLE"] = "Watching for deals"
L["SHOP_DEALS_NONE_TICKED"] = "Tick a category to start."
L["SHOP_DEALS_STOPPED_PANE"] = "Deals runs only inside the auction house's window."
L["SHOP_DEALS_UNREADABLE"] = "Your Watch settings could not be read. Type /reload, then try again."
-- A deal found, under its item: _VENDOR, the words before what a vendor pays for one;
-- _PROFIT_ROW, before that less the listing's price. The vendor figure's hover is
-- _VENDOR_PAID (%s: the short date of the player's own sale to a merchant, "Nov 18") or
-- _VENDOR_DATA (the game's item data).
L["SHOP_DEALS_VENDOR"] = "Vendor pays"
L["SHOP_DEALS_PROFIT_ROW"] = "Profit"
L["SHOP_DEALS_VENDOR_PAID"] = "What a merchant paid you for one, %s."
L["SHOP_DEALS_VENDOR_DATA"] = "The game's own figure."
-- /bbb watch while Deals runs, counts only (a typed command, so not held to the chat budget):
-- _RUNNING and _RUNNING_ONE, how many categories it reads; _COUNTS, pages read, then of the
-- times Deals read a category (it reads them again and again, any category) how many reached
-- that category's last page out of all it finished (no noun after either count, which can be
-- 1), then the possible deals it checked with a search of their own, and the deals found;
-- _PASSED, how many items it skipped because the game had not loaded their data yet.
L["CMD_WATCH_DEALS_RUNNING"] = "Watching for deals in %d categories."
L["CMD_WATCH_DEALS_RUNNING_ONE"] = "Watching for deals in 1 category."
L["CMD_WATCH_DEALS_COUNTS"] = "Pages read: %d. Times a category was read to its last page: %d of"
    .. " %d. Possible deals checked: %d. Deals found: %d."
L["CMD_WATCH_DEALS_PASSED"] = "Items skipped: %d not loaded yet."
-- The readout's last line: how many times Deals asked the game for an item's data, and how
-- many item-key reads it counted.
L["CMD_WATCH_DEALS_ASKS"] = "Item-data asks: %d. Item-key reads counted: %d."
-- /bbb presses (Retail and WoW Forever): how long Post, Buy next and Cancel next took to come
-- back this session. _MEANING_PRESSES is its /bbb help row (the press names are the
-- UI_CONFIRM_*_NEXT captions in this language). _LINE is one family's line: its press's
-- caption, the presses, the median and worst seconds to one decimal (strings, in the client's
-- decimal mark), the mouse-downs on the press while it was greyed, and the clicks the game
-- refused; _UNTIMED the same before any wait has ended. _NONE answers with nothing recorded,
-- _CLEARED /bbb presses reset.
L["CMD_HELP_MEANING_PRESSES"] = "how long Post, Buy next and Cancel next took to be ready again; /bbb presses reset clears the times"
L["CMD_PRESSES_LINE"] = "%s — presses: %d · ready again in %s s (median), %s s (worst) · clicks while greyed: %d · refused: %d"
L["CMD_PRESSES_LINE_UNTIMED"] = "%s — presses: %d · clicks while greyed: %d · refused: %d"
L["CMD_PRESSES_NONE"] = "No presses recorded this session."
L["CMD_PRESSES_CLEARED"] = "Press timings cleared."
-- The Market's selected-item band: the label beside a line drawn under the item's figures,
-- its market value on each of the last fourteen days, with the first and last day's dates
-- under the line's ends; and the hover over a day the line has no figure for, under that
-- day's date. The label stands beside the line: keep it about as short as the English.
L["MARKET_LABEL_BY_DAY"] = "Market value by day"
L["MARKET_BY_DAY_NONE"] = "No price that day"
-- WoW Forever, the Leveling page's selected step: where the nearest trainer of the
-- profession stands, from the Ferryman addon where it is installed, on one line beside a
-- press. TRAVEL_WHERE joins the trainer's name and the zone, both the client's own words;
-- TRAVEL_YARDS is the distance from the player in whole yards (%s the grouped number),
-- after a " · ". TRAVEL_GO is the press that hands the trip to Ferryman: one or two words,
-- and not the word the page uses for the leveling route. TRAVEL_REFUSED stands in the
-- line's place when Ferryman did not take the trip (most often over a trip the player set
-- there): one short clause. TRAVEL_NO_TRAINER is said beside the page's bar when a step row's
-- Status press looked for the step's trainer and found none: one short clause.
L["TRAVEL_WHERE"] = "%s, %s"
L["TRAVEL_YARDS"] = "%s yd"
L["TRAVEL_GO"] = "Directions"
L["TRAVEL_REFUSED"] = "Ferryman refused the trip"
L["TRAVEL_NO_TRAINER"] = "No trainer found"
-- The same line names who stands there: TRAVEL_TEACHES leads a trainer this character saw
-- list the step's recipe or rank, TRAVEL_NEAREST the profession's nearest trainer from
-- Ferryman, which this character has not seen list it, so it may not teach it (%s the
-- trainer, zone and distance). TRAVEL_PIN is the press where it sets the game's own map pin
-- instead of a trip: one or two words.
-- TRAVEL_PIN_REFUSED stands in the line's place when the game took no pin on that map (%s
-- the zone and the map coordinates): one short clause. CRAFT_LEVEL_ALSO_HERE(_ONE) sits
-- under the line: how many other recipes of the route that trainer teaches at the
-- character's skill now.
L["TRAVEL_TEACHES"] = "Teaches it: %s"
L["TRAVEL_NEAREST"] = "Might teach it: %s"
L["TRAVEL_PIN"] = "Map pin"
L["TRAVEL_PIN_REFUSED"] = "No map pin here: %s"
L["CRAFT_LEVEL_ALSO_HERE_ONE"] = "1 more of this route's recipes can be learned here"
L["CRAFT_LEVEL_ALSO_HERE"] = "%d more of this route's recipes can be learned here"

-- ── The Destroy page's Bags tab (Retail and WoW Forever) ────────────────────
-- The page's tabs: the carried stacks this character can break down, and the website's
-- task list (with the rows still to do in brackets). Keep both short.
L["DESTROY_TAB_BAGS"] = "Bags"
L["DESTROY_TAB_TASKS"] = "Task list"
L["DESTROY_TAB_TASKS_COUNT"] = "Task list (%d)"
-- The Bags tab's three views, as chips: the stacks ready to break down, the ones held back for
-- the player's own pick, and the kept items (BAG_SPACE_KEPT_VIEW). Keep them short.
L["DESTROY_VIEW_LISTED"] = "Ready (%d)"
L["DESTROY_VIEW_HELD"] = "Held back (%d)"
-- The list's column heads: how a stack is broken down (shown only where the character knows
-- two ways), what it brings at auction, why a stack is held back, and _BEST: over the one way a
-- held-back stack brings most by, with its sum ("Auction 5g 70s"). The heads beside them are
-- VENDOR_COL_VENDOR_PAYS and DESTROY_METHOD_DISENCHANT. _AUCTION_TIP and _DISENCHANT_TIP are the
-- Auction and the Disenchant head's hovers; in the last sentence the figure stands out in its row, by
-- a brighter colour, only where it is that much more than every other way brings; %s is the player's
-- Minimum profit in money ("3s 0c").
L["DESTROY_COL_METHOD"] = "Method"
L["DESTROY_COL_AUCTION"] = "Auction"
L["DESTROY_COL_AUCTION_TIP"] = "After the auction house's cut."
L["DESTROY_COL_DISENCHANT_TIP"] = "What its materials bring on average, after the auction house's cut. It is bright only when it pays at least a fifth and %s more."
L["DESTROY_COL_BEST"] = "Best"
L["DESTROY_COL_WHY"] = "Why"
-- A row's Method cell: the game's three ways to break an item down. Keep them short.
L["DESTROY_METHOD_DISENCHANT"] = "Disenchant"
L["DESTROY_METHOD_MILL"] = "Mill"
L["DESTROY_METHOD_PROSPECT"] = "Prospect"
-- The one press: it disenchants the marked stack. _CANCEL drops a spell left waiting on the
-- cursor. Keep them as short as the English.
L["DESTROY_PRESS_DISENCHANT"] = "Disenchant next"
L["DESTROY_PRESS_CANCEL"] = "Cancel spell"
-- Keep's hover: the item leaves this list and Bag space's (BAG_SPACE_TITLE) list.
L["DESTROY_KEEP_TIP"] = "Every version of this item stays off this list and off Bag space."
-- Why a stack is held back, in the Why cell (several joined by commas). Keep them short.
-- _WORN: a bound piece whose item level is not below the one worn in some slot it fits, said
-- as the reason a player keeps it: it could be an upgrade.
L["DESTROY_WHY_RARE"] = "Rare"
L["DESTROY_WHY_EPIC"] = "Epic"
L["DESTROY_WHY_TRINKET"] = "Trinket"
L["DESTROY_WHY_USE"] = "Has a use"
L["DESTROY_WHY_EQUIP"] = "Equip effect"
L["DESTROY_WHY_ENCHANT"] = "Enchanted or gemmed"
L["DESTROY_WHY_ITEM_SET"] = "Set piece"
L["DESTROY_WHY_WORN"] = "Could be an upgrade"
-- The foot under the list: how many stacks it leaves out. Its hover names one reason a
-- line; _ONE is the form for one stack. _SHORT: stacks under the size the game breaks down
-- (the second %d, five).
L["DESTROY_OUT_SET"] = "%d in an equipment set"
L["DESTROY_OUT_QUEST_ONE"] = "%d quest item"
L["DESTROY_OUT_QUEST"] = "%d quest items"
L["DESTROY_OUT_KEPT"] = "%d kept"
L["DESTROY_OUT_SKIPPED"] = "%d skipped in every task"
L["DESTROY_OUT_LOCKED"] = "%d locked"
L["DESTROY_OUT_REFUND"] = "%d still refundable"
L["DESTROY_OUT_TOOL_ONE"] = "%d tool"
L["DESTROY_OUT_TOOL"] = "%d tools"
L["DESTROY_OUT_COSMETIC"] = "%d cosmetic"
L["DESTROY_OUT_REFUSED"] = "%d the game will not break down"
L["DESTROY_OUT_UNREAD"] = "%d not read yet"
L["DESTROY_OUT_SHORT"] = "%d under %d a stack"
-- The line over the press. _UNKNOWN: the game did not say whether the stack was broken
-- down; _CURSOR: a spell waits for a target (beside DESTROY_PRESS_CANCEL); _BY_HAND: no press
-- stands, %s the spell's own name from the game ("Disenchant"), and "it" is the item.
L["DESTROY_PRESS_COMBAT"] = "In combat."
L["DESTROY_PRESS_UNKNOWN"] = "Not confirmed. Check your bags."
L["DESTROY_PRESS_CURSOR"] = "A spell is waiting on your cursor."
L["DESTROY_BY_HAND"] = "Cast %s, then click it in your bags."
-- That line while no item of the list is marked, so the press is grey: pick one; pick one, since
-- nothing says what the first of them bring at auction; or, where every item in the list brings more
-- sold than disenchanted, that they do, _REST once some were disenchanted and _ALL before. _ONE_SELLS
-- is the same of one item: the only one left, or the one the player picked.
L["DESTROY_PICK"] = "Pick one to disenchant."
L["DESTROY_PICK_NO_PRICE"] = "No auction price: pick one to start."
L["DESTROY_REST_SELL"] = "The rest sell for more."
L["DESTROY_ALL_SELL"] = "These sell for more."
L["DESTROY_ONE_SELLS"] = "This sells for more."
-- Why a press acted on nothing, one clause each: the stack moved or changed; the list no
-- longer holds it (the hover names why); one of its figures moved (%s the new figure, then
-- the one shown, both in coins); the cursor holds something; the bags have no place for the
-- materials; the game would not identify it.
L["DESTROY_STOP_CHANGED"] = "That stack changed."
L["DESTROY_STOP_LEFT_OUT"] = "No longer listed."
L["DESTROY_STOP_PRICE"] = "Its price changed: %s, was %s."
L["DESTROY_STOP_CURSOR"] = "Your cursor is holding something."
L["DESTROY_STOP_BAGS_FULL"] = "Your bags are full."
L["DESTROY_STOP_IDENTITY"] = "The game would not name that stack."
-- Under "Nothing to destroy" for a character with none of the game's ways to break an item
-- down: _ONE where the game has Disenchant alone (WoW Forever), _ALL where it has all three.
-- Where another character of the player's can, _TITLE is the title and DESTROY_OTHER_CAN the line under
-- it, %s that character's name: "This character cannot disenchant", then "Averys can."
L["DESTROY_NO_SPELL_ONE"] = "This character cannot disenchant."
L["DESTROY_NO_SPELL_ALL"] = "This character cannot disenchant, mill or prospect."
L["DESTROY_NO_SPELL_TITLE"] = "This character cannot disenchant"
L["DESTROY_OTHER_CAN"] = "%s can."
-- The empty page's title on WoW Forever, whose page breaks items down by Disenchant alone
-- (LOGISTICS_DESTROY_NONE_TITLE elsewhere).
L["DISENCHANT_NONE_TITLE"] = "Nothing to disenchant"
-- The item lock (Retail and WoW Forever). A carried stack the player locked is never sold,
-- posted, mailed, destroyed or moved away by the addon. "Locked" is the word players read
-- for it everywhere.
--
-- A tooltip line of its own over a locked stack, above the price rows: the same word as
-- ITEM_LOCK_REASON, led by the game's padlock icon where the client draws it.
L["TOOLTIP_ITEM_LOCK"] = "Locked"
-- One chat line when a lock press is refused at the cap. %d is the cap (200). A click on a
-- locked item while choosing unlocks it.
L["ITEM_LOCK_CHAT_CAP"] = "%d items locked. Unlock one first."
-- One chat line when a lock or unlock press is refused because a newer version of the
-- addon saved the locks: they still hold, and only an update can change them.
L["ITEM_LOCK_CHAT_READ_ONLY"] = "Locked items were saved by a newer version. Update to change them."
-- Said once at login when the saved locks cannot be read at all: none of them hold.
L["ITEM_LOCK_CHAT_UNREADABLE"] = "Locked items could not be read. Lock them again."
-- One chat line when the addon stops putting locked items back into their slots after the
-- game's bag sort, because something sorts again each time it does. "for now": it puts them
-- back again at a sort a minute later, and the line is said once a session.
L["ITEM_LOCK_CHAT_RETURN_BREAKER"] = "Something keeps re-sorting your bags. Locked items stay where they land for now."
-- One chat line when the game refused the move that puts a locked item back into its slot
-- after a bag sort; the addon stops trying for the session.
L["ITEM_LOCK_CHAT_RETURN_REFUSED"] = "The game refused to move a locked item. Locked items stay where they land."
-- The reason a press of the addon refuses a locked stack (selling, posting, mailing,
-- destroying, moving), shown beside the refused row.
L["ITEM_LOCK_REASON"] = "Locked"
-- Under a post of more than one unit, and under the game's Sell slot, when another carried
-- stack of the same item is locked.
L["ITEM_LOCK_OTHER_STACK"] = "Another stack is locked."
-- The hover of an Auctioning row refused with ITEM_LOCK_OTHER_STACK: the game picks which
-- stack such a post takes, so the locked one leaves the bags (to the bank) for the rest to post.
L["ITEM_LOCK_OTHER_STACK_TIP"] = "Bank the locked stack to post the rest."
-- Under the game's Sell slot when the stack in it is locked.
L["ITEM_LOCK_THIS_STACK"] = "This item is locked."
-- After a locked stack was sold by a path the addon could not stop, while the merchant's
-- buyback list holds it. %s is the item's link.
L["ITEM_LOCK_SOLD_BUYBACK"] = "Buy back %s: it was locked."
-- The same, once the buyback list no longer holds it. %s is the item's link.
L["ITEM_LOCK_SOLD"] = "Sold %s: it was locked."
-- A kept item (Bag space's Keep, BAG_SPACE_KEEP) sold by hand, in ITEM_LOCK_SOLD's two forms:
-- while the merchant's buyback list holds the sale, then once it no longer does. "marked
-- Keep" names that press. %s is the item's link.
L["VENDOR_KEPT_SOLD_BUYBACK"] = "Buy back %s: it's marked Keep."
L["VENDOR_KEPT_SOLD"] = "Sold %s: it's marked Keep."
-- The hover of the merchant's own Sell All Junk button while an item marked Keep holds it back, the
-- last line under "Kept" (VENDOR_DOCK_KEPT) and the items' names: the press that sells the rest.
-- "Sell all" is VENDOR_DOCK_SELL_ALL as that press reads.
L["ITEM_LOCK_JUNK_KEPT"] = "Sell all in BootyBayBroker skips it."
-- An item the character still needs, sold by hand: by what needs it (the crafts queued on the
-- Crafting section's Queue tab, the profession leveling route, an open quest, or more than one
-- of these), then once the merchant's buyback list no longer holds the sale. %s is the item's
-- link.
L["VENDOR_NEEDED_SOLD_QUEUE"] = "Buy back %s: your craft queue needs it."
L["VENDOR_NEEDED_SOLD_ROUTE"] = "Buy back %s: your leveling route needs it."
L["VENDOR_NEEDED_SOLD_QUEST"] = "Buy back %s: a quest needs it."
L["VENDOR_NEEDED_SOLD_CRATE"] = "Buy back %s: a crate needs it."
L["VENDOR_NEEDED_SOLD_BUYBACK"] = "Buy back %s: you still need it."
L["VENDOR_NEEDED_SOLD"] = "Sold %s: you still need it."
-- Settings: the title of the tab that lists the locks.
L["UI_SETTINGS_ITEM_LOCK"] = "Locked items"
-- The line under "None" (UI_SETTINGS_HIDDEN_NONE) when nothing is locked: how to lock an item.
-- "Lock items" is the press above the list: write that press's caption as ITEM_LOCK_MODE
-- carries it in this language. It wraps under the list at the window's narrowest.
L["UI_SETTINGS_ITEM_LOCK_HOW"] = "Press Lock items above, then click an item in your bags."
-- The small press at the end of each locked item's row that unlocks that item.
L["UI_SETTINGS_ITEM_LOCK_RELEASE"] = "Unlock"
-- The press under the list that unlocks every lock whose item is not in the bags. %d is how
-- many (2 or more, or 1).
L["UI_SETTINGS_ITEM_LOCK_RELEASE_AWAY"] = "Unlock %d not in bags"
-- The press under the list that unlocks every lock.
L["UI_SETTINGS_ITEM_LOCK_RELEASE_ALL"] = "Unlock all"
-- What each of those two presses says after its first press, until it is pressed again (or
-- the moment passes): %d is how many locks the second press unlocks. The press is as wide as
-- the longer of its two captions, so keep these near the English length.
L["UI_SETTINGS_ITEM_LOCK_AGAIN_ALL"] = "Press again to unlock %d"
L["UI_SETTINGS_ITEM_LOCK_AGAIN_AWAY"] = "Press again to unlock %d not in bags"
-- Where a locked item is, in a narrow column of its row: in the character's bags, or anywhere
-- else (banked, worn, mailed, sold).
L["UI_SETTINGS_ITEM_LOCK_PLACE_BAGS"] = "Bags"
L["UI_SETTINGS_ITEM_LOCK_PLACE_AWAY"] = "Not in bags"
-- The switch, on by default, that turns the item lock on or off as a whole: the Locked items
-- tab's first row. Off, no item is treated as locked and no click locks one.
L["PREF_BAGS_LOCK_ENABLED"] = "Lock items in your bags"
-- That switch's hover: what off does, and that the player's locks are not lost.
L["PREF_BAGS_LOCK_ENABLED_HINT"] = "Applies to all your characters. While off, locked items are treated like any other. Your locks are kept."
-- The switch, on by default, that puts each locked item back in the slot it was locked in
-- after the game's own bag sort ("Clean Up" is the game's button that sorts the bags).
L["PREF_BAGS_LOCK_RETURN"] = "Return locked items to their slots after Clean Up"
-- The title of the hover of the small padlock button on the game's bag window, left of its
-- search box. A click on it starts choosing items to lock.
L["ITEM_LOCK_MODE"] = "Lock items"
-- The same hover while choosing: each click on an item in the bags locks or unlocks it, and
-- a click on the padlock button again ends choosing.
L["ITEM_LOCK_MODE_ON"] = "Click items to lock or unlock them. Click here when done."
-- The muted line under ITEM_LOCK_MODE: what a lock does, and only that ("Clean Up" is the
-- game's button that sorts the bags; a mouse click on a locked item at a merchant does not sell
-- it; "the addon" is BootyBayBroker, which never sells, posts or mails a locked item; another
-- addon, or the player by other means, still can).
L["ITEM_LOCK_MODE_HINT"] = "They keep their slot after Clean Up. A mouse click won't sell them, and the addon never sells, posts or mails them."
-- Added to the Locked items switch's hover where a bag addon is loaded whose own sort button
-- moves items itself: a locked item can move with that sort and stays locked ("your bag addon"
-- is whatever addon replaces the game's bag window).
L["ITEM_LOCK_SORT_FOREIGN"] = "Your bag addon's own sort can move them, still locked."
-- Added to the same hover where that bag addon draws no padlock in its own item buttons: the
-- padlock shows only over the item under the mouse pointer.
L["ITEM_LOCK_HOVER_ONLY"] = "Your bag addon shows the padlock only under the pointer."
-- The same line while the button cannot start choosing: in combat, or while a window that gives
-- a click on a bag item its own meaning is open.
L["ITEM_LOCK_MODE_COMBAT"] = "Not in combat."
L["ITEM_LOCK_MODE_MUTED"] = "Not with an auction house, mailbox or trade open."
-- Two more reasons choosing cannot start, said on the same line and as /bbb lock's answer:
-- the game's gamepad interface is on, or the cursor holds something.
L["ITEM_LOCK_MODE_GAMEPAD"] = "Not with the gamepad interface."
L["ITEM_LOCK_MODE_CURSOR"] = "Not with something on the cursor."
-- One chat line, /bbb lock's answer when it starts choosing items to lock; /bbb lock is typed
-- as is. Keep it within 100 characters.
L["ITEM_LOCK_CHAT_MODE"] = "Click items to lock or unlock them. Type /bbb lock again when done."
-- The press that ends choosing items to lock, at the top of the screen and in Settings.
L["ITEM_LOCK_DONE"] = "Done"
-- The answers to /bbb lock trace, a diagnostic record of what the game did with locked items,
-- kept in the character's own saved file. Entries are the lines of that record; a bag sort is
-- the game's Clean Up. ON: %d entries kept so far, then how many more bag sorts it records in
-- full. OFF and PAUSED: the entries kept.
-- PAUSED: the item lock's own switch (PREF_BAGS_LOCK_ENABLED) is off.
L["ITEM_LOCK_TRACE_ON"] = "Lock trace is on, with %d entries kept. It will record the next %d bag sorts."
L["ITEM_LOCK_TRACE_OFF"] = "Lock trace is off, with %d entries kept."
L["ITEM_LOCK_TRACE_PAUSED"] = "Lock trace is paused while the item lock is off, with %d entries kept."
-- The same command's answer when the character's trace was saved by a newer version of the
-- addon: it is kept and read as it is, and nothing is added to it. Within 100 characters.
L["ITEM_LOCK_TRACE_READ_ONLY"] = "The lock trace was saved by a newer version and stays as it is."
-- /bbb help's row for /bbb lock: what the command does, a lower-case fragment as the other
-- rows are ("it" is the command).
L["CMD_HELP_MEANING_LOCK"] = "click items to lock or unlock them; type it again when done"
-- The Crafting menu's refusal when a material the craft could consume is in a stack the
-- player locked (the game picks which stacks a craft uses): %s is the material's name. The same
-- on the note that a cooldown ended, beside COOLDOWN_CARD_STOP: keep it short.
L["CRAFT_LOCKED_ITEM"] = "Locked: %s"
-- That row's hover, last: the way out ("it" is the locked material; "the game's own window" is
-- the profession window, where the player crafts by hand).
L["CRAFT_LOCKED_TIP"] = "Unlock it, or craft in the game's own window."
-- The reason on a task row's state badge when the item lock blocks it: a lower-case fragment
-- after the word, as the badge's other reasons are ("Blocked · locked").
L["LOGISTICS_REASON_LOCKED"] = "locked"
-- The guided mail's refusal when an attachment may hold units of an item the player locked
-- (one dragged in by hand, or split off a locked stack): %s is the item's name.
L["MAIL_SEND_BLOCK_LOCKED_ITEM"] = "Locked: %s"
-- /bbb realm forget's answer (Identity.lua): the character file's record of its realm is gone.
L["CMD_REALM_FORGOTTEN"] = "This character's realm record is cleared."
-- Identity voice and the desktop app's notices (Notices.lua)
-- What stops is sync (the Dashboard card's own word): sales, held invoices and gold are
-- still kept in game. UNRESOLVED is said only where no realm is known at all: the game has
-- not yet named the character's realm, and the pause ends by itself once it does, with
-- nothing for the player to do. UNCONFIRMED for every known realm that keys no upload.
-- PARTIAL: the realm is known and the game has not yet given the character's region,
-- faction or name; the pause ends by itself once it does, with nothing for the player to do.
L["IDENTITY_CHAT_UNRESOLVED"] = "Prices and sync are paused until the game names your realm."
L["IDENTITY_CHAT_UNCONFIRMED"] = "Your realm cannot be confirmed, so sync is paused."
L["IDENTITY_CHAT_PARTIAL"] = "Sync is paused until the game gives your character's details."
-- PARTIAL where the unread part (the region, or a faction-keyed house's faction) shuts prices too.
L["IDENTITY_CHAT_PARTIAL_PRICES"] = "Prices and sync are paused until the game gives your"
    .. " character's details."
-- On an install no desktop app has written nothing syncs: only a pause of prices is said.
L["IDENTITY_CHAT_UNRESOLVED_STANDALONE"] = "Prices are paused until the game names your realm."
L["IDENTITY_CHAT_PARTIAL_PRICES_STANDALONE"] = "Prices are paused until the game gives your"
    .. " character's details."
-- %s is the addon version the desktop app installed while the game ran ("0.77.0").
L["NOTICE_ADDON_ON_DISK"] = "Version %s is installed. Type /reload to load it."
-- Said at the login where an addon manager put the packaged AppData.lua back over the desktop
-- app's own (Bridge.lua AppDataReplaced), once until the app's next settings are loaded. The app
-- may already be running: the player waits for its next sync, then types /reload.
L["NOTICE_APPDATA_REPLACED"] = "The desktop app's settings file was replaced. Open the app; /reload"
    .. " after its next sync."
-- Said once after an update, in chat, at the login. The first %s is the version now running
-- ("0.98.0"), the second a link a player clicks: UI_SETTINGS_NEWS in square brackets, [What's new].
L["NOTICE_UPDATED"] = "Updated to %s. %s"
-- /bbb status's first line while the identity cannot key an upload. IDENTITY: the game has
-- not yet named the realm (the chat line's words).
L["CMD_STATUS_VERDICT_IDENTITY"] = "Prices and sync are paused until the game names your realm."
L["CMD_STATUS_VERDICT_IDENTITY_UNCONFIRMED"] = "Your realm cannot be confirmed, so sync is"
    .. " paused until it is confirmed."
-- %s lists the parts the game does not name, joined from IDENTITY_PART_*.
L["CMD_STATUS_VERDICT_IDENTITY_PARTIAL"] = "Sync is paused until the game gives the rest of your"
    .. " character's details (%s)."
L["CMD_STATUS_VERDICT_IDENTITY_PARTIAL_PRICES"] = "Prices and sync are paused until the game gives"
    .. " the rest of your character's details (%s)."
-- IDENTITY and PARTIAL_PRICES on an install no desktop app has written, which syncs nothing.
L["CMD_STATUS_VERDICT_IDENTITY_STANDALONE"] = "Prices are paused until the game names your realm."
L["CMD_STATUS_VERDICT_IDENTITY_PARTIAL_PRICES_STANDALONE"] = "Prices are paused until the game"
    .. " gives the rest of your character's details (%s)."
L["IDENTITY_PART_REALM"] = "realm"
L["IDENTITY_PART_REGION"] = "region"
L["IDENTITY_PART_FACTION"] = "faction"
L["IDENTITY_PART_NAME"] = "name"
-- Where a status sentence would name the realm and none is known.
L["STATUS_REALM_UNKNOWN"] = "realm unknown"
-- The same where the player's own scan prices the market with no realm known.
L["STATUS_REALM_HERE"] = "this realm"
-- The same where it stands first in a status row ("in-game prices: %s ...").
L["STATUS_REALM_HERE_ROW"] = "this realm"
-- CMD_STATUS_IDENTITY's row with no realm known: version, game version.
L["CMD_STATUS_IDENTITY_NO_REALM"] = "v%s · %s · realm unknown"
-- The collection verdict's closed rung (a short fact, no stop). REALM_UNREADABLE: the game
-- has not yet named the realm.
L["STATUS_COLLECTION_REALM_UNREADABLE"] = "Realm not read yet: sync is paused"
L["STATUS_COLLECTION_REALM_UNCONFIRMED"] = "Realm not confirmed: sync is paused"
L["STATUS_COLLECTION_IDENTITY"] = "Character details not read yet: sync is paused"
-- The Dashboard's status card: the warning row's name, its warning, and its hover's rows.
L["UI_DASH_STATUS_IDENTITY_REALM"] = "Realm"
L["UI_DASH_STATUS_IDENTITY_CHARACTER"] = "Character"
L["UI_DASH_STATUS_IDENTITY_UNREADABLE"] = "Unreadable"
L["UI_DASH_STATUS_IDENTITY_UNCONFIRMED"] = "Unconfirmed"
L["UI_DASH_STATUS_IDENTITY_PARTLY"] = "Partly read"
L["UI_DASH_IDENTITY_TIP_MISSING"] = "Unreadable"
L["UI_DASH_IDENTITY_TIP_SINCE"] = "Since"
-- The price row, the item value and the crafting, Leveling and Market empty states while no
-- realm is known; each _PARTLY or _PARTIAL twin where the realm is known and the region or
-- faction is not.
L["UI_DASH_STATUS_REALM_UNKNOWN"] = "Realm unknown"
L["UI_DASH_STATUS_CHARACTER_PARTLY"] = "Character partly read"
L["UI_DASH_VALUE_IDENTITY"] = "No prices: realm not read yet"
L["UI_DASH_VALUE_IDENTITY_PARTLY"] = "No prices: character details not read yet"
L["CRAFT_NO_PRICES_IDENTITY"] = "No prices load until the game names this character's realm."
L["CRAFT_NO_PRICES_IDENTITY_PARTIAL"] = "No prices until the game gives this character's full"
    .. " details."
-- Identity resilience: what the game shows once is kept (a scan refusal, the Ledger's rebuilt rows).
L["SCANMSG_IDENTITY_NOT_ASKED"] = "Not scanned: realm or faction could not be read."
L["UI_LEDGER_KIND_RECOVERED"] = "%s*"
L["UI_LEDGER_RECOVERED_HOVER"] = "Rebuilt from the mail history."
L["UI_LEDGER_PRICE_NOT_RECORDED"] = "Price not recorded."

-- ── The Ledger's Holdings view (LedgerHoldings.lua, UI/ViewLedger.lua; Retail and WoW Forever)
-- The chip beside the ranges, the list's five own column heads (Item is the shared catalog's)
-- and the strip's two other captions (Invested is the column's word): each short for its column.
L["UI_LEDGER_HOLDINGS"] = "Holdings"
L["UI_LEDGER_COL_HELD"] = "Held"
L["UI_LEDGER_COL_AVG_COST"] = "Avg cost"
L["UI_LEDGER_COL_INVESTED"] = "Invested"
L["UI_LEDGER_COL_NOW"] = "Now"
L["UI_LEDGER_COL_GAIN"] = "Gain"
L["UI_LEDGER_SUM_WORTH"] = "Worth now"
L["UI_LEDGER_SUM_REALISED"] = "Realised"
-- Held units past the purchases on record (%d, the count after the words): no cost is known
-- for them, so Invested and Gain leave them out.
L["UI_LEDGER_HOLD_UNCOSTED"] = "Held with no cost on record: %d"
-- Under Invested: the held items (%d) with a cost that Invested and Worth now both leave out,
-- so the two compare the same items: nothing prices them, or (NO_GAIN) their row shows no gain.
-- _ONE for one item.
L["UI_LEDGER_HOLD_UNPRICED"] = "%d items with no price are left out"
L["UI_LEDGER_HOLD_UNPRICED_ONE"] = "%d item with no price is left out"
L["UI_LEDGER_HOLD_NO_GAIN"] = "%d items with no gain shown are left out"
L["UI_LEDGER_HOLD_NO_GAIN_ONE"] = "%d item with no gain shown is left out"
-- A row's hover where units on record went by a way no record names (used, sold to a merchant,
-- traded): the average cost is over all the units bought (first %d), and the second %d is how
-- many of those are gone with no record; they still count in the average.
L["UI_LEDGER_HOLD_UNRECORDED"] = "You bought %d, and there is no record of where %d of them went."
-- Under Worth now: the age of the oldest price behind it (%s, that price's own age words).
L["UI_LEDGER_HOLD_OLDEST"] = "Oldest price: %s"
-- A WoW Forever item that comes in versions: its rows name none, so it shows no price.
L["UI_LEDGER_HOLD_VERSIONS"] = "Each version has its own price."
-- The Realised tile's hover: units sold with no purchase on record add nothing to it.
L["UI_LEDGER_HOLD_UNMATCHED"] = "Sales with no purchase on record add nothing to Realised."
-- The list's empty state: its title, and what fills it.
L["UI_LEDGER_HOLD_EMPTY_TITLE"] = "No holdings yet"
L["UI_LEDGER_HOLD_EMPTY"] = "Items you bought at auction show here while they are in your bags or bank."
-- Under the list before the bank was ever read: what it holds is not counted yet.
L["UI_LEDGER_HOLD_BANK"] = "Bank not counted yet: open it once."

-- ── Farm routes (FarmsView.lua, FarmRoute.lua, FarmRouteView.lua; WoW Forever) ────
-- The page's sidebar row and its hover: the farm list, and the routes, mining loops ridden on
-- a mount.
L["UI_NAV_FARM_ROUTES"] = "Farm routes"
L["UI_NAV_HINT_FARM_ROUTES"] = "Farms and mining routes, ranked by gold an active hour."
-- A route's name: its zone (%s), then its lap ridden in whole minutes (%d). FARM_ROUTE_MINUTES
-- is the same without the zone, where a heading already names it; FARM_ROUTE_SPOTS tells two
-- routes of one zone and length apart by their spot counts (%d), in FARMS_NAME_BAND's brackets.
-- FARM_ROUTE_LINE is a route's line under a mining farm: those words (%s), then the route's
-- centre in whole map percent, across and down.
L["FARM_ROUTE_NAME"] = "%s · %d-min route"
L["FARM_ROUTE_MINUTES"] = "%d-min route"
L["FARM_ROUTE_SPOTS"] = "%d spots"
L["FARM_ROUTE_LINE"] = "%s · around %d, %d"
-- A route's figure is a ceiling, what its ores bring an hour where no one else mines them:
-- "Up to" and its money (%s); FARMS_UP_TO_LEAD is the same words alone, before a figure in the
-- list's Gold column. Its hover says what the figure is (the best case, with no one else
-- mining the route), then what players mining in the zone (%s) make an active hour (%s the
-- money, rounded), or that none was measured there.
L["FARMS_UP_TO"] = "Up to %s"
L["FARMS_UP_TO_LEAD"] = "Up to"
L["FARM_ROUTE_GOLD_TIP"] = "What you earn if no one else mines this route, at your prices."
L["FARM_ROUTE_MEASURED"] = "Players mining in %s make about %s an active hour."
L["FARM_ROUTE_UNMEASURED"] = "No mining measured in %s."
-- A route's press: ride it, or stop the one ridden or led to (the Now line's press too).
L["FARM_ROUTE_RIDE"] = "Ride"
L["FARM_ROUTE_STOP"] = "Stop"
-- On the Now line, after the ridden route's name and a dot, while the route is not led
-- along: why, as one clause in lower case. Too far from the loop; waiting for the position (a
-- loading screen included); paused while dead, flying or in an instance; another addon holding
-- the arrow; no way found back to the loop. The route is drawn whole on the world map and the
-- minimap and the arrow points the way round it.
L["FARM_ROUTE_WAIT_FAR"] = "too far from the route"
L["FARM_ROUTE_WAIT_POSITION"] = "waiting for your position"
L["FARM_ROUTE_WAIT_DEAD"] = "paused while dead"
L["FARM_ROUTE_WAIT_TAXI"] = "paused while flying"
L["FARM_ROUTE_WAIT_INSTANCE"] = "paused in an instance"
L["FARM_ROUTE_WAIT_HELD"] = "another addon holds the arrow"
L["FARM_ROUTE_WAIT_REFUSED"] = "no way back to the route"
-- The same clause where the game gives the addon no timer or no clock to follow the route by
-- (Ride then starts nothing).
L["FARM_ROUTE_NO_TIMER"] = "the game gave no timer"
L["FARM_ROUTE_NO_CLOCK"] = "the game gave no clock"
-- One sentence over the Farm routes list while routes are held back: Ferryman (the travel
-- addon's own name) is not installed; it is switched off in the game's AddOns list; it is too
-- old to draw routes; it is another version than the routes were made for (nothing the player
-- can do, so no step is named); the farm data the desktop app wrote is too old, or came without
-- its off list. It folds onto a second line on a narrow window and shows whole on the hover:
-- keep it short.
L["FARM_ROUTE_WITHHELD_MISSING"] = "Routes need Ferryman. Install it from the desktop app, then /reload."
L["FARM_ROUTE_WITHHELD_OFF"] = "Routes need Ferryman. Turn it on in the AddOns list, then /reload."
L["FARM_ROUTE_WITHHELD_OLD"] = "Routes need a newer Ferryman. Update it in the desktop app, then /reload."
L["FARM_ROUTE_WITHHELD_VERSION"] = "Routes made for another Ferryman version are hidden."
L["FARM_ROUTE_WITHHELD_DATA"] = "Routes wait for fresh farm data. Open the desktop app, then /reload."
-- The hover of a route's lap: what the lap's time counts.
L["FARM_ROUTE_LAP_TIP"] = "Riding, mining and fights included."
-- The Now line, beside the page's title, while a route is ridden: the route's name (%s).
L["FARM_ROUTE_STRIP_BARE"] = "Riding %s"
-- The Now line's other words: a trip leading to a farm or a route (%s its name), the player at
-- the farm a trip led to, a trip that ended short of it or that the travel addon says failed
-- (each with the press that tries again),
-- a ride's words (first %s) and why it waits (second %s), and This session after a ride's words
-- (second %s, FARMS_KPI_LOOTED's or FARMS_KPI_YOURS's words). The name's hover says a press on
-- it selects that row.
L["FARMS_NOW_LEADING"] = "Leading you to %s"
L["FARMS_NOW_AT"] = "At %s"
L["FARMS_NOW_ENDED"] = "Trip ended: %s"
L["FARMS_NOW_FAILED"] = "Trip failed: %s"
L["FARMS_NOW_WAIT"] = "%s · %s"
L["FARMS_NOW_YOURS"] = "%s · %s"
L["FARMS_NOW_ROW_TIP"] = "Select it in the list."
-- The help row of /bbb route, after "  route — "; lower case like the other meanings.
L["CMD_HELP_MEANING_ROUTE"] = "the farms that pay you best an active hour; /bbb route stop ends a ride or a trip"
-- /bbb route stop's answers, by what it stopped: the route ridden, a farm's trip, or nothing.
L["CMD_ROUTE_STOPPED"] = "Farm route stopped."
L["CMD_ROUTE_TRIP_STOPPED"] = "Trip stopped."
L["CMD_ROUTE_IDLE"] = "No farm route or trip is running."
-- The help row of /bbb farms, after "  farms — ", and its answers: the Farms switch in Settings.
L["CMD_HELP_MEANING_FARMS"] = "show or hide farm routes and chests; /bbb farms on or off sets it"
L["CMD_FARMS_ON"] = "Farms on."
L["CMD_FARMS_OFF"] = "Farms off."
-- /bbb minimap's answers: the minimap button shown or hidden, as Settings' "Show the button" sets it.
L["CMD_MINIMAP_ON"] = "Minimap button shown."
L["CMD_MINIMAP_OFF"] = "Minimap button hidden."
-- /bbb status: the Farm routes page's own reads of the game. %s lists the game's calls that
-- answered nothing usable this session, each with its state in brackets ("absent", "raised",
-- "secret", "implausible"); the call names are the game's and stay as they are.
L["FARMS_STATUS_UNREAD"] = "Farm routes: not read %s"
-- After it, the calls whose answer differs from the last game build's; the first %s is that
-- build's number.
L["FARMS_STATUS_CHANGED"] = "Changed since build %s: %s"
-- /bbb status: the farm documents the desktop app delivers (WoW Forever), one row a document:
-- which part it is (yields, routes, chests, off list: what the farms, routes and chest marks
-- leave out) and which copy is in use: delivered on a day (YYYY-MM-DD), the file that came
-- with the addon, or none.
L["CMD_STATUS_FARM_ROW"] = "Farm data, %s: %s"
L["CMD_STATUS_FARM_YIELDS"] = "yields"
L["CMD_STATUS_FARM_ROUTES"] = "routes"
L["CMD_STATUS_FARM_CHESTS"] = "chests"
L["CMD_STATUS_FARM_INSTANCES"] = "dungeons"
L["CMD_STATUS_FARM_OFF"] = "off list"
L["CMD_STATUS_FARM_DELIVERED"] = "delivered %s"
L["CMD_STATUS_FARM_DELIVERED_UNDATED"] = "delivered"
L["CMD_STATUS_FARM_FILE"] = "addon's file %s"
L["CMD_STATUS_FARM_FILE_UNDATED"] = "addon's file"
L["CMD_STATUS_FARM_NONE"] = "none"
-- The routes row's delivered copy: how many routes it holds (%d) and the day (YYYY-MM-DD) of
-- the data they were made from, which is not the day they were delivered.
L["CMD_STATUS_FARM_ROUTES_DELIVERED"] = "%d delivered, from data of %s"
-- After a row: how many of the off list's lines were left out as unreadable, and the word
-- (a code, as it stands) for why a delivered copy was refused. HELD is a whole row in a row's
-- place: the file that came with the addon is not used because the off list turns that part
-- off, and nothing was delivered. %s is the part (yields, routes, chests, dungeons as above);
-- the player never met the off list by name, so it says only that the part is switched off.
L["CMD_STATUS_FARM_DROPPED"] = "%s · dropped: %d"
L["CMD_STATUS_FARM_REFUSED"] = "%s · refused: %s"
L["CMD_STATUS_FARM_HELD"] = "Farm %s: switched off"
-- The page's filters: one kind of row shown at a time or every kind (a route counts as
-- mining), the zone filter's first choice, the character filter (on by default) and the basis
-- switch (the Market's own two words).
L["FARMS_KIND_ALL"] = "All"
L["FARMS_KIND_KILLS"] = "Kills"
L["FARMS_KIND_MINING"] = "Mining"
L["FARMS_KIND_HERBALISM"] = "Herbalism"
L["FARMS_KIND_DUNGEONS"] = "Dungeons"
L["FARMS_ZONE_ALL"] = "All zones"
-- The character filter's box is as short as the bar's room allows at the smallest window;
-- its hover says what it hides.
L["FARMS_FITS"] = "Fits me"
L["FARMS_FITS_TIP"] = "Hides farms above your level, skill or class."
-- The stamp line under the title, drawn in every state: the oldest price behind the figures
-- (%s its source and age), or that only what a vendor pays and the coin count, or which of the
-- realm, region and faction the game did not answer (%s those words, joined); FARMS_STAMP_SHOWN
-- adds how many rows the list shows (%d) after those words (%s), and FARMS_STAMP_THEN the
-- warning that the character is not read (second %s) after the rest (first %s). How many farms
-- and routes are listed opens its hover, the two counts joined by FARMS_STAMP_BOTH.
L["FARMS_STAMP_ONE"] = "1 farm"
L["FARMS_STAMP_COUNT"] = "%d farms"
L["FARMS_STAMP_ONE_ROUTE"] = "1 route"
L["FARMS_STAMP_ROUTES"] = "%d routes"
L["FARMS_STAMP_BOTH"] = "%s, %s"
L["FARMS_STAMP_OLDEST"] = "Oldest price: %s"
L["FARMS_STAMP_VENDOR"] = "Vendor value only"
L["FARMS_STAMP_UNREAD"] = "Vendor value only: %s not read"
L["FARMS_STAMP_SHOWN"] = "%s · %d shown"
L["FARMS_STAMP_THEN"] = "%s · %s"
L["FARMS_MISSING_REALM"] = "realm"
L["FARMS_MISSING_REGION"] = "region"
L["FARMS_MISSING_FACTION"] = "faction"
L["FARMS_MISSING_LEVEL"] = "level"
L["FARMS_AND"] = "%s and %s"
-- The stamp's hover: the last day the farm table measured (%s, a short date such as "Nov 21"),
-- and the realm, as the game names it, and faction the prices are for.
L["FARMS_STAMP_TABLE"] = "Measured to %s"
L["FARMS_STAMP_FOR"] = "Prices for %s, %s"
L["FARMS_FACTION_ALLIANCE"] = "Alliance"
L["FARMS_FACTION_HORDE"] = "Horde"
-- The stamp line's last words, with the warn mark, where the game does not say the character's
-- level, faction or a gathering profession: every farm is then listed. Its hover names what (%s).
L["FARMS_FIT_UNKNOWN"] = "Cannot read your character"
L["FARMS_FIT_UNKNOWN_TIP"] = "Not read: %s."
-- The list's columns: the farm, the item it is farmed for, what it needs (a level band, or a
-- profession and its skill) and its gold an active hour, whose hover says once what every
-- figure is.
L["FARMS_COL_FARM"] = "Farm"
L["FARMS_COL_LEAD"] = "Main drop"
L["FARMS_COL_NEEDS"] = "Needs"
L["FARMS_COL_GOLD"] = "Gold an active hour"
L["FARMS_COL_GOLD_TIP"] = "Valued at your prices. A route's figure assumes no one else mines it."
-- A farm's name: the zone, then its leading drop or "Coin, vendor goods"; a mining or herbalism
-- zone's the zone alone, its profession added where two shown rows would share the name; a level
-- band in brackets where two farms of one zone share a name, and where two shown rows would
-- still share one, FARMS_NAME_COORDS adds the farm's centre in whole map percent. A dungeon
-- farm's name is its dungeon's alone; where its kill farm and its pickpocket farm are both
-- shown, each adds after the dot how it is farmed: FARMS_KIND_KILLS, or FARMS_NAME_PICK (one or
-- two words, beside the kill farm's "Kills").
L["FARMS_NAME"] = "%s · %s"
L["FARMS_NAME_BAND"] = "%s (%s)"
L["FARMS_NAME_COORDS"] = "%s · %d, %d"
L["FARMS_NAME_PICK"] = "Pickpocketing"
L["FARMS_BAND"] = "%d–%d"
-- Beside the selected kill area's name: its creatures' level band (%s).
L["FARMS_LEVELS"] = "Levels %s"
L["FARMS_LEAD_COIN"] = "Coin, vendor goods"
L["FARMS_ZONE_UNREAD"] = "Unnamed zone"
L["FARMS_ITEM_UNREAD"] = "Item %d"
-- An estimate: a figure rounded to the nearest at two significant figures (%s the money).
L["FARMS_ABOUT"] = "About %s"
-- A row's hover under its name: up to three drops, each its name (%s) and how many an active
-- hour (%s), on a dungeon row how many an hour with its resets (FARMS_DROP_LINE_RUNS, in
-- FARMS_HERO_HOUR_RUNS's words), then what the row's figure is, then the clause of each mark it
-- wears: the glyph tinted over elite creatures, and after the figure "?"
-- (FARMS_MARK_UNPRICED_TIP) or "~" (FARMS_THIN_LOWERED).
L["FARMS_DROP_LINE"] = "%s · %s an active hour"
L["FARMS_DROP_LINE_RUNS"] = "%s · %s an hour, resets included"
L["FARMS_KIND_FARM_TIP"] = "What players earn here, at your prices."
L["FARMS_DUNGEON_TIP"] = "Measured from players who farm it alone. Your class may not manage it."
L["FARMS_DUNGEON_PICK_TIP"] = "Measured from players who farm it alone."
L["FARMS_MARK_ELITE_TIP"] = "Elite creatures."
L["FARMS_MARK_UNPRICED_TIP"] = "Some drops have no price here."
-- With "Fits this character" off, a farm that does not fit is greyed, its Needs cell in the
-- caution colour, and its hover says why.
L["FARMS_UNFIT_LEVEL_TIP"] = "Above your level."
L["FARMS_UNFIT_ELITE_TIP"] = "Elite creatures too strong for your level."
L["FARMS_UNFIT_FACTION_TIP"] = "Your faction cannot fight here."
L["FARMS_UNFIT_PROFESSION_TIP"] = "You have not learned this profession."
L["FARMS_UNFIT_SKILL_TIP"] = "Most nodes here need more skill."
L["FARMS_UNFIT_ROGUE_TIP"] = "Pickpocketing needs a Rogue."
L["FARMS_UNFIT_UNREAD_TIP"] = "Your level or class could not be read."
-- A mining or herbalism farm whose creatures stand more than two levels above the character:
-- it still fits, its danger level drawn in the caution colour, and this on the row's hover.
L["FARMS_DANGER_TIP"] = "Creatures here are above your level."
-- The list's own states, where no row shows: one sentence each, with no title over it, and
-- where a filter hid every row the one press that shows them again ("Fits me" off; every kind
-- and every zone).
L["FARMS_NO_FARMS"] = "No farm data."
L["FARMS_NO_FIT"] = "No farm fits this character."
L["FARMS_SHOW_ALL_FARMS"] = "Show all farms"
L["FARMS_NO_MATCH"] = "Nothing matches these filters."
L["FARMS_SHOW_ALL"] = "Show all"
-- The whole page while Farms is switched off in Settings, and its one press, which turns
-- Farms on.
L["FARMS_SWITCHED_OFF"] = "Farms are off."
L["FARMS_TURN_ON"] = "Turn on"
-- The pane under the list, the selected row alone. Its head band: the figure (FARMS_ABOUT's
-- coins) and after it, small, FARMS_HERO_HOUR; under the name, a kill area's level band and the
-- place joined by FARMS_FACTS. FARMS_THIN_LOWERED is the figure's hover where few runs lowered
-- it (%d the percent; "%%" is one percent sign).
L["FARMS_HERO_HOUR"] = "an active hour"
L["FARMS_HERO_HOUR_RUNS"] = "an hour, resets included"
L["FARMS_FACTS"] = "%s · %s"
L["FARMS_GOLD_TIP"] = "What players earn here, at your prices."
L["FARMS_BOUND_ENCHANTING_TIP"] = "Bound drops count at disenchant value."
L["FARMS_BOUND_VENDOR_TIP"] = "Bound drops count at vendor price."
L["FARMS_THIN_LOWERED"] = "Few runs: lowered %d%%."
-- Where, under the name that says the zone: the centre in whole map percent, across and down.
L["FARMS_WHERE"] = "Around %d, %d"
-- The press in the head band that hands the travel addon a trip to the farm's centre, offered
-- while the player is away from it: one or two words. FARMS_TRIP_REFUSED is the Now line where
-- the travel addon did not take a trip to the row named (%s): one short clause, the press that
-- tries again beside it.
L["FARMS_DIRECTIONS"] = "Directions"
-- Its hover, and Ride's: what each press does, in a few words.
L["FARMS_DIRECTIONS_TIP"] = "The arrow leads you to this farm."
L["FARM_ROUTE_RIDE_TIP"] = "The arrow leads you round this route."
L["FARMS_TRIP_REFUSED"] = "Trip refused: %s"
-- The Now line where Ride asked nothing of the travel addon because the route named (%s) can no
-- longer be read and has left the list: one short clause, with no press beside it.
L["FARM_ROUTE_GONE"] = "Route not available: %s"
-- The strip of figures under the head band: a short label over each value, an en dash where
-- a slot has nothing. FARMS_KPI_ABOUT is a count an hour (%d); FARMS_NEEDS_SKILL a profession
-- (%s) and its skill (%d).
L["FARMS_DETAIL_EACH_KILL"] = "Each looted kill"
L["FARMS_DETAIL_EACH_PICK"] = "Each pickpocket"
L["FARMS_DETAIL_EACH_NODE"] = "Each node visit"
L["FARMS_KPI_KILLS"] = "Kills an active hour"
L["FARMS_KPI_KILLS_RUNS"] = "Kills an hour"
L["FARMS_KPI_PICKS"] = "Pickpockets an hour"
L["FARMS_KPI_NODES"] = "Nodes an active hour"
L["FARMS_KPI_ABOUT"] = "About %d"
-- The pace figure's hover: which pauses between kills or nodes still count as active time;
-- _RUN, on a dungeon's pace, an hour that includes its runs and resets.
L["FARMS_PACE_KILL_TIP"] = "Gaps of up to 5 minutes between kills count as active time."
L["FARMS_PACE_NODE_TIP"] = "Gaps of up to 15 minutes between nodes count as active time."
L["FARMS_PACE_RUN_TIP"] = "The hour includes runs, resets and breaks of up to 20 minutes."
L["FARMS_KPI_NEEDS"] = "Needs"
L["FARMS_NEEDS_SKILL"] = "%s %d"
L["FARMS_NEEDS_LEVEL"] = "Level %d"
L["FARMS_NEEDS_LEVEL_ROGUE"] = "Level %d, Rogue"
L["FARMS_NEEDS_UNKNOWN_TIP"] = "Some nodes have no known skill."
L["FARMS_KPI_CHESTS"] = "Chests nearby"
-- A route's slots: its lap (%d minutes, or seconds, then %d spots) and the chests by its spots.
L["FARM_ROUTE_KPI_LAP"] = "A lap"
L["FARM_ROUTE_LAP_VALUE"] = "%d min · %d spots"
L["FARM_ROUTE_LAP_SECONDS"] = "%d s · %d spots"
L["FARM_ROUTE_KPI_CHESTS"] = "Chests along it"
-- This session: what this player looted on the row's map, the money (%s) and active minutes
-- (%d), and from 30 active minutes the rate. Its hover says how the minutes are counted.
L["FARMS_KPI_SESSION"] = "This session"
L["FARMS_KPI_LOOTED"] = "Looted %s · %d min"
L["FARMS_KPI_YOURS"] = "Yours %s an active hour"
L["FARMS_YOURS_TIP"] = "Your loot here this session at your prices; waits over 15 minutes left out."
L["FARMS_YOURS_TIP_KILL"] = "Your loot here this session at your prices; waits over 5 minutes left out."
-- The figure's breakdown: each item's count an active hour (on a dungeon row an hour with its
-- resets, FARMS_COL_COUNT_TIP_RUNS, in FARMS_HERO_HOUR_RUNS's words), what one brings and their
-- product, with where each figure came from ("vendor" where only what a vendor pays prices it,
-- beside the other rows' age words, which open in lower case too; the other figure's name first
-- where the basis chosen had none; a bound drop counted disenchanted names its material,
-- FARMS_SOURCE_DISENCHANT, on the row's hover, its cell keeping the age alone). A kill area's
-- coin and vendor goods close it; FARMS_ROW_OTHER holds the drops past the table's rows (%d of
-- them).
L["FARMS_COL_COUNT"] = "Count"
L["FARMS_COL_COUNT_TIP"] = "How many an active hour."
L["FARMS_COL_COUNT_TIP_RUNS"] = "How many an hour, resets included."
L["FARMS_COL_ITEM_GOLD"] = "Gold"
L["FARMS_COL_ITEM_GOLD_TIP"] = "Count times each."
L["FARMS_SOURCE_VENDOR"] = "vendor"
L["FARMS_SOURCE_DISENCHANT"] = "disenchanted: %s"
L["FARMS_SOURCE_OTHER"] = "%s · %s"
L["FARMS_ROW_COIN"] = "Coin"
L["FARMS_ROW_GOODS"] = "Vendor goods"
L["FARMS_ROW_OTHER"] = "%d more drops"
-- On that row's hover, each drop (first %s) with its figure's source and age (second %s).
L["FARMS_ROW_OTHER_LINE"] = "%s · %s"
-- Rare drops: one in how many kills or visits (%d), and on hover what a vendor pays (%s).
L["FARMS_RARE_DROPS"] = "Rare drops"
L["FARMS_RARE_ODDS"] = "1 in %d"
L["FARMS_RARE_VENDOR"] = "Vendor %s"
-- On a mining farm: the heading over a press for each route of its zone (%s the zone).
L["FARMS_ROUTES_IN"] = "Routes in %s"

-- ── Farming in Settings (Preferences.lua; WoW Forever) ─────────────────────────────
-- Settings, General tab: the heading over the travel planner, Farms and the two chest
-- switches.
L["PREF_GROUP_FARMING"] = "Farming"
-- The travel planner's own switch (the addon that plans trips anywhere on the world map),
-- shown here as well; off, its own map buttons and trips leave the game.
L["PREF_TRAVEL_LABEL"] = "Travel planner"
L["PREF_TRAVEL"] = "Plan trips anywhere"
-- The switch for the Farm routes page and the chest marks together; its words say only what its
-- label does not.
L["PREF_FARMS_LABEL"] = "Farms"
L["PREF_FARMS"] = "Routes and chests"
-- The switch that marks each place where a chest has been found, on the world map and the
-- minimap.
L["PREF_CHESTS_LABEL"] = "Chests"
L["PREF_CHESTS"] = "On the map"
-- Its hover. A chest moves among several places, so a mark promises none.
L["PREF_CHESTS_HINT"] = "Places where players have found chests; one is not always there."
-- Under it: also the chests only a character who picks locks opens (footlockers, strongboxes).
-- The label alone names it in the world map's chest menu, under "Chests" and "On the map".
L["PREF_CHESTS_LOCKED_LABEL"] = "Locked chests"
L["PREF_CHESTS_LOCKED"] = "Show them too"

-- ── What the character still needs (Needs.lua; Retail and WoW Forever) ──────────
-- Over a carried stack the character still needs, in the sell word's place: the reason it is
-- offered nowhere. %s, the last one, is how many units are needed, those carried included.
-- A leveling route (WoW Forever): the first %s is its profession (the game's own name).
L["TOOLTIP_KEEP_ROUTE"] = "%s route needs %s"
-- The same where routes of more than one profession need the item.
L["TOOLTIP_KEEP_ROUTES"] = "Leveling routes need %s"
-- The crafts the player queued on the Crafting section's Queue tab.
L["TOOLTIP_KEEP_QUEUE"] = "Craft queue needs %s"
-- An open quest that asks for the item.
L["TOOLTIP_KEEP_QUEST"] = "Quest needs %s"
-- The same where a Waylaid Crate in the bags takes them.
L["TOOLTIP_KEEP_CRATE"] = "Crate needs %s"
-- More than one of these.
L["TOOLTIP_KEEP_ANY"] = "You need %s"
-- The same five over a merchant's goods: how many units are still to buy.
L["TOOLTIP_BUY_ROUTE"] = "%s route needs %s more"
L["TOOLTIP_BUY_ROUTES"] = "Leveling routes need %s more"
L["TOOLTIP_BUY_QUEUE"] = "Craft queue needs %s more"
L["TOOLTIP_BUY_QUEST"] = "Quest needs %s more"
L["TOOLTIP_BUY_CRATE"] = "Crate needs %s more"
L["TOOLTIP_BUY_ANY"] = "You need %s more"
-- Settings, the Leveling step banner's switch (PREF_LEVELING_BANNER): its label, shown only where
-- it takes a row of its own.
L["PREF_LEVELING_KEEP_LABEL"] = "Leveling"
-- Settings, on the Vendor panel's line (the Sections tab on Retail and WoW Forever): the switch
-- that keeps what the character still needs off every list that sells.
L["PREF_LEVELING_KEEP"] = "Keep needed items"
-- Its hover on WoW Forever, then on Retail, which has no leveling routes.
L["PREF_LEVELING_KEEP_HINT"] = "Only extras are offered for sale, never what your leveling routes, craft queue, quests or crates need."
L["PREF_NEEDS_KEEP_HINT"] = "Only extras are offered for sale, never what your craft queue or quests need."
-- Bag space's and the Destroy page's left-out count: stacks the character still needs (%d).
L["BAG_SPACE_OUT_ROUTE"] = "%d you still need"
L["DESTROY_OUT_ROUTE"] = "%d you still need"

-- ── /bbb errors (Verify.lua) ────────────────────────────────────────────────
-- The session's list of faults the addon caught and of actions the game blocked or
-- forbade it, for a bug report. %s is the addon's version.
L["ERRORS_HEADER"] = "Errors this session, version %s:"
-- A fault seen once: its kind (one of ERRORS_KIND_*), the clock time, the fault's own text.
L["ERRORS_ROW_ONCE"] = "%s at %s: %s"
-- A fault seen more than once: its kind, how often, the first and last clock times, its text.
L["ERRORS_ROW"] = "%s %d times, first at %s, last at %s: %s"
-- Past the list's cap, how many more were only counted.
L["ERRORS_DROPPED"] = "%d more not kept."
-- The last line, where the feedback address opened in its copy box.
L["ERRORS_REPORT_BOX"] = "To report them, copy the address in the box."
-- The last line where no box can open; %s is the address.
L["ERRORS_REPORT_AT"] = "Report them at %s."
L["ERRORS_NONE"] = "No errors this session."
-- /bbb errors clear.
L["ERRORS_CLEARED"] = "Error list cleared."
-- What a fault came from: a step of the addon's start, a /bbb command, a game event the
-- addon was handling, data it read, and an action the game blocked or forbade it.
L["ERRORS_KIND_STARTUP"] = "Startup"
L["ERRORS_KIND_COMMAND"] = "Command"
L["ERRORS_KIND_EVENT"] = "Event"
L["ERRORS_KIND_DATA"] = "Data"
L["ERRORS_KIND_BLOCKED"] = "Blocked"
L["ERRORS_KIND_FORBIDDEN"] = "Forbidden"

-- ── Sections, list columns and what's new (UI/Window.lua, UI/List.lua, Core.lua) ─────────
-- Retail and WoW Forever.
-- Settings: the tab that hides sidebar sections and picks the one the window opens on; it also
-- holds the panels beside the game's windows, the vendor's minimum profit and the alerts.
-- "Section" is a row of the window's sidebar (Dashboard, Market, Mail ...).
L["UI_SETTINGS_TAB_SECTIONS"] = "Sections"
-- The label of the choice of the section the window opens on.
L["UI_SETTINGS_NAV_OPEN"] = "Opens on"
-- That choice's first member, and the first member of the auction house tabs' default tab
-- (UI_SETTINGS_DOCK_TABS_OPEN): the section, or the tab, the player last had open. Word it
-- without agreeing with either noun.
L["UI_SETTINGS_NAV_OPEN_LAST"] = "Where you left it"
-- The label beside the switches, one per section, that keep a section in the sidebar.
L["UI_SETTINGS_NAV_SHOWN"] = "In the sidebar"
-- On the hover of a switch whose section is the last one left besides Settings.
L["UI_SETTINGS_NAV_KEEP"] = "One section besides Settings stays in the sidebar."
-- The same tab's group for the row of tabs the addon draws inside the auction house (Shopping,
-- Auctioning, Scan ...): which one a visit opens on and their order.
L["PREF_GROUP_DOCK_TABS"] = "Auction house tabs"
-- The label of the tab a visit to the auction house opens on: its list holds the tabs and
-- UI_SETTINGS_NAV_OPEN_LAST. A noun, never the window's "Opens on": beside a tab named for
-- selling that read as starting a sale, and as the window's own row on the same page.
L["UI_SETTINGS_DOCK_TABS_OPEN"] = "Default tab"
-- The label of that order: the tabs side by side, one of them picked.
L["UI_SETTINGS_DOCK_TABS_ORDER"] = "Order"
-- The hover of the two arrow presses that move the picked tab one place along the row.
L["UI_SETTINGS_DOCK_TABS_LEFT"] = "Move left"
L["UI_SETTINGS_DOCK_TABS_RIGHT"] = "Move right"
-- Why those presses are greyed: no tab picked, or the picked tab already at that end.
L["UI_SETTINGS_DOCK_TABS_PICK"] = "Pick a tab first."
L["UI_SETTINGS_DOCK_TABS_FIRST"] = "Already the first tab."
L["UI_SETTINGS_DOCK_TABS_LAST"] = "Already the last tab."
-- /bbb and a hidden section's word (/bbb mail). %s is the section's name.
L["CMD_SECTION_HIDDEN"] = "%s is hidden; show it again in Settings, Sections."
-- The title of the menu a right-click on a list's header opens: a line per column to show or hide.
L["UI_LIST_COLUMNS"] = "Columns"
-- /bbb new: the line over what the newest releases added. Its lines come from several
-- releases, each named on its own line (WHATS_NEW_LINE), so it names no version.
L["CMD_NEW_HEADER"] = "New in recent versions:"
-- One of those lines in chat: the first %s is the version the line came in ("0.93.0"), the
-- second is the line itself (a WHATS_NEW_* sentence).
L["WHATS_NEW_LINE"] = "%s: %s"
-- The line of a release that only fixed things, where the release running now is one: it
-- stands after that version as the lines above do.
L["WHATS_NEW_FIXES"] = "Fixes only."
-- The help row of /bbb new, after "  new — ". Its lines come from the newest releases that
-- added something, up to three of them: recent versions, never one newest version.
L["CMD_HELP_MEANING_NEW"] = "what recent versions added"
-- The heading over the same lines on Settings' Help tab, the link in the chat line after an
-- update (NOTICE_UPDATED) and the hover of the version in the window's footer: all three open
-- that list. No version: each line stands beside its own.
L["UI_SETTINGS_NEWS"] = "What's new"
-- What the newest releases added, one line each, newest first.
-- Addon 0.98.0. Every section, tab and press these lines name stands as it reads on the screen: use
-- that translation, never a new one. "Ready" is the word on the item's row (AUC_ROW_READY), "Post"
-- the press (UI_CONFIRM_POST_NEXT). The addon picks the item as the auction house opens.
L["WHATS_NEW_FIRST_PICKED"] = "The auction house opens with your first Ready item picked: press Post."
-- "Shopping" is the section (UI_NAV_SHOPPING), "Buy next" its press (UI_CONFIRM_BUY_NEXT). Goods that
-- stack: cloth, ore, potions.
L["WHATS_NEW_BUY_ONE_PRESS"] = "Shopping: one press of Buy next now buys goods that stack."
-- A press that opens the switch PREF_LEVELING_KEEP. No list of the addon that sells offers these
-- goods; the player can still sell them by hand.
L["WHATS_NEW_KEEP_NEEDED"] = "What your craft queue and quests need is kept from being sold."
-- "Undercuts" is the section (UI_NAV_UNDERCUTS), "Cancel next" its press (UI_CONFIRM_CANCEL_NEXT). Only
-- the check starts by itself, never a cancel.
L["WHATS_NEW_UNDERCUTS_CHECK"] = "Undercuts checks your auctions by itself; Cancel next needs one press."
-- A press that opens the item tooltips' settings. The sums come up on the item's tooltip while the key
-- is held; %s is TOOLTIP_DETAIL_KEY or TOOLTIP_DETAIL_KEYS.
L["WHATS_NEW_SHIFT_SUMS"] = "Hold %s over an item to see what it sells for and costs to make."
-- "Mail" is the section (UI_NAV_MAIL); each press sends one mail.
L["WHATS_NEW_MAIL_MATERIALS"] = "Mail: send materials to your other characters, one press a mail."
-- These three are WoW Forever's alone. The section once called "Destroy" (UI_NAV_DESTROY) is called
-- "Disenchant" there (DESTROY_METHOD_DISENCHANT). "Greens" are uncommon items, as players say it.
L["WHATS_NEW_DISENCHANT"] = "Destroy is now Disenchant: what each green brings, sold or broken down."
-- "Leveling" is the section (UI_NAV_LEVELING), "Craft next step" its press (CRAFT_LEVEL_CRAFT_NEXT). A
-- route's next craft is a part its step needs first, or the step's own recipe.
L["WHATS_NEW_CRAFT_NEXT"] = "Leveling: Craft next step makes your route's next craft in one press."
-- "Crafting" is the section (UI_NAV_CRAFTING), "Favor" its tab (CRAFT_TAB_FAVOR), and its crates are
-- CRAFT_FAVOR_CRATES: the tab lists them by what one Merchant's Favor costs with each.
L["WHATS_NEW_FAVOR_TAB"] = "Crafting has a Favor tab: Waylaid Crates by what each Favor costs."
-- Addon 0.97.0: Keep on the merchant panel (VENDOR_DOCK_KEPT, VENDOR_DOCK_STOP_KEEPING). "Keep"
-- and "Sell all" are the panel's presses as they read there (BAG_SPACE_KEEP, VENDOR_DOCK_SELL_ALL).
-- Name both as presses, quoted where the language quotes a press, never as the sentence's verbs:
-- a loose "keep" reads as keeping gold or bags, and a bare "Sell all" as telling the player to
-- sell. It says only that Sell all leaves the item unsold.
L["WHATS_NEW_VENDOR_KEEP"] = "At a merchant, press Keep on an item so Sell all skips it."
-- Addon 0.96.0: the auction house tabs' default and order (PREF_GROUP_DOCK_TABS). "Auctioning"
-- and "Scan" are the tabs as they read there (UI_DOCK_TAB_AUCTIONING, UI_DOCK_TAB_SCAN).
-- Name the Auctioning tab as a tab: "opens on Auctioning" read as starting to post. The line is
-- itself the press that opens the setting, so it says no way there.
L["WHATS_NEW_DOCK_TABS"] = "The auction house opens on its Auctioning tab, and Scan is the last tab."
-- Addon 0.95.0. "Undercuts" is the section's own name (UI_NAV_UNDERCUTS) and "Cancel next" its
-- press (UI_CONFIRM_CANCEL_NEXT), named as they read there; "a bid" as the row's Reason says it
-- (AUC_VERDICT_HAS_BID).
L["WHATS_NEW_BID_SKIPPED"] = "Undercuts: Cancel next skips an auction with a bid unless you pick it."
-- Addon 0.95.0: the Lock the button switch (UI_SETTINGS_MINIMAP_LOCK); a press that opens it.
L["WHATS_NEW_MINIMAP_LOCK"] = "The minimap button can be locked in place."

-- The Leveling route's step banner (LevelingBanner.lua, WoW Forever): its Settings switch
-- and its hover, the /bbb step help row, the hovers of its two arrows, and the same switch as
-- a check on the Leveling page's head beside Route options (short: it shares that row). The
-- route is the Leveling page's route for raising a profession's skill, not a character's level.
-- In the hover, "this window" is the addon's own window, where the switch is. FEE is a
-- trainer's fee under the lesson's name, beside a "Learn" press; OFFER is the banner's one line
-- while the page shows CRAFT_LEVEL_OFFER or its quicker form.
L["PREF_LEVELING_BANNER"] = "Leveling step banner"
L["PREF_LEVELING_BANNER_HINT"] = "Shows the current step of your profession leveling route and its"
    .. " buttons, even when this window is closed."
L["CMD_HELP_MEANING_STEP"] = "your leveling route's current step on a banner"
L["CRAFT_LEVEL_BANNER_PREV"] = "Previous step"
L["CRAFT_LEVEL_BANNER_NEXT"] = "Next step"
L["CRAFT_LEVEL_BANNER_CHECK"] = "Step banner"
L["CRAFT_LEVEL_BANNER_FEE"] = "Fee: %s"
L["CRAFT_LEVEL_BANNER_OFFER"] = "The Leveling page has a better route."
-- The one chat line of the Leveling route (LevelingObserve.lua, WoW Forever), said once when
-- a craft of the current step leaves the bags without what one more craft takes: the first
-- `%s` is the material, the second the step's recipe, both the client's own names. No
-- figure. Keep it to one chat row: the two names may run to 76 characters together.
L["CRAFT_LEVEL_RAN_OUT_CHAT"] = "Not enough %s for %s."
-- The one chat line as a profession reaches the skill its trained rank stops at, said once a rank:
-- %s is the profession, %d that skill. The second form names the book that gives the next rank, the
-- third is for a book with no name yet or a quest: its last %s is one of the two clauses beside
-- CRAFT_LEVEL_RANK_BOOK. One chat row at most.
L["CRAFT_LEVEL_CHAT_RANK"] = "%s stops at %d until you train the next rank."
L["CRAFT_LEVEL_CHAT_BOOK"] = "%s stops at %d until you read \"%s\"."
L["CRAFT_LEVEL_CHAT_STOPS"] = "%s stops at %d: %s"
-- The Recipes tab's To learn detail (Crafting.lua, Retail and WoW Forever): the name cell of
-- the line naming this account's other characters on this realm that already know the
-- selected recipe; their names follow it in the line's next cell. A short label, as
-- "Trainer fee" is.
L["CRAFT_LEARN_KNOWN_BY"] = "Known by"
-- A trainer's fee another of this account's characters saw (LevelingObserve.lua, WoW Forever),
-- wherever the fee shows: the Leveling page's step detail and the Recipes tab's To learn detail,
-- in place of where this character saw it. `%s` is how long ago it was read ("2 h ago"). The second
-- also stands, joined to that age (AUC_STATUS_JOIN), under a merchant's price ("Vendor 2s") on the
-- hover of a Leveling material, where another character was asked it.
L["TRAINER_FEE_SEEN_BY_OTHER"] = "seen by another character · %s"
L["TRAINER_FEE_BY_OTHER"] = "seen by another character"
-- Starred items and their price alerts (PriceAlerts.lua, UI/AlertToast.lua).
L["ALERTS_REFUSE_MARKET"] = "Your realm is not known yet, so nothing changed."
L["ALERTS_REFUSE_STORE"] = "Your starred items could not be read, so nothing changed."
L["ALERTS_REFUSE_FULL"] = "You have %d starred items here, the most kept. Unstar one first."
L["ALERTS_REFUSE_MARKETS"] = "Stars are kept on %d realms at most. Unstar everything on another first."
-- Said under the two boxes when the lower one is not below the upper one: "Alert below" and
-- "Alert above" are those boxes' labels (MARKET_ITEM_ALERT_BELOW, MARKET_ITEM_ALERT_ABOVE).
L["ALERTS_REFUSE_LINES"] = "Alert below must be lower than Alert above."
L["ALERTS_REFUSE_ITEM"] = "That item cannot be starred."
L["ALERT_TOAST_TITLE"] = "Price alert"
L["ALERT_TOAST_TITLE_MANY"] = "%d price alerts"
-- The note's line for "Alert below" (`%s` is that price, in coins): what the player asked to
-- buy at, now reached. ALERT_TOAST_OVER is the one for "Alert above".
L["ALERT_TOAST_YOUR_PRICE"] = "Your price: %s"
L["ALERT_TOAST_OVER"] = "Over %s"
L["ALERT_TOAST_MORE"] = "%d more"
L["ALERT_TOAST_SHOP"] = "Add to Shopping"
L["ALERT_TOAST_ADDED_TO"] = "Added to %s"
L["ALERT_TOAST_ADDED"] = "Added to Shopping"
-- The same note where a craft's long cooldown ended (Cooldowns.lua): a transmute, Mooncloth.
-- Its item stands under the title. _ON: whose cooldown it is, another of the player's
-- characters (`%s`). _SHOW opens that recipe in our window; where the bags lack its materials
-- _BANK stands there instead, or CRAFT_BOM_SHORT. _STOP is a small press at the right end:
-- it ends these notes for good. Its hover, and the card once it was pressed, say where they come
-- back ("Settings, Sections" is UI_NAV_SETTINGS and UI_SETTINGS_TAB_SECTIONS). Keep _SHOW and
-- _STOP short, and on no common word: they share a row, where "show" beside "show no more" reads
-- as one question about the notes; _SHOW may name the recipe instead ("To the recipe").
L["COOLDOWN_CARD_TITLE"] = "Cooldown ready"
L["COOLDOWN_CARD_TITLE_MANY"] = "%d cooldowns ready"
L["COOLDOWN_CARD_SHOW"] = "Show"
L["COOLDOWN_CARD_ON"] = "On %s"
L["COOLDOWN_CARD_BANK"] = "Materials in your bank"
L["COOLDOWN_CARD_STOP"] = "Stop these notes"
L["COOLDOWN_CARD_STOP_HINT"] = "Turn them back on in Settings, Sections."
L["PREF_GROUP_ALERTS"] = "Alerts"
L["PREF_ALERTS_LABEL"] = "Price alerts"
-- Settings' Price alerts switch and its hover: a note when a starred item's price crosses the
-- Alert below or Alert above figure set on its Market page (MARKET_ITEM_ALERT_BELOW/_ABOVE).
-- The switch's words stand whole on its row at the shipped window in every language: keep
-- them short. The hover says where the note shows (on screen) and where the two figures are
-- set; name them and the Market as this language's Market page names them.
L["PREF_ALERTS"] = "Show a note when a starred item hits its alert"
L["PREF_ALERTS_HINT"] = "Shows a note on screen when an item's price crosses the Alert below or Alert above you"
    .. " set on its Market page. The note makes no sound and writes nothing in chat."
-- Settings' switch for that note, under PREF_ALERTS, and its hover. As with PREF_ALERTS the
-- switch's words stand whole on one row.
L["PREF_COOLDOWNS_LABEL"] = "Cooldowns"
L["PREF_COOLDOWNS"] = "Show a note when a craft's cooldown ends"
L["PREF_COOLDOWNS_HINT"] = "For crafts that cool down for 20 hours or more, on all your characters."
-- The Market's Deals and Starred views and its item page (decisions 105 and 106).
L["MARKET_CHIP_BROWSE"] = "Browse"
L["MARKET_CHIP_DEALS"] = "Deals"
L["MARKET_CHIP_STARRED"] = "Starred"
L["MARKET_CHIP_DEALS_HINT"] = "Items you can buy at the min buyout and sell at auction or to a merchant for at least"
    .. " your minimum profit."
L["MARKET_SHOP_THESE"] = "Shop these"
L["MARKET_DETAILS"] = "Details"
L["MARKET_BACK"] = "Back"
L["MARKET_COL_PROFIT"] = "Profit"
L["MARKET_COL_PROFIT_HINT"] = "What one brings, less its min buyout."
L["MARKET_DEAL_FLIP"] = "Flip"
L["MARKET_DEAL_VENDOR"] = "Vendor"
L["MARKET_DEAL_FLIP_HINT"] = "Market value after the house's cut, less the min buyout."
L["MARKET_DEAL_VENDOR_HINT"] = "What a merchant pays, less the min buyout."
L["MARKET_DEAL_ONE_CHEAP"] = "one cheap listing"
-- The two tags' hovers: _ONE_CHEAP_HINT, a min buyout far below the item's usual price, whose
-- one listing may already be bought; _UNPROVEN_HINT (Retail), a vendor deal whose merchant price
-- no sale of this character's has confirmed, which Shop these adds only one of at a time ("Shop
-- these" is quoted as MARKET_SHOP_THESE is translated).
L["MARKET_DEAL_ONE_CHEAP_HINT"] = "One listing is far below the usual price and may already be gone."
L["MARKET_DEAL_UNPROVEN"] = "unconfirmed"
L["MARKET_DEAL_UNPROVEN_HINT"] = "Sell one to a merchant to confirm its vendor price. \"Shop these\" adds only one unconfirmed deal at a time."
L["MARKET_DEALS_READING"] = "Finding deals"
L["MARKET_DEALS_NONE_TITLE"] = "No deals right now"
L["MARKET_DEALS_NONE_PLAIN"] = "Nothing pays your minimum profit."
L["MARKET_DEALS_NONE"] = "Nothing pays your minimum profit of %s."
L["MARKET_DEALS_STALE_TITLE"] = "No fresh deals"
L["MARKET_DEALS_STALE"] = "Deals use prices from the last hour."
L["MARKET_DEALS_STALE_HOUSE"] = "Scan the auction house."
L["MARKET_DEALS_SCAN_TAB"] = "Go to Scan"
-- The band after Shop these left a picked unconfirmed vendor deal out (Retail): the deals list
-- takes one such deal until it is bought.
L["MARKET_SHOP_LEFT"] = "Left out: Shop these adds one unconfirmed deal at a time."
L["MARKET_STARRED_EMPTY_TITLE"] = "No starred items"
L["MARKET_STARRED_EMPTY"] = "Star an item from its row menu or its page."
L["MARKET_STAR"] = "Star"
L["MARKET_UNSTAR"] = "Unstar"
L["MARKET_DEALS_COUNT_ONE"] = "%s deal"
L["MARKET_DEALS_COUNT"] = "%s deals"
L["MARKET_DEALS_STALE_COUNT"] = "%s stale"
L["MARKET_DEALS_LIST_NAME"] = "Deals"
L["MARKET_ITEM_OWN_BUYOUT"] = "Your own min buyout"
L["MARKET_ITEM_VENDOR"] = "Vendor pays"
L["MARKET_ITEM_COST"] = "Average cost"
L["MARKET_ITEM_YOU"] = "you"
L["MARKET_ITEM_VERSIONS"] = "Your versions"
L["MARKET_ITEM_NO_PRICE"] = "no price"
L["MARKET_ITEM_ALERT_BELOW"] = "Alert below"
L["MARKET_ITEM_ALERT_ABOVE"] = "Alert above"
L["MARKET_ITEM_ALERT_SET"] = "Set"
L["MARKET_ITEM_ALERT_CLEAR"] = "Clear"
L["MARKET_ITEM_COPY_LINK"] = "Copy link"
L["MARKET_ITEM_SHARE"] = "Share"
L["MARKET_ITEM_SHARE_HINT"] = "Puts this item in your chat box for you to send."
L["MARKET_ITEM_SHARE_BUYOUT"] = "min buyout %s"
L["MARKET_ITEM_SHARE_MARKET"] = "market value %s"
-- Share on gear that comes in versions, opened with no version named: %s is the two figures above,
-- which are the lowest of any variant. Written into chat after the item's link, for strangers to read.
L["MARKET_ITEM_SHARE_ANY"] = "any variant: %s"
-- Why Share is greyed: only the player's own prices go into chat, never a guildmate's that the page
-- shows. _VARIANT: for the version of the item he linked ("of the Bear").
L["MARKET_ITEM_SHARE_NONE"] = "You have no price of your own for this item."
L["MARKET_ITEM_SHARE_NONE_VARIANT"] = "You have no price of your own for this variant."
L["MARKET_ITEM_KNOWN_BY"] = "Known by: %s"

-- Sales (SaleNotices.lua, MyAuctionsView.lua; Retail and WoW Forever). The sale line,
-- one a turn and at most 100 characters: SALE_LINE_ONE's `%d` is the units sold, its
-- first `%s` the item, its second the price each and its third what the sale brings
-- after the house's cut; SALE_LINE_MANY's `%d` is the sales and `%s` their net. The
-- SALE_DUE_* words are when sale gold reaches the mailbox ("in about 40 m"), and
-- UI_LAUNCHER_COMING's first `%s` is that gold, its second one of them.
L["SALE_LINE_ONE"] = "Sold %d %s at %s each, %s after the cut"
-- The same for one unit sold: the item, its price and what it brings after the house's cut.
L["SALE_LINE_SINGLE"] = "Sold %s for %s, %s after the cut"
-- Part or all of a stack sold and the game does not say how many: `%d` is the stack's size, then
-- the item and its price each.
L["SALE_LINE_UP_TO"] = "Sold up to %d %s at %s each"
L["SALE_LINE_MANY"] = "Sold %d auctions, %s after the cut"
-- Several sales in one turn with a stack among them, whose sum the addon cannot know.
L["SALE_LINE_COUNT"] = "Sold %d auctions"
L["SALE_DUE_IN"] = "in %s"
L["SALE_DUE_ABOUT"] = "in about %s"
L["SALE_DUE_NOW"] = "any moment"
L["PREF_CHAT_SALES_LABEL"] = "Sales"
L["PREF_CHAT_SALES"] = "Say in chat what sold and what came in the mail"
L["PREF_CHAT_SALES_HINT"] = "Sales only when the addon can tell the price."
-- Mail the game is about to delete (MailNotices.lua; Retail and WoW Forever): one chat line at login,
-- at most 100 characters. The first `%s` is a character's name, the second one of the three
-- MAIL_ENDS_WHEN words; the last two lines are for other characters whose mail goes after that one's.
-- PREF_CHAT_MAIL_ENDS is its switch in Settings, the _HINT that switch's hover.
L["MAIL_ENDS_ONE"] = "Mail on %s will be deleted %s."
L["MAIL_ENDS_TWO"] = "Mail on %s will be deleted %s, and soon on 1 more character."
L["MAIL_ENDS_MANY"] = "Mail on %s will be deleted %s, and soon on %d more characters."
L["MAIL_ENDS_WHEN_DAYS"] = "in %d days"
L["MAIL_ENDS_WHEN_DAY"] = "in 1 day"
L["MAIL_ENDS_WHEN_HOURS"] = "in less than a day"
L["PREF_CHAT_MAIL_ENDS_LABEL"] = "Mail"
L["PREF_CHAT_MAIL_ENDS"] = "Say at login when mail is about to be deleted"
L["PREF_CHAT_MAIL_ENDS_HINT"] = "For every character, as of its last visit to a mailbox."
L["UI_DASH_COMING_TITLE"] = "Gold on the way"
L["UI_DASH_COMING_TOTAL"] = "After the cut"
L["UI_DASH_COMING_SALES"] = "Sales"
L["UI_DASH_COMING_NEXT"] = "Next arrives"
L["UI_LAUNCHER_COMING"] = "Gold on the way: %s, next %s"
-- The minimap button's hover, between that gold and its click hints: how many of the player's
-- auctions are undercut; then a line a craft with a long cooldown, `%s (%s)` the item it makes
-- and the character ("Mooncloth (Bankalt): ready in 1 d 4 h", the last `%s` the time left), and
-- how many more crafts there are.
L["UI_LAUNCHER_UNDERCUT_ONE"] = "Undercut: 1 auction"
L["UI_LAUNCHER_UNDERCUT"] = "Undercut: %d auctions"
L["UI_LAUNCHER_COOLDOWN_READY"] = "%s (%s): ready"
L["UI_LAUNCHER_COOLDOWN_IN"] = "%s (%s): ready in %s"
L["UI_LAUNCHER_COOLDOWN_MORE"] = "+%d more"
L["UI_NAV_MY_AUCTIONS"] = "My auctions"
L["UI_NAV_HINT_MY_AUCTIONS"] = "Your listings as the auction house last showed them, and sale gold on its way."
L["MYAUC_EMPTY_TITLE"] = "No auctions read yet"
L["MYAUC_EMPTY"] = "Visit an auctioneer and your listings show here."
L["MYAUC_NONE_TITLE"] = "Nothing listed"
L["MYAUC_NONE"] = "As of your last visit to the auction house."
L["MYAUC_READ"] = "Read %s"
L["MYAUC_TIME_UP_TO"] = "up to %s"
-- My auctions, in the Time left column of an auction that sold: when its gold reaches the
-- mailbox (`%s` a time such as "40 m", "~40 m" where it is an estimate). Short, in a narrow cell.
L["MYAUC_GOLD_IN"] = "gold in %s"
-- Its Status column, beside the words Undercut, Lowest and Sold of the Auctioning tab: part of a
-- stack sold and the rest is still up; and an auction whose time ran out. A word or two.
L["MYAUC_SOME_SOLD"] = "Some sold"
L["MYAUC_ENDED"] = "Ended"
-- The hover of the My auctions row in the sidebar, over the number it carries.
L["MYAUC_BADGE"] = "%d auctions are undercut"
L["MYAUC_BADGE_ONE"] = "%d auction is undercut"
-- The depth at the house (decision 110, Retail and WoW Forever). TOOLTIP_SHOP_MAX: the item
-- tooltip's row for an item on one of the player's Shopping lists; its figure is that line's
-- max price, or "Any price". SHOP_STEP_*: the Shopping ladder, the band's rows as price steps:
-- four one-word marks in a narrow column (a bait run, the player's own units, a price past
-- the line's max price, a price the buy lane never buys at), then a step's hover sentences:
-- what a pick sets (`%s` the step's price), why a step takes no pick (`%d` a multiple), and
-- what its mark means. AUC_STEPS_LEAD and AUC_STEP_PICK: the Auctioning editor's price line,
-- a lead word before the steps a post price is picked from, and a step's hover (`%s` its
-- price, `%d` how many are listed there).
L["TOOLTIP_SHOP_MAX"] = "your max price each"
L["SHOP_STEP_BAIT"] = "Bait"
L["SHOP_STEP_YOURS"] = "Yours"
L["SHOP_STEP_OVER"] = "Over max"
L["SHOP_STEP_HELD"] = "Held"
L["SHOP_STEP_PICK"] = "Buy up to %s each."
L["SHOP_STEP_OVER_TIP"] = "Over your max price; type a higher one to buy here."
L["SHOP_STEP_FAR_HELD"] = "Over %d times your in-game price; type it as your max price to buy here."
L["SHOP_STEP_FAR_LISTED"] = "Over %d times the cheapest listed; type it as your max price to buy here."
L["SHOP_STEP_NOTHING"] = "Nothing here to buy."
L["SHOP_STEP_BAIT_TIP"] = "A few units far under the next price."
L["SHOP_STEP_YOURS_TIP"] = "%d of them are yours."
L["AUC_STEPS_LEAD"] = "Match"
-- The count on each of those steps, beside its price inside the press: how many units are
-- listed at that price on the auction house, never the stack the player posts. Keep it short:
-- two or three steps share the line. A step only the player's own units stand at shows
-- SHOP_STEP_YOURS in its place.
L["AUC_STEP_UNITS"] = "%d listed"
L["AUC_STEP_PICK"] = "Post at %s each, matching %d listed."

-- ── Bank worth and guild prices ─────────────────────────────────────────────
-- The bank's worth (Bags.lua, Retail and WoW Forever): the line under the bank window, as
-- BAG_TOTAL_LABEL is the bag line's; `%s` is the figure. Keep the bag label's join.
L["BAG_BANK_TOTAL_LABEL"] = "BootyBayBroker · bank value: %s"
-- The bank line's hover title, above its auction and vendor parts.
L["BAG_BANK_HOVER_TITLE"] = "Bank value"
-- The bag line switch's hover (Preferences.lua), after PREF_BAGS_HINT, where the bank line
-- is drawn too.
L["PREF_BAGS_HINT_BANK"] = "Another under the bank window: what the items in your bank would sell for."
-- The guild price lane's switch on the Settings page (Preferences.lua): what the player gets
-- from it, named plainly. PREF_PEERS stays its hover title.
L["PREF_PEERS_PRICES"] = "Prices from your guild's scans"
-- The Ledger's Profit view (Retail and WoW Forever): one week's or month's profit from this
-- character's own sales, each matched to what its units cost. "the cut" is the auction house's
-- share of a sale; "Watch" and "Deals" name the addon's Watch tab and its Deals mode; "Game's
-- window" is the game's own auction house window; a "deposit" is what posting an auction
-- costs. UI_PROFIT_SHARE_LINE goes in the chat box for the player to send and must stay under
-- 100 characters with the longest date span and gold figure: keep it as short as the English.
L["UI_PROFIT_CHIP"] = "Profit"
L["UI_PROFIT_WEEK"] = "This week"
L["UI_PROFIT_LAST_WEEK"] = "Last week"
L["UI_PROFIT_MONTH"] = "This month"
L["UI_PROFIT_LAST_MONTH"] = "Last month"
L["UI_PROFIT_SHARE"] = "Share"
L["UI_PROFIT_SHARE_TIP"] = "Puts this line in your chat box to send."
L["UI_PROFIT_SHARE_NO_CHAT"] = "Open your chat box, then press again."
L["UI_PROFIT_SHARE_NOTHING"] = "No sale matched to a cost in this period."
L["UI_PROFIT_TILE_PROFIT"] = "Profit"
L["UI_PROFIT_TILE_SPENT"] = "Spent"
L["UI_PROFIT_TILE_CUT"] = "House's cut"
L["UI_PROFIT_TILE_GAINS"] = "Gains"
L["UI_PROFIT_RETURN"] = "%s return"
L["UI_PROFIT_NO_COST"] = "No cost on record"
L["UI_PROFIT_PURCHASES_ONE"] = "%d purchase"
L["UI_PROFIT_PURCHASES"] = "%d purchases"
L["UI_PROFIT_DEPOSITS"] = "Deposits %s"
L["UI_PROFIT_DEPOSITS_BACK"] = "Deposits back %s"
L["UI_PROFIT_LOSSES_ONE"] = "%d loss"
L["UI_PROFIT_LOSSES"] = "%d losses"
L["UI_PROFIT_TIP_PROFIT"] = "Sales after the cut, less what the units sold cost you."
L["UI_PROFIT_TIP_GAINS"] = "Items that sold for more than they cost you; losses sold for less."
L["UI_PROFIT_TIP_UNMATCHED"] = "Not counted: %s from units with no cost on record."
-- The Profit tile's hover, last: how many units (%d) went with no sale (used, destroyed,
-- mailed or traded away), so they book no profit.
L["UI_PROFIT_TIP_USED"] = "Units gone with no sale: %d"
L["UI_PROFIT_EMPTY_TITLE"] = "No sales in this period"
L["UI_PROFIT_EMPTY"] = "Your sales show here, matched to what the items cost you."
L["UI_PROFIT_META_ONE"] = "%s · %d sale"
L["UI_PROFIT_META_MANY"] = "%s · %d sales"
-- Where rows have left the Ledger and it holds the period only from a later day: the meta
-- line above (%s, the span and its sales) and that day (%s, as UI_DASH_DATE_* writes it).
L["UI_PROFIT_META_FROM"] = "%s · records from %s"
L["UI_PROFIT_SPAN"] = "%s – %s"
L["UI_PROFIT_SHARE_LINE"] = "BootyBayBroker · %s: %s profit, %s return"
L["UI_PROFIT_SHARE_LINE_PLAIN"] = "BootyBayBroker · %s: %s profit"
L["UI_PROFIT_COL_SOLD"] = "Sold"
L["UI_PROFIT_COL_FROM"] = "From"
L["UI_PROFIT_COL_BROUGHT"] = "Brought"
L["UI_PROFIT_COL_COST"] = "Cost"
L["UI_PROFIT_COL_PROFIT"] = "Profit"
L["UI_PROFIT_COL_RETURN"] = "Return"
L["UI_PROFIT_FROM_MORE"] = "%s +%d"
L["UI_PROFIT_FROM_SHOPPING"] = "Shopping"
L["UI_PROFIT_FROM_WATCH"] = "Watch"
L["UI_PROFIT_FROM_WATCH_DEALS"] = "Watch deals"
L["UI_PROFIT_FROM_MARKET_DEALS"] = "Market deals"
L["UI_PROFIT_FROM_HOUSE"] = "Auction house"
L["UI_PROFIT_FROM_FRAME"] = "Game's window"
L["UI_PROFIT_FROM_VENDOR"] = "Merchant"
L["UI_PROFIT_FROM_CRAFTED"] = "Crafted"
L["UI_PROFIT_FROM_LOOTED"] = "Looted"
L["UI_PROFIT_FROM_MAILED"] = "Mailed in"
L["UI_PROFIT_FROM_UNPRICED"] = "Bought, no price"
L["UI_PROFIT_FROM_NONE"] = "No record"

-- The Recipes tab's Known list (Crafting.lua, Retail and WoW Forever): the head of the column
-- that shows each recipe's profit per craft as a percent of its cost per craft, and its hover.
L["CRAFT_COL_MARGIN"] = "Margin"
L["CRAFT_COL_MARGIN_HINT"] = "Profit each as a share of cost each."
-- A margin as a percent (CraftOverview.lua): %s is the whole number in the client's grouping,
-- with its minus where it is a loss ("34", "-12", "1,250"); "%%" is one percent sign.
L["CRAFT_MARGIN_PERCENT"] = "%s%%"
-- The overview band over the Recipes tab's Known list (UI/CraftOverviewBand.lua): how many of
-- the listed recipes with a profit figure make more than they cost (the first %d) of how many
-- have one (the second %d), and the middle of their margins (%s, "34%"); the bare form where none
-- has a margin. Then the head of the five recipes that make the most each, and the band's hover.
L["CRAFT_OVERVIEW_HEAD"] = "%d of %d pay · median margin %s"
L["CRAFT_OVERVIEW_HEAD_BARE"] = "%d of %d pay"
L["CRAFT_OVERVIEW_BEST"] = "Best"
-- Beside each of those recipes and its profit: about how many of its product sell a day, %s the tooltip's
-- own estimate ("~38", "<1"). As short as the English: up to five stand on a line.
L["CRAFT_OVERVIEW_SOLD"] = "%s/day"
L["CRAFT_OVERVIEW_HINT"] = "Of the listed recipes with a profit figure, how many make more than they cost. Margin is profit each over cost each."

-- The Market's Shop these (UI/MarketFrames.lua), said on the band: a picked deal left out
-- because the player's deals list already holds an unconfirmed vendor deal not yet bought
-- (Retail), and every picked deal gone from the Deals view when the press came.
L["MARKET_SHOP_LEFT_HELD"] = "Left out: your deals list already holds one unconfirmed deal."
L["MARKET_SHOP_GONE"] = "No longer a deal."
-- The price alert toast (UI/AlertToast.lua) after its press, where a list already held the
-- item: %s is that list's name. Nothing was written to it.
L["ALERT_TOAST_ALREADY_ON"] = "Already on %s"
-- The merchant dock's callout over a sold WoW Forever version judged by its item's figure
-- (VendorHistory.lua): %s the piece, %d its count, %s that figure, which is any variant's.
L["VENDOR_WARN_WORTH_AUCTION_ANY_VARIANT"] = "%s ×%d: %s at auction, any variant"
-- Where a desktop app never signed in wrote its policy (a sequence, no generation and no lane
-- key): /bbb status, the scan verdict, a refused scan or Black Market read and the Scan tab's
-- hover. The wait is the player's sign-in, not a sync. No trailing period, like
-- STATUS_POLICY_UNWRITTEN beside which it stands.
L["STATUS_POLICY_NOT_SIGNED_IN"] = "The desktop app has not been signed in yet; sign in to it, then /reload"
-- The Leveling page's materials head, its hover while no material is selected: the title over
-- the names of the items the player priced apart that the route in view does not use.
L["CRAFT_LEVEL_BASIS_OFF_ROUTE"] = "Changed, not on this route"
-- The Materials tab's detail where character sync is off or no desktop app is in use: the game
-- itself counts this character's banks, so the line says they hold none and names the places
-- this list still does not count.
L["CRAFT_NEEDS_BANK_ONLY"] = "None in your banks. This list does not count your mail or other characters."
-- The focused row's listing where its reading passed a bait listing (AUC_BAIT_PASSED follows):
-- the first price past it, which is not the lowest, then the reading's age. As
-- AUC_SOURCE_LIVE_UNDERCUT_BAIT says "next listing": the listing above the bait.
L["AUC_SOURCE_LISTING_AT"] = "next listing %s · %s"
-- The offer line (AUC_OFFER_LINE, AUC_OFFER_LINE_AT) where its reading passed a bait listing
-- (PREF_SELL_BAIT_LABEL's word): the next listing above it, as AUC_SOURCE_LISTING_AT says it,
-- with and without the undercut taken off, always followed by the units skipped
-- (AUC_BAIT_PASSED); and where the listing it matches is the player's own (AUC_SOURCE_LIVE_OWN_AT).
L["AUC_SOURCE_OFFER_LISTING"] = "no market value to compare with · next listing %s, less your %s undercut · %s"
L["AUC_SOURCE_OFFER_LISTING_AT"] = "no market value to compare with · next listing %s · %s"
L["AUC_SOURCE_OFFER_OWN_AT"] = "no market value to compare with · your listing %s · %s"
-- A bag row's min price where it is the vendor's price the house's whole silver lifted to a
-- post that earns more than the vendor pays after the cut: the figure is named as the vendor
-- price rounded up to whole silver, never as a min price the player set. The skip line with
-- and without the reading's age and beside the next listing (as AUC_SKIP_FIGURES,
-- AUC_SKIP_FIGURES_AGED and AUC_SKIP_NEXT), the
-- waiting row's line (as AUC_HELD_UNDER_MIN), and the row's cell (as AUC_SOURCE_BELOW_FLOOR).
L["AUC_SKIP_VENDOR_SILVER"] = "lowest listing %s · vendor price rounded up to %s"
L["AUC_SKIP_VENDOR_SILVER_AGED"] = "lowest listing %s · %s · vendor price rounded up to %s"
L["AUC_SKIP_VENDOR_SILVER_NEXT"] = "lowest listing %s · vendor price rounded up to %s · next listing %s"
L["AUC_HELD_UNDER_VENDOR_SILVER"] = "min buyout %s · %s · vendor price rounded up to %s"
L["AUC_SOURCE_BELOW_VENDOR_SILVER"] = "under the vendor price in whole silver"
-- The Dashboard's item value chart (UI/ViewDashboard.lua, Retail and WoW Forever), the line
-- under its time labels: each point is the items valued at the prices open at that hour or day.
L["UI_DASH_VALUE_PRICED_THEN"] = "Each point is what the items were worth at that time's prices."
-- Beside it on "All characters" where a character not played since stands at its last
-- recorded value (Dashboard.lua keeps it with no time limit, as the Item value tile does).
L["UI_DASH_VALUE_CARRY"] = "A character counts at its last recorded item value until it is played again."
-- The chart's sentence before any value has been recorded.
L["UI_DASH_VALUE_NO_HISTORY"] = "No item value recorded yet: it is kept hour by hour from now on."
-- The chart's hover on the hour or day a character is first counted: %s the character's name.
L["UI_DASH_VALUE_JOINS_ONE"] = "%s's items added"
-- The same for several characters at once: %s the first name, %d how many more.
L["UI_DASH_VALUE_JOINS_MANY"] = "Items added for %s and %d more"
-- Under the chart wherever such a line is drawn.
L["UI_DASH_VALUE_RULES"] = "A vertical line marks where a character's items are first counted."
-- The hover's clauses on one hour's value, joined (AUC_STATUS_JOIN): no bank reading yet,
L["UI_DASH_VALUE_NO_BANK"] = "Bank not read yet"
-- a mailbox never read or read in part,
L["UI_DASH_VALUE_NO_MAIL"] = "Mailbox not fully read"
-- an item held that no price reached,
L["UI_DASH_VALUE_SOME_UNPRICED"] = "Some items have no price"
-- and a value taken because prices arrived, with no item moved since the last one.
L["UI_DASH_VALUE_REPRICED"] = "New prices arrived"
-- Why the chart keeps nothing while BootyBayBroker Data (WoW Forever's optional price addon)
-- prices the items: its prices are never saved, so no total priced from them is either. The
-- reason comes first: without it the line reads as a fault.
L["UI_DASH_VALUE_NOT_KEPT"] = "Prices from BootyBayBroker Data are not saved, so no item value is kept while they price your items."
-- The Item value hover's last line on Retail and WoW Forever (bound: soulbound or account-bound):
-- such an item counts at what a vendor pays, or at what disenchanting it brings where that is
-- known and more.
L["UI_DASH_VALUE_BOUND"] = "Bound items count at vendor price, or at their disenchant value where that is known and higher."
-- The bag and bank value hover's third figure, beside BAG_HOVER_AUCTION and BAG_HOVER_VENDOR:
-- what the bound items counted disenchanted bring.
L["BAG_HOVER_DISENCHANT"] = "Disenchant"
-- Shopping's editor, beside a deals line's max price: the Market's Shop these wrote it, from the
-- market value after the house's cut less the player's minimum profit.
L["SHOP_CAP_BASIS_DEAL"] = "from a deal"
-- The Scan tab's title while it reads page by page (UI_DOCK_SCAN_STATE_WALKED once it has).
L["UI_DOCK_SCAN_STATE_WALKING"] = "Reading page by page"
-- The Scan tab's line under UI_DOCK_SCAN_STATE_WALKED when a page-by-page read ended because the
-- whole-market scan is allowed again (%s ITEM_COUNT's phrase). The first two sentences are
-- UI_DOCK_SCAN_WALK_DONE's; the last says the player may scan the whole market again, which
-- starts only when they press Scan now.
L["UI_DOCK_SCAN_WALK_HANDED_BACK"] = "Read %s. Your tooltips show their min buyout beside the prices you already have. You can scan the whole market again."
-- The chat line a "Skip this item in every task" press prints where no realm can be read yet:
-- the skip holds until logout and is saved only once the realm reads that session.
L["LOGISTICS_SKIP_SESSION"] = "Skipped for this session; it is saved once this realm can be read."
-- `/bbb logistics allow <name>` where no realm can be read yet (%s is the name as typed): the
-- name may be offered until logout and is saved only once the realm reads that session.
L["CMD_LOGISTICS_ALLOW_SESSION"] = "%s may be offered as a mail recipient this session; it is saved once this realm can be read."
-- A bag row's figure held to a max price the vendor floor raised over the player's own: on
-- Retail and WoW Forever the least price that, once the auction house takes its cut, still
-- brings what a vendor pays: "vendor price plus AH cut", the vendor's price with the auction
-- house's cut (CRAFT_FIELD_CUT) added on top, so it reads higher than the vendor's price. On the
-- line: the max price was raised to that figure (the player's own stood under it, and is never
-- named as this one), and a higher listing's price came down to it. The row's cell with the
-- reading's age (as AUC_SOURCE_CEILING; as short as AUC_SOURCE_FLOOR_HELD), and its line (as
-- AUC_SOURCE_CEILING_HELD). Then the skip line where that price, rounded up to a whole silver,
-- stands over the player's max price (as AUC_SKIP_OVER_MAX): the rounded price, then the max
-- price. Last, the cell and the line where the figure is the vendor's price
-- itself, with no cut (the Classic clients).
L["AUC_SOURCE_VENDOR_CUT"] = "vendor price plus AH cut · %s"
L["AUC_SOURCE_VENDOR_HELD"] = "max price raised to vendor price plus AH cut"
L["AUC_SOURCE_OVER_MAX_VENDOR_SILVER"] = "this house posts whole silver · vendor price plus AH cut rounds up to %s, over your max price %s"
L["AUC_SOURCE_VENDOR_PRICE"] = "vendor price · %s"
L["AUC_SOURCE_VENDOR_PRICE_HELD"] = "held to vendor price"
-- A bag row's figure held UP to a min price the vendor's price set (Retail and WoW Forever),
-- where the listing less the undercut fell under it: the cell on a house that posts whole
-- silver, where the figure is the vendor's price plus the cut lifted to a whole silver (as
-- AUC_SOURCE_VENDOR_CUT); then the line on a house that takes copper and on one that posts
-- whole silver ("raised to": the price went up to it). Last, the bar's sentence after "Your move:" over a row skipped under that min price, or with it over
-- the max price, where it is the vendor's price in whole silver (as AUC_STATE_BELOW_FLOOR and
-- AUC_STATE_OVER_MAX): "the min price" is the one "Use min price" (AUC_EDIT_ACCEPT_FLOOR)
-- takes as the player's price.
L["AUC_SOURCE_VENDOR_CUT_SILVER"] = "vendor price plus AH cut, in whole silver · %s"
L["AUC_SOURCE_VENDOR_RAISED"] = "raised to vendor price plus cut"
L["AUC_SOURCE_VENDOR_RAISED_SILVER"] = "raised to vendor price plus AH cut, in whole silver"
L["UI_GUIDED_AUC_VENDOR_MIN"] = "use the min price, set by the vendor price, or type a price."

-- ── Key binding (Bindings.xml) ──────────────────────────────────────────────
--
-- GLOBALS, not L entries: the client reads these names off _G to label the rows in
-- Game Menu -> Key Bindings, and nothing in the addon reads them. Each translation
-- assigns the same globals on its own client; nothing outside the locale files
-- assigns any of them.
_G.BINDING_HEADER_BOOTYBAYBROKER = "BootyBayBroker"
_G.BINDING_NAME_BBB_TOGGLE_WINDOW = "Toggle the BootyBayBroker window"
-- The second row: a key that presses the auction bar's Buy next, Post or
-- Cancel next ("button" is the press on the bar under the BootyBayBroker tab).
_G.BINDING_NAME_BBB_PRESS_AUCTION_BAR = "Press the auction bar's button"
