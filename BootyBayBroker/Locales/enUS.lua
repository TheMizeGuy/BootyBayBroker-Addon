-- The English strings, which every translation loads after and overwrites. A new key goes into all
-- seven translations in the same change, and the comment above it is all a translator gets. A
-- translation keeps the `%` conversions in the English order, which WoW cannot change, and each
-- value's leading and trailing spaces, which join it to other text. No value carries an indent.

local _, BBB = ...

BBB.L = BBB.L or {}
local L = BBB.L

-- The item tooltip's price rows: a label on the left, its figure on the right. "each" is the price
-- of one item, not of a stack ("je Stück", "por unidad", "à l'unité"). Lower case, because the
-- addon raises the first letter where a label opens a row.
L["TOOLTIP_LABEL"] = "min buyout each"
L["TOOLTIP_MARKET_LABEL"] = "market value each"
-- For an item with several variants: the figure is the lowest of any of them, not the hovered
-- one's.
L["TOOLTIP_MARKET_LABEL_ANY_VARIANT"] = "market value each, any variant"
-- WoW Forever, where no price is held for the hovered variant of a weapon or armor piece ("of the
-- Bear"). "this variant" stands on the left, also after TOOLTIP_SELL_AUCTION, and "no price" on the
-- right; it does not say whether the variant is listed. Keep all three short: the tooltip is
-- narrow.
L["TOOLTIP_VARIANT_UNPRICED_LABEL"] = "this variant"
L["TOOLTIP_VARIANT_UNPRICED"] = "no price"
L["TOOLTIP_ANY_VARIANT_MIN_BUYOUT"] = "min buyout each, any variant"
-- Under the first price row over a stack: the price of the whole stack stands on its right. %d is
-- the stack's size. Keep it short.
L["TOOLTIP_STACK_TOTAL"] = "stack of %d"
-- TOOLTIP_WINDOW_SOON ends the tooltip's last row in the last half hour before prices expire; %s is
-- the time left ("12 m"). In TOOLTIP_DELIVERY_AGED %s is an age ("2 h ago", "just now"). Say
-- "updated", never "priced": the age is when listings were read, not when anything sold.
L["TOOLTIP_WINDOW_SOON"] = "prices end in %s"
L["TOOLTIP_DELIVERY_AGED"] = "updated %s"
-- The age of a price from the player's own auction house scan. Keep "updated" here too.
L["TOOLTIP_SCAN_AGED"] = "your scan · updated %s"
-- WoW Forever's age of one item's price; %s is a span ("3 d 2 h"). "updated", never "scanned": the
-- price need not come from a scan. "age unknown" also ends the tooltip after the addon's name.
L["TOOLTIP_FOREVER_ITEM_AGE"] = "updated %s ago"
L["TOOLTIP_FOREVER_ITEM_AGE_UNKNOWN"] = "age unknown"
-- The same age under a minute old, then the three forms for the player's own scan.
L["TOOLTIP_FOREVER_ITEM_AGE_JUST_NOW"] = "updated just now"
L["TOOLTIP_FOREVER_SCAN_ITEM_AGE"] = "your scan · %s ago"
L["TOOLTIP_FOREVER_SCAN_ITEM_AGE_UNKNOWN"] = "your scan · age unknown"
L["TOOLTIP_FOREVER_SCAN_ITEM_AGE_JUST_NOW"] = "your scan · just now"
-- The market value's own age, where the min buyout above it is from the player's scan. %s is a
-- whole age phrase ("updated 2 d ago", "age unknown").
L["TOOLTIP_MARKET_AGED"] = "market value · %s"
-- WoW Forever, for an item the newest scan did not list. In TOOLTIP_LAST_SEEN %s is money, so the
-- phrase must read whole before a figure ("last seen 4g 50s"). In the _AGED keys %s is an age ("3 d
-- ago"): _SEEN is when a scan saw it, _YOU_SAW when the player looked at the listing himself, so
-- the two never use the same words.
L["TOOLTIP_LAST_SEEN"] = "last seen %s"
L["TOOLTIP_SEEN_AGED"] = "seen %s"
L["TOOLTIP_YOU_SAW_AGED"] = "you saw it %s"
L["TOOLTIP_NOT_IN_NEWEST_SCAN"] = "not in the newest scan"
-- Retail and WoW Forever: labels with a figure on the right. "est." marks an estimate, never a
-- count of sales. _RANGE holds the estimate, then the low and high ends of its range ("120
-- (80-200)"). TOOLTIP_CHANGE_* stand beside a signed percentage ("+4.2%"). Keep them short.
L["TOOLTIP_SOLD_PER_DAY"] = "est. sold per day"
L["TOOLTIP_SOLD_PER_DAY_RANGE"] = "%s (%s-%s)"
L["TOOLTIP_CHANGE_1D"] = "price change, 24 hours"
L["TOOLTIP_CHANGE_3D"] = "price change, 3 days"
L["TOOLTIP_CHANGE_7D"] = "price change, 7 days"
-- The age of the two rows above where no market value row is drawn. %s is a whole age phrase
-- ("updated 2 h ago").
L["TOOLTIP_TREND_AGED"] = "sales and trend · %s"
-- One age for the market value and the two rows above. Use the words of TOOLTIP_MARKET_AGED and
-- TOOLTIP_TREND_AGED, in that order.
L["TOOLTIP_MARKET_TREND_AGED"] = "market value, sales and trend · %s"
-- How many auctions list the item, never how many units. %s is a grouped count ("1,240"). Lower
-- case and short.
L["TOOLTIP_AUCTIONS_ONE"] = "1 auction"
L["TOOLTIP_AUCTIONS"] = "%s auctions"
-- What to do with a stack in the player's bags, on the tooltip's first row (Retail and WoW
-- Forever): _AUCTION where the player's Bag highlight rule would mark it, followed by the price
-- row's label ("Auction it · min buyout each"); _VENDOR, on a row of its own with what he pays for the
-- stack at its right and AUC_SOURCE_VENDOR_MORE_CUT behind that ("16s · a vendor pays more after the cut"),
-- where a vendor pays more than its auction figures bring after the house's cut; over a soulbound piece
-- the sum alone. Short imperatives; _VENDOR is the Auctioning row's AUC_ROW_VENDOR, so use that
-- translation. Where none of them is said of an item the player keeps, BAG_SPACE_KEEP stands on that
-- row alone.
L["TOOLTIP_SELL_AUCTION"] = "Auction it"
L["TOOLTIP_SELL_VENDOR"] = "Vendor it"
-- Behind that sum over grey goods the auction house would bring a little more for, too little to be
-- worth listing: %s how much more, coins, for the whole stack after the house's cut. Such a stack's row
-- in the post list says it too, under "Price from", there in letters ("95c").
L["TOOLTIP_SELL_VENDOR_LITTLE"] = "only %s more at auction"
-- WoW Forever, for a character who can disenchant. _SELL_DISENCHANT is the third of those words,
-- on a row of its own with TOOLTIP_ABOUT at its right ("about 14s 20c", what the materials bring on
-- average after the house's cut; %s is money in coin icons). TOOLTIP_DISENCHANT is the label of the
-- same figure where another word stands or none does, an age behind it at times ("disenchant · 3 h
-- ago"), and in the Bag space list the source of a figure, where "vendor price" stands for others: what
-- the piece gives, never advice, so not the words of _SELL_DISENCHANT. Use the game's own word for
-- disenchanting. _SELL_DISENCHANT is also such a piece's word in the post list's State column, beside
-- AUC_ROW_VENDOR: keep it short.
L["TOOLTIP_SELL_DISENCHANT"] = "Disenchant it"
L["TOOLTIP_ABOUT"] = "about %s"
L["TOOLTIP_DISENCHANT"] = "disenchant"
-- An item a merchant sells without limit for less than the min buyout; his price for one is on the
-- right. Not "vendor", which on this tooltip is where the player sells. Also where such a line names
-- who sells an item (TRAVEL_SELLS) and the game has not named him yet: "A merchant sells it ·
-- Stormwind City · 120 yd".
L["TOOLTIP_MERCHANT"] = "a merchant sells it"
-- One tooltip line, joined by " · ": who else of the player's characters holds the item, and this
-- one's bank ("40 on Bankalt · 28 in your bank"). The %s are a count, a character's name and, in
-- _AGED, when he was last played ("6 d ago"). Keep them short.
L["TOOLTIP_WHO_HOLDS"] = "%s on %s"
L["TOOLTIP_WHO_HOLDS_AGED"] = "%s on %s, %s"
L["TOOLTIP_WHO_BANK"] = "%s in your bank"
-- Rows a held Shift adds to the tooltip. _KEY and _KEYS name the keys, as PREF_TOOLTIP_KEY_SHIFT
-- and _ALT do. _AUCTION: what the stack brings after the auction house's cut. _AMOUNT: the least
-- and most of a material that disenchanting gives. _COST: %s is money, the materials for one.
-- _PAID: what the character paid on average for one.
L["TOOLTIP_DETAIL_AUCTION"] = "auction, after the cut"
L["TOOLTIP_DETAIL_VENDOR"] = "vendor"
L["TOOLTIP_DETAIL_AMOUNT"] = "%d to %d"
L["TOOLTIP_DETAIL_COST"] = "costs %s each to make"
L["TOOLTIP_DETAIL_PAID"] = "you paid, each"
L["TOOLTIP_DETAIL_KEY"] = "Shift"
L["TOOLTIP_DETAIL_KEYS"] = "Shift+Alt"
-- WoW Forever: the tooltip's list of an item's variants, a label on the left and a figure on the
-- right; keep them short. Use one word for "variant" everywhere. In _THIS (the hovered one) and
-- _MARKET (its figure is the market value) %s is the variant's name ("of the Bear"). In _FOLDED the
-- %d are how many are shown and how many there are, and %s is the key to hold. _UNNAMED stands
-- where the game gives no name.
L["TOOLTIP_VARIANT_THIS"] = "%s · this one"
L["TOOLTIP_VARIANT_MARKET"] = "%s · market value"
L["TOOLTIP_VARIANTS_FOLDED"] = "%d of %d variants · hold %s for all"
L["TOOLTIP_VARIANT_UNNAMED"] = "unnamed variant"
-- Units of an age ("3 d 2 h"), used only where the game does not publish its own
-- `DAY_ONELETTER_ABBR` and siblings. Each value is that locale's client string, character for
-- character.
L["TIME_UNIT_DAYS"] = "%d d"
L["TIME_UNIT_HOURS"] = "%d h"
L["TIME_UNIT_MINUTES"] = "%d m"
L["TIME_UNIT_SECONDS"] = "%d s"
-- %s is a span in the units above ("3 h", "3 d 2 h"). Put it where your language does ("vor %s",
-- "il y a %s", "%s назад").
L["UI_AGE_AGO"] = "%s ago"
-- A price's source (UI_SOURCE_*, or a name the player gave), then its age.
L["UI_SOURCE_AGE"] = "%s · %s"
-- Where a task list's price came from, shown only inside UI_SOURCE_AGE, so lower case. "your price"
-- is one the player set.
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
-- Once a session in chat, when the prices a player was seeing run out; %s is the realm. _RENEWABLE
-- is for players whose own scan is the only source, so only it mentions scanning. Never suggest
-- that prices can be bought or that they last for good.
L["TOOLTIP_WINDOW_CLOSED"] = "Your in-game prices for %s have ended."
L["TOOLTIP_WINDOW_CLOSED_RENEWABLE"] = "Your in-game prices for %s have ended; scan again to bring them back."
-- The same where the desktop app delivers prices: they return with its next delivery, so it names
-- no scan.
L["TOOLTIP_WINDOW_CLOSED_DELIVERED"] = "Your in-game prices for %s have ended until the desktop app's next delivery."
-- The age where nobody knows when the market was read: %s is how long ago the prices arrived ("2 h
-- ago"). "delivered", never "updated".
L["TOOLTIP_DELIVERY_FETCHED_AGED"] = "delivered %s"

-- On the bag window. %s is money, or BAG_NONE_PRICED_* where nothing carried has a price, so the
-- label must read well before either. "value", not "worth" or "total": it is an estimate for the
-- carried bags, without the bank. Keep the " · " after the full name: on the narrow backpack the
-- line breaks there.
L["BAG_TOTAL_LABEL"] = "BootyBayBroker · bag value: %s"
-- Added to the line above when some carried items have no price. %d counts different items, not
-- slots or units. Keep the leading space and the parentheses. "unpriced", never "worthless".
L["BAG_UNPRICED_ONE"] = " (%d item unpriced)"
L["BAG_UNPRICED_MANY"] = " (%d items unpriced)"
-- The same count after the figure on the two-line backpack ("48g 20s 0c · 3 unpriced"), one form
-- for every number. Keep the leading " · ".
L["BAG_UNPRICED_SHORT"] = " · %d unpriced"
-- Stands in BAG_TOTAL_LABEL when none of the carried items has a price. %d counts different items
-- an auction house could list.
L["BAG_NONE_PRICED_ONE"] = "no price for %d item"
L["BAG_NONE_PRICED_MANY"] = "no prices for %d items"
-- Added to the bag line when its oldest price is over a day old; %s is that age ("5 d 2 h ago").
-- Keep the leading " · ".
L["BAG_OLDEST_PRICE"] = " · oldest price %s"
-- The bag value line's hover: a title, then two labels with money on the right. "Auction house" is
-- the part counted at auction prices, "Vendor" the part counted at what a vendor pays. Keep both
-- labels short.
L["BAG_HOVER_TITLE"] = "Bag value"
-- The title where a click opens the Bag space window; use the translation of BAG_SPACE_TITLE.
L["BAG_HOVER_OPEN"] = "Click: open Bag space"
L["BAG_HOVER_AUCTION"] = "Auction house"
L["BAG_HOVER_VENDOR"] = "Vendor"
-- %d counts different items, not slots.
L["BAG_HOVER_VENDOR_ONLY_ONE"] = "%d item has no auction price here and is counted at vendor price."
L["BAG_HOVER_VENDOR_ONLY_MANY"] = "%d items have no auction price here and are counted at vendor price."
-- Names of highlight profiles, drawn in a dropdown, so keep them short. "Default" names the first
-- until the player renames it; %d is a later one's place in the list.
L["BAG_HIGHLIGHT_PROFILE_DEFAULT"] = "Default"
L["BAG_HIGHLIGHT_PROFILE_NUMBERED"] = "Profile %d"
-- Both %s are money, for all the player carries of an item together. The auction house's cut
-- belongs to the second amount only.
L["BAG_HIGHLIGHT_RULE"] = "Marks items that would sell at auction for at least %s in total, and for at least %s more than a vendor pays, after the auction house's cut."
-- The hover of the tick box beside the bag value: a title, then BAG_HIGHLIGHT_RULE, then this label
-- before the name of the profile in use.
L["BAG_HIGHLIGHT_TICK_TITLE"] = "Highlight items worth auctioning"
L["BAG_HIGHLIGHT_TICK_PROFILE"] = "Profile"
-- Why a change to the profiles did not happen, drawn under the control. %d is how many may be kept.
L["BAG_HIGHLIGHT_UNREADABLE"] = "Your bag settings could not be read. Nothing was changed. Type /reload, then try again."
L["BAG_HIGHLIGHT_NAME_REFUSED"] = "A profile needs a name. Nothing was changed."
L["BAG_HIGHLIGHT_NAME_TAKEN"] = "Another profile already has that name. Nothing was changed."
L["BAG_HIGHLIGHT_FULL"] = "You can keep %d profiles. Delete one to add another."
L["BAG_HIGHLIGHT_LAST"] = "This is your only profile, so it cannot be deleted."
L["BAG_HIGHLIGHT_MISSING"] = "That profile no longer exists."

-- Classic's auction house tab. The caption has to fit beside the game's own three.
L["AH_TAB_LABEL"] = "BootyBayBroker"
L["AH_TAB_TITLE"] = "BootyBayBroker"
L["AH_TAB_SYNC"] = "Sync now"
-- In place of "Sync now" on an install without the desktop app: the press reloads, which writes the
-- scan to disk.
L["AH_TAB_SAVE"] = "Save now"
L["AH_TAB_SCAN"] = "Scan now"

-- ── The panel body ──────────────────────────────────────────────────────────

L["AH_TAB_STATE_OK"] = "Collection is on for this realm"
-- The same line where this client's scans are shared. It means the sharing, not whether scans start
-- by themselves, which the line below it says. No full stop.
L["AH_TAB_STATE_SCANS_ON"] = "Auction scan sharing: on for this realm"
-- Small headings over the Status view's two columns.
L["AH_TAB_HEAD_HOUSE"] = "This auction house"
L["AH_TAB_HEAD_ACCOUNT"] = "Your account"
-- In place of the lines above at a neutral (goblin) auction house.
L["AH_TAB_NEUTRAL"] = "Neutral auction house: its market is its own, so it is not scanned."
    .. " Scan at your faction's auction house."

-- Keep "saved": a scan that ran but kept nothing does not count here.
L["AH_TAB_LAST_SCAN"] = "Last saved scan: %s"

-- Use the same words for "automatic auction scanning" as /bbb autoscan and the help list.
L["AH_TAB_AUTOSCAN_ON"] = "automatic auction scanning: on"
L["AH_TAB_AUTOSCAN_OFF"] = "automatic auction scanning: off"
-- A check box for the same switch.
L["AH_TAB_AUTOSCAN_BOX"] = "Scan automatically when the auction house opens"
-- Added to the check box's words while scanning is not allowed. "nothing is scanned" uses the same
-- words as CMD_AUTOSCAN_NO_CONSENT.
L["AH_TAB_AUTOSCAN_IDLE"] = " (nothing is scanned yet)"

-- States, not instructions. Use the words that /bbb tooltip and /bbb status use for them.
L["AH_TAB_TOOLTIP_ON"] = "Tooltip prices: on"
L["AH_TAB_TOOLTIP_OFF"] = "Tooltip prices: off"
-- Added to the line above: the command that changes it.
L["AH_TAB_TOOLTIP_CMD"] = " (/bbb tooltip)"

-- The panel's last line: a data key, the game version's code ("tbc", "mists") and the addon's
-- version.
L["AH_TAB_IDENTITY"] = "%s · %s · v%s"

-- Hovers of the two buttons, under their captions; whole sentences.
L["AH_TAB_SYNC_TIP"] = "Saves your collected data by reloading your interface."
L["AH_TAB_SCAN_TIP"] = "Reads this auction house's listings from the top down. Leave the"
    .. " window open and let it work: closing the auction house cuts the scan short."

-- AH_TAB_SCAN_LINE wraps the parts below, joined with " · ", so each part must stand alone; the
-- numbers come grouped ("1,204"). The whole line may hold 71 characters: it does not wrap.
-- AH_TAB_IDLE_AUTO and AH_TAB_IDLE_PRESS must fit one row too.
L["AH_TAB_SCAN_LINE"] = "Scanning: %s"
L["AH_TAB_SCAN_PAGE"] = "page %d"
L["AH_TAB_SCAN_OF"] = "%s of %s listings"
L["AH_TAB_SCAN_OF_ONE"] = "%s of %s listing"
L["AH_TAB_SCAN_SEEN"] = "%s listings so far"
L["AH_TAB_SCAN_SEEN_ONE"] = "%s listing so far"
L["AH_TAB_SCAN_EMPTY"] = "no listings to read"
L["AH_TAB_SCAN_WAIT"] = "waiting for the auction house to answer"
-- Shown where the percentage would sit at 0%. Keep "this visit": a continued scan also holds pages
-- from an earlier one.
L["AH_TAB_SCAN_VISIT"] = "%s listings this visit"
L["AH_TAB_SCAN_VISIT_ONE"] = "%s listing this visit"
-- At most about 39 characters, or the longest line around it passes 71. "at once" tells why the
-- counter stands still: one request for everything.
L["AH_TAB_SCAN_DOWNLOAD"] = "asking for the whole listing at once"
L["AH_TAB_SCAN_SHORT"] = "bbb scan: |cffffd100%d%%|r"
-- The short form in the auction house's header: a count where the percentage would be 0. Keep the
-- gold (`|cffffd100` to `|r`) around the figure in both.
L["AH_TAB_SCAN_SHORT_COUNT"] = "bbb scan: |cffffd100%s|r"
-- Three ASCII dots, not "…": some client fonts lack that character. "bbb" is the slash command.
L["AH_TAB_SCAN_BUSY"] = "bbb scanning..."
-- The header while another addon's search is running: say "paused" and name no culprit.
L["AH_TAB_SCAN_SHORT_YIELD"] = "bbb scan: |cffffd100%d%%|r paused"
L["AH_TAB_SCAN_BUSY_YIELD"] = "bbb scan paused"

-- ── Shared sentences (Core.lua) ─────────────────────────────────────────────
--
-- Each value is also the fallback in the method that reads it; change both together.

-- No full stop: it is joined into longer lines.
L["STATUS_NOT_SCANNABLE"] = "This realm's auction house is not scannable by this addon version"

-- Say "unknown", never 0, where the records cannot be read.
L["STATUS_CHARACTERS_UNKNOWN"] = "characters tracked: unknown"
L["STATUS_CHARACTERS_TRACKED"] = "characters tracked: %d"
-- The same line without the desktop app, which keeps only each character's gold. It counts the game
-- version being played.
L["STATUS_CHARACTERS_GOLD_RECORDED_ONE"] = "gold recorded on this computer for 1 character on this game version"
L["STATUS_CHARACTERS_GOLD_RECORDED"] = "gold recorded on this computer for %d characters on this game version"
-- Added to the count above; %s is money, or a dash where it cannot be read.
L["STATUS_CHARACTERS_GOLD"] = " · this character: %s"
-- Units of money written as text ("12g 34s 56c"), used where the game publishes none. Use the
-- letters of your language's client (deDE "G", "S", "K"; frFR "o", "a", "c"; ruRU "з", "с", "м").
L["MONEY_GOLD_SYMBOL"] = "g"
L["MONEY_SILVER_SYMBOL"] = "s"
L["MONEY_COPPER_SYMBOL"] = "c"
-- Added to the character count, so it is clear why it does not grow. Use the words of
-- CMD_CHAR_SYNC_OFF.
L["STATUS_CHARACTERS_CLOSED"] = " · character sync is off in the desktop app"
-- The same where only gold is recorded. "Track gold on this computer" is the desktop app's switch:
-- keep it in English.
L["STATUS_CHARACTERS_GOLD_TRACKING_OFF"] = " · Track gold on this computer is off in the"
    .. " desktop app"

-- Why scans are not shared. No full stop, and a capital first: each opens a line.
L["STATUS_SCAN_UNSUPPORTED"] = "Auction scan sharing is not available for this game version or region"
-- The desktop app is signed out, not linked or waiting at its first screen, and the game cannot
-- tell which. So say "open the app and follow its prompts", never "enable" something: there is no
-- switch.
L["STATUS_SCAN_SHARING_OFF"] = "Auction scans are not collected; open the BootyBayBroker desktop app and follow its prompts, then /reload"

-- An addon manager replaced AppData.lua; nothing is lost, and the app writes it again at its next
-- sync. No full stop; CMD_CHAR_POLICY_UNWRITTEN is the same sentence with one.
L["STATUS_POLICY_UNWRITTEN"] = "The desktop app has not written its settings to this install yet (an addon manager may"
    .. " have replaced AppData.lua); /reload after the desktop app's next sync"

-- %s is a grouped number ("1,204").
L["STATUS_LISTING_ONE"] = "%s listing"
L["STATUS_LISTING_MANY"] = "%s listings"

-- The game writes saved data only at /reload, logout and quit.
L["SCANMSG_SYNC_HINT"] = "/reload or log out to sync."

-- In chat after a scan: how many listings (STATUS_LISTING_*), then SCANMSG_CHAT_SAVE.
L["SCANMSG_CAPTURE_COMPLETE"] = "Scan complete: %s. %s"
L["SCANMSG_CAPTURE_STOPPED"] = "Scan stopped early: %s. %s"
-- The same with how much of this auction house was read: `%d%%` is a number and the percent sign.
L["SCANMSG_CAPTURE_STOPPED_SHARE"] = "Scan stopped early: %s, %d%% of this house. %s"
L["SCANMSG_CAPTURE_STOPPED_SHARE_SMALL"] = "Scan stopped early: %s, under 1%% of this house. %s"
-- The listings read (STATUS_LISTING_*), then how many items the game never loaded (ITEM_COUNT),
-- then SCANMSG_CHAT_SAVE.
L["SCANMSG_CAPTURE_ITEMS_UNREAD"] = "Scan read %s, priced all but %s the game did not load. %s"
-- The same three on Retail and WoW Forever. Keep it to one chat line.
L["SCANMSG_CAPTURE_ITEMS_UNLOADED"] = "Scan read %s; %s the game did not load. %s"
-- The same lines where nothing has to be saved, then the one for the scan that brings a realm its
-- first prices.
L["SCANMSG_CAPTURE_KEPT"] = "Scan complete: %s."
L["SCANMSG_CAPTURE_ITEMS_KEPT"] = "Scan read %s; the game did not load %s."
L["SCANMSG_CAPTURE_PRICED"] = "Scan complete: item tooltips now show prices."
-- Ends the lines above.
L["SCANMSG_CHAT_SAVE"] = "/reload to save."
-- On Retail and WoW Forever. Never say that the game saves by itself.
L["SCANMSG_CHAT_SAVE_LOGOUT"] = "/reload or log out to save."
-- After UI_DOCK_SCAN_PRICED on a Retail scan. "Battle pets" is the game's own term.
L["SCANMSG_CAPTURE_VARIANTS_UNPRICED"] = "Scans price gear and battle pets only on an exact match."

-- "never" means nothing was ever stored; "unknown" means the time cannot be read. Keep the two
-- apart.
L["STATUS_AGE_NEVER"] = "never"
L["STATUS_AGE_UNKNOWN"] = "unknown"
L["STATUS_AGE_JUST_NOW"] = "just now"

-- Why nothing is collected at all; each opens a line. "Collection" is the word of AH_TAB_STATE_OK.
L["STATUS_COLLECTION_TEST_REALM"] = "Test realm: nothing is collected"
L["STATUS_COLLECTION_REGION_UNKNOWN"] = "Couldn't tell this realm's region: nothing is collected"
L["STATUS_COLLECTION_SHARING_OFF"] = "Collection is off; open the BootyBayBroker desktop app and follow its prompts, then /reload"
-- Say "game version or region", as STATUS_SCAN_UNSUPPORTED does: the same region may work on
-- another game version.
L["STATUS_COLLECTION_REGION_UNSUPPORTED"] = "Uploads: not available for this game version or region"
-- While the desktop app does not say that it carries them.
L["STATUS_COLLECTION_FOREVER_HARDCORE"] = "Uploads: not available on WoW Forever hardcore realms yet"

-- How the last scan ended: a status line, no full stop. %s is a listing count (STATUS_LISTING_*).
L["OUTCOME_KEPT_BETTER"] = "scan not saved: your larger recent scan is kept"
L["OUTCOME_NO_SERVER_TIME"] = "scan finished but not saved: the game did not report the server time"
L["OUTCOME_IDENTITY"] = "scan not saved: your realm or faction could not be read"
-- WoW Forever. At most 70 characters: the panel's line does not wrap.
L["OUTCOME_RULESET"] = "scan finished but not saved: could not tell if the realm is hardcore"
L["OUTCOME_NO_ROWS"] = "scan stopped: no listings were read"
-- %s is a listing count, which may be one: say "none usable", not "none of them".
L["OUTCOME_NOTHING_USABLE"] = "scan stopped: %s read, none usable"
-- It is about the scan and says nothing of the auction house.
L["OUTCOME_SWEEP_FAILED"] = "scan failed: nothing was saved"
L["OUTCOME_COMPLETE"] = "scan complete: %s captured"
-- The listings read, then how many items (ITEM_COUNT) have no price because the game never loaded
-- them.
L["OUTCOME_ITEMS_UNREAD"] = "scan read %s, priced all but %s the game did not load"
-- "captured" is the same verb as in the counted lines below.
L["OUTCOME_NOTHING_NEW_RESUMABLE"] = "scan stopped early: nothing new captured; it carries on next visit"
L["OUTCOME_NOTHING_NEW"] = "scan stopped early: nothing new captured"
-- Only _RESUMABLE may promise that the scan carries on.
L["OUTCOME_STOPPED_RESUMABLE"] = "scan stopped early: %s captured; it carries on next visit"
L["OUTCOME_STOPPED"] = "scan stopped early: %s captured"

-- ── The scanner's chat lines (Scanner.lua) ──────────────────────────────────
--
-- Whole sentences with a full stop. The panel's limit of 71 characters does not apply.

-- Closing the auction house ends a page-by-page scan, so that line asks for the window to stay
-- open.
L["SCANMSG_START_FULL"] = "Reading the whole auction house…"
L["SCANMSG_START_PAGED"] = "Reading the auction house page by page. Leave the window open."
-- %d counts pages from 1.
L["SCANMSG_RESUME_PAGE"] = "Resuming scan at page %d…"

-- Only SCANMSG_THROTTLE_BUSY may advise waiting: that block lifts by itself.
L["SCANMSG_NEEDS_AUCTION_HOUSE"] = "Open the auction house first. A scan reads the auctioneer's listing."
-- The goblin houses (Booty Bay, Gadgetzan, Everlook), shared by both factions.
L["SCANMSG_NEUTRAL_HOUSE"] = "Neutral auction houses are not scanned: use your faction's."
-- WoW Forever, where such a house is scanned as a market of its own and does not price the
-- tooltips.
L["SCANMSG_NEUTRAL_HOUSE_KEYED"] = "This is a neutral auction house. Its scan is saved"
    .. " separately from your faction's."
-- WoW Forever: the house may be a neutral one, so it is not scanned. One chat line, in the words of
-- UI_DOCK_SCAN_NEUTRAL_UPDATE for the faction's house.
L["SCANMSG_UNIDENTIFIED_HOUSE"] = "Can't tell which auction house this is. Use your faction's."
L["SCANMSG_ALREADY_RUNNING"] = "A scan is already running. It will report when it finishes."
L["SCANMSG_THROTTLE_BUSY"] = "Can't query the auction house right now. Wait a few seconds."
L["SCANMSG_QUERY_REFUSED"] = "The game refused the auction-house query. Try /reload."

-- Two different states: an empty answer, and no answer at all. Only the second is worth trying
-- again.
L["SCANMSG_EMPTY"] = "Scan finished: no listings (the auction house is empty or not ready)."
L["SCANMSG_NO_ANSWER"] = "The auction house never answered."
L["SCANMSG_ANSWER_TIMEOUT"] = "No listings arrived in two minutes, so the scan was cancelled."
-- Retail and WoW Forever wait five minutes.
L["SCANMSG_ANSWER_TIMEOUT_LONG"] = "No listings arrived in five minutes, so the scan was cancelled."
-- Retail, where a scan counts only when every listing was read. It suggests no retry: the next scan
-- has to wait.
L["SCANMSG_LIST_GONE"] = "The auction house stopped answering, so the scan priced nothing."
-- The game allows one such scan every 15 minutes for the whole account. Write both times with the
-- same short unit.
L["SCANMSG_REPLICATE_WAIT"] = "One whole-market scan every 15 min: the next in %d min."
-- The scan has not finished: it goes on another way.
L["SCANMSG_GETALL_FALLBACK"] = "The full download read nothing; reading the auction house page by page instead."

-- A scan that was read but not saved; %s is a listing count (STATUS_LISTING_*). SCANMSG_RULESET and
-- SCANMSG_RULESET_BARE use the words of OUTCOME_RULESET after the colon.
L["SCANMSG_KEPT_BETTER"] = "Scan read %s; your larger recent scan is kept."
L["SCANMSG_NO_CLOCK"] = "Not saved: the game gave no server time (%s read)."
L["SCANMSG_UNRESOLVED_IDENTITY"] = "Not saved: realm or faction could not be read (%s read)."
L["SCANMSG_RULESET"] = "Not saved: could not tell if the realm is hardcore (%s read)."
L["SCANMSG_RULESET_BARE"] = "Not saved: could not tell if the realm is hardcore."
L["SCANMSG_NO_WHOLE_ITEM"] = "No item was read in full; your last saved scan is kept."

L["SCANMSG_LIST_CHANGED"] = "The auction list changed, so nothing was saved."
L["SCANMSG_SCAN_FAILED"] = "Scan failed, so nothing was saved."

-- In place of AH_TAB_SCAN_LINE while another search is running. The addon does not know whose it
-- is, so name nobody.
L["AH_TAB_SCAN_YIELD"] = "Another search is running: %s"
-- Fills the %s above while there are no numbers yet.
L["AH_TAB_SCAN_YIELD_WAIT"] = "the scan carries on by itself"

-- Two more in place of AH_TAB_SCAN_LINE. _THROTTLE uses the opening words of SCANMSG_THROTTLE_BUSY;
-- _CONTINUE means the counts include an earlier visit.
L["AH_TAB_SCAN_THROTTLE"] = "Can't query the auction house: %s"
L["AH_TAB_SCAN_CONTINUE"] = "Continuing an earlier scan: %s"
-- Fill the %s of those lines while there are no numbers: the answer is being read, or the listing
-- began again.
L["AH_TAB_SCAN_READING"] = "reading what the auction house sent"
L["AH_TAB_SCAN_RESTARTED"] = "starting the listing again"

-- ── The auction tab (AuctionTab.lua) ────────────────────────────────────────

L["AH_TAB_TAB_TIP"] = "This addon's collection status and auction scan controls"

L["AH_TAB_SCAN_TIP_BUSY"] = "A scan is already running."
-- The scan button while a page-by-page scan runs: its caption, its hover, and the reason shown
-- while the pause waits for the current page.
L["AH_TAB_PAUSE"] = "Pause scan"
L["AH_TAB_PAUSE_TIP"] = "Stops the market scan for this visit so your own searches can run. Press Scan now to carry on."
L["AH_TAB_PAUSE_PENDING"] = "Pausing once the page in hand is read."
-- Title and sentence over the shopping and auctioning bars while a scan keeps their searches
-- waiting. The hint follows where the player can pause it.
L["AH_SWEEP_TITLE"] = "Market scan running"
L["AH_SWEEP_WAITS"] = "Your searches start when it finishes."
-- Retail and WoW Forever, where the searches start long before the scan ends, so name no end. "it"
-- is the scan in the title.
L["AH_SWEEP_WAITS_FOR_IT"] = "Your searches wait for it."
L["AH_SWEEP_PAUSE_HINT"] = "Pause it to search now; it carries on next visit."
L["AH_TAB_SYNC_TIP_RUNNING"] = "A scan is running. Reloading now ends it."
-- Why the button is greyed. The same words as CMD_SYNC_COMBAT.
L["AH_TAB_SYNC_TIP_COMBAT"] = "Not while you're in combat."

-- In the panel's scan row while no scan has run.
L["AH_TAB_IDLE_AUTO"] = "No scan yet this visit. The automatic scan starts on its own."
L["AH_TAB_IDLE_PRESS"] = "Press Scan now to read this auction house."
L["AH_TAB_IDLE_MANUAL"] = "The automatic scan is off. Press Scan now to read this auction house."

-- After a scan has ended; each names its button (AH_TAB_SYNC, AH_TAB_SAVE).
L["AH_TAB_SYNC_HINT"] = "Press Sync now to write it to disk."
L["AH_TAB_SAVE_HINT"] = "Press Save now to write it to disk."
-- What a scan does for the player, in the words of UI_DOCK_SCAN_REWARD_FOREVER. Prices from the
-- desktop app need no scan, so do not say that prices depend on one.
L["AH_TAB_SCAN_REWARD"] = "When a scan finishes, your item tooltips and bags show this"
    .. " realm's prices right away."

-- %s is a count of auctions (CMD_CHAR_LISTINGS_*), never a price.
L["AH_TAB_AUCTIONS_HELD"] = "Your auctions: %s"
L["AH_TAB_AUCTIONS"] = "Your auctions: %d stored"
-- How many realms' Black Markets were seen. "Black Market" is that auction house's name in the
-- game.
L["AH_TAB_BMAH_ONE"] = "Black Market: %d market"
L["AH_TAB_BMAH"] = "Black Market: %d markets"

-- Also the hover of the press UI_DASH_STATUS_APP on an item's page in the Market.
L["AH_TAB_APP_SOURCE"] = "The desktop app is at bootybaybroker.com"
-- On a Mac, where the app does not run. Promise no Mac version.
L["AH_TAB_APP_SOURCE_MAC"] = "The desktop app runs on Windows"
L["AH_TAB_APP_VERSION"] = "desktop app v%s"
-- The Sync now button's caption while a scan runs; keep it short.
L["AH_TAB_SYNC_RUNNING"] = "Reload (ends scan)"
-- ── The slash commands (Core.lua) ───────────────────────────────────────────

-- The addon's version, the game version's name ("MoP Classic") and the realm.
L["CMD_STATUS_IDENTITY"] = "v%s · %s · realm %s"
-- %s lists the names that /bbb tasks adapters prints.
L["CMD_STATUS_RELEASE_OFF"] = "switched off for this addon release: %s"
-- A fact, not an instruction. The addon was updated while the game was running.
L["CMD_STATUS_FILES_NEWER"] = "Files on disk v%s; this session read v%s"
L["CMD_STATUS_HOST_SKIN_MATCHING"] = "Matching EllesmereUI's look"
-- A game version the addon does not know: its code, then the client's interface number. "interface"
-- is the game's word for it.
L["GAME_VERSION_UNMAPPED"] = "%s (interface %s)"
-- The game's product name; translate it only if your market has its own.
L["GAME_VERSION_FOREVER"] = "WoW Forever"
-- Product names; translate one only if your market has its own.
L["GAME_VERSION_RETAIL"] = "Retail"
L["GAME_VERSION_CLASSIC_ERA"] = "Classic Era"
L["GAME_VERSION_TBC"] = "TBC Anniversary"
L["GAME_VERSION_MISTS"] = "MoP Classic"
-- Keep "saved", as in AH_TAB_LAST_SCAN.
L["CMD_STATUS_LAST_SCAN"] = "last saved scan: %s"
-- The game threw the saved data away because the file was too large. Keep the cause and the remedy,
-- and blame neither the scan nor the player.
L["CMD_STATUS_SCAN_TOO_LARGE"] = "last saved scan was too large to reload — scan again"
-- %d is a percentage.
L["CMD_STATUS_SCANNING"] = "scanning now"
L["CMD_STATUS_SCANNING_SHARE"] = "scanning now — %d%%"
-- Name no culprit, as in AH_TAB_SCAN_YIELD.
L["CMD_STATUS_YIELDED"] = "another search is running"
-- Keep "read as": it is how the addon judged each search, not who made it.
L["CMD_STATUS_YIELD_STATS"] = "other searches seen: %d read as a person, %d as an addon"
-- The last visit to the auction house. The parts are joined with " · ", so each must stand alone.
L["CMD_STATUS_VISIT_SECONDS"] = "last visit: %d s"
-- For a visit whose end was never seen. Keep the colon: the parts after it are the counts.
L["CMD_STATUS_VISIT_OPEN"] = "this visit so far:"
L["CMD_STATUS_VISIT_PAGE"] = "%d page"
L["CMD_STATUS_VISIT_PAGES"] = "%d pages"
-- %s is one of the words below: what became of the whole-market download.
L["CMD_STATUS_VISIT_DOWNLOAD"] = "download: %s"
L["CMD_STATUS_DOWNLOAD_WAITING"] = "waiting"
L["CMD_STATUS_DOWNLOAD_LANDED"] = "landed"
L["CMD_STATUS_DOWNLOAD_NO_ANSWER"] = "not answered"
L["CMD_STATUS_DOWNLOAD_UNCHANGED"] = "not answered"
L["CMD_STATUS_DOWNLOAD_LATE"] = "arrived too late"
-- Another search took over while the addon was waiting.
L["CMD_STATUS_DOWNLOAD_INTERRUPTED"] = "interrupted"
L["CMD_STATUS_DOWNLOAD_NOT_OFFERED"] = "not offered"
L["CMD_STATUS_DOWNLOAD_OFF"] = "off"
-- The last whole-market scan: %s is one of the words below.
L["CMD_STATUS_REPLICATE_LAST"] = "last scan: %s"
L["CMD_STATUS_REPLICATE_LAST_UNNAMED"] = "last scan"
L["CMD_STATUS_REPLICATE_RUNNING"] = "in progress"
L["CMD_STATUS_REPLICATE_COMPLETE"] = "complete"
L["CMD_STATUS_REPLICATE_INCOMPLETE"] = "incomplete"
L["CMD_STATUS_REPLICATE_NO_ANSWER"] = "not answered"
-- The house answered with no listings, so never "complete".
L["CMD_STATUS_REPLICATE_EMPTY"] = "empty answer"
L["CMD_STATUS_REPLICATE_NOT_SENT"] = "not sent"
L["CMD_STATUS_REPLICATE_NOT_SAVED"] = "not saved"
L["CMD_STATUS_REPLICATE_ROWS_OF"] = "%s of %s listings"
-- Listings read (STATUS_LISTING_MANY), then how many of them the desktop app uploads where that is
-- fewer.
L["CMD_STATUS_REPLICATE_READ"] = "%s read"
L["CMD_STATUS_REPLICATE_SHARED"] = "%s in the shared copy"

-- "not this one": also shown on a realm of these games in a region without prices.
L["CMD_STATUS_PRICES_NO_LANE"] = "in-game prices: delivered on supported Retail, TBC, MoP Classic, SoD and WoW Forever realms, not this one"
-- The same segment on a WoW Forever hardcore realm where no scan can run either, which the
-- sentence above would list as served. Worded as STATUS_COLLECTION_FOREVER_HARDCORE is.
L["CMD_STATUS_PRICES_FOREVER_HARDCORE"] = "in-game prices: not available on WoW Forever hardcore realms yet"
-- No prices are loaded. _NONE is for an install without the desktop app, _NONE_DELIVERED for one
-- with it, and _NONE_SHUT, further down, where neither can help. Prices from the app are read only
-- at a reload, so _NONE_DELIVERED must keep /reload.
L["CMD_STATUS_PRICES_NONE"] = "in-game prices: none yet. Scan this auction"
    .. " house to get them right away"
L["CMD_STATUS_PRICES_NONE_DELIVERED"] = "in-game prices: none right now — the desktop"
    .. " app delivers them; /reload picks them up"
-- Where a delivery also loads without a reload.
L["CMD_STATUS_PRICES_NONE_DELIVERED_LIVE"] = "in-game prices: none right now; the desktop app"
    .. " delivers them, and they load on their own within minutes, or at once on /reload"
-- A realm the desktop app has not seen for a while: it learns of this login only at the next
-- /reload or logout.
L["CMD_STATUS_PRICES_NONE_AFTER_RELOAD"] = "in-game prices: none yet; the desktop app delivers this realm's prices within the hour after your next /reload or logout"
-- The same for a Classic realm. Promise no time.
L["CMD_STATUS_PRICES_NONE_AFTER_FLUSH"] = "in-game prices: none yet; the desktop app delivers"
    .. " this realm's prices after your next /reload or logout"
L["CMD_STATUS_PRICES_NONE_SHUT"] = "in-game prices: none right now"
-- The realm (with the faction on Classic), then the time left.
L["CMD_STATUS_PRICES_OPEN"] = "in-game prices: %s for another %s"
-- WoW Forever's prices do not expire, so there is no time left here. %s is the realm.
L["CMD_STATUS_PRICES_CONTINUOUS"] = "in-game prices: %s, delivered"
L["CMD_STATUS_PRICES_SCAN_CONTINUOUS"] = "in-game prices: %s from your own scan"
-- The realm, then how old the newest price is ("10 m ago"). The whole line stays within 150
-- characters.
L["CMD_STATUS_PRICES_CONTINUOUS_AGED"] = "in-game prices: %s, delivered, newest %s"
-- The same for prices from the addon BootyBayBroker Data; keep that name. Never "delivered".
L["CMD_STATUS_PRICES_PACKAGED"] = "in-game prices: %s, from BootyBayBroker Data"
L["CMD_STATUS_PRICES_PACKAGED_AGED"] = "in-game prices: %s, from BootyBayBroker Data, newest %s"
-- The realm, then the time left. "from your own scan" is what this line is for.
L["CMD_STATUS_PRICES_SCAN"] = "in-game prices: %s from your own scan for another %s"
-- The realm, the name of the guild or group member who shared the scan, then the time left.
L["CMD_STATUS_PRICES_PEER"] = "in-game prices: %s from %s's scan for another %s"
L["CMD_STATUS_PRICES_PEER_OPEN"] = "in-game prices: %s from %s's scan"
-- The price row on a market no delivery reaches but the player's own sweep prices
-- (Constants.lua LocalSweepOnlyMarket: plain Classic Era, Hardcore Era, and WoW Forever's
-- hardcore realms while the desktop app does not carry them), when no sweep is pricing it
-- now. It replaces CMD_STATUS_PRICES_NO_LANE there, which would say the realm has no price
-- at all. Names no data source and no website.
L["CMD_STATUS_PRICES_OWN_SCANS"] = "in-game prices: only from your own scans on this realm. Scan here to get them right away"
-- WoW Forever in Korea and Taiwan while the website does not serve them. "None" is the prices.
L["CMD_STATUS_PRICES_OWN_SCANS_FOREVER_REGION"] = "in-game prices: from your own scans only — none are delivered in this region yet"
-- Added to a /bbb status line, which holds 150 characters, so keep them short. _EMPTY must keep
-- /reload: a delivery is read only then.
L["CMD_STATUS_PRICES_EMPTY"] = " — none loaded until your next /reload"
-- The same where a delivery also loads without a reload. "They" is the prices.
L["CMD_STATUS_PRICES_EMPTY_LIVE"] = " — none loaded yet. They load within minutes, or at once"
    .. " on /reload"
L["CMD_STATUS_PRICES_UNREADABLE"] = " — this install's tooltip preference is unreadable"
L["CMD_STATUS_PRICES_HIDDEN"] = " — the tooltip price line is hidden — /bbb tooltip"
L["CMD_STATUS_PRICES_REVOKED"] = " — delivered while you were signed in"
-- The same about the bag value line, or about both. Use the words of CMD_TOOLTIP_* and CMD_BAGS_*.
-- An unreadable setting names no command, because the command cannot help. Within 150 characters
-- for the whole line.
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

-- When gold and bags were last read from the game: %s is an age ("2 h ago"), "never" or "unknown",
-- so "read" is past tense. Keep it short.
L["CMD_STATUS_LAST_CAPTURE"] = "gold and bags read: %s"
L["CMD_STATUS_BMAH_ONE"] = "Black Market: %d market"
L["CMD_STATUS_BMAH_MANY"] = "Black Market: %d markets"

-- ── The desktop app's settings, refused ─────────────────────────────────────
--
-- %s is one of the reasons below. "version stamp" is the settings' order number, which tells which
-- of two is newer.
L["CMD_STATUS_POLICY_REFUSED"] = "desktop app settings refused: %s"
L["CMD_STATUS_POLICY_REFUSED_UNREADABLE"] = "they could not be read"
L["CMD_STATUS_POLICY_REFUSED_STAMP_UNREADABLE"] = "their version stamp could not be read"
L["CMD_STATUS_POLICY_REFUSED_RECORD_DAMAGED"] = "the saved record of earlier settings is damaged"
L["CMD_STATUS_POLICY_REFUSED_UNSTAMPED"] = "they carry no version stamp, and earlier ones did"
L["CMD_STATUS_POLICY_REFUSED_OLDER"] = "they are older than settings already accepted"
L["CMD_STATUS_POLICY_REFUSED_CONFLICT"] = "they differ from settings already accepted with the same stamp"
L["CMD_STATUS_POLICY_REFUSED_UNNAMED"] = "for a reason this addon cannot name"

-- ── Saved data: its size, and what was dropped ──────────────────────────────
--
-- The game cannot load a file past a certain size, so the addon trims it at logout. `%d%%` is how
-- full it is.
L["CMD_STATUS_SV_BUDGET"] = "saved data at logout: %d%% of the size the game can safely load"
-- Beside the line above: this character's own saved file.
L["CMD_STATUS_SV_CHAR_FILE"] = "this character's file: %d%%"
L["CMD_STATUS_SV_EVICTED"] = "last logout dropped %s"
L["CMD_STATUS_SV_BREACH"] = "still over the safe line (%s of %s)"
L["CMD_STATUS_SV_FAULT"] = "the saved-data check failed at last logout"
-- Older scans dropped to make room: the market, its listings and how long ago.
L["CMD_STATUS_LAST_EVICTION"] = "scan dropped for room: %s, %s, %s"
L["CMD_STATUS_LAST_EVICTIONS"] = "%d scans dropped for room, last %s, %s, %s"
-- What was dropped, joined by SV_DROPPED_AND into CMD_STATUS_SV_EVICTED. The %s are the market and
-- its listings.
L["SV_DROPPED_SCAN"] = "1 scan (%s, %s)"
L["SV_DROPPED_SCAN_BARE"] = "1 scan"
L["SV_DROPPED_SCANS"] = "%d scans"
L["SV_DROPPED_NAME_LIST"] = "1 item-name list"
L["SV_DROPPED_NAME_LISTS"] = "%d item-name lists"
-- What was last read in a character's mailbox; opening it again brings it back.
L["SV_DROPPED_MAIL"] = "1 mailbox reading"
L["SV_DROPPED_MAILS"] = "%d mailbox readings"
L["SV_DROPPED_AND"] = " and "
-- In chat at login.
L["SV_BUDGET_LOGIN_EVICTED"] = "Saved data was trimmed at your last logout. See /bbb status."
L["SV_BUDGET_LOGIN_BREACH"] = "Saved data is still too large after trimming. See /bbb status."
L["SV_BUDGET_LOGIN_FAULT"] = "The saved-data check failed at your last logout. See /bbb status."
-- Printed once, at the first login without the desktop app. _PRESS names the button
-- UI_DOCK_SCAN_NOW. _WINDOW is for a realm where a scan would not price tooltips, so it promises no
-- price.
L["LOGIN_NOTE_SCAN_OPENS"] = "Open the auction house once to price your tooltips; /bbb opens the"
    .. " window."
-- _SCAN_OPENS on Retail and WoW Forever (FirstOpen.lua): the player waits at the auction house
-- until the scan is over, since leaving sooner can lose it, and is told how long that takes.
L["LOGIN_NOTE_SCAN_WAIT"] = "Open the auction house and wait about a minute: a scan prices your tooltips. /bbb opens the window."
L["LOGIN_NOTE_SCAN_PRESS"] = "Press Scan now at the auction house to price your tooltips; /bbb"
    .. " opens the window."
L["LOGIN_NOTE_WINDOW"] = "Type /bbb to open the window."
-- Parts of the /bbb status scan line.
L["CMD_STATUS_NEUTRAL_HOUSE"] = "neutral auction house — not scanned"
L["CMD_STATUS_NEUTRAL_HOUSE_KEYED"] = "neutral auction house — scanned as its own market"
-- "unresolved" are listings the game could not name; the %s in brackets are item numbers.
L["CMD_STATUS_UNIDENTIFIED_HOUSE"] = "auction house not identified — not scanned"
L["CMD_STATUS_REPLICATE_UNRESOLVED"] = "%s unresolved"
L["CMD_STATUS_REPLICATE_UNRESOLVED_ITEMS"] = "%s unresolved (items %s)"
L["CMD_STATUS_REPLICATE_UNRESOLVED_MORE"] = "%s unresolved (items %s and %d more)"
-- What the addon is doing about the player's own auctions.
L["CMD_STATUS_OWNED_ASKER_WAITING"] = "your auctions: waiting for the auction house"
L["CMD_STATUS_OWNED_ASKER_REFRESHING"] = "your auctions: refreshing"
L["CMD_STATUS_OWNED_ASKER_CHECKING"] = "your auctions: checking a recent change"

-- ── The command list ────────────────────────────────────────────────────────
--
-- %s is what the player typed. Keep it in single quotes: the tests cannot read an escaped double
-- quote here.
L["CMD_UNKNOWN"] = "'%s' isn't a BootyBayBroker command."
-- Retail in a region with no scanner.
L["CMD_CLOSED_SCAN_REGION"] = "This addon does not scan the auction house in this region."
-- The addon has no scanner here; the game is not to blame.
L["CMD_CLOSED_NO_SCANNER"] = "This addon has no auction scanner for this game version."
-- A file of the addon is missing: blame no game version.
L["CMD_CLOSED_NO_LOCATIONS"] = "Item locations didn't load. Reinstall the addon."
L["CMD_CLOSED_SCANNER_UNREADABLE"] = "This install's scanner preference is unreadable, so the scan commands are unavailable."
-- What the player typed, then the names that work.
L["CMD_CLOSED_PACE_TIER"] = "There is no '%s' auction scan pace. The tiers are %s."
-- The pace matters only where a scan reads page by page.
L["CMD_CLOSED_PACE_ONE_REQUEST"] = "This auction house is read whole in one request, so there is no pace to set."
L["CMD_CLOSED_TOOLTIP_OFF"] = "Prices are switched off in the addon, so there is nothing to show or hide."
L["CMD_CLOSED_TOOLTIP_UNREADABLE"] = "This install's tooltip preference is unreadable, so the tooltip command is unavailable."
L["CMD_CLOSED_BAGS_OFF"] = "No in-game price line is drawn, so there is no bag value to show or hide."
L["CMD_CLOSED_BAGS_UNREADABLE"] = "This install's bag preference is unreadable, so the bags command is unavailable."
L["CMD_CLOSED_LOGISTICS_UNREADABLE"] = "This install's saved warehouse, mail, vendor and destroy lists are unreadable, so the logistics commands are unavailable."
-- For a command that only opens a page of the window.
L["CMD_CLOSED_WINDOW"] = "The BootyBayBroker window cannot open here, so this command has nothing to show."

-- One line per command: the command, then its meaning (CMD_HELP_MEANING_*), which has no full stop.
L["CMD_HELP_ROW"] = "%s — %s"
L["CMD_HELP_TYPED"] = "Commands: %s"
L["CMD_HELP_HEADER"] = "Type /bbb followed by one of these:"
-- After the reason a command was refused, the second where no window can open. "help" is typed in
-- English on every client.
L["CMD_HELP_WINDOW"] = "Type /bbb help for the commands, or /bbb alone to open the BootyBayBroker window."
L["CMD_HELP_REFUSED_HINT"] = "Type /bbb help for the commands."

-- What each command does: no full stop. The three _AUTOSCAN_* forms differ in what the default is,
-- so keep "off by default" and "on by default" apart. Keep typed words such as "autoscan on" in
-- English. In _PACE %s lists the paces. _STATUS uses the words of UI_SETTINGS_STATUS.
L["CMD_HELP_MEANING_STATUS"] = "whether this realm has prices yet, and anything switched off"
L["CMD_HELP_MEANING_SYNC"] = "write your collected data to disk now; the UI reloads"
L["CMD_HELP_MEANING_BMAH"] = "Black Market snapshots this account has stored"
L["CMD_HELP_MEANING_SCAN"] = "start a scan of this auction house now"
L["CMD_HELP_MEANING_AUTOSCAN"] = "say whether automatic auction scanning is on (off by default with the desktop app), or set it with autoscan on / autoscan off"
L["CMD_HELP_MEANING_AUTOSCAN_ALONE"] = "say whether automatic auction scanning is on (on by default without the desktop app), or set it with autoscan on / autoscan off"
L["CMD_HELP_MEANING_AUTOSCAN_ON"] = "say whether automatic auction scanning is on (on by default), or set it with autoscan on / autoscan off"
L["CMD_HELP_MEANING_AUTOSCAN_OFF"] = "say whether automatic auction scanning is on (off by default), or set it with autoscan on / autoscan off"
L["CMD_HELP_MEANING_PACE"] = "how quickly the auction scan finishes, against how smoothly the game runs while it does: %s"
-- Also explains the tooltip's two figures, so use the words of TOOLTIP_LABEL and
-- TOOLTIP_MARKET_LABEL for them.
L["CMD_HELP_MEANING_TOOLTIP_TERMS"] = "show or hide the prices on item tooltips with /bbb tooltip on or off. Min buyout is the cheapest listing when the auction house was last read. Market value is a typical price, steadier than one listing"
L["CMD_HELP_MEANING_TOOLTIP_SHORT"] = "show or hide the prices on item tooltips with /bbb tooltip on or off"
-- For "minimap", give the word a player of your language would type to find the minimap button's
-- setting. "one" is a setting: avoid a fixed phrase that means "one by one".
L["CMD_HELP_MEANING_SETTINGS"] = "open the settings, or find one: /bbb settings minimap"
-- "your bags", never "your inventory": the bank is not counted.
L["CMD_HELP_MEANING_BAGS"] = "show or hide the total value of your bags on the bag window; /bbb bags on or off sets it"
-- Only a note can be acknowledged; other tasks are done by doing them.
L["CMD_HELP_MEANING_TASKS"] = "your task list; /bbb tasks ack <number> acknowledges a note"
-- Say in each that the player confirms every step.
L["CMD_HELP_MEANING_SHOP"] = "work your shopping list at the auction house, one confirmed buy"
    .. " at a time; /bbb shop add <item> [quantity] [max price] adds a line"
L["CMD_HELP_MEANING_AUCTIONING"] = "your post queue, one confirmed post at a time"
L["CMD_HELP_MEANING_CANCELSCAN"] = "check your own listings against the market, then cancel the"
    .. " ones you choose"
-- Keep "/bbb market" as typed.
L["CMD_HELP_MEANING_MARKET"] = "every item with a price at your auction house; /bbb market <name> searches it"
-- "Craft next" is UI_CONFIRM_CRAFT_NEXT. Do not say how many crafts one press makes: it differs by
-- game version.
L["CMD_HELP_MEANING_CRAFT"] = "your craft queue (nothing is crafted until you press Craft next);"
    .. " /bbb craft reset lets you try again after the game refuses a craft"
-- Keep the commands as typed. "forget" undoes "allow": the name may no longer be mailed.
L["CMD_HELP_MEANING_LOGISTICS"] = "your warehouse, mail, vendor and destroy lists. /bbb logistics allow <name> lets this addon mail a character it has never seen, and /bbb logistics forget <name> undoes that. /bbb logistics unskip <item> stops skipping it"
L["CMD_HELP_MEANING_HELP"] = "this list, and what each command is for"
-- The window line /bbb help ends on, in place of CMD_HELP_WINDOW: it also names the
-- sidebar's own words as commands (/bbb mail, /bbb settings and the rest open that
-- section). Those words are typed in English on every client, which a translation
-- says. A refusal prints CMD_HELP_WINDOW under its reason instead.
-- On a standalone install (no desktop app ever wrote here) the tasks row changes to
-- CMD_HELP_MEANING_TASKS_STANDALONE, since /bbb tasks there says task lists need the app and
-- points to the player's own lists by their nav words (UI_NAV_SHOPPING, UI_NAV_AUCTIONING,
-- UI_NAV_CRAFTING), as UI_NAV_HINT_TASKS_STANDALONE.
L["CMD_HELP_WINDOW_SECTIONS"] = "Type /bbb alone to open the BootyBayBroker window, or /bbb and a section's name (/bbb mail) to open that section."
L["CMD_HELP_MEANING_TASKS_STANDALONE"] = "task lists need the desktop app; your own lists are in Shopping, Auctioning and Crafting"

-- ── Commands that change something ──────────────────────────────────────────
--
-- _MID_SCAN follows _SAVING; keep its leading space.
L["CMD_SYNC_COMBAT"] = "Not while you're in combat."
L["CMD_SYNC_SAVING"] = "Saving your collected data now. The UI will reload."
L["CMD_SYNC_MID_SCAN"] = " The running scan stops unsaved."
L["CMD_SYNC_NO_RELOAD"] = "The game could not reload the UI. Type /reload to save."

L["CMD_TOOLTIP_ON"] = "Tooltip price line on."
L["CMD_TOOLTIP_OFF"] = "Tooltip price line off."

-- The line is one value for all bags, so do not write "bag prices".
L["CMD_BAGS_ON"] = "Bag value line on."
L["CMD_BAGS_OFF"] = "Bag value line off."
-- After CMD_BAGS_ON. Name no addon.
L["CMD_BAGS_NO_WINDOW"] = "Your bag addon replaces the game's bag window, so the bag value line"
    .. " has nowhere to show."

-- /bbb tasks. Keep /reload: a new task list is read only then.
L["CMD_TASKS_NONE_HERE"] = "No task list is on this computer. /reload after the desktop app"
    .. " delivers one."
L["CMD_TASKS_EXPIRED"] = "Your task list has expired. The desktop app fetches a fresh one; /reload picks it up."
L["CMD_TASKS_NO_CLOCK"] = "The game has not given a time yet, so the task list cannot be shown."
-- The website sent an empty list, which is not the same as no list.
L["CMD_TASKS_EMPTY"] = "Your task list is empty: nothing is published for this account right now."
L["CMD_TASKS_HEADER"] = "Your task list: %d to do"
L["CMD_TASKS_ROW"] = "%d. %s"
-- Rows made for a newer version of the addon.
L["CMD_TASKS_UNDISPLAYABLE"] = "%d rows need a newer addon version to display"
L["CMD_TASKS_UNDISPLAYABLE_ONE"] = "%d row needs a newer addon version to display"
-- Said once a visit. Reopening the auction house is the only way to go on.
L["CMD_TASKS_SEARCH_BUDGET_SPENT"] = "No auction house searches left this visit (%d of %d); reopen it"
    .. " to search again."
-- /bbb tasks ack: %d is the number that /bbb tasks shows. "recorded" is on this computer: the
-- website gets it only after a /reload or logout.
L["CMD_TASKS_ACK_USAGE"] = "Acknowledge which task? Type /bbb tasks ack <number>. The numbers are on /bbb tasks."
L["CMD_TASKS_ACK_NO_SUCH"] = "There is no task %d on your list. /bbb tasks shows the numbers."
-- "Tasks" is the section's name, UI_NAV_TASKS.
L["CMD_TASKS_ACK_NOT_NOTE"] = "Task %d is something to do, not a note to acknowledge. The"
    .. " window's Tasks section shows where to do it."
-- "Results of tasks you run in game" is a setting of the desktop app: keep it in English, in
-- quotes. _OFF: the setting is off. _UNKNOWN: the app has not said, so do not claim that the player
-- turned it off.
L["CMD_TASKS_ACK_SYNC_OFF"] = "To acknowledge tasks, turn on \"Results of tasks you run in game\""
    .. " in the desktop app and /reload."
L["CMD_TASKS_ACK_SYNC_UNKNOWN"] = "To acknowledge tasks, \"Results of tasks you run in game\" must be"
    .. " on in the desktop app."
L["CMD_TASKS_ACK_ALREADY"] = "Task %d is already acknowledged. /reload or log out to sync."
L["CMD_TASKS_ACK_OK"] = "Task %d acknowledged. /reload or log out to sync."
L["CMD_TASKS_ACK_FAILED"] = "The acknowledgement could not be recorded"

-- Not a version problem: that is CMD_TASKS_UNDISPLAYABLE.
L["CMD_TASKS_BLOCKED"] = "%d tasks are not shown because this addon could not verify"
    .. " their actions"
L["CMD_TASKS_BLOCKED_ONE"] = "%d task is not shown because this addon could not verify"
    .. " its action"

-- Each kind of task action and its state. "switched off" is a choice, "not offered here" a limit of
-- the game version: keep them apart.
L["CMD_TASKS_ADAPTER_HEADER"] = "Task actions on this game version:"
L["CMD_TASKS_ADAPTER_STATE"] = "%s: %s"
L["CMD_TASKS_ADAPTER_ON"] = "on"
L["CMD_TASKS_ADAPTER_OFF"] = "switched off"
L["CMD_TASKS_ADAPTER_UNSUPPORTED"] = "not offered here"
L["CMD_TASKS_ADAPTERS_NONE"] = "No task action can run this session."

-- ── /bbb tasks receipts ─────────────────────────────────────────────────────
--
-- "Evidence" is the addon's record of what was done, kept until the desktop app collects it.
-- "cannot be read" does not mean empty.
L["CMD_TASKS_QUEUES_HEADER"] = "Evidence waiting for the desktop app:"
-- "task results" is the word of the desktop app's setting; the "receipts" below are the same thing.
L["CMD_TASKS_RECEIPT_QUEUE"] = "task results waiting for the desktop app: %d (limit %d)"
-- "that" is the limit in the line above.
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
-- Without a server time the same invoice could be counted twice. The cause is the game, not the
-- addon.
L["CMD_TASKS_LEDGER_UNKEYABLE"] = "%d invoices were seen but not recorded: the game"
    .. " gives no server time"
L["CMD_TASKS_LEDGER_UNKEYABLE_ONE"] = "%d invoice was seen but not recorded: the game"
    .. " gives no server time"
L["CMD_TASKS_LEDGER_UNREADABLE"] = "your own transaction evidence:"
    .. " that queue cannot be read"

-- /bbb tasks support. The %s are version numbers. The second line must keep /reload.
L["CMD_TASKS_SUPPORT_LINE"] = "addon %s reads task lists %s, receipts %s,"
    .. " ledger %s, professions %s"
L["CMD_TASKS_SUPPORT_STALE"] = "The desktop app still has older details about what this addon"
    .. " can read. /reload or log out to update them."
L["CMD_TASKS_SUPPORT_UNWRITTEN"] = "This addon could not tell the desktop app what it reads."

-- /bbb tasks search: searches used, then how many a visit allows.
L["CMD_TASKS_SEARCH_REMAINING"] = "auction house searches this visit: %d of %d used"
-- Retail and WoW Forever, where a visit has no limit.
L["CMD_TASKS_SEARCH_COUNT"] = "auction house searches this visit: %d"
L["CMD_TASKS_SEARCH_SLOT"] = "auction house query slot: %s"
L["CMD_TASKS_SEARCH_SLOT_FREE"] = "free"
-- Something holds the search and the addon cannot tell what: never "free".
L["CMD_TASKS_SEARCH_SLOT_HELD"] = "held, unreadable"
-- The game runs one auction house search at a time; here the addon cannot read who has it.
L["CMD_TASKS_SEARCH_SLOT_UNREADABLE"] = "who is using the auction house search: unknown"
L["CMD_TASKS_SEARCH_UNREADABLE"] = "The auction house search budget cannot be read."

-- ── Words used in tasks ─────────────────────────────────────────────────────

-- Why an item is sold to a vendor (the first four) or bought from one (the next three).
L["CMD_TASKS_VENDOR_REASON_BELOW_VENDOR"] = "worth less than the vendor pays"
L["CMD_TASKS_VENDOR_REASON_DESTROY_UNECONOMIC"] = "not worth milling or prospecting"
L["CMD_TASKS_VENDOR_REASON_RESTOCK_EXCESS"] = "more than your restock level"
L["CMD_TASKS_VENDOR_REASON_JUNK"] = "junk"
L["CMD_TASKS_VENDOR_REASON_RESTOCK_REAGENT"] = "restocking a reagent"
L["CMD_TASKS_VENDOR_REASON_RESTOCK_CONSUMABLE"] = "restocking a consumable"
L["CMD_TASKS_VENDOR_REASON_CHEAPER_THAN_AH"] = "cheaper here than at the auction house"

-- Verbs: what the player is about to do.
L["CMD_TASKS_DESTROY_METHOD_MILL"] = "mill"
L["CMD_TASKS_DESTROY_METHOD_PROSPECT"] = "prospect"
L["CMD_TASKS_DESTROY_METHOD_DISENCHANT"] = "disenchant"

-- Instructions on a checklist: how to get the material.
L["CMD_TASKS_GATHER_VIA_GATHER"] = "gather it"
L["CMD_TASKS_GATHER_VIA_VENDOR"] = "buy it from a vendor"
L["CMD_TASKS_GATHER_VIA_CRAFT"] = "craft it"
L["CMD_TASKS_GATHER_VIA_BUY"] = "buy it at the auction house"

-- The answer to /bbb autoscan on or off.
L["CMD_AUTOSCAN_ON"] = "Automatic auction scanning on"
L["CMD_AUTOSCAN_OFF"] = "Automatic auction scanning off"
-- "this install", not "this character": the setting covers the account. The second follows
-- CMD_AUTOSCAN_ON and, as in STATUS_SCAN_SHARING_OFF, names no switch.
L["CMD_AUTOSCAN_SCOPE"] = " (this install only)"
L["CMD_AUTOSCAN_NO_CONSENT"] = " — nothing is scanned until you open the"
    .. " BootyBayBroker desktop app and follow its prompts, then /reload"
-- The same where the desktop app has not written its settings yet (STATUS_POLICY_UNWRITTEN).
L["CMD_AUTOSCAN_POLICY_UNWRITTEN"] = " — nothing is scanned until you /reload after the desktop app's next sync"
-- Added to the state: whether it is the default or the player's own choice. The last one names the
-- commands; keep them as typed.
L["CMD_AUTOSCAN_DEFAULT_APP"] = ", the default with the desktop app"
L["CMD_AUTOSCAN_DEFAULT_ALONE"] = ", the default without the desktop app"
L["CMD_AUTOSCAN_DEFAULT"] = ", the default"
L["CMD_AUTOSCAN_SET_BY_YOU"] = ", as you set it"
L["CMD_AUTOSCAN_HOW"] = ". Type /bbb autoscan on or /bbb autoscan off to change it."

-- /bbb pace: the current pace, then one line for each.
L["CMD_PACE_HEADER"] = "Auction scan pace: %s"
L["CMD_PACE_ROW_BARE"] = "%s"
-- The pace just chosen, then what it does (CMD_PACE_MEANING_*).
L["CMD_PACE_SET_MEANING"] = "Auction scan pace: %s — %s (this install only)"
L["CMD_PACE_SET"] = "Auction scan pace: %s (this install only)"
-- Frame time is the share of the game's drawing time a scan takes: more makes the game less smooth
-- and the scan shorter.
L["CMD_PACE_MEANING_BACKGROUND"] = "least frame time, slowest to finish"
L["CMD_PACE_MEANING_BALANCED"] = "half of fast's frame time"
L["CMD_PACE_MEANING_FAST"] = "most frame time, quickest to finish"

-- The three words join into a list ("gold, inventory and auctions"), which is the %s of
-- CMD_HELP_CHARACTERS. Keep the joiners' spaces.
L["CMD_HELP_LANE_GOLD"] = "gold"
L["CMD_HELP_LANE_INVENTORY"] = "inventory"
L["CMD_HELP_LANE_AUCTIONS"] = "auctions"
L["CMD_HELP_LANE_NEXT"] = ", %s"
L["CMD_HELP_LANE_LAST"] = " and %s"
L["CMD_HELP_CHARACTERS"] = "%s stored for your characters"

-- ── /bbb characters (Collectors.lua) ────────────────────────────────────────
--
-- A count of items, a count of auctions, and how long ago they were read.
L["CMD_CHAR_THIS_CHARACTER"] = "this character: inventory %s · auctions %s · updated %s"

L["CMD_CHAR_SYNC_OFF"] = "Character sync is off. Enable it in the BootyBayBroker desktop app, then /reload."
-- The app has not said: its sync is off, its sign-in has lapsed, or the website has yet to confirm.
L["CMD_CHAR_SYNC_PAUSED"] = "Character sync is paused. Open the BootyBayBroker desktop app to see"
    .. " why, then /reload."
-- STATUS_POLICY_UNWRITTEN with a full stop.
L["CMD_CHAR_POLICY_UNWRITTEN"] = "The desktop app has not written its settings to this install yet (an addon manager may"
    .. " have replaced AppData.lua). /reload after the desktop app's next sync."
-- Added after CMD_CHAR_SYNC_OFF or _PAUSED, so keep the leading space. "Track gold on this computer"
-- is the desktop app's switch: keep it in English, in quotes.
L["CMD_CHAR_LOCAL_ONLY_REGION"] = " In this region, only gold is tracked, and it stays on this computer."
L["CMD_CHAR_LOCAL_SHUT_REGION"] = " In this region, not even gold is tracked while \"Track gold on this computer\" is off in the desktop app."
L["CMD_CHAR_REGION_UNKNOWN"] = "Couldn't tell this realm's region, so no character data can be"
    .. " collected."
L["CMD_CHAR_REALM_UNKNOWN"] = "Couldn't tell which realm this is, so no character data can be"
    .. " collected."
-- _GOLD is for a character of whom only gold is recorded.
L["CMD_CHAR_EMPTY_FULL"] = "Nothing recorded for this character yet. Recording starts when your gold or bags change."
L["CMD_CHAR_EMPTY_GOLD"] = "Nothing recorded for this character yet. Recording starts when your gold changes."

-- "%d of %d" has the total the game gave; "%d+" is for when it gave none.
L["CMD_CHAR_LISTINGS_OF"] = "%d of %d listings"
L["CMD_CHAR_LISTINGS_AT_LEAST"] = "%d+ listings"
L["CMD_CHAR_LISTINGS_ONE"] = "%d listing"
L["CMD_CHAR_LISTINGS_MANY"] = "%d listings"
-- Added after the count of auctions; %s is an age ("2 h ago").
L["CMD_CHAR_AUCTIONS_SEEN"] = ", seen at the auction house %s"
L["CMD_CHAR_ITEMS_ONE"] = "%d item"
L["CMD_CHAR_ITEMS_MANY"] = "%d items"
-- Added when the bank was counted too. Keep the leading space.
L["CMD_CHAR_ITEMS_BANK"] = " (+bank)"
-- Items in the character's mailbox. _PARTIAL and _SEEN are added after the count; %s is an age ("2
-- h ago").
L["CMD_CHAR_MAIL_ITEMS_ONE"] = "%d item in the mail"
L["CMD_CHAR_MAIL_ITEMS_MANY"] = "%d items in the mail"
L["CMD_CHAR_MAIL_PARTIAL"] = " (not every mail was read)"
L["CMD_CHAR_MAIL_SEEN"] = ", seen at the mailbox %s"
L["CMD_CHAR_MAIL_UNREAD"] = "The mail is not counted yet. Open a mailbox on this character to count it."

-- The end of a long list.
L["CMD_CHAR_MORE_ONE"] = "… and %d more character"
L["CMD_CHAR_MORE_MANY"] = "… and %d more characters"

-- ── /bbb bmah (Collectors.lua) ──────────────────────────────────────────────
--
-- "Black Market" is that auction house's name in the game. An old count is normal: an empty market
-- replaces a stocked one only after a while.
L["CMD_BMAH_NO_VERSION"] = "The Black Market is not collected on this game version."
L["CMD_BMAH_REGION_UNKNOWN"] = "Couldn't tell this realm's region, so no Black Market data can"
    .. " be collected."
L["CMD_BMAH_REGION_CLOSED"] = "The Black Market is not collected for this realm's region."
L["CMD_BMAH_EMPTY"] = "No Black Market data captured yet. Visit the Black Market auctioneer."
L["CMD_BMAH_SNAPSHOTS"] = "Black Market snapshots: %d"

L["CMD_BMAH_ROW"] = "%s · %s · %s"
L["CMD_BMAH_LISTINGS_ONE"] = "%d listing"
L["CMD_BMAH_LISTINGS_MANY"] = "%d listings"
-- In place of the count, never 0.
L["CMD_BMAH_UNREADABLE"] = "unreadable"
-- Added after the row of the realm the player is on. Keep the leading space.
L["CMD_BMAH_THIS_REALM"] = " (this realm)"
L["CMD_BMAH_NOT_HERE"] = "Nothing stored for this realm's Black Market yet."
L["CMD_BMAH_MORE_ONE"] = "… and %d more market"
L["CMD_BMAH_MORE_MANY"] = "… and %d more markets"

-- A count of listings, then the market.
L["CMD_BMAH_CAPTURED"] = "Black Market: %s recorded for %s."

-- The game counted %d listings and the addon could read none of them.
L["CMD_BMAH_DECODE_FAILED"] = "The Black Market's %d listings could not be read, so nothing was stored."
-- In CMD_NAMES_LOCALE_CAP %s is a language code and %d the most languages kept.
L["CMD_OWNED_DECODE_FAILED"] = "Your %d auctions could not be read, so nothing was stored."
L["CMD_OWNED_COUNT_UNREADABLE"] = "The owner-list count could not be read. Nothing was stored."
L["CMD_NAMES_LOCALE_CAP"] = "Item names for %s are not recorded: %d languages is the most."

-- Added after STATUS_NOT_SCANNABLE.
L["CMD_AH_MODERN_CUE"] = ". See /bbb status."

-- ── Faults in the addon ─────────────────────────────────────────────────────
--
-- Added after each line below, so keep the leading space and dash.
L["CMD_FAULT_REPORT"] = " — please report it at bootybaybroker.com."
-- %s is the step's name in the code, not translated.
L["CMD_FAULT_STARTUP"] = "Startup step %s failed. See /bbb status."
-- Stands where a fault has no text of its own.
L["CMD_FAULT_UNNAMED"] = "An unnamed fault"
-- The brackets hold a part's name (PRICES, APP_INFO) and the error, both in English.
L["CMD_FAULT_APPDATA"] = "The desktop app's data could not be read (%s: %s)"
-- "BootyBayBroker Data" is the name of another addon of ours.
L["CMD_FAULT_PACKAGED"] = "BootyBayBroker Data could not be read: %s"
L["CMD_FAULT_OWNER_READ"] = "Your auctions could not be read: %s"
-- The game event, the name of the addon's function, and the error; none is translated.
L["CMD_FAULT_LISTENER"] = "%s listener %s failed: %s"
L["CMD_FAULT_LISTENER_MISSING"] = "%s listener %s is not defined"

-- Said because an empty list would otherwise look like a character without auctions.
L["CMD_CHAR_NO_OWNED_API"] = "The game does not report your auctions here. They are not captured."

-- Bags are counted before the bank, so what is missing is the end of the bank.
L["CMD_INVENTORY_CAPPED"] = "Inventory capped at %d unique items: the rest was not recorded."

-- ── /bbb probe (Probe.lua) ──────────────────────────────────────────────────
--
-- A report for bug hunting. Only these sentences are translated: the values inside them stay in
-- English in every language, because reports are compared.
L["PROBE_HEADER"] = "Capability probe: it reads this client and changes nothing."
L["PROBE_IDENTITY"] = "v%s · %s · build %s · interface %s · project %s · key %s · faction %s"
L["PROBE_GENERATION"] = "auction generation: %s (IsUsingLegacyAuctionClient: %s)"
L["PROBE_ROW"] = "%s: %s"
-- The game writes saved data only at /reload, logout or quit.
L["PROBE_RECORDED"] = "Copy the lines above to report them; /reload or logging out also saves them to SavedVariables."
L["PROBE_NOT_RECORDED"] = "Copy the lines above to report them. This client could not store the record."

-- ── /bbb record (Recorder.lua) ──────────────────────────────────────────────
--
-- Another such report; its values stay in English too. Keep the commands as typed.
L["RECORD_ON"] = "Recording this client's calls. Perform the step, then /bbb record dump."
L["RECORD_ALREADY_ON"] = "Already recording. /bbb record dump prints what has been seen so far."
L["RECORD_OFF"] = "Recording stopped; /bbb record dump still prints what was seen."
L["RECORD_USAGE"] = "Usage: /bbb record on · /bbb record off · /bbb record dump"
L["RECORD_EMPTY"] = "Nothing recorded yet. /bbb record on, perform the step, then dump."
L["RECORD_HEADER"] = "Action recorder: %d rows, %d dropped, %s seconds"
L["RECORD_IDENTITY"] = "v%s · build %s · interface %s · project %s · key %s"
L["RECORD_ROW"] = "%d %s"
L["RECORD_REFUSAL"] = "Refused: %s · addon %s · action %s"
-- The game itself is what refuses here.
L["RECORD_NO_REFUSAL"] = "The game refused nothing in this recording."
-- Never "nothing": the list is full, so a refusal could have been missed.
L["RECORD_REFUSAL_UNKNOWN"] = "Refused: unknown. The refusal record is full, so a refusal in this session could not be"
    .. " kept."
-- "secure post-hook" is a function of the game that this version lacks.
L["RECORD_UNSUPPORTED"] = "Unsupported: this client publishes no secure post-hook, so nothing can be recorded."
L["RECORD_FALLBACK"] = "Type a /dump by hand for this step instead."
L["RECORD_STORED"] = "Copy the lines above to report them; /reload or logging out also saves them to SavedVariables."
L["RECORD_NOT_STORED"] = "This client could not store the record, so the dump is the only copy."

-- ── The window (UI/) ────────────────────────────────────────────────────────
--
-- On the Settings page. It is about the font file, not its size.
L["UI_THEME_FALLBACK_FONT"] = "The game could not load the addon's font, so text uses Blizzard's fonts."

-- ── Shared words of the lists (UI/Widgets.lua) ──────────────────────────────
--
-- Column headers: short, no full stop.
L["UI_COL_ITEM"] = "Item"
L["UI_COL_QTY"] = "Qty"
L["UI_COL_NEED"] = "Need"
L["UI_COL_HAVE"] = "Have"
L["UI_COL_STATUS"] = "Status"
L["UI_COL_TIME_LEFT"] = "Time left"
L["UI_COL_REASON"] = "Reason"
L["UI_COL_RECIPE"] = "Recipe"
-- How many crafts the carried materials cover: a count, not a command.
L["UI_COL_MAKE"] = "Make"
L["UI_COL_FROM"] = "From"
L["UI_COL_TO"] = "To"
L["UI_COL_BECAUSE"] = "Because"
L["UI_COL_WHEN"] = "When"
L["UI_COL_WHAT"] = "What"
L["UI_COL_KIND"] = "Kind"
L["UI_COL_ACTION"] = "Action"
L["UI_COL_PROGRESS"] = "Progress"
L["UI_COL_FOR"] = "For"
L["UI_COL_STATE"] = "State"
L["UI_COL_TASK"] = "Task"
-- A row's number. Use what tables in your language use.
L["UI_COL_NUM"] = "No."

-- Button captions, no full stop.
L["UI_BTN_CLOSE"] = "Close"
L["UI_BTN_SKIP"] = "Skip"
L["UI_BTN_RESCAN"] = "Rescan"
L["UI_BTN_ACKNOWLEDGE"] = "Acknowledge"
L["UI_BTN_BACK"] = "Back"

-- Why a button is greyed. Lower-case fragments with a full stop: they also follow a colon. Speak of
-- the game or the addon, never of "the client". The STEPPER lines are for the ends of a plus and
-- minus control.
L["UI_REASON_ADAPTER_OFF"] = "this action is switched off in the addon."
L["UI_REASON_IN_COMBAT"] = "not while you are in combat."
L["UI_REASON_STEPPER_AT_MIN"] = "as low as it goes."
L["UI_REASON_STEPPER_AT_MAX"] = "as high as it goes."
L["UI_CONFIRM_NOT_READY"] = "ready in a moment."

-- Keep the shift-click: nothing else tells the player that an item link works here.
L["UI_SEARCH_PLACEHOLDER"] = "Search, or shift-click an item link"
L["UI_SEARCH_PLACEHOLDER_SHORT"] = "Search"

L["UI_STATE_TIMED_OUT"] = "This took too long to answer, so the addon stopped waiting."
L["UI_STATE_TIMED_OUT_TITLE"] = "No answer in time"
L["UI_STATE_TIMED_OUT_NEXT"] = "Close this and open it again to try once more."

-- A list row's state: capitalized, no full stop. "Waiting" is not a fault: the row waits for
-- something the player opens, such as the bank.
L["UI_STATUS_READY"] = "Ready"
L["UI_STATUS_QUEUED"] = "Queued"
L["UI_STATUS_WAITING"] = "Waiting"
L["UI_STATUS_BLOCKED"] = "Blocked"
L["UI_STATUS_ATTENTION"] = "Needs a look"
L["UI_STATUS_DONE"] = "Done"
L["UI_STATUS_SKIPPED"] = "Skipped"
-- After a state word: "Blocked · bank closed". %s is a lower-case reason.
L["UI_STATUS_REASON"] = "· %s"

-- ── Confirming an action (UI/Confirm.lua) ───────────────────────────────────

-- Button captions. Each press does one step for the player; never use a word that sounds as if the
-- addon acts by itself.
L["UI_CONFIRM_BUY_NEXT"] = "Buy next"
L["UI_CONFIRM_POST_NEXT"] = "Post"
L["UI_CONFIRM_CANCEL_NEXT"] = "Cancel next"
L["UI_CONFIRM_CRAFT_NEXT"] = "Craft next"
L["UI_CONFIRM_SEND_NEXT"] = "Send next"
L["UI_CONFIRM_MOVE_NEXT"] = "Move next"
L["UI_CONFIRM_DESTROY_NEXT"] = "Destroy next"
-- For a sale the player made himself.
L["UI_CONFIRM_MARK_SOLD"] = "Mark as sold"
-- The second press of a two-press purchase of stackable goods.
L["UI_CONFIRM_COMPLETE_PURCHASE"] = "Complete purchase"
-- After a press stopped because the price moved: the next press acts at the new price.
L["UI_CONFIRM_BUY_NEW_PRICE"] = "Buy at new price"
L["UI_CONFIRM_POST_NEW_PRICE"] = "Post at new price"
-- The caption while the numbers are too old to act on, and the sentence that goes with it.
L["UI_CONFIRM_REFRESH"] = "Refresh"
L["UI_CONFIRM_STALE"] = "refresh the list, then press again."

-- An action the addon cannot check again before the press is never offered; these say what was
-- missing.
L["UI_CONFIRM_NO_REVALIDATE"] = "this action has no way to re-check itself, so it is not offered."
L["UI_CONFIRM_NO_MECHANISM"] = "this action does not say how it would be confirmed, so it is not offered."
L["UI_CONFIRM_NO_PERFORM"] = "this action is not offered because of an addon bug."
L["UI_CONFIRM_NO_GUIDED"] = "this action has no instructions to give you, so it is not offered."

-- Where the game reserves an action for its own window, the player may still let the addon try. %s
-- is a button caption ("Enable Buy next").
L["UI_CONFIRM_TRY_BUTTON"] = "Use the addon's button"
L["UI_CONFIRM_TRY_ENABLE"] = "Enable %s"
L["UI_CONFIRM_TRY_WARNING"] = "The game may answer with a blocked-action message; nothing else happens if it does."
L["UI_CONFIRM_TASK_HELD"] = "this task is already waiting for your press in"
    .. " another copy of this list."
-- Never suggest that nothing happened: pressing again could buy it twice.
L["UI_CONFIRM_UNKNOWN_LATCH"] = "The game never said whether that went through. Check your bags and mail before trying again."
L["UI_CONFIRM_DISARMED"] = "something changed just before your press."

-- ── When something changed before the press ─────────────────────────────────
--
-- A title and the buttons; the reasons further down are lower-case fragments after a colon.
L["UI_DIFF_TITLE"] = "Something changed"
L["UI_DIFF_REVIEW"] = "Check the new numbers"
L["UI_DIFF_NEXT_LISTING"] = "Show the next listing"
-- Between an old value and a new one ("4g to 5g"). One short word in lower case.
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
L["UI_DIFF_REASON_PRICE_UNREADABLE"] = "the price in the box could not be read, so nothing was posted."
-- Titles over the reasons above: no full stop.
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
L["UI_DIFF_TITLE_PRICE_UNREADABLE"] = "Price not read"
-- For a sale to a vendor, stopped because the item's auction price moved.
L["UI_DIFF_TITLE_AUCTION_PRICE"] = "Auction price changed"
-- A task may already have spent gold before the game closed without saving.
L["UI_DIFF_TITLE_ALREADY_BOUGHT"] = "Already bought this?"
-- One task ran out while the task list itself is still current.
L["UI_DIFF_TITLE_TASK_EXPIRED"] = "This task expired"
-- After that title. Do not suggest a reload: it does not bring the task back.
L["UI_DIFF_REASON_TASK_EXPIRED"] = "this task's time ran out; a new task list replaces it."

-- Labels of the values that changed.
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
-- What one brings at auction, beside a sale to a vendor; not the price of that sale.
L["DIFF_FIELD_AUCTION_UNIT"] = "Auction price, each"

-- Instructions for what the game lets only the player do in its own window.
L["UI_GUIDED_MAIL_SEND"] = "open the mailbox, attach this stack and send it yourself."
L["UI_GUIDED_GENERIC"] = "the game does not let addons do this; do it yourself and this list updates."
-- The tabs are the game's own: Browse and Auctions on the old auction house, Buy, Sell and Auctions
-- on the new one. Use the names your client shows.
L["UI_GUIDED_BUY_LEGACY"] = "buy it in the Browse tab, then check the count."
L["UI_GUIDED_BUY_MODERN"] = "buy it in the Buy tab, then check the count."
L["UI_GUIDED_POST_LEGACY"] = "post it in the Auctions tab and this list updates."
L["UI_GUIDED_POST_MODERN"] = "post it in the Sell tab and this list updates."
L["UI_GUIDED_CANCEL"] = "cancel it in the Auctions tab and this list updates."

-- %s is the caption of the blocked button ("Buy next"); the next line is for a button without one.
-- _NEXT follows a colon; _NEXT_STEP is a sentence of its own.
L["UI_REFUSED_TITLE"] = "The game refused that"
L["UI_REFUSED_BECAUSE"] = "the game blocked the addon's %s press."
L["UI_REFUSED_BECAUSE_PRESS"] = "the game blocked the addon's press."
L["UI_REFUSED_NEXT"] = "you can still do it yourself, and this list updates."
L["UI_REFUSED_NEXT_STEP"] = "You can still do it yourself, and this list updates."

-- "it" is the game's own question, which is on the screen.
L["UI_STATE_BLIZZARD_CONFIRM"] = "nothing goes ahead until you answer it."

-- Titles on the bar that holds the action button: no full stop. "Not confirmed" must not read as
-- "refused", or the player would buy the item again.
L["UI_ACTION_TITLE_PENDING"] = "Waiting for the game"
L["UI_ACTION_TITLE_ASK"] = "Answer the game's window"
L["UI_ACTION_TITLE_STALE"] = "Numbers out of date"
L["UI_ACTION_TITLE_UNKNOWN"] = "Not confirmed"
L["UI_ACTION_TITLE_DISARMED"] = "Not done"
L["UI_ACTION_TITLE_GUIDED"] = "Your move"
L["UI_ACTION_TITLE_DONE"] = "Done"
L["UI_ACTION_TITLE_COMBAT"] = "In combat"
-- After "Waiting for the game" and "In combat".
L["UI_ACTION_PENDING_BECAUSE"] = "the game has not answered yet; nothing else will be pressed."
L["UI_ACTION_COMBAT_BECAUSE"] = "this works again when the fight ends."
-- After a price on the action bar.
L["UI_ACTION_CONTEXT_EACH"] = "each"
L["UI_ACTION_CONTEXT_TOTAL"] = "total"

-- ── Lists (UI/List.lua) ─────────────────────────────────────────────────────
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

-- ── Why an action cannot run (Actions.lua) ──────────────────────────────────
L["ACTION_REASON_OK"] = "ready"
L["ACTION_REASON_KILL_SWITCH_OFF"] = "this action is switched off"
-- Switched off from outside the game, so no setting of the player's caused it.
L["ACTION_REASON_RELEASE_OFF"] = "this is paused for now; do it in the game's own window meanwhile."
L["ACTION_REASON_API_ABSENT"] = "the game does not offer that action"
L["ACTION_REASON_GENERATION_MISMATCH"] = "this action does not work with this realm's auction house"
L["ACTION_REASON_FRAME_CLOSED"] = "open the window this action needs"
L["ACTION_REASON_PLAN_STALE"] = "your task list is out of date; the next one from the desktop app"
    .. " can load on its own, or right away after a reload"
-- Not a refusal: the action still runs.
L["ACTION_REASON_UNVERIFIED_CLIENT"] = "this action has not been tested on this game version yet"
-- _NOT_LOADED is a fault; _NOT_REGISTERED goes away once the player opens that page of the window.
L["ACTION_REASON_NOT_LOADED"] = "the addon has not loaded this action"
L["ACTION_REASON_NOT_REGISTERED"] = "open this action's section to set it up"
L["ACTION_REASON_PLAYER_EXECUTES"] = "the game does not let addons do this; do it yourself and this list updates"

-- Why the player's press did nothing: each ends in what to do next. Keep /bbb verify as typed.
L["ACTION_ARM_REFUSAL_NOT_ARMED"] = "nothing is set up to confirm; press the button again to start this action."
L["ACTION_ARM_REFUSAL_ARM_SUPERSEDED"] = "another action was set up after this one; press this row's button again."
L["ACTION_ARM_REFUSAL_ARM_EXPIRED"] = "this confirmation ran out of time; press the button again to re-check the numbers."
L["ACTION_ARM_REFUSAL_IN_COMBAT"] = "you are in combat; leave the fight and press the button again."
L["ACTION_ARM_REFUSAL_NO_CLOCK"] = "the game has not given a time yet; wait a moment, then press the button again."
L["ACTION_ARM_REFUSAL_KILL_SWITCH_OFF"] = "this action is switched off; /bbb verify lists what is switched on."
L["ACTION_ARM_REFUSAL_NOT_PROBED"] = "this action is not ready here; open the window again, and /bbb verify says why."
L["ACTION_ARM_REFUSAL_ARM_FAILED"] = "this action could not be set up; press the button again, and /bbb verify if it keeps failing."
-- Never "press again" alone: it may have gone through, and a second press could buy it twice.
L["ACTION_ARM_REFUSAL_COMMIT_FAILED"] = "the game did not answer that action; check whether it went through before pressing again."
L["ACTION_ARM_REFUSAL_UNKNOWN"] = "that action did not happen; press the button again to try it."

-- ── The window's frame and sidebar (UI/Window.lua) ──────────────────────────
--
-- The product's name: do not translate it.
L["UI_WINDOW_TITLE"] = "BootyBayBroker"
-- At the bottom of the window: the addon's version, then the character and the realm.
L["UI_WINDOW_VERSION"] = "Version %s"
L["UI_WINDOW_CHARACTER"] = "%s · %s"
-- A small window with the site's address to copy, because an addon cannot open a browser. Name the
-- copy keys as keyboards of your language show them.
L["UI_WINDOW_WEBSITE_TITLE"] = "BootyBayBroker website"
L["UI_WINDOW_WEBSITE_HINT"] = "Press Ctrl+C (Cmd+C on a Mac) to copy the address, then paste it into your browser."
-- The line over any text the addon shows to be copied (the Ledger's Copy): the same keys, no more.
L["UI_COPY_TEXT_HINT"] = "Press Ctrl+C (Cmd+C on a Mac) to copy."

-- The sidebar's pages, then the headings over them. Short labels.
L["UI_NAV_DASHBOARD"] = "Dashboard"
L["UI_NAV_TASKS"] = "Tasks"
L["UI_NAV_SHOPPING"] = "Shopping"
L["UI_NAV_AUCTIONING"] = "Auctioning"
L["UI_NAV_CANCEL"] = "Cancel scan"
-- The page with every price held for this realm.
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
-- On a page's hover: a state word (UI_STATUS_*) and how many rows are in it.
L["UI_NAV_BADGE_COUNT"] = "%s: %d"
-- What each page is for, on its hover. Name other pages by their UI_NAV_* words, and "Move all" as
-- WAREHOUSE_MOVE_ALL. _TASKS_STANDALONE is for an install without the desktop app.
L["UI_NAV_HINT_DASHBOARD"] = "Your gold across characters, your daily net and your own auctions."
L["UI_NAV_HINT_TASKS"] = "Your task list from the desktop app, one confirmed step at a time."
L["UI_NAV_HINT_TASKS_STANDALONE"] = "Task lists come with the desktop app; your own lists are in Shopping, Auctioning and Crafting."
L["UI_NAV_HINT_SHOPPING"] = "Buy your shopping list at the auction house, one confirmed purchase at a time."
L["UI_NAV_HINT_AUCTIONING"] = "Post from your bags at the auction house,"
    .. " priced by your posting rules."
L["UI_NAV_HINT_CANCEL"] = "Checks your own auctions for undercuts while the auction house is open."
-- "from anywhere": also away from the auction house.
L["UI_NAV_HINT_MARKET"] = "Prices for every item at your auction house, to search, sort and compare from anywhere."
-- _LEARN is for Retail and WoW Forever, where the page also lists recipes to learn.
L["UI_NAV_HINT_CRAFTING"] = "Your craft queue and the materials it needs."
L["UI_NAV_HINT_CRAFTING_LEARN"] = "Recipes to make or learn, and your queue."
L["UI_NAV_HINT_MAIL"] = "The mail you opened and sent, and items to send to your other characters at a mailbox."
L["UI_NAV_HINT_VENDOR"] = "What you sold to merchants."
L["UI_NAV_HINT_WAREHOUSE"] = "Rules for what stays in your bags and what goes to the bank; Move all works at the bank."
L["UI_NAV_HINT_DESTROY"] = "Items to break down into materials, one at a time, by hand."
-- The same page on Retail, then on WoW Forever. "Greens" are uncommon items, as players say it.
L["UI_NAV_HINT_DESTROY_NEXT"] = "Items to break down into materials, one at a time."
L["UI_NAV_HINT_DISENCHANT"] = "What your greens bring, sold or disenchanted."
L["UI_NAV_HINT_LEDGER"] = "The sales, purchases and fees this character has recorded."
L["UI_NAV_HINT_SETTINGS"] = "What the addon shows in its window and in the game, scanning and sharing, and help."
L["UI_SIDEBAR_COLLAPSE"] = "Collapse the sidebar"
L["UI_SIDEBAR_EXPAND"] = "Expand the sidebar"

-- ── The Settings page (UI/Window.lua) ───────────────────────────────────────
L["UI_SETTINGS_WINDOW"] = "Window"
L["UI_SETTINGS_DISPLAY"] = "Display"
L["UI_SETTINGS_SCALE"] = "Scale"
-- A percentage, written as your language writes it.
L["UI_SETTINGS_SCALE_VALUE"] = "%d%%"
L["UI_SETTINGS_RESET"] = "Reset size and position"
L["UI_SETTINGS_DENSITY"] = "Row height"
L["UI_SETTINGS_DENSITY_REGULAR"] = "Regular"
L["UI_SETTINGS_DENSITY_COMPACT"] = "Compact"
-- A label, then the words beside the switch.
L["UI_SETTINGS_SIDEBAR_LABEL"] = "Sidebar"
L["UI_SETTINGS_SIDEBAR"] = "Keep it expanded"
L["UI_SETTINGS_COLOUR"] = "Color vision"
L["UI_SETTINGS_COLOUR_OFF"] = "Standard"
L["UI_SETTINGS_COLOUR_DEUTER"] = "Deuteranopia"
L["UI_SETTINGS_COLOUR_PROTAN"] = "Protanopia"
L["UI_SETTINGS_COLOUR_TRITAN"] = "Tritanopia"
-- So the color setting is never needed to read a status.
L["UI_SETTINGS_ACCESS"] = "Status marks always show a symbol as well as a color."
L["UI_SETTINGS_MINIMAP_LABEL"] = "Minimap"
L["UI_SETTINGS_MINIMAP"] = "Show the button"
-- While ticked, dragging does not move the button.
L["UI_SETTINGS_MINIMAP_LOCK"] = "Lock the button"
-- Where the addon's lists stand at the auction house. A short noun.
L["UI_SETTINGS_DOCK"] = "Place"
L["UI_SETTINGS_DOCK_AUTO"] = "Dock into the auction house"
L["UI_SETTINGS_DOCK_COMPANION"] = "Keep a separate window"
-- Moves the separate window back beside the auction house after the player dragged it away.
L["UI_SETTINGS_DOCK_PUT_BACK"] = "Put the separate window back"
-- UI_SETTINGS_DIAG heads the lines below about what this game version lacks.
L["UI_SETTINGS_HELP"] = "Help"
L["UI_SETTINGS_DIAG"] = "What this version of WoW does without"
-- What each command does, beside the command: no full stop.
L["UI_SETTINGS_SLASH"] = "Open or close this window"
L["UI_SETTINGS_SLASH_HELP"] = "List the commands"
-- The same for /bbb status, tooltip, bags and peers. UI_SETTINGS_STATUS uses the words of
-- CMD_HELP_MEANING_STATUS.
L["UI_SETTINGS_STATUS"] = "Whether this realm has prices yet, and anything switched off"
L["UI_SETTINGS_TOOLTIP"] = "Show or hide the BootyBayBroker line on item tooltips"
L["UI_SETTINGS_BAGS"] = "Show or hide the bag value line"
L["UI_SETTINGS_PEERS"] = "Share auction scans with your guild and group"
-- "on" and "off" are typed in English. It is about when a scan starts, not about sharing.
L["UI_SETTINGS_AUTOSCAN"] = "Set on to scan the auction house when it opens, or off to scan only when you ask"
-- On Retail and WoW Forever, where the scan may start a little later.
L["UI_SETTINGS_AUTOSCAN_ITSELF"] = "Set on to scan the auction house by itself, or off to scan only when you ask"
-- The least extra profit at auction before the panel beside a vendor names an item.
L["UI_SETTINGS_VENDOR_GAIN"] = "Minimum profit"
L["UI_SETTINGS_VENDOR_NOTE"] = "The panel beside a vendor names a carried item only when the auction house would pay at least this much more for it, after its cut."
-- Items the player took off the list of things to post (AUC_EDIT_HIDE), and the press that puts one
-- back. _NONE stands while there are none, and _EMPTY says on hover why the greyed list and press take
-- no click then. _LEVEL is an item's name and its item level. Keep the label short.
L["UI_SETTINGS_HIDDEN"] = "Hidden items"
L["UI_SETTINGS_HIDDEN_SHOW"] = "Show again"
L["UI_SETTINGS_HIDDEN_NONE"] = "None"
L["UI_SETTINGS_HIDDEN_LEVEL"] = "%s, item level %d"
L["UI_SETTINGS_HIDDEN_EMPTY"] = "Nothing is hidden."
-- The settings of the marks on carried items. _PROFILE and _NAME label the profile and its name,
-- _PRICE and _GAIN two boxes for money: keep these four short. Each _NOTE is a hover. Use the words
-- of BAG_HIGHLIGHT_RULE.
L["UI_SETTINGS_HIGHLIGHT"] = "Bag highlight"
L["UI_SETTINGS_HIGHLIGHT_PROFILE"] = "Profile"
L["UI_SETTINGS_HIGHLIGHT_NEW"] = "New"
L["UI_SETTINGS_HIGHLIGHT_DELETE"] = "Delete"
L["UI_SETTINGS_HIGHLIGHT_NAME"] = "Name"
L["UI_SETTINGS_HIGHLIGHT_PRICE"] = "Minimum price"
L["UI_SETTINGS_HIGHLIGHT_PRICE_NOTE"] = "Items are marked only if the ones in your bags would sell for at least this much at auction, all together."
L["UI_SETTINGS_HIGHLIGHT_GAIN"] = "Minimum profit"
L["UI_SETTINGS_HIGHLIGHT_GAIN_NOTE"] = "Items are marked only if selling the ones in your bags at auction earns at least this much more than selling them to a vendor, after the auction house's cut."
-- "Bags" is PREF_GROUP_BAGS and "In game" is UI_SETTINGS_TAB_GAME.
L["UI_SETTINGS_HIGHLIGHT_OFF"] = "The highlight is off, so nothing is marked. Its switch is under Bags, on the In game tab."
-- The quoted words are TOOLTIP_SELL_AUCTION.
L["UI_SETTINGS_HIGHLIGHT_OFF_WORD"] = "The highlight is off, so only the tooltip's \"Auction it\" follows this rule. The highlight's switch is under Bags, on the In game tab."
L["UI_SETTINGS_KEYBINDING_LABEL"] = "Key bindings"
-- The names of the two key bindings (BINDING_NAME_BBB_TOGGLE_WINDOW,
-- BINDING_NAME_BBB_PRESS_AUCTION_BAR), each with its key ("CTRL-B") or UI_SETTINGS_KEYBINDING_NONE.
L["UI_SETTINGS_KEYBINDINGS"] = "Toggle the BootyBayBroker window: %s · Press the auction bar's button: %s"
-- In place of a key, after a colon.
L["UI_SETTINGS_KEYBINDING_NONE"] = "not bound"
-- Opens the game's own key binding page. One or two words.
L["UI_SETTINGS_KEYBINDING_SET"] = "Set keys"
-- Where that page cannot be opened: the path to it, in the game menu's words.
L["UI_SETTINGS_KEYBINDING_WHERE"] = "Set them in the game menu: Options, Keybindings, AddOns"
L["UI_SETTINGS_NO_ESC"] = "This version of WoW has no Escape list, so the Close button is the only"
    .. " way out."
L["UI_SETTINGS_NO_MINIMAP"] = "This version of WoW has no minimap frame, so there is no minimap"
    .. " button. /bbb and a key binding still open the window."

-- ── The Settings page's tabs and switches (UI/Window.lua, Preferences.lua) ──────
--
-- One or two words each.
L["UI_SETTINGS_TAB_GENERAL"] = "General"
L["UI_SETTINGS_TAB_GAME"] = "In game"
L["UI_SETTINGS_TAB_AUCTION"] = "Auction house"
L["UI_SETTINGS_TAB_HELP"] = "Help"
-- Puts back the settings of the open tab only.
L["UI_SETTINGS_RESTORE"] = "Restore defaults"
-- The same button after one press, and UI_SETTINGS_HIGHLIGHT_DELETE after one. No wider than
-- UI_SETTINGS_RESTORE, if possible.
L["UI_SETTINGS_RESTORE_AGAIN"] = "Press again"
-- Why that button is greyed. True as well while a switch it leaves alone (UI_SETTINGS_ACCOUNT) is off.
L["UI_SETTINGS_RESTORE_NONE"] = "There is nothing to restore on this page."
-- Why a switch is greyed: %s is the text of the other switch.
L["UI_SETTINGS_NEEDS"] = "Turn this on first: %s"
-- %s is a command as typed ("/bbb tooltip").
L["UI_SETTINGS_ALSO"] = "The same switch as %s."
-- On the hover of a switch that UI_SETTINGS_RESTORE does not touch.
L["UI_SETTINGS_ACCOUNT"] = "Restoring defaults leaves this switch as you set it."
-- On the addon's page in the game's own options. Keep "/bbb settings" as typed.
L["UI_SETTINGS_GAME_OPTIONS"] = "BootyBayBroker's settings are in its own window. Type /bbb settings, or right-click the minimap button."
L["UI_SETTINGS_GAME_OPTIONS_OPEN"] = "Open the settings"
L["PREF_REFUSED"] = "That setting could not be changed here."
-- Headings over groups of switches.
L["PREF_GROUP_SOUND"] = "Sound"
L["PREF_GROUP_CHAT"] = "Chat"
L["PREF_GROUP_TOOLTIP"] = "Item tooltips"
L["PREF_GROUP_BAGS"] = "Bags"
L["PREF_GROUP_PROFESSIONS"] = "Profession window"
L["PREF_GROUP_PANELS"] = "Panels beside the game's windows"
L["PREF_GROUP_SCAN"] = "Scanning"
L["PREF_GROUP_SHARE"] = "Sharing"
L["PREF_GROUP_HOUSE"] = "Auction house window"
-- WoW Forever: the auction house's own Sell tab, by the name your client shows.
L["PREF_GROUP_SELL"] = "Sell tab"
-- Each switch has a _LABEL of one or two words, the text beside its tick box (no full stop), and a
-- _HINT in whole sentences on its hover. Switches show or hide something: write "Show", never
-- "Enable".
L["PREF_SOUND_LABEL"] = "Sounds"
L["PREF_SOUND"] = "Play sounds for presses, tabs and windows"
L["PREF_SOUND_HINT"] = "These are the game's own interface sounds, at the volume the game's sound settings give them."
-- "automatic scan" is the one that starts by itself at the auction house.
L["PREF_CHAT_SCAN_LABEL"] = "Scans"
L["PREF_CHAT_SCAN"] = "Say in chat when an automatic scan has finished"
L["PREF_CHAT_SCAN_HINT"] = "A scan you start yourself always reports in chat."
L["PREF_CHAT_PEERS_LABEL"] = "Shared scans"
L["PREF_CHAT_PEERS"] = "Say in chat when a scan is shared or arrives"
L["PREF_CHAT_VENDOR_LABEL"] = "Vendor"
L["PREF_CHAT_VENDOR"] = "Warn in chat when an item is worth more at auction"
L["PREF_CHAT_VENDOR_HINT"] = "Only while the panel beside the vendor is not on screen."
-- "min buyout" and "market value" are the words of TOOLTIP_LABEL and TOOLTIP_MARKET_LABEL.
L["PREF_TOOLTIP_LABEL"] = "Prices"
L["PREF_TOOLTIP"] = "Show prices on item tooltips"
L["PREF_TOOLTIP_HINT"] = "Each figure says where it came from and how old it is."
-- When the tooltip's prices show: always, or while a key is held. Name the keys as your client
-- does. The four choices share one line, and the label is no longer than the tab's others.
L["PREF_TOOLTIP_KEY_LABEL"] = "Show"
L["PREF_TOOLTIP_KEY_ALWAYS"] = "Always"
L["PREF_TOOLTIP_KEY_SHIFT"] = "With Shift"
L["PREF_TOOLTIP_KEY_CTRL"] = "With Ctrl"
L["PREF_TOOLTIP_KEY_ALT"] = "With Alt"
-- What stays on the tooltip while that key is not held. The label is no longer than the tab's
-- others, or the choices move.
L["PREF_TOOLTIP_KEEP_LABEL"] = "Key not held"
L["PREF_TOOLTIP_KEEP"] = "Keep the min buyout"
L["PREF_TOOLTIP_KEEP_HINT"] = "The min buyout and its age show without the key."
-- _BUYOUT and _MARKET_SHOW share one row: keep both short.
L["PREF_TOOLTIP_BUYOUT_LABEL"] = "Min buyout"
L["PREF_TOOLTIP_BUYOUT"] = "Show the min buyout"
L["PREF_TOOLTIP_STACK_LABEL"] = "Stack"
L["PREF_TOOLTIP_STACK"] = "Add the total for the whole stack"
L["PREF_TOOLTIP_MARKET_LABEL"] = "Market value"
L["PREF_TOOLTIP_MARKET"] = "Show the market value under the min buyout"
L["PREF_TOOLTIP_MARKET_SHOW"] = "Show the market value"
L["PREF_TOOLTIP_MARKET_HINT"] = "An item with no buyout to show still shows its market value."
-- WoW Forever. Shares a row with _STACK, so keep it short. "of the Bear" is an example: write it as
-- your client does, in your language's quotation marks.
L["PREF_TOOLTIP_VARIANTS_LABEL"] = "Variants"
L["PREF_TOOLTIP_VARIANTS"] = "List each variant's price"
L["PREF_TOOLTIP_VARIANTS_HINT"] = "Weapons and armor such as \"of the Bear\", each variant with its own price."
-- Switches for TOOLTIP_SOLD_PER_DAY and TOOLTIP_CHANGE_*. _SOLD and _SOLD_RANGE share a row; _HIGH,
-- _MEDIUM and _LOW, one word each, choose estimates by how sure they are. "Change over" reads on
-- into its choice ("Change over 3 days"). Keep all of them short: the widest label sets the column
-- for the whole tab.
L["PREF_TOOLTIP_SOLD_LABEL"] = "Sold per day"
L["PREF_TOOLTIP_SOLD"] = "Show est. sold per day"
L["PREF_TOOLTIP_SOLD_HINT"] = "An estimate that comes with the prices the desktop app delivers."
L["PREF_TOOLTIP_PRICE_CHANGE_LABEL"] = "Price change"
L["PREF_TOOLTIP_PRICE_CHANGE"] = "Show the price change"
L["PREF_TOOLTIP_PRICE_CHANGE_HINT"] = "Comes with the prices the desktop app delivers."
-- The switch for TOOLTIP_WHO_HOLDS. In the hint %s is the key TOOLTIP_DETAIL_KEY, and "this side"
-- is the player's region and faction, whose characters can mail each other.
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
-- The switch for TOOLTIP_SELL_* and TOOLTIP_AUCTIONS. Keep the text and the label short, and
-- different from each other. The hint quotes TOOLTIP_SELL_AUCTION and TOOLTIP_SELL_VENDOR; "Bag
-- highlight" is UI_SETTINGS_HIGHLIGHT, "Auction house" UI_SETTINGS_TAB_AUCTION, and %s the key
-- TOOLTIP_DETAIL_KEY.
L["PREF_TOOLTIP_SELL_LABEL"] = "Where to sell"
L["PREF_TOOLTIP_SELL"] = "Show where to sell"
L["PREF_TOOLTIP_SELL_HINT"] = "Tooltips of items in your bags say \"Auction it\" or \"Vendor it\", and how many auctions are listed. \"Auction it\" uses your Bag highlight rule from the Auction house tab. Hold %s for the sums, the cost to make and what you paid."
L["PREF_BAGS_LABEL"] = "Value"
L["PREF_BAGS"] = "Show the bag value line"
L["PREF_BAGS_HINT"] = "One line on the bag window: what the items in your bags would sell for."
-- "Bag highlight" is UI_SETTINGS_HIGHLIGHT and "Auction house" is UI_SETTINGS_TAB_AUCTION.
L["PREF_BAGS_HIGHLIGHT_LABEL"] = "Highlight"
L["PREF_BAGS_HIGHLIGHT"] = "Mark items worth selling on the auction house"
L["PREF_BAGS_HIGHLIGHT_HINT"] = "The same switch as the tickbox beside the bag value. Choose what is marked under Bag highlight, on the Auction house tab."
-- Added to that hover where another addon draws the bags.
L["BAG_HIGHLIGHT_NOT_REACHED"] = "Your bag addon shows no marks."
-- In the game's profession window: the figure beside each recipe, and the figures under the
-- selected one.
L["PREF_CRAFT_ROWS_LABEL"] = "Recipe list"
L["PREF_CRAFT_ROWS"] = "Show the profit beside each recipe"
L["PREF_CRAFT_DETAIL_LABEL"] = "Selected recipe"
L["PREF_CRAFT_DETAIL"] = "Show the cost and profit table"
L["PREF_PANEL_VENDOR_LABEL"] = "Vendor"
L["PREF_PANEL_VENDOR"] = "Show the panel beside a vendor"
-- "Worth more" is the tab VENDOR_DOCK_TAB_WORTH.
L["PREF_PANEL_VENDOR_LIST_LABEL"] = "Vendor list"
L["PREF_PANEL_VENDOR_OPEN_WORTH"] = "Open on Worth more"
L["PREF_PANEL_BANK_LABEL"] = "Bank"
L["PREF_PANEL_BANK"] = "Show the panel beside the bank"
-- "Scan now" is UI_DOCK_SCAN_NOW.
L["PREF_AUTOSCAN_LABEL"] = "Automatic scan"
L["PREF_AUTOSCAN"] = "Scan when the auction house opens"
-- On Retail and WoW Forever, where the scan may start a little later. No longer than the line
-- above.
L["PREF_AUTOSCAN_ITSELF"] = "Scan the auction house by itself"
L["PREF_AUTOSCAN_HINT"] = "When this is off, the auction house is scanned only"
    .. " when you press Scan now."
-- How fast a page-by-page scan runs: three choices, one word each.
L["PREF_PACE_LABEL"] = "Scan pace"
L["PREF_PACE_BACKGROUND"] = "Background"
L["PREF_PACE_BALANCED"] = "Balanced"
L["PREF_PACE_FAST"] = "Fast"
L["PREF_PEERS_LABEL"] = "Guild and group"
L["PREF_PEERS"] = "Share auction scans with your guild and group"
L["PREF_PEERS_HINT"] = "Sends your newest scan to guildmates and party or raid members who ask for it, and you can use the scans they share. When this is off, scans are neither sent nor received."
-- WoW Forever: the price filled in when gear goes in the auction house's own Sell slot. "min
-- buyout" and "variant" are the words of TOOLTIP_LABEL and TOOLTIP_VARIANT_UNPRICED_LABEL. The
-- switch also turns off the warning SELL_SLOT_UNDER_VENDOR.
L["PREF_SELL_SLOT_LABEL"] = "Sell price"
L["PREF_SELL_SLOT"] = "Price gear at its variant's min buyout"
L["PREF_SELL_SLOT_HINT"] = "In the auction house's own Sell tab. Also warns when any item's price nets less than a vendor pays. A price you type or pick is kept."
L["PREF_MONEY_COPPER_LABEL"] = "Price entry"
L["PREF_MONEY_COPPER"] = "One box, in copper"
-- One narrow line under that price box. _OWN: the box holds this variant's price; %s is an age ("3
-- m ago"). _OTHER: the game filled in another variant's price. Keep them short.
L["SELL_SLOT_OWN"] = "BootyBayBroker · this variant's min buyout · %s"
-- Follows a warning on the same line. The age comes first, so that a narrow window cuts the words
-- and not the age.
L["SELL_SLOT_OWN_WARNED"] = "%s · this variant's min buyout"
L["SELL_SLOT_OTHER"] = "BootyBayBroker · that price is another variant's"
-- The same line where the price would bring less than a vendor pays: what is left after the auction
-- house's cut, then what a vendor pays, both money. Keep it short.
L["SELL_SLOT_UNDER_VENDOR"] = "Nets %s after the cut · a vendor pays %s"
-- A bait listing is a few cheap units far under the next price. "Post" is UI_CONFIRM_POST_NEXT and
-- "Sell tab" PREF_GROUP_SELL. "How far under" labels a choice of percentages.
L["PREF_SELL_BAIT_LABEL"] = "Bait listings"
L["PREF_SELL_BAIT"] = "Skip a few units far under the next price"
L["PREF_SELL_BAIT_HINT"] = "Where the next price holds ten times as many, the Sell tab and Post both price by it. A price you type or pick is kept."
L["PREF_SELL_BAIT_PERCENT_LABEL"] = "How far under"
-- One short line under the Sell tab's button: how many units, then how many percent under the next
-- price they are. _SKIPPED: the price box ignores them. _WARN: the player's price is as low as
-- theirs.
L["SELL_BAIT_SKIPPED"] = "BootyBayBroker · skipped %s listed %s%% lower"
L["SELL_BAIT_WARN"] = "BootyBayBroker · %s listed %s%% under the next price"
-- Its hover: how many units, then their price.
L["SELL_BAIT_HOVER_LOW"] = "Cheapest: %s at %s"
L["SELL_BAIT_HOVER_NEXT"] = "Next price: %s at %s"

-- ── The minimap launcher's hover (UI/Window.lua) ────────────────────────────
--
-- Hints joined by line breaks into one tooltip body, one per gesture, each in the "Gesture:
-- what it does" shape: a capital first, no closing full stop. The drag's stands on the Classic
-- clients alone; the Shift-click's on the others, last of all, naming the window it shows by
-- PREF_LOOT_SESSION's words. The tooltip wraps at about 40 letters: keep it to one line.
L["UI_LAUNCHER_HINT_OPEN"] = "Left-click: open or close the window"
-- The same click where it opens one page: %s is that page's name (UI_NAV_*). Put it in quotes if it
-- is a verb in your language.
L["UI_LAUNCHER_HINT_OPEN_PAGE"] = "Left-click: open %s"
L["UI_LAUNCHER_HINT_MORE"] = "Right-click: open the settings"
L["UI_LAUNCHER_HINT_DRAG"] = "Drag: move this button around the minimap"
L["UI_LAUNCHER_HINT_LOOT"] = "Shift-click: loot and gold per hour"

-- ── What a page says when it has nothing to show ────────────────────────────
--
-- A title, a reason and, where there is one, what to do.
L["UI_STATE_EMPTY_TITLE"] = "Nothing here yet"
L["UI_STATE_EMPTY_BECAUSE"] = "There is nothing on this list."
L["UI_STATE_LOADING_TITLE"] = "Reading"
L["UI_STATE_LOADING_BECAUSE"] = "This takes a moment."
L["UI_STATE_ERROR_TITLE"] = "This section could not be read"
L["UI_STATE_ERROR_BECAUSE"] = "The addon could not read what it needed."
L["UI_STATE_ERROR_NEXT"] = "Sync with the desktop app, then reload."
L["UI_STATE_RELOAD"] = "Reload"
L["UI_STATE_UNSUPPORTED_TITLE"] = "Not available in this version of WoW"
L["UI_STATE_UNSUPPORTED_BECAUSE"] = "The addon does not offer this on this version of WoW."
L["UI_STATE_REFUSED_BECAUSE"] = "The game blocked the addon's press."
-- In the sidebar's window while the list is open at the auction house.
L["UI_STATE_EMPTY_IN_AH"] = "This list is open at the auction house."
-- The same with the place named: %s is a tab's caption. The two buttons bring that place into view.
L["UI_STATE_HELD_TAB"] = "This list is open on the %s tab of the auction house."
L["UI_STATE_HELD_WINDOW"] = "This list is open on the %s tab beside the auction house."
L["UI_STATE_HELD_SHOW"] = "Show the list"
L["UI_STATE_HELD_SHOW_AH"] = "Show the auction house"

-- Under each page's title below; whole sentences.
L["UI_SECTION_EMPTY_TASKS"] = "No tasks are waiting."
L["UI_SECTION_EMPTY_SHOPPING"] = "Nothing is on your shopping list yet."
L["UI_SECTION_EMPTY_AUCTIONING"] = "Nothing is queued to post."
L["UI_SECTION_EMPTY_CANCEL"] = "You have nothing posted on this realm."
L["UI_SECTION_EMPTY_MARKET"] = "No item has a price at this auction house yet."
L["UI_SECTION_EMPTY_MAIL"] = "Your task list has no mail to send."
L["UI_SECTION_EMPTY_VENDOR"] = "Nothing is queued for a vendor."
L["UI_SECTION_EMPTY_WAREHOUSE"] = "Nothing needs moving between your bags and banks."
L["UI_SECTION_EMPTY_DESTROY"] = "Nothing is queued to be destroyed."
L["UI_SECTION_EMPTY_LEDGER"] = "Nothing has been recorded on this character yet."
-- Titles over those sentences: no full stop.
L["UI_SECTION_EMPTY_TITLE_TASKS"] = "All clear"
L["UI_SECTION_EMPTY_TITLE_SHOPPING"] = "Nothing to buy"
L["UI_SECTION_EMPTY_TITLE_AUCTIONING"] = "Nothing to post"
L["UI_SECTION_EMPTY_TITLE_CANCEL"] = "Nothing to cancel"
L["UI_SECTION_EMPTY_TITLE_MARKET"] = "No prices yet"
L["UI_SECTION_EMPTY_TITLE_MAIL"] = "Nothing to send"
L["UI_SECTION_EMPTY_TITLE_VENDOR"] = "Nothing to trade"
L["UI_SECTION_EMPTY_TITLE_WAREHOUSE"] = "Nothing to move"
L["UI_SECTION_EMPTY_TITLE_DESTROY"] = "Nothing to destroy"
L["UI_SECTION_EMPTY_TITLE_LEDGER"] = "No records yet"

-- ── The Tasks page (UI/ViewTasks.lua) ───────────────────────────────────────
L["UI_TASKS_KIND_NOTE"] = "Note"
-- In the For column when a task is for no one character. A dash, not a word.
L["UI_TASKS_FOR_ANYONE"] = "—"
L["UI_TASKS_PICK"] = "Select a task to see where to do it."
-- %s is a page's name (UI_NAV_*).
L["UI_TASKS_GO_TO"] = "Go to %s"
L["UI_TASKS_COL_DETAILS"] = "Details"
L["UI_TASKS_META_ONE"] = "%d task"
L["UI_TASKS_META_MANY"] = "%d tasks"
L["UI_TASKS_TITLE_NONE"] = "No task list yet"
L["UI_TASKS_TITLE_EXPIRED"] = "Your task list is out of date"
L["UI_TASKS_TITLE_NO_CLOCK"] = "Waiting for the game's clock"
L["UI_TASKS_TITLE_EMPTY"] = "Your task list is empty"
L["UI_TASKS_TITLE_NO_LANE"] = "No task lists here"
-- The list has rows, but this version of the addon can show none of them.
L["UI_TASKS_TITLE_HIDDEN"] = "Nothing on your task list can be shown"
-- Without the desktop app no list is on its way, so no "yet".
L["UI_TASKS_TITLE_STANDALONE"] = "No task list"
-- Numbered steps shown when there is no task list. "In-game tasks" and "Publish" are the website's
-- words: use them as the site shows them in your language. "Reload now" is UI_TASKS_RELOAD.
L["UI_TASKS_STEP_INSTALL"] = "Install the desktop app from bootybaybroker.com."
L["UI_TASKS_STEP_MAKE"] = "Write notes under In-game tasks on bootybaybroker.com."
L["UI_TASKS_STEP_PUBLISH"] = "Press Publish there."
L["UI_TASKS_STEP_RELOAD"] = "With the desktop app running, press Reload now."
-- In _EXPIRED_AT %s is a time ("14:05", "Sep 03 14:05").
L["UI_TASKS_NONE_NO_LANE"] = "Task lists are not available on this version of WoW."
L["UI_TASKS_EXPIRED"] = "It has expired."
L["UI_TASKS_EXPIRED_AT"] = "It expired at %s."
L["UI_TASKS_NO_CLOCK"] = "The game has not given a time yet, so the task list cannot be shown."
L["UI_TASKS_EMPTY"] = "Nothing on it is for this account right now."
-- The second is a label over buttons that open the player's own lists.
L["UI_TASKS_RELOAD"] = "Reload now"
L["UI_TASKS_WITHOUT_LIST"] = "You can use these without a task list:"
-- The window a task needs: first as a place, then as what to do.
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
-- For a task that needs no window, a note, and a note already acknowledged.
L["UI_TASKS_DETAIL_ANYWHERE"] = "Anywhere"
L["UI_TASKS_DETAIL_NOTE"] = "Read it, then acknowledge"
L["UI_TASKS_DETAIL_ACKED"] = "Acknowledged"
-- Why a task is blocked, in a few words for a column.
L["UI_TASKS_WHY_CHARACTER"] = "Another character's task"
L["UI_TASKS_WHY_REALM"] = "Another realm's task"
L["UI_TASKS_WHY_COMBAT"] = "In combat"
L["UI_TASKS_WHY_OFF"] = "Switched off in the addon"
L["UI_TASKS_WHY_UNSUPPORTED"] = "Not on this version of WoW"
L["UI_TASKS_WHY_NEUTRAL"] = "At a neutral auction house"
L["UI_TASKS_WHY_OTHER"] = "Cannot run here"
-- After a state word and a colon, so lower case. In the first, %s is a page's name (UI_NAV_*).
L["UI_TASKS_READY_BECAUSE"] = "you can do it now in the %s section."
L["UI_TASKS_QUEUED_AH"] = "you can do it once the auction house is open."
L["UI_TASKS_QUEUED_MAILBOX"] = "you can do it once a mailbox is open."
L["UI_TASKS_QUEUED_MERCHANT"] = "you can do it while you talk to a merchant."
L["UI_TASKS_QUEUED_BANK"] = "you can do it once your bank is open."
L["UI_TASKS_QUEUED_PROFESSION"] = "you can do it once the profession window is open."
L["UI_TASKS_BLOCKED_BECAUSE"] = "this task cannot run here."
-- The first is not sent yet; the second already is.
L["UI_TASKS_DONE_BECAUSE"] = "acknowledged; reload or log out to sync it."
L["UI_TASKS_DONE_SYNCED_BECAUSE"] = "acknowledged; the desktop app has synced it."
-- %s is a time ("18:00", "Sep 03 18:00"), never a countdown.
L["UI_TASKS_META_ONE_UNTIL"] = "%d task · until %s"
L["UI_TASKS_META_MANY_UNTIL"] = "%d tasks · until %s"
-- How many of what the task asks for are done.
L["UI_TASKS_DETAIL_PROGRESS"] = "%d of %d done"
-- %s is a character.
L["UI_TASKS_DETAIL_FOR"] = "For %s"
-- For a note that cannot be acknowledged here.
L["UI_TASKS_DETAIL_READ"] = "Read it"
-- The game does not let the addon do this one.
L["UI_TASKS_DETAIL_BY_HAND"] = "Do it by hand"
-- One word that does not suggest a setting of the player's (ACTION_REASON_RELEASE_OFF).
L["UI_TASKS_WHY_PAUSED"] = "Paused"
-- A note's state: it is read, not worked.
L["UI_TASKS_STATE_TO_READ"] = "To read"
-- After a colon. "Results of tasks you run in game" is a setting of the desktop app: keep it in
-- English. _UNKNOWN must not claim that the player turned it off.
L["UI_TASKS_NOTE_SYNC_OFF"] = "a note on your task list; to acknowledge it, turn on \"Results of tasks you"
    .. " run in game\" in the desktop app."
L["UI_TASKS_NOTE_SYNC_UNKNOWN"] = "a note on your task list; you can acknowledge it when \"Results of tasks"
    .. " you run in game\" is on in the desktop app."
-- After "Done:".
L["UI_TASKS_COMPLETE_BECAUSE"] = "nothing is left to do on this task."
-- How many are done, then another lower-case sentence such as UI_TASKS_QUEUED_AH.
L["UI_TASKS_PROGRESS_BECAUSE"] = "%d of %d done; %s"
-- After "Ready:". "Crafting" is UI_NAV_CRAFTING and "Gather" is CRAFT_TAB_GATHER.
L["UI_TASKS_READY_GATHER"] = "collect them anywhere; the Crafting section's Gather tab counts what you have."
-- One task ran out while the task list is still current. The second follows "Blocked:".
L["UI_TASKS_WHY_TASK_EXPIRED"] = "This task expired"
L["UI_TASKS_TASK_EXPIRED_BECAUSE"] = "this task expired."

-- ── The dock (UI/AHDock.lua) ────────────────────────────────────────────────
--
-- The tab captions, then the word on our tab in the auction house's own row, which opens
-- the pane inside the house on Retail and WoW Forever and toggles the separate window
-- elsewhere. Shopping, Auctioning and Cancel scan are read only while that surface has
-- registered no caption of its own (UI.RegisterDockSurface), and match the sidebar's nav
-- rows. Title Case: these are captions on a tab, not reasons under a title.
L["UI_DOCK_TAB_STATUS"] = "Status"
L["UI_DOCK_TAB_SCAN"] = "Scan"
-- The Scan tab while a scan runs: `%d%%` is a number and the percent sign. The tab's width is fixed
-- for this text, so add nothing.
L["UI_DOCK_TAB_SCAN_PERCENT"] = "Scan %d%%"
L["UI_DOCK_TAB_SHOPPING"] = "Shopping"
-- Watch's own tab, on WoW Forever only, between Shopping and Auctioning: the mode's name
-- (see the Watch section below). Use the shortest natural word for it, a verb where that
-- is shorter than the noun (German "Beobachten", not "Beobachtung"): the row holds up to
-- seven tabs and has no room to spare.
L["UI_DOCK_TAB_WATCH"] = "Watch"
-- The Deals tab, after Shopping: what can be bought here and sold for more, in the word of
-- MARKET_CHIP_DEALS, the same list in the Market. UI_DOCK_TAB_UPGRADES, on WoW Forever only: gear
-- for sale that makes the character better, in VENDOR_OUT_UPGRADE's word. Both share the row of
-- tabs with five more: one short noun each.
L["UI_DOCK_TAB_DEALS"] = "Deals"
L["UI_DOCK_TAB_UPGRADES"] = "Upgrades"
L["UI_DOCK_TAB_AUCTIONING"] = "Auctioning"
L["UI_DOCK_TAB_CANCEL"] = "Cancel scan"
-- The addon's own tab at the auction house. A product name: do not translate it.
L["UI_DOCK_IN_AH"] = "BootyBayBroker"
-- The same tab at a merchant: how many carried stacks the addon would sell and how many goods it would buy.
L["UI_DOCK_IN_AH_COUNT"] = "BootyBayBroker (%d)"
-- In place of the name on the old auction house, where AH_TAB_LABEL already stands in the same row.
L["UI_DOCK_IN_AH_LEGACY"] = "Buying and selling"

-- ── The Scan tab ────────────────────────────────────────────────────────────
L["UI_DOCK_SCAN_TITLE"] = "WoW Forever auction house scan"
-- On Retail and MoP Classic.
L["UI_DOCK_SCAN_TITLE_CLASSIC"] = "Auction house scan"
L["UI_DOCK_SCAN_NOW"] = "Scan now"
L["UI_DOCK_SCAN_TIP"] = "Asks this auction house for every listing at once. Leave the"
    .. " window open until it finishes."
-- Added to that hover. The limit is the game's, for the whole account.
L["UI_DOCK_SCAN_TIP_ALLOWANCE"] = "Your account can run one whole-market scan every 15 minutes."
-- Titles over the lines below: no full stop. _LOADED means the desktop app's prices are in and no
-- scan is needed.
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
L["UI_DOCK_SCAN_IDLE_MANUAL"] = "The automatic scan is off."
-- Under "Prices loaded": %s is an age ("6 m ago").
L["UI_DOCK_SCAN_IDLE_DELIVERED"] = "Updated %s."
L["UI_DOCK_SCAN_WAITING"] = "The auction house has not allowed a scan yet."
-- The addon stops waiting after that time.
L["UI_DOCK_SCAN_ASKED_BOUND"] = "Waiting for the auction house to answer. It can take up to two minutes."
L["UI_DOCK_SCAN_ASKED_BOUND_LONG"] = "Waiting for the auction house to answer. It can take up to five minutes."
-- %d is how many seconds the last scan took; "s" is the short form of seconds.
L["UI_DOCK_SCAN_ASKED_TOOK"] = "Waiting for the auction house. Last time it took %d s."
-- Under "Scan complete".
L["UI_DOCK_SCAN_PRICED"] = "Your item tooltips and bags now use this scan's prices."
-- The same where the player switched off the bag line or the tooltip prices.
L["UI_DOCK_SCAN_PRICED_TOOLTIPS"] = "Your item tooltips now use this scan's prices."
L["UI_DOCK_SCAN_PRICED_BAGS"] = "Your bags now use this scan's prices."
L["UI_DOCK_SCAN_READING"] = "Read %s of %s."
-- Listings read, then all of them. Where closing the auction house would lose the scan.
L["UI_DOCK_SCAN_READING_KEEP_OPEN"] = "Read %s of %s. Keep the auction house open until the"
    .. " scan finishes."
-- %s is a count of listings. How many more will come is not known.
L["UI_DOCK_SCAN_READING_MORE"] = "Read %s so far. Keep the auction house open until the scan"
    .. " finishes."
-- How a scan ended.
L["UI_DOCK_SCAN_DONE"] = "Scan complete"
L["UI_DOCK_SCAN_REFUSED"] = "The game refused the scan request. Try again after a reload."
L["UI_DOCK_SCAN_NO_API"] = "This version of WoW does not provide the auction house scan"
    .. " call."
L["UI_DOCK_SCAN_DROPPED"] = "The auction house dropped the request. Try again in a few"
    .. " minutes."
L["UI_DOCK_SCAN_PARTIAL"] = "The game could not read some listings."
-- Retail, where a scan counts only when every listing was read. It suggests no retry: the next scan
-- has to wait.
L["UI_DOCK_SCAN_NOTHING_PRICED"] = "The scan could not read every listing, so nothing was"
    .. " priced."
-- %s is how many items (ITEM_COUNT).
L["UI_DOCK_SCAN_ITEMS_UNREAD"] = "This scan priced everything except %s the game did not"
    .. " load."
-- How many listings the desktop app shares, then all that were read. The player's own prices still
-- use all of them.
L["UI_DOCK_SCAN_SHARED_PART"] = "The desktop app shares %s of these %s: one upload holds no"
    .. " more."
-- Listings read, then all of them (STATUS_LISTING_MANY).
L["UI_DOCK_SCAN_CUT_SHORT"] = "The auction house closed after %s of %s were read, so this"
    .. " scan priced nothing. Keep it open until the scan finishes."
-- On Retail and WoW Forever, where the line stays until the next scan, so the advice is for next
-- time.
L["UI_DOCK_SCAN_CUT_SHORT_NEXT_TIME"] = "The auction house closed after %s of %s were read, so this scan priced nothing. Next time, keep it open."
-- A third reading under "Scan incomplete": the house answered with no listings at all
-- (empty, or not ready yet), so nothing was read. The allowance is spent all the same: on
-- MoP Classic the countdown on the row under it says when the next scan can run, and on
-- Retail and WoW Forever Scan now reads page by page meanwhile.
L["UI_DOCK_SCAN_EMPTY"] = "The auction house answered with no listings. It may not have been ready; scan again."
-- WoW Forever, where only a newer desktop app is missing.
L["UI_DOCK_SCAN_NEUTRAL_UPDATE"] = "Update the BootyBayBroker desktop app to scan this house; until then, use your faction's auction house."
-- Why Scan now is greyed; SCANMSG_REPLICATE_WAIT shows the time left.
L["UI_DOCK_SCAN_WAIT_REASON"] = "The auction house allows one whole-market scan every 15"
    .. " minutes."
-- An age and a count of listings. Not "saved": the scan reaches the disk at the next reload.
L["UI_DOCK_SCAN_LAST"] = "Last scan: %s, %s"
L["UI_DOCK_SCAN_SAVE"] = "Reload to save"
L["UI_DOCK_SCAN_SAVE_TIP"] = "Reloads your interface to save this scan now."
-- On Retail and WoW Forever. It must fit one line of a button.
L["UI_DOCK_SCAN_SAVE_NOW"] = "Save now (reload)"
-- %s is that scan's age ("15 m ago", "just now").
L["UI_DOCK_SCAN_SAVE_TIP_AGO"] = "Reload or log out to save your scan from %s."
-- The words of AH_TAB_SCAN_REWARD.
L["UI_DOCK_SCAN_REWARD_FOREVER"] = "When a scan finishes, your item tooltips and bags show this"
    .. " realm's prices right away."
-- Why the reload button is greyed. It must stay on one line.
L["UI_DOCK_SCAN_COMBAT"] = "In combat: reload once the fight ends."

-- ── /bbb verify (Verify.lua) ────────────────────────────────────────────────
--
-- A report for bug hunting: the values inside it stay in English, because reports are compared.
L["VERIFY_HEADER"] = "Action verify: it reads this client and changes nothing."
L["VERIFY_IDENTITY"] = "identity: %s"
L["VERIFY_GENERATION"] = "auction generation: %s (evidence: %s)"
L["VERIFY_PLAN"] = "task list: %s"
L["VERIFY_LANES"] = "lanes: %s"
L["VERIFY_ADAPTER_ROW"] = "%s: %s"
L["VERIFY_REFUSAL_ROW"] = "refusals: %s"
-- Which other addons the game blamed. It often blames another addon for a fault of ours.
L["VERIFY_FOREIGN_REFUSAL_ROW"] = "other addons: %s"
L["VERIFY_NO_ADAPTERS"] = "None of the addon's actions loaded, so none of them can run. Reinstall"
    .. " the addon."
-- The game writes saved data only at /reload, logout or quit.
L["VERIFY_RECORDED"] = "/reload or logging out saves the lines above to SavedVariables."
L["VERIFY_NOT_RECORDED"] = "Copy the lines above to report them. This client could not store the record."

-- ── Searching the auction house (AHCoordinator.lua) ─────────────────────────
--
-- Shared by shopping, auctioning and the cancel scan. Lower-case fragments.
L["AHC_NOT_READY_AH_CLOSED"] = "open the auction house first"
L["AHC_NOT_READY_COMBAT"] = "not while you are in combat"
L["AHC_NOT_READY_THROTTLED"] = "the auction house is throttling; waiting for a turn"
L["AHC_NOT_READY_GENERATION"] = "this addon does not recognise this auction house"
L["AHC_NOT_READY_DISABLED"] = "auction-house actions are switched off"
L["AHC_NOT_READY_UNSUPPORTED"] = "this version of WoW does not let an addon act at the auction house"

-- ── Search results (AHSearch.lua) ───────────────────────────────────────────
--
-- Only "checked all %d listings" means the whole market was read; keep the three "checked" lines
-- apart. "Bid-only" listings have no buyout price.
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
-- The search stopped early, so others may still be selling the item.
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
-- answer at all (_NO_ANSWER): no claim about the market, only what came back. _NO_ANSWER is also
-- said after "Not done:" of a press of Post the house never answered.
L["AH_SEARCH_NONE_SENT"] = "the auction house sent no listings"
L["AH_SEARCH_NO_ANSWER"] = "the auction house did not answer"
L["AH_SEARCH_SOLD_OUT"] = "nothing at or below your max price right now"
L["AH_SEARCH_SOLD_OUT_BID_ONLY"] =
    "nothing at or below your max price (%d bid-only listings not shown; guided buying buys at"
    .. " buyout)"
L["AH_SEARCH_SOLD_OUT_BID_ONLY_ONE"] =
    "nothing at or below your max price (%d bid-only listing not shown; guided buying buys at"
    .. " buyout)"
-- The same for a search without a max price.
L["AH_SEARCH_NONE"] = "nothing to buy right now"
L["AH_SEARCH_NONE_BID_ONLY"] =
    "nothing to buy (%d bid-only listings not shown; guided buying buys at buyout)"
L["AH_SEARCH_NONE_BID_ONLY_ONE"] =
    "nothing to buy (%d bid-only listing not shown; guided buying buys at buyout)"
-- WoW Forever: do not say that the listings are another variant, nor that this one is sold out.
L["AH_SEARCH_VARIANT_UNREAD"] = "could not tell if %d listings are this variant"
L["AH_SEARCH_VARIANT_UNREAD_ONE"] = "could not tell if 1 listing is this variant"

-- ── Why an item cannot be posted (AHPost.lua) ───────────────────────────────
L["AH_POST_BLOCK_ADAPTER_DISABLED"] = "posting is switched off"
L["AH_POST_BLOCK_ADAPTER_UNSUPPORTED"] = "the game does not let this addon post"
L["AH_POST_BLOCK_WRONG_GENERATION"] =
    "this realm's auction house is not the one this post was prepared for"
L["AH_POST_BLOCK_WRONG_CHARACTER"] = "this post was selected for another character"
-- %s is a character.
L["AH_POST_BLOCK_WRONG_CHARACTER_NAMED"] = "this post was selected for %s"
L["AH_POST_BLOCK_IN_COMBAT"] = "not while you are in combat"
L["AH_POST_BLOCK_CLIENT_REFUSED"] = "the game refused this post"
L["AH_POST_BLOCK_ITEM_ABSENT"] = "that item is not in your bags"
L["AH_POST_BLOCK_QTY_SHORT"] = "your bags hold fewer than this post needs"
L["AH_POST_BLOCK_VARIANT_UNRESOLVED"] =
    "the game has not said yet which version of that item this is"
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
-- "the warning" is the game's own, before maintenance; only the player may accept it.
L["AH_POST_BLOCK_CLIENT_WARNING"] =
    "the auction house warned about posting right now, so nothing was posted; post it in the"
    .. " auction house's own window to accept the warning"
-- Every caged pet is the same item to the auction house, so the wrong one could be posted.
L["AH_POST_BLOCK_CAGED_PET"] = "caged pets are not supported yet; post them by hand"
-- Skipped, not refused: the price fell under the player's own limit.
L["AH_POST_SKIP_BELOW_MIN"] = "the price this would post at is under your min price"
-- Added after a reason: the split stack is still in the player's bags.
L["AH_POST_SPLIT_STRANDED"] = "part of a stack was split off for this post and not used"
-- ── The queue of items to post ──────────────────────────────────────────────
--
-- Reasons to wait, not refusals: each row gets its price later.
L["AH_POST_DEFER_NOT_PRICED"] = "not priced yet"
L["AH_POST_DEFER_RESERVED"] = "another row in this queue is holding these"
L["AH_POST_DEFER_ITEM_DATA"] = "the game has not loaded this item yet"
L["AH_POST_DEFER_SCAN_RUNNING"] = "a market scan is running; your searches wait for it"
L["AH_POST_DEFER_BUDGET_SPENT"] =
    "no searches left this visit; close and reopen the auction house"
L["AH_POST_DEFER_PRICE_STALE"] = "re-checking the price"
L["AH_POST_DEFER_OWNED_UNREAD"] = "reading your auctions to check your posting cap"
-- Without the whole market the lowest price is unknown, and undercutting a guess would lower the
-- player's own price.
L["AH_POST_BLOCK_LOWEST_UNKNOWN"] =
    "the whole market could not be read; nothing was undercut"
-- What became of a post.
L["AH_POST_OUTCOME_CONFIRMED"] = "Listed"
L["AH_POST_OUTCOME_FAILED"] = "the game refused the post; nothing was listed"
-- Said once after the game refused a press that set out to list several identical items, or never
-- answered it: from there each press lists one, for this visit or until the next login.
L["AH_POST_ONE_A_PRESS"] = "posting one at a time for now"
L["AH_POST_OUTCOME_UNKNOWN"] = "the post could not be confirmed; check My auctions, then press Price all items to carry on"
-- What changed since the player's press; the next press agrees to it.
L["AH_POST_DIFF_SHORTFALL"] = "post %d instead of %d"
L["AH_POST_DIFF_PRICE_MOVED"] = "the price moved to %s each"
L["AH_POST_DIFF_CAP_REDUCED"] = "this task's posting limit allows %d more"
-- Two lines under AUC_TITLE_TYPED_LOW: the task list's price, then what a vendor pays, or the
-- market value with its age.
L["AH_POST_DIFF_LOW_PRICE"] = "Your task list posts at %s each"
L["AH_POST_DIFF_VENDOR_PAYS"] = "The vendor pays %s each"
L["AH_POST_DIFF_MARKET_VALUE"] = "Market value %s · %s"
-- "posting limit" is the most the task may list; "newer than this addon" means made for a later
-- version.
L["AH_POST_ROW_WRONG_REALM"] = "this post belongs to another realm and faction"
L["AH_POST_ROW_SCHEMA_UNSUPPORTED"] = "this task list is newer than this addon; update the addon"
L["AH_POST_ROW_REVALIDATION_DIFF"] = "something changed; check the difference before posting"
L["AH_POST_ROW_THROTTLED"] = "the auction house is busy; try again in a moment"
-- Nothing was sent, and the button works again shortly.
L["AH_POST_ROW_CLIENT_BUSY"] = "Nothing posted: the auction house is busy with another request. Press again in a moment."
-- "Sell slot" is the auction house's own.
L["AH_POST_ROW_SELL_SLOT"] = "it is in the auction house's Sell slot; post it there or take it out"
-- Locked by a move or a trade, for example.
L["AH_POST_ROW_SLOT_LOCKED"] = "that stack is in use; try again in a moment"
L["AH_POST_ROW_TASK_LIMIT"] = "this task's posting limit for this item is already reached"
L["AH_POST_ROW_TASK_LISTED"] = "listed in full; nothing left to post"
-- ── The cancel scan (AHCancel.lua) ──────────────────────────────────────────
--
-- Why it could not look at the player's own auctions.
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
-- After "Not done": only one price was being checked again, and the scan itself is finished. "press
-- again" is the bar's own button.
L["AHCANCEL_RECHECK_BUDGET_SPENT"] =
    "no searches left this visit; close and reopen the auction house to re-check this price"
L["AHCANCEL_RECHECK_PAGES_SPENT"] =
    "this item cannot be searched again on this visit; close and reopen the auction house"
    .. " to re-check this price"
L["AHCANCEL_RECHECK_UNREAD"] = "the price could not be checked; press again to check it once more"
-- ── Cancelling an auction (AHCancel.lua) ────────────────────────────────────
--
-- On the old auction house the deposit is lost and its amount cannot be read, so that sentence
-- names no number. _INDEX_MISMATCH: the list changed, and cancelling by position could take the
-- wrong auction.
L["AH_CANCEL_BLOCK_ADAPTER_DISABLED"] = "cancelling is switched off"
L["AH_CANCEL_BLOCK_ADAPTER_UNSUPPORTED"] =
    "the game does not let an addon cancel auctions; cancel it in the auction house's own"
    .. " window"
L["AH_CANCEL_BLOCK_WRONG_GENERATION"] =
    "this realm's auction house is not the one this cancel was prepared for"
L["AH_CANCEL_BLOCK_WRONG_CHARACTER"] = "this cancel was selected for another character"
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
-- ── Buying (AHBuy.lua) ──────────────────────────────────────────────────────
--
-- A bought item arrives by mail. The old auction house never says that a purchase worked, so
-- AH_BUY_UNCONFIRMED is normal there: keep the mail check, or the player may pay twice.
-- AH_BUY_OVER_DELIVERY is a question: a stack cannot be split.
L["AH_BUY_PLAN_STALE"] = "your task list is out of date; the next one from the desktop app can load on its own, or right away after a reload"
L["AH_BUY_NOT_AVAILABLE_HERE"] = "this task belongs to another realm or another character"
L["AH_BUY_NOT_AVAILABLE_CHARACTER_NAMED"] = "this task belongs to %s"
-- At a neutral (goblin) auction house: the realm and the character are right, only the house is
-- not.
L["AH_TASK_NEUTRAL_HOUSE"] = "this auction house is a neutral one;"
    .. " the task is for your faction's house"
L["AH_BUY_SWITCHED_OFF"] = "guided buying is switched off"
L["AH_BUY_UNSUPPORTED"] = "buying is not supported here"
-- The addon buys only at the buyout price.
L["AH_BUY_BID_UNSUPPORTED"] = "this task asks for a bid, and guided buying buys only at buyout"
L["AH_BUY_NOT_BUYABLE_QTY"] = "this task sets no quantity, so nothing is bought for it"
L["AH_BUY_NOT_BUYABLE_CAP"] = "this task has no max price to buy under, so nothing is bought for it"
L["AH_BUY_NOT_BUYABLE"] = "nothing can be bought for this task"
L["AH_BUY_AH_CLOSED"] = "open the auction house first"
L["AH_BUY_COMBAT"] = "not while you are in combat"
-- "it" is the auction house. Opening it again lets the addon read which kind it is.
L["AH_BUY_WRONG_GENERATION"] =
    "the addon lost track of the auction house, so reopen it and search again"
L["AH_BUY_WRONG_PAGE"] = "load page %d to buy this listing"
-- Loading a page would not help here, so do not name one.
L["AH_BUY_PAGE_UNTRACKED"] = "the game will not say which page the auction house"
    .. " is showing, so buying from the list is off here"
L["AH_BUY_PAGE_UNKNOWN"] = "search again so the page is known"
L["AH_BUY_LISTING_MOVED"] = "that listing changed while you were reading it; search again"
-- For an item with variants ("of the Bear"): the listing is another one, or could not be read.
L["AH_BUY_OTHER_VARIANT"] = "that listing is another variant of this item"
L["AH_BUY_VARIANT_UNREAD"] = "that listing's variant could not be read"
L["AH_BUY_OWN_AUCTION"] = "that listing is your own"
L["AH_BUY_OVER_DELIVERY"] = "this buys %d; you asked for %d more"
L["AH_BUY_CAP_EXCEEDED"] = "that costs more than your max price allows"
L["AH_BUY_CAP_EXCEEDED_TOTAL"] = "this costs %s, more than the %s you set for the whole purchase"
L["AH_BUY_CAP_STALE"] = "your max price has not been refreshed lately; check it before you buy"
L["AH_BUY_CAP_OVER_HELD"] = "your max price is over %d times your in-game market value or min buyout for this item; check it before you buy"
-- The same for an item without a max price: the listing itself is too dear.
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
-- A button: "I" is the player, who looked in the mail. It buys nothing and only clears the open
-- question, so use no word for buying again.
L["AH_BUY_TRY_AGAIN"] = "I checked my mail, start over"
-- Only that character's bags and mail can answer it. %s is the character.
L["AH_BUY_UNCONFIRMED_ELSEWHERE"] = "waiting on a purchase by %s that could not be confirmed; check that character's bags and"
    .. " mail"
L["AH_BUY_UNCONFIRMED_ELSEWHERE_UNNAMED"] = "waiting on another character's purchase that could not be confirmed; check that"
    .. " character's bags and mail"
-- ── Buying stackable goods (AHBuy.lua) ──────────────────────────────────────
--
-- The auction house first quotes a price, and a second press accepts it. In AH_BUY_QUOTE_CHANGED
-- the %s are the old price and the new one.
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

-- ── Warehouse, mail, vendor and destroy tasks (Logistics.lua) ───────────────
--
-- The _BLOCKED_ lines follow a title and a colon, so lower case with a full stop.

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
-- %s is a character.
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
L["LOGISTICS_STATE_EMPTY"] = "Your task list has nothing for this section."
L["LOGISTICS_STATE_PLAN_EXPIRED"] = "Your task list has expired."
L["LOGISTICS_STATE_NO_PLAN_THIS_COMPUTER"] = "No task list on this computer. Task lists come"
    .. " from the desktop app."
L["LOGISTICS_NO_SYNC_LANE"] = "Task lists are not available on this version of WoW."
L["LOGISTICS_ADAPTER_DISABLED"] = "This action is switched off in the addon."
L["LOGISTICS_NOT_VERIFIED_ON_THIS_CLIENT"] = "Nobody has confirmed this action on this version of WoW yet."
L["LOGISTICS_STATE_READY"] = "Ready."
L["LOGISTICS_STATE_BLOCKED"] = "%d of %d cannot start right now."
-- How many items are done, then how many the task asked for.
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
-- A row's state; the others are UI_STATUS_*. The _REASON_ words follow a state ("Waiting · bank
-- closed"), so lower case.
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
-- Where an item is, which way a sale goes, and how an item is broken down.
L["LOGISTICS_PLACE_BAGS"] = "bags"
L["LOGISTICS_PLACE_BANK"] = "bank"
L["LOGISTICS_PLACE_REAGENT_BANK"] = "reagent bank"
L["LOGISTICS_PLACE_WARBAND_BANK"] = "warband bank"
L["LOGISTICS_PLACE_GUILD_BANK"] = "guild bank"
L["LOGISTICS_PLACE_MAIL"] = "mailbox"
L["LOGISTICS_PLACE_AUCTIONS"] = "auctions"
L["LOGISTICS_DIRECTION_SELL"] = "sell"
L["LOGISTICS_DIRECTION_BUY"] = "buy"
L["LOGISTICS_METHOD_MILL"] = "mill"
L["LOGISTICS_METHOD_PROSPECT"] = "prospect"
L["LOGISTICS_METHOD_DISENCHANT"] = "disenchant"
-- How well the last sync could see the two ends of a move.
L["LOGISTICS_COVERAGE_OBSERVED"] = "seen"
L["LOGISTICS_COVERAGE_PARTIAL"] = "partly seen"
L["LOGISTICS_COVERAGE_NOT_OBSERVED"] = "not seen yet"
L["LOGISTICS_COVERAGE_UNSUPPORTED"] = "not readable in this version of WoW"
L["LOGISTICS_COVERAGE_DISABLED"] = "not collected"
L["LOGISTICS_NOTE_PLACE"] = "%s: %s"
L["LOGISTICS_NOTE_UNPLANNED_ONE"] = "%d move could not be worked out from what the last sync saw."
L["LOGISTICS_NOTE_UNPLANNED_MANY"] = "%d moves could not be worked out from what the last sync saw."
L["LOGISTICS_NOTE_BLOCKED"] = "This move cannot be made: %s"
-- On the action bar: an amount, where an item goes, and how far a task is.
L["LOGISTICS_CONTEXT_QTY"] = "×%d"
L["LOGISTICS_NOTE_MOVE"] = "%s → %s"
L["LOGISTICS_NOTE_MAIL"] = "to %s"
L["LOGISTICS_NOTE_SELL"] = "sell · %d of %d done"
L["LOGISTICS_NOTE_BUY"] = "buy · %d of %d still to buy"
L["LOGISTICS_META_JOIN"] = "%s · %s"
L["LOGISTICS_SKIP_ALWAYS"] = "Skip this item in every task"
L["LOGISTICS_SKIP_UNDO"] = "Stop skipping this item"
-- "Stop skipping this item" is LOGISTICS_SKIP_UNDO.
L["LOGISTICS_SKIP_ALWAYS_TIP"] = "Skips it on this realm and faction until you press Stop skipping this item. Your own Warehouse rules still move it."
L["LOGISTICS_SKIP_TASK"] = "Skip this task"
L["LOGISTICS_SKIP_TASK_UNDO"] = "Stop skipping this task"
L["LOGISTICS_SKIPPED_TASK"] = "you skipped this task; it is offered again after a reload or the next task list."
L["LOGISTICS_GUIDED_MAIL_SET"] = "open the mailbox, attach all %d items listed above and send it yourself."
L["LOGISTICS_MAIL_CUT"] = "this window is too small to show the whole mail; make it taller to send from here."
L["LOGISTICS_MAIL_CHANGED"] = "this mail changed since you read it; nothing was sent. Pick its row again to read it as it is now."
L["LOGISTICS_MAIL_ROW_CHANGED"] = "Changed; the mail above now shows its current contents"
L["LOGISTICS_MARK_DONE"] = "Mark as done"
-- A skip list belongs to one realm and faction. In _FULL %d is the most items it holds; in
-- _MARKETS_FULL it is how many such lists there may be, not how many realms. Keep the commands as
-- typed; <item> is what the player types.
L["LOGISTICS_SKIP_FULL"] = "Your skip list is full (%d items). Type /bbb logistics unskip <item>."
L["LOGISTICS_SKIP_MARKETS_FULL"] = "All %d skip lists are in use. On a realm with one, type /bbb logistics unskip all."
L["LOGISTICS_PICK_A_ROW"] = "pick a row in the list to work it."
L["LOGISTICS_TITLE_NOTHING_SELECTED"] = "Nothing selected"
L["LOGISTICS_PICK_A_MAIL_ROW"] = "pick a row in the task list above to send it."
L["LOGISTICS_DONE_THIS_SESSION"] = "you finished this one; pick the next row."
L["LOGISTICS_MARKED_DONE"] = "you marked this task done; it is offered again after a reload or the next task list."
L["LOGISTICS_OUTCOME_MOVED"] = "the stack landed."
L["LOGISTICS_OUTCOME_BOUGHT"] = "bought; it is in your bags."
L["LOGISTICS_OUTCOME_BOUGHT_PART"] = "bought; %d of %d still to buy."
L["LOGISTICS_OUTCOME_NOT_DESTROYED"] = "nothing was destroyed."
L["LOGISTICS_OUTCOME_SOLD"] = "%d sold; this list moves on."
L["LOGISTICS_OUTCOME_SOLD_PART"] = "sold; %d of %d still to sell."
L["LOGISTICS_OUTCOME_NOT_SOLD"] =
    "nothing has left your bags yet; sell it at the merchant, then press again."

-- ── Shopping (UI/Shopping.lua) ──────────────────────────────────────────────
L["SHOP_PICK_TITLE"] = "Nothing selected"
L["SHOP_PICK_A_TASK"] = "Pick an item in the list to buy it."
L["SHOP_SEARCH"] = "Search this item"
L["SHOP_COL_EACH"] = "Unit price"
L["SHOP_COL_TOTAL"] = "Total"
-- Over the listings that "Buy next" buys from; %s is an age ("3 m ago").
L["SHOP_BAND_TITLE"] = "Listings at or under your max price · read %s"
-- The same for an item without a max price.
L["SHOP_BAND_TITLE_ANY"] = "Listings · read %s"
L["SHOP_CAP_LABEL"] = "Max price each"
L["SHOP_NOT_SEARCHED"] = "Not searched yet."
L["SHOP_QTY_PROGRESS"] = "%d of %d"
L["SHOP_LIST_QTY"] = "%d/%d"
L["SHOP_STOCK_HAVE"] = "%d in your bags and bank"
L["SHOP_STATUS_WAITING"] = "Not searched"
L["SHOP_STATUS_SEARCHED"] = "Searched"
L["SHOP_STATUS_UNCONFIRMED"] = "Not confirmed"

-- ── Running the whole list ──────────────────────────────────────────────────
--
-- Columns are narrow, so keep the _STATUS_ words short. "Yours only": every listing is the player's
-- own. SHOP_ALREADY_STOCKED ends the task without buying, so use another word than UI_BTN_SKIP,
-- which only goes to the next row.
L["SHOP_STATUS_UNDER_CAP"] = "Under max"
L["SHOP_STATUS_NONE_AT_CAP"] = "None at max"
L["SHOP_STATUS_OWN_ONLY"] = "Yours only"
L["SHOP_STATUS_PARTIAL"] = "Partial"
L["SHOP_STATUS_BLOCKED"] = "Blocked"
L["SHOP_STATUS_SKIPPED"] = "Skipped"
L["SHOP_SKIPPED"] = "Skipped. A later list can bring it back."
L["SHOP_RUN_START"] = "Run the list"
L["SHOP_RUN_STOP"] = "Stop"
-- The same press on a list with nothing left to buy: every line wants its whole amount again.
L["SHOP_RUN_OVER"] = "Start over"
L["SHOP_RUN_PROGRESS"] = "%d of %d searched"
L["SHOP_RUN_PACE"] = "About %s s per search"
-- In that average's place while Watch reads the house for deals: %s is the auction house's own word for the
-- category ("Weapons") and %d the page of it being read.
L["SHOP_WATCH_PAGE"] = "%s, page %d"
L["SHOP_RUN_THROTTLED_VISIT"] = "No searches left this visit. Close and reopen the auction house to continue."
-- On Retail and WoW Forever, where the player presses again himself.
L["SHOP_RUN_THROTTLED_BUSY"] = "The auction house is busy. Run the list again in a moment."
-- After the minute's messages are spent, on the strip under the list, counting down: SHOP_RUN_START is the press.
L["SHOP_RUN_AGAIN"] = "Search limit reached. Run the list again in %d s."
L["SHOP_RUN_DONE"] = "Every item on the list has been searched."
L["SHOP_REMAINING"] = "%d still wanted"
L["SHOP_REDUCE_REMAINING"] = "Subtract what I already have"
L["SHOP_ALREADY_STOCKED"] = "I have enough"
-- A small press at the end of the Quantity line, for one of the player's own lists: how many of what
-- they hold come off what is left to buy; SHOP_ALREADY_STOCKED's words where that is all of it. _HINT
-- is its hover. Keep the press as short as the English.
L["SHOP_SUBTRACT_HELD"] = "Subtract %d"
L["SHOP_SUBTRACT_HELD_HINT"] = "What is in your bags, bank and mail. The quantity stays."
L["SHOP_COL_STACKS"] = "Stacks"

-- ── Questions before a purchase (AHBuy.lua) ─────────────────────────────────
--
-- Each button says what it does, never "Confirm": it only answers the question, and the purchase is
-- the next press. "in-game" marks the player's own price data. A _WHY line that ends in a colon
-- goes on in its _FIGURE line, which holds money.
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
-- The same for a listing where no max price is set.
L["SHOP_ACK_OFFER_OVER_HELD"] = "Buy at this price anyway"
L["SHOP_ACK_OFFER_OVER_MARKET_WHY"] = "this listing is over %d times your in-game market value:"
L["SHOP_ACK_OFFER_OVER_BUYOUT_WHY"] = "this listing is over %d times your in-game min buyout:"
-- The same for stackable goods bought from several listings at once: %s is the dearest unit's
-- price, %d a multiple (3). Short clauses.
L["SHOP_ACK_FILL_OVER_MARKET_WHY"] = "up to %s each, over %d times your in-game market value."
L["SHOP_ACK_FILL_OVER_BUYOUT_WHY"] = "up to %s each, over %d times your in-game min buyout."
L["SHOP_ACK_FILL_SPREAD_WHY"] = "up to %s each, over %d times the cheapest listed."
-- The dearest unit's price now, the multiple, and the price that buying started at.
L["SHOP_ACK_FILL_SPREAD_FROM_WHY"] = "up to %s each, over %d times the %s you started buying it at."
-- The dearest unit when the purchase spans several prices. A few words in lower case.
L["SHOP_FILL_UP_TO"] = "up to %s each"
-- How many more units are wanted, and the price the next ones start at. A few words in lower case.
L["SHOP_FILL_REST"] = "%d more from %s"
-- How many units and what they cost together. "quoted" is a price the auction house gave and
-- "estimated" the addon's own guess: keep them apart. Nothing is bought yet, so never "buying". "s"
-- is seconds.
L["SHOP_QUOTE_SERVER"] = "%d units · the auction house quoted %s · %d s left"
L["SHOP_QUOTE_SERVER_ONE"] = "%d unit · the auction house quoted %s · %d s left"
L["SHOP_QUOTE_ESTIMATE"] = "%d units · estimated %s · the auction house has not quoted yet"
L["SHOP_QUOTE_ESTIMATE_ONE"] = "%d unit · estimated %s · the auction house has not quoted yet"
L["SHOP_QUOTE_NO_CLOCK"] = "%d units · the auction house quoted %s · the game does not say for how long"
L["SHOP_QUOTE_NO_CLOCK_ONE"] = "%d unit · the auction house quoted %s · the game does not say for how long"
L["SHOP_QUOTE_RAN_OUT"] = "%d units · the auction house quoted %s · that quote ran out"
L["SHOP_QUOTE_RAN_OUT_ONE"] = "%d unit · the auction house quoted %s · that quote ran out"
L["SHOP_QUOTE_WAITING"] = "waiting for the auction house to price this"
-- Pages are counted from 1.
L["SHOP_SEARCHING"] = "searching the auction house…"
L["SHOP_LOAD_PAGE"] = "Load page %d"
-- ── Moving items (MoveAdapter.lua) ──────────────────────────────────────────
--
-- Why a move cannot be made, in lower case after a title and a colon.
L["MOVE_REFUSAL_PLAN_OUT_OF_DATE"] = "your task list is out of date; the next one from the desktop"
    .. " app can load on its own, or right away after a reload."
L["MOVE_REFUSAL_SCHEMA_UNSUPPORTED"] = "the addon does not understand that move yet; update the addon."
L["MOVE_REFUSAL_VALIDATION_FAILED"] = "that move failed the addon's checks, so it is not offered."
-- The list moves one item from A to B and from B to A. Only its moves are refused.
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
L["MOVE_REFUSAL_QTY_SHORT"] = "you have fewer there than this move needs."
L["MOVE_REFUSAL_RESERVE_SHORT"] = "moving this many would dip into the amount you keep."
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
-- ── Sending mail (MailAdapter.lua) ──────────────────────────────────────────
L["MAIL_SEND_BLOCK_ADAPTER_DISABLED"] = "sending mail is switched off."
L["MAIL_SEND_BLOCK_ADAPTER_UNSUPPORTED"] = "the game does not let this addon send mail."
L["MAIL_SEND_BLOCK_MAILBOX_CLOSED"] = "open a mailbox first."
L["MAIL_SEND_BLOCK_WINDOW_HIDDEN"] = "the game's mail window is not on screen."
-- Sending would empty the letter the player has begun in the game's own Send tab, so the addon
-- waits.
L["MAIL_SEND_BLOCK_INBOX_BUSY"] = "your mail is still being opened."
L["MAIL_SEND_BLOCK_LETTER_UNFINISHED"] = "the game's Send tab holds a letter you began; send or clear it first."
L["MAIL_SEND_BLOCK_IN_COMBAT"] = "not while you are in combat."
L["MAIL_SEND_BLOCK_VALIDATION_FAILED"] = "this task is not sendable."
L["MAIL_SEND_BLOCK_PLAN_OUT_OF_DATE"] = "your task list is out of date; the next one from the"
    .. " desktop app can load on its own, or right away after a reload."
L["MAIL_SEND_BLOCK_ITEM_IGNORED"] = "this mail holds an item you skip in every task, so nothing is sent."
-- It is the sender who is wrong here, not the recipient.
L["MAIL_SEND_BLOCK_WRONG_CHARACTER"] = "another of your characters is meant to send this mail."
-- %s is that character.
L["MAIL_SEND_BLOCK_WRONG_CHARACTER_NAMED"] = "%s is meant to send this mail."
L["MAIL_SEND_BLOCK_MONEY_UNSUPPORTED"] = "it carries gold or cash on delivery; send it from the mailbox."
L["MAIL_SEND_BLOCK_ATTACHMENTS_OVER_CAP"] =
    "this mail needs more attachment slots than the mailbox has."
L["MAIL_SEND_BLOCK_RECIPIENT_INCOMPATIBLE"] = "you cannot mail that character from here."
L["MAIL_SEND_BLOCK_RECIPIENT_UNVERIFIED"] =
    "this addon has never seen that character; allow the name with /bbb logistics allow <name>."
-- %s is the name and the realm. Keep the command as typed.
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
L["MAIL_SEND_GUIDED"] = "attachments staged and checked; click Send on the mailbox"
L["MAIL_SEND_OUTCOME_CONFIRMED"] = "the mail was sent"
L["MAIL_SEND_OUTCOME_FAILED"] = "the mail was not sent"
L["MAIL_SEND_OUTCOME_CANCELLED"] = "you declined the game's confirmation; the mail was not sent"
L["MAIL_SEND_SECURE_CONFIRM"] = "the game is asking you to confirm this mail; answer its own dialog"
L["MAIL_SEND_OUTCOME_UNKNOWN"] =
    "the game never said whether the mail went; check your mailbox"
L["MAIL_SEND_TRY_AGAIN"] = "Try sending again"
-- ── Selling to and buying from a vendor (VendorAdapter.lua) ─────────────────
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
-- Room comes only once the desktop app has synced, not at the reload itself.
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
-- "Buyback" and "Merchant" are the two tabs of the game's merchant window: use its words.
L["VENDOR_REFUSAL_SALE_BUYBACK_TAB"] = "the merchant window is on its Buyback tab."
    .. " Click its Merchant tab first."
-- Repair mode is the merchant's hammer cursor.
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
-- The stack is still in the bags.
L["VENDOR_REFUSAL_SALE_FAILED"] = "the game did not sell this stack. Right-click it in your bags."
L["VENDOR_REFUSAL_SALE_UNKNOWN"] = "check your bags before pressing again."
L["VENDOR_GUIDED_SALE"] = "right-click it in your bags to sell it."
-- ── Crafting (Crafting.lua) ─────────────────────────────────────────────────
L["CRAFT_HEADING"] = "Crafting"
L["CRAFT_HEADING_TAB"] = "Crafting · %s"
L["CRAFT_TAB_QUEUE"] = "Queue"
L["CRAFT_TAB_GATHER"] = "Gather"
L["CRAFT_TAB_MATERIALS"] = "Materials"
-- WoW Forever: the short name of the currency Merchant's Favor.
L["CRAFT_TAB_FAVOR"] = "Favor"
L["CRAFT_TAB_ORDERS"] = "Orders"
L["CRAFT_ORDERS_REWARDS"] = "Rewards"
L["CRAFT_ORDERS_NET"] = "After fee"
L["CRAFT_ORDERS_AVG"] = "Avg. tip"
L["CRAFT_ORDERS_TOP"] = "Top tip"
L["CRAFT_ORDERS_QUALITY"] = "Quality %d"
L["CRAFT_ORDERS_GROUP"] = "Select the recipe at the table to compare orders."
L["CRAFT_ORDERS_CHECK"] = "Check quality and Concentration in the order."
L["CRAFT_ORDERS_UNKNOWN"] = "Check the details in the order."
L["CRAFT_ORDERS_SUPPLIED"] = "All materials supplied"
L["CRAFT_ORDERS_NEED"] = "You supply"
L["CRAFT_ORDERS_TIP"] = "Commission"
L["CRAFT_ORDERS_ROW"] = "Row %d"
L["CRAFT_ORDERS_CHANGED"] = "The order changed. Check it again."
L["CRAFT_ORDERS_EMPTY"] = "No orders in view"
L["CRAFT_ORDERS_TABLE"] = "At a crafting table, open Crafting Orders and search."
L["CRAFT_ORDERS_VIEW"] = "Back to table"
-- Crafting's tab for every craft with a long cooldown (a transmute, Mooncloth) of all the player's
-- characters, and the same with how many are ready: the word for CRAFT_COOLDOWN in the plural. It
-- stands beside four or five other tabs: one word, as short as the language has.
L["CRAFT_TAB_COOLDOWNS"] = "Cooldowns"
L["CRAFT_TAB_COOLDOWNS_COUNT"] = "Cooldowns (%d)"
L["CRAFT_STATE_NO_PLAN"] =
    "No task list is loaded. Reload once the desktop app has fetched one."
L["CRAFT_STATE_NO_TASKS"] = "Your task list has no crafts."
L["CRAFT_STATE_ADAPTER_OFF"] = "Crafting is switched off in the addon."
L["CRAFT_STATE_NOT_VERIFIED"] = "Crafting is not confirmed on this version of WoW yet."
L["CRAFT_STATE_WINDOW_CLOSED"] = "Open a profession window to craft from this list."
-- WoW Forever's Professions window opens on an overview, where the player first has to click a
-- profession.
L["CRAFT_STATE_PICK_PROFESSION"] =
    "In the Professions window, click one of your professions to craft from this list."
L["CRAFT_STATUS_PICK_PROFESSION"] = "Pick a profession"
L["CRAFT_STATE_BLOCKED"] = "%d of %d cannot start yet."
L["CRAFT_STATE_BLOCKED_BECAUSE"] = "%d of %d cannot start yet: %s"
L["CRAFT_STATE_READY"] = "%s is open."
-- Crafts in the queue, then how many of them the carried materials cover.
L["CRAFT_FOOTER"] = "%d queued · %d ready"
L["CRAFT_STATUS_READY"] = "Ready"
-- %d counts different materials, not units.
L["CRAFT_STATUS_SHORT"] = "%d materials short"
-- Every missing material is one the player makes first, such as the bolts for a shirt. Keep it
-- short.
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
L["CRAFT_STATUS_NOT_LISTED"] = "Not listed"
L["CRAFT_BLOCKED_GENERIC"] = "this craft cannot start yet."
-- %s is a character.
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
-- The game gave no answer, so the craft may have happened. The button's caption is the player's own
-- word that he looked.
L["CRAFT_OUTCOME_UNKNOWN"] =
    "The game never said whether that craft happened. Check your bags before crafting again."
L["CRAFT_UNKNOWN_CHECKED"] = "I checked my bags"
L["CRAFT_TASK_DONE"] = "this task is done; nothing is left to craft."
L["CRAFT_MADE_ELSEWHERE"] =
    "this recipe is made in the profession window; this list cannot craft it."

-- The Gather tab.
L["CRAFT_GATHER_NO_TASKS"] = "Your task list has nothing to gather."
L["CRAFT_GATHER_EMPTY_TITLE"] = "Nothing to gather"
-- Blocked gather tasks, then all of them.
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

-- The Materials tab before the addon has seen any recipe.
L["CRAFT_BOM_EMPTY"] = "Open one of your professions once to list its recipes here."
-- WoW Forever, whose window opens on an overview without recipes.
L["CRAFT_BOM_EMPTY_FOREVER"] =
    "In the Professions window, click one of your professions once to list its recipes here."
-- The open window was a linked, guild or order book of another player.
L["CRAFT_BOM_EMPTY_FOREIGN"] =
    "The game marked the open profession window as another player's, so its recipes were not listed."
L["CRAFT_BOM_EMPTY_TITLE"] = "No recipes yet"
-- The same page, its To learn and its All, for a character with no profession that makes anything (none, or
-- gathering ones alone): what to do before there is a recipe to list.
L["CRAFT_BOM_EMPTY_NO_PROFESSION"] = "Learn a crafting profession from a trainer first."
L["CRAFT_BOM_FOOTER"] = "%d recipes · %d you can make"
L["CRAFT_BOM_FOOTER_ONE"] = "%d recipe · %d you can make"
-- Crafting, Recipes tab (Retail and WoW Forever): the row over the list. The profit
-- floor's words beside its money box (keep short) and the box's hover, on the To learn view as well; on the
-- Known view the presses that put back
-- the recipes the floor leaves off and the ones the player hid (%d how many; "Show" and "Show
-- all" say what the press does); and the hidden press's hover head, over the recipes' names.
L["CRAFT_BOM_MIN_PROFIT"] = "Min profit"
L["CRAFT_BOM_MIN_PROFIT_HINT"] = "Recipes making less per craft leave the list."
L["CRAFT_BOM_UNDER"] = "%d under · Show"
L["CRAFT_BOM_HIDDEN"] = "%d hidden · Show all"
-- A tick on the same row. %d is how many recipes the carried materials cover. Keep it short.
L["CRAFT_BOM_MAKEABLE"] = "Only what I can make (%d)"
-- The same on a narrow row.
L["CRAFT_BOM_MAKEABLE_SHORT"] = "Can make (%d)"
L["CRAFT_BOM_HIDDEN_HEAD"] = "Hidden recipes"
-- The buttons again for a narrow row, then the hover that says what the first one does.
L["CRAFT_BOM_UNDER_SHORT"] = "%d under"
L["CRAFT_BOM_HIDDEN_SHORT"] = "%d hidden"
L["CRAFT_BOM_UNDER_HINT"] = "Clears the min profit."
-- A button on the selected recipe, and why it could not hide one.
L["CRAFT_QUALITY_SELECT"] = "Select the recipe to spend Concentration."
L["CRAFT_QUALITY_UPDATE"] = "Update queue"
L["CRAFT_QUALITY_RANK"] = "Quality %d"
L["CRAFT_QUALITY_SPEND"] = "%d Concentration"
L["CRAFT_QUALITY_LOW"] = "Not enough Concentration."
L["CRAFT_QUALITY_CHANGED"] = "Check quality and materials again."
L["CRAFT_QUALITY_SKILL"] = "Skill %d · Difficulty %d"
L["CRAFT_QUALITY_POINT"] = "Profit per point"
L["CRAFT_QUALITY_OFF"] = "Remove Concentration"
L["CRAFT_QUALITY_USE"] = "Use %d Concentration"
L["CRAFT_QUALITY_HAVE"] = "%d available"
L["CRAFT_QUALITY_CHEAPEST"] = "Lowest cost"
L["CRAFT_QUALITY"] = "Quality"
L["CRAFT_BOM_HIDE"] = "Hide"
L["CRAFT_BOM_HIDE_FULL"] = "Your hidden list is full."
L["CRAFT_BOM_HIDE_UNREADABLE"] = "Your hidden recipes could not be read."
-- Every recipe is under the min profit or hidden.
L["CRAFT_BOM_FILTERED_TITLE"] = "Nothing left to show"
-- When the recipe can be made again: %s is a time ("3 h 20 m").
L["CRAFT_COOLDOWN"] = "Cooldown"
L["CRAFT_COOLDOWN_READY"] = "Ready"
L["CRAFT_COOLDOWN_IN"] = "Ready in %s"
-- Crafting, Cooldowns tab: one row a craft and character. Its Materials cell (CRAFT_COL_MATS_ALL) says where
-- what the craft takes lies: CRAFT_LEARN_HELD, _BANK, or for another of the player's characters _HELD, who has
-- all of it ("them": the materials). _MUTED: the Character cell of one the player muted (%s its name), whose
-- cooldowns are neither counted nor told of. _SHARES, on a row's hover: the other crafts that
-- cool down with this one (%s, item names with commas between). Then the menu of a right-click on a row:
-- _HIDE and under it on hover _HIDE_HINT ("Recipes" is CRAFT_TAB_RECIPES) or, under another character's
-- craft, _HIDE_HINT_OTHER: it goes from that tab as that character sees it; and _MUTE or _UNMUTE that
-- character (%s its name in each, never declined). _RIGHT_CLICK, the row's hover, names the menu.
L["CRAFT_RESOURCE_FOCUS"] = "Concentration"
L["CRAFT_RESOURCE_KNOWLEDGE"] = "Knowledge"
L["CRAFT_RESOURCE_WEEK"] = "%d left this week"
L["CRAFT_RESOURCE_FULL"] = "Full"
L["CRAFT_RESOURCE_AMOUNT"] = "Stock"
L["CRAFT_RESOURCE_NAME"] = "Craft or resource"
L["CRAFT_COOLDOWNS_BANK"] = "In your bank"
L["CRAFT_COOLDOWNS_HELD"] = "Has them"
L["CRAFT_COOLDOWNS_MUTED"] = "%s · muted"
L["CRAFT_COOLDOWNS_SHARES"] = "Shares its cooldown with %s."
L["CRAFT_COOLDOWNS_HIDE"] = "Hide this craft"
L["CRAFT_COOLDOWNS_HIDE_HINT"] = "Also hides it on the Recipes tab."
L["CRAFT_COOLDOWNS_HIDE_HINT_OTHER"] = "Also hides it on %s's Recipes tab."
L["CRAFT_COOLDOWNS_MUTE"] = "Mute %s"
L["CRAFT_COOLDOWNS_UNMUTE"] = "Unmute %s"
L["CRAFT_COOLDOWNS_RIGHT_CLICK"] = "Right-click to hide or mute."
-- What the queued crafts bring in all; "Loss" where that is less than nothing.
L["CRAFT_QUEUE_TOTAL_PROFIT"] = "Profit"
L["CRAFT_QUEUE_TOTAL_LOSS"] = "Loss"
L["CRAFT_BOM_SHORT"] = "Short %s"
L["CRAFT_BOM_SHORT_ENTRY"] = "%d × %s"
-- In CRAFT_BOM_SHORT's place, in the same cells, where a merchant always has everything the craft is short
-- of: %s what to buy, CRAFT_BOM_SHORT_ENTRY's words with commas between. _MORE, in a list cell with more
-- than one: the first of them, then how many others (CRAFT_BOM_SHORT_MORE's form). A short instruction.
L["CRAFT_BOM_BUY"] = "Buy %s"
L["CRAFT_BOM_BUY_MORE"] = "Buy %s +%d more"
L["CRAFT_BOM_MATS_UNREADABLE"] = "the game did not list what this takes."
L["CRAFT_BOM_NO_SELECTION"] = "Select a recipe to see its materials and costs."
L["CRAFT_BOM_SHOP"] = "Shop this"
-- In _CAPPED the player chose more than one press makes.
L["CRAFT_BOM_MAKE"] = "Make %d"
L["CRAFT_BOM_MAKE_CAPPED"] = "Make %d · each press makes %d"
L["CRAFT_BOM_CRAFT_NONE"] =
    "select a recipe the game listed the materials for."
-- "withdraw" is from this character's own storage, "retrieve" from another character's: a number,
-- then that character, then the place.
L["CRAFT_BOM_WITHDRAW"] = "withdraw %d from your %s"
L["CRAFT_BOM_RETRIEVE"] = "retrieve %d from %s's %s"
L["CRAFT_BOM_LOC_BAGS"] = "bags"
L["CRAFT_BOM_LOC_BANK"] = "bank"
L["CRAFT_BOM_LOC_WARBAND_BANK"] = "warband bank"
L["CRAFT_BOM_LOC_MAIL"] = "mailbox"

-- ── Why a craft cannot start (CraftAdapter.lua) ─────────────────────────────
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
-- In the two _SHORT lines: how many the player has, the item, and how many the craft needs.
L["CRAFT_BLOCKED_ROW_NOT_LISTED"] =
    "the profession window is not listing this recipe; clear its search or open its category."
L["CRAFT_BLOCKED_UNPINNED_SLOT"] = "this recipe has a material choice (a quality or an"
    .. " optional material); craft it in the profession window."
L["CRAFT_BLOCKED_MATERIAL_SHORT"] = "you carry %d %s; this craft needs %d."
L["CRAFT_BLOCKED_MATERIAL_SHORT_BANKS"] = "you have %d %s in your bags and banks; this craft needs %d."
-- Makes the recipe on screen, unlike "Craft next".
L["CRAFT_PRESS_CRAFT"] = "Craft"
-- %s is a profession in the first two. "Craft next step" makes the leveling route's current step,
-- whichever row is selected; its %s is "3 crafts of X", then the step it is needed for. In the
-- _STOPPED_ lines %d is a skill level. _BY_HAND follows "Your move".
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
-- The open window is a linked, guild or order book.
L["CRAFT_BLOCKED_FOREIGN_BOOK"] =
    "this is another player's recipe book; open your own profession window."
L["CRAFT_BLOCKED_CLIENT_REFUSED"] = "the game refused that craft call; nothing was made."
L["CRAFT_BLOCKED_CAST_FAILED"] =
    "the game stopped that craft, so nothing was made; its own message says why."
-- "Enable" is the button UI_CONFIRM_TRY_ENABLE. Keep the command as typed.
L["CRAFT_BLOCKED_LATCHED"] = "the game refused a craft call this session; press Enable on the"
    .. " bar to try once more, or type /bbb craft reset."
-- The same where that button is not shown.
L["CRAFT_BLOCKED_LATCHED_RELOAD"] = "the game refused a craft call this session; craft it in the"
    .. " profession window, or type /bbb craft reset to let the addon try again."
-- ── /bbb craft ──────────────────────────────────────────────────────────────
--
-- "allowed again" follows /bbb craft reset.
L["CRAFT_LATCH_CLEARED"] = "Crafting is allowed again; the game had refused a craft call"
    .. " this session."
L["CMD_CRAFT_LATCH_NONE"] = "Nothing to reset: the game has not refused a craft this session."
L["CRAFT_PROFESSION_NOT_OPEN"] = "Open a profession window first."
L["CRAFT_UNSUPPORTED_CLIENT"] = "this version of WoW has no crafting call the addon can make; craft it in the profession window."
L["CMD_CRAFT_UNAVAILABLE"] = "Crafting is not available here."
L["CRAFT_BATCH_SIZE"] = "This press makes %d."
-- "Professions window" is the game's window on Retail and WoW Forever, "trade skill window" the one
-- on Classic. _GUIDED: the game refused a craft this session, so the player crafts by hand.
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

-- ── /bbb auctioning and /bbb cancelscan (Core.lua) ──────────────────────────
L["CMD_AUCTIONING_READY"] = "Your post queue is ready; open the auction house to work it."
L["CMD_AUCTIONING_UNAVAILABLE"] = "The post queue could not be read here."
L["CMD_CANCELSCAN_CLOSED"] = "Open the auction house first. The cancel scan reads the listings in front of you."
L["CMD_CANCELSCAN_STARTED"] = "Checking your own listings against the market."
L["CMD_CANCELSCAN_UNAVAILABLE"] = "The cancel scan did not start, and the reason could not be read."

-- ── /bbb ledger and /bbb dashboard (Core.lua) ───────────────────────────────
--
-- The %s are the player's own money, never market prices.
L["CMD_LEDGER_FIGURES"] =
    "everything kept — sales %s · purchases %s · fees %s · net %s"
-- Keep both numbers apart: rows the website already has, and rows it will never get.
L["CMD_LEDGER_OVERFLOW"] =
    "The oldest end was dropped to make room: %d already uploaded, %d never sent."
L["CMD_LEDGER_OVERFLOW_NONE"] = "Nothing has been dropped to make room."
-- "invoice" is the auction house's mail about a sale or a purchase.
L["CMD_LEDGER_FAULT_NO_CLOCK"] =
    "%d invoices went unrecorded because the server clock did not answer"
L["CMD_LEDGER_FAULT_NO_CLOCK_ONE"] =
    "%d invoice went unrecorded because the server clock did not answer"
-- _HELD: the invoice is kept and recorded once the realm is known. _DROPPED: it never will be.
L["CMD_LEDGER_FAULT_HELD"] = "%d invoices wait to be recorded until your realm is confirmed"
L["CMD_LEDGER_FAULT_HELD_ONE"] = "%d invoice waits to be recorded until your realm is confirmed"
L["CMD_LEDGER_FAULT_ARITY"] =
    "%d mails reported an invoice that cannot be read — /bbb probe has the detail"
L["CMD_LEDGER_FAULT_ARITY_ONE"] =
    "%d mail reported an invoice that cannot be read — /bbb probe has the detail"
-- "Sale Pending" is the game's mail that comes before the one with the gold: use its subject as
-- your client writes it. No sale is lost by skipping it. The first %d counts skips, and the same
-- mail may be skipped several times.
L["CMD_LEDGER_FAULT_TEMP"] = "Sale Pending mails were skipped %d times this session. Sales are"
    .. " still recorded when the gold arrives."
L["CMD_LEDGER_FAULT_TEMP_ONE"] = "%d Sale Pending mail was skipped so its sale is not recorded twice"
-- %d counts attempts: the same invoice may fail several times. _FAULTS_UNREAD means no mailbox was
-- looked at yet, so it must not sound like "nothing wrong".
L["CMD_LEDGER_FAULT_REFUSED"] =
    "%d attempts to record a sale invoice failed this session"
L["CMD_LEDGER_FAULT_REFUSED_ONE"] =
    "%d attempt to record a sale invoice failed this session"
L["CMD_LEDGER_INVOICE_CLOSED"] =
    "The game does not report sale invoices, so no sale is booked from mail."
L["CMD_LEDGER_FAULTS_NONE"] = "Nothing the game reported went unrecorded."
L["CMD_LEDGER_FAULTS_UNREAD"] =
    "No mailbox has been read yet, so nothing is known about sale invoices."
-- "Your own sales and purchases" is a setting of the desktop app: keep it in English. _UNKNOWN: the
-- app has not said, so do not claim that the player turned it off.
L["CMD_LEDGER_SHARING_ON"] = "Your own sales and purchases is on in the desktop app."
L["CMD_LEDGER_SHARING_OFF"] = "These entries stay on this computer. Your own sales and"
    .. " purchases is off in the desktop app's Settings, under Sharing and privacy."
L["CMD_LEDGER_SHARING_UNKNOWN"] = "The desktop app has not said whether Your own sales and"
    .. " purchases is on, so nothing leaves this computer."
L["CMD_LEDGER_LANE_OFF"] = "Transaction recording is switched off, so nothing new is written."
-- The words of UI_LEDGER_STORE_UNREADABLE.
L["CMD_LEDGER_UNREADABLE"] = "This character's ledger could not be read."
-- Money, then the number of characters. Never a zero where nothing was read.
L["CMD_DASHBOARD_GOLD"] = "gold: %s across %d characters on this game version"
L["CMD_DASHBOARD_GOLD_ONE"] = "gold: %s for %d character on this game version"
-- Money, then how many characters were read of how many there are.
L["CMD_DASHBOARD_GOLD_OF"] = "gold: %s across %d of %d characters on this game version"
L["CMD_DASHBOARD_GOLD_NONE"] = "Gold: no character has been recorded on this computer yet."
L["CMD_DASHBOARD_GOLD_UNREAD_ONE"] = "Gold: no balance read yet for %d character on this game version."
L["CMD_DASHBOARD_GOLD_UNREAD"] = "Gold: no balance read yet for %d characters."
L["CMD_DASHBOARD_AUCTIONS"] = "your auctions: %d listed, %s asked in total"
-- Added after the line above; _READ takes an age ("2 h ago"). Keep the leading space and comma.
L["CMD_DASHBOARD_AUCTIONS_PARTIAL"] = " (at least: the list may be longer)"
L["CMD_DASHBOARD_AUCTIONS_READ"] = ", read %s"
L["CMD_DASHBOARD_AUCTIONS_CLIENT"] = "Your auctions: not tracked here."
L["CMD_DASHBOARD_AUCTIONS_PENDING"] = "Your auctions: nothing has been read from your auction house yet. Open it once."
L["CMD_DASHBOARD_UNBUILT"] = "The dashboard could not be built here, so there is nothing to read."
-- "The ledger's settings" are only the view's choices, such as the range of dates.
L["CMD_CLOSED_LEDGER_UNREADABLE"] = "The ledger's settings are unreadable, so /bbb ledger cannot"
    .. " run. Its records are untouched."
L["CMD_CLOSED_DASHBOARD_UNREADABLE"] = "This install's saved dashboard view is unreadable, so the dashboard command is unavailable."
-- What each command does: lower case, no full stop.
L["CMD_HELP_MEANING_LEDGER"] =
    "the sales, purchases and fees this character has recorded"
L["CMD_HELP_MEANING_DASHBOARD"] =
    "your gold across characters, your daily net, and your own auctions"
-- %s is the address https://bootybaybroker.com.
L["CMD_WEBSITE"] = "The BootyBayBroker website is %s"
L["CMD_HELP_MEANING_WEBSITE"] = "the website's address, ready to copy"

-- ── /bbb perf (Core.lua) ────────────────────────────────────────────────────
--
-- What the addon costs the game, for bug reports. "live updates" are the desktop app's updates that
-- load without a reload. "script time" is measured only while the player has turned on the game's
-- `scriptProfile`; keep that command as typed.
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
-- Counts, in this order: items listed, names known, names loading, milliseconds to build, rows,
-- sort orders and names held, prices drawn in a test, and the memory that took the addon's way and
-- the plain way.
L["CMD_PERF_MARKET"] = "market: %s items, %s names known and %s loading; last build %s ms; holds %s rows, %s sort orders and %s names; drawing %s prices costs %s KB (%s KB the plain way)"
L["CMD_PERF_MARKET_IDLE"] = "market: not built yet"

-- ── The Ledger page (UI/ViewLedger.lua) ─────────────────────────────────────
--
-- Plain words about money, not bookkeeping terms. "observed" means that the addon saw it happen on
-- this character.
L["UI_LEDGER_SCOPE"] = "This character's own record."
-- Where the file also holds rows of another character.
L["UI_LEDGER_SCOPE_SHARED"] = "This character's record, with some rows another character recorded."
-- Shown while the player looks at one item.
L["UI_LEDGER_SCOPE_DRILLED"] = "The totals below still count every item in this range."
-- The range on screen ("7 days"), then its rows.
L["UI_LEDGER_META_ONE"] = "%s · %d row"
L["UI_LEDGER_META_MANY"] = "%s · %d rows"
-- An item's name, its rows, then all rows in the range.
L["UI_LEDGER_META_DRILLED_ONE"] = "%s · %d of %d row"
L["UI_LEDGER_META_DRILLED_MANY"] = "%s · %d of %d rows"
L["UI_LEDGER_RANGE_24H"] = "1 day"
L["UI_LEDGER_RANGE_7D"] = "7 days"
L["UI_LEDGER_RANGE_30D"] = "30 days"
L["UI_LEDGER_RANGE_ALL"] = "All"
-- The first of the chips that choose a view, beside Holdings, Bought and Profit: the Ledger's own list
-- of every sale, purchase, posting and mail. One short word.
L["UI_LEDGER_TRADES"] = "Trades"
L["UI_LEDGER_KIND_SALE"] = "Sold"
-- A purchase at the auction house. One word, for a narrow column.
L["UI_LEDGER_KIND_SALE_BUYER"] = "Bought"
-- Purchases at the auction house and from vendors together.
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
-- How many rows are behind the figure above. _NOT_RECORDED stands in place of a zero where no such
-- row was ever kept.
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
-- The hover of the column "Gross".
L["UI_LEDGER_GROSS_TIP"] = "Money paid or received. Posts and cancels have none; hover the"
    .. " row for its listing price."
-- Labels with money beside them. "Listed at" is the asking price, which nobody has paid.
L["UI_LEDGER_HOVER_CUT"] = "Auction house cut"
L["UI_LEDGER_HOVER_DEPOSIT"] = "Deposit"
L["UI_LEDGER_HOVER_DEPOSIT_BACK"] = "Deposit returned"
L["UI_LEDGER_HOVER_LISTED"] = "Listed at"

-- The hover of a summary tile whose class the store has never carried. A zero would
-- claim the addon looked and found nothing, so the tile shows a dash and its hover says
-- the class is unrecorded and names what records it. Where there is no Profit view (the Classic
-- clients) nothing records what an expired auction brings back, and the Net tile's hover says so
-- without a "yet".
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
-- The press at that line's end, which opens the list's rows as text, its hover, and in the box the
-- text stands in, how many older rows (%d) it could not hold.
L["UI_LEDGER_COPY"] = "Copy"
L["UI_LEDGER_COPY_TIP"] = "The trades in the list as text, for a sheet or a support ticket."
L["UI_LEDGER_COPY_LEFT_OUT"] = "Older trades left out: %d"
-- The label that shows only one item is listed: %s is its name and × closes it.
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

-- At the bottom of the page. "limit" is the most rows the ledger keeps, not how many there were.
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
-- Over UI_LEDGER_FOOTER_LANE_OFF.
L["UI_LEDGER_LANE_OFF_TITLE"] = "Recording switched off"
L["UI_LEDGER_FAULT_NO_CLOCK_ONE"] = "%d invoice could not be recorded: the game's server"
    .. " clock did not answer."
L["UI_LEDGER_FAULT_NO_CLOCK_MANY"] = "%d invoices could not be recorded: the game's server"
    .. " clock did not answer."
L["UI_LEDGER_FAULT_HELD_ONE"] = "%d invoice waits to be recorded until your realm is confirmed."
L["UI_LEDGER_FAULT_HELD_MANY"] = "%d invoices wait to be recorded until your realm is confirmed."
L["UI_LEDGER_FAULT_ARITY_ONE"] = "%d mail reported an invoice the addon cannot read."
L["UI_LEDGER_FAULT_ARITY_MANY"] = "%d mails reported an invoice the addon cannot read."
-- "Sale Pending" as in CMD_LEDGER_FAULT_TEMP.
L["UI_LEDGER_FAULT_TEMP_ONE"] = "%d Sale Pending mail was skipped. Its sale is recorded when the"
    .. " gold arrives."
L["UI_LEDGER_FAULT_TEMP_MANY"] = "Sale Pending mails were skipped %d times. Sales are recorded when"
    .. " the gold arrives."
-- %d counts attempts: the same invoice may fail several times.
L["UI_LEDGER_FAULT_REFUSED_ONE"] = "%d attempt to record a sale invoice failed this"
    .. " session."
L["UI_LEDGER_FAULT_REFUSED_MANY"] = "%d attempts to record a sale invoice failed this"
    .. " session."
L["UI_LEDGER_STORE_UNREADABLE"] = "This character's ledger could not be read."

-- The list is empty because of the chosen range or the search. "Show all" removes the range.
L["UI_LEDGER_EMPTY_RANGE"] = "Nothing was recorded in this range. A longer range reaches"
    .. " older rows."
L["UI_LEDGER_EMPTY_RANGE_TITLE"] = "Nothing to show"
L["UI_LEDGER_EMPTY_RANGE_ACTION"] = "Show all"
L["UI_LEDGER_EMPTY_FILTER"] = "No row in this range matches the search."
-- In place of an average sale price: no auction sold it in this range.
L["UI_LEDGER_ITEM_VENDOR_ONLY"] = "Sold to vendors only"
-- How many fees (UI_LEDGER_SUB_FEES_*), then the deposit money that came back. Keep it short, with
-- the money last: a long line breaks before the amount.
L["UI_LEDGER_SUB_FEES_BACK"] = "%s · returned %s"
-- A row's kind (UI_LEDGER_KIND_*), then its date and time ("Sep 3 15:33").
L["UI_LEDGER_HOVER_HEAD"] = "%s · %s"
-- Shown while the window is too narrow for the column "Gross" (UI_LEDGER_COL_GROSS).
L["UI_LEDGER_NET_TIP_GROSS_HIDDEN"] = "The Gross column does not fit at this width; each"
    .. " row's hover shows its Gross."

-- ── The Dashboard's ranges and dates (UI/ViewDashboard.lua) ─────────────────
L["UI_DASH_RANGE_1D"] = "1 day"
L["UI_DASH_RANGE_3D"] = "3 days"
L["UI_DASH_RANGE_7D"] = "7 days"
L["UI_DASH_RANGE_30D"] = "30 days"
-- %s is a date. The days are counted in UTC, so an evening sale in the Americas can fall on the
-- next day.
-- A whole short date: %s is the day ("04"). Put it where your language does ("%s. Sep."), and keep
-- it about as short as the English.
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

-- ── Auctioning and Cancel scan (UI/Auctioning.lua, UI/CancelScan.lua) ───────
L["AUC_PANE_MY_AUCTIONS"] = "My auctions"
L["AUC_MY_AH_CLOSED"] = "Open the auction house to see your own listings."
L["AUC_STATE_READING"] = "Reading your auctions."
-- The queue of items to post. The lower-case lines follow a title and a colon.
L["AUC_STATE_AH_CLOSED"] = "open the auction house to work this list."
L["AUC_STATE_WRONG_SCOPE"] = "These posting tasks belong to another character or realm."
L["AUC_STATE_ADAPTER_DISABLED"] = "posting is switched off."
L["AUC_STATE_ADAPTER_UNSUPPORTED"] = "The game will not let an addon post for you. Post in the auction house's own window."
L["AUC_STATE_IN_COMBAT"] = "not while you are in combat."
L["AUC_STATE_SWEEP_RUNNING"] = "A market scan is running; posting waits until it finishes."
-- On Retail and WoW Forever, where posting comes back long before the scan ends, so name no end.
L["AUC_STATE_SWEEP_RUNNING_FOR_IT"] = "A market scan is running; posting waits for it."
L["AUC_STATE_PLAYER_RESULTS"] = "waiting: you or another addon is searching."
L["AUC_STATE_SEARCH_BUDGET"] = "no searches left this visit; close and reopen the auction house."
L["AUC_STATE_THROTTLED"] = "The auction house is throttling. Waiting for a turn."
L["AUC_STATE_BUILDING"] = "pricing the queue."
L["AUC_STATE_REPRICE"] = "re-checking the price."
L["AUC_STATE_DIFF"] = "Something changed. Check the difference."
L["AUC_STATE_ALL_BLOCKED"] = "Nothing here can be posted right now. Each row says why."
-- One word for each of the player's own auctions. "Undercut": someone lists it cheaper; "Lowest":
-- nobody does; "Expiring": its time is nearly up.
L["AUC_OWNED_UNDERCUT"] = "Undercut"
-- "Undercuts" is the tab UI_DOCK_TAB_UNDERCUTS.
L["AUC_OWNED_UNDERCUT_CLICK"] = "Click to open it on Undercuts."
L["AUC_OWNED_LOWEST"] = "Lowest"
-- %s is how old the compared price is ("25 m ago").
L["AUC_OWNED_LOWEST_UPDATED"] = "Lowest · updated %s"
L["AUC_OWNED_EXPIRING"] = "Expiring"
-- Nothing has compared this auction with the market yet. Short, for a narrow column.
L["AUC_OWNED_UNKNOWN"] = "Unchecked"
-- The same where the column is wide enough.
L["AUC_OWNED_NOT_CHECKED_YET"] = "Not checked yet"
-- The addon holds no price for this item or this version of it. As short as AUC_OWNED_UNKNOWN.
L["AUC_OWNED_NO_PRICE"] = "No price"
L["AUC_OWNED_SOLD"] = "Sold"
-- The state of an item in the queue to post: one word each.
L["AUC_ROW_READY"] = "Ready"
L["AUC_ROW_SKIPPED"] = "Skipped"
-- Waiting for its search.
L["AUC_ROW_QUEUED"] = "Queued"
L["AUC_ROW_REPRICE"] = "Re-checking"
L["AUC_ROW_BLOCKED"] = "Blocked"
-- Column headers.
L["AUC_COL_UNIT"] = "Unit"
L["AUC_COL_TOTAL"] = "Total"
L["AUC_COL_DEPOSIT"] = "Deposit"
L["AUC_COL_YOUR_PRICE"] = "Your price"
L["AUC_COL_LOWEST"] = "Lowest"
-- Time left on an auction. %d is 8 on Classic Era and 12 elsewhere.
L["AUC_TIME_SHORT"] = "under 30 min"
L["AUC_TIME_MEDIUM"] = "30 min – 2 h"
L["AUC_TIME_LONG"] = "2 – %d h"
L["AUC_TIME_VERY_LONG"] = "over %d h"
-- Buttons. _CONFIRM_CLIENT is a second press that the game itself asks for, and it lists the
-- auction.
L["AUC_CONFIRM_CLIENT"] = "Confirm the post"
L["AUC_ACCEPT_DIFF"] = "Post the difference"
L["AUC_CANCEL_START"] = "Scan my auctions"
L["AUC_CANCEL_STOP"] = "Stop"
-- Counts beside the page's title: keep them short. "posted" is all of the player's auctions.
L["AUC_STATUS_POSTED_UNDERCUT"] = "%d posted · %d undercut"
L["AUC_STATUS_POSTED_UNCHECKED"] = "%d posted · %d unchecked"
L["AUC_STATUS_POSTED_UNDERCUT_UNCHECKED"] = "%d posted · %d undercut · %d unchecked"
-- The same counts in the words of AUC_OWNED_NOT_CHECKED_YET.
L["AUC_STATUS_POSTED_NOT_CHECKED_YET"] = "%d posted · %d not checked yet"
L["AUC_STATUS_POSTED_UNDERCUT_NOT_CHECKED_YET"] = "%d posted · %d undercut · %d not checked yet"
-- Posted, undercut, lowest (AUC_OWNED_LOWEST).
L["AUC_STATUS_POSTED_UNDERCUT_LOWEST"] = "%d posted · %d undercut · %d lowest"
-- Posted, undercut, lowest, unchecked.
L["AUC_STATUS_POSTED_UNDERCUT_LOWEST_UNCHECKED"] = "%d posted · %d undercut · %d lowest · %d unchecked"
-- Posted, undercut, lowest, not checked yet.
L["AUC_STATUS_POSTED_UNDERCUT_LOWEST_NOT_CHECKED_YET"] = "%d posted · %d undercut · %d lowest · %d not checked yet"
-- Without a count for undercut, in the same words.
L["AUC_STATUS_POSTED_LOWEST"] = "%d posted · %d lowest"
L["AUC_STATUS_POSTED_LOWEST_UNCHECKED"] = "%d posted · %d lowest · %d unchecked"
L["AUC_STATUS_POSTED_LOWEST_NOT_CHECKED_YET"] = "%d posted · %d lowest · %d not checked yet"
-- Added after those counts: auctions the addon holds no price for (AUC_OWNED_NO_PRICE).
L["AUC_STATUS_NO_PRICE"] = "%d no price"
L["AUC_STATUS_QUEUE"] = "%d ready · %d blocked"
-- The queue's count with nothing blocked, in the word of AUC_STATUS_QUEUE.
L["AUC_STATUS_READY"] = "%d ready"
-- "unsearched" are items whose price was not looked up yet. Keep it as short as AUC_STATUS_QUEUE.
L["AUC_STATUS_QUEUE_UNSEARCHED"] = "%d ready · %d unsearched"
L["AUC_STATUS_QUEUE_UNSEARCHED_BLOCKED"] = "%d ready · %d unsearched · %d blocked"
-- Added after the queue's counts, each in the word its rows show. These need the player to set a
-- price (AUC_ROW_NEEDS_PRICE).
L["AUC_STATUS_NEEDS_PRICE_ONE"] = "%d needs price"
L["AUC_STATUS_NEEDS_PRICE"] = "%d need price"
-- Better sold to a vendor (AUC_ROW_VENDOR).
L["AUC_STATUS_TO_VENDOR"] = "%d to vendor"
-- rows worth most disenchanted (TOOLTIP_SELL_DISENCHANT, which is their word in the list);
L["AUC_STATUS_TO_DISENCHANT"] = "%d to disenchant"
-- Waiting for the player to have them priced (AUC_ROW_PRICE_IT).
L["AUC_STATUS_TO_PRICE"] = "%d to price"
-- Waiting for their search (AUC_ROW_QUEUED).
L["AUC_STATUS_QUEUED"] = "%d queued"
-- Being searched (AUC_ROW_CHECKING, AUC_ROW_REPRICE).
L["AUC_STATUS_CHECKING"] = "%d checking"
-- rows passed over, a task list's or pieces the player keeps back (AUC_ROW_SKIPPED);
L["AUC_STATUS_SKIPPED"] = "%d skipped"
-- rows listed in full, all their task asked for or all the player typed (AH_POST_OUTCOME_CONFIRMED);
L["AUC_STATUS_LISTED"] = "%d listed"
-- Posting is switched off for them now (AUC_ROW_PAUSED).
L["AUC_STATUS_PAUSED"] = "%d paused"
L["AUC_STATUS_PRICED"] = "priced %d of %d"
-- In the same place while a scan runs and no price is held yet. Keep both short: they stand beside
-- the page's title.
L["AUC_STATUS_SCANNING"] = "Scanning prices, keep the auction house open"
L["AUC_STATUS_SCANNING_SHORT"] = "Scanning prices"
L["AUC_STATUS_SCANNED"] = "scanned %d of %d"
L["AUC_STATUS_BUDGET_LEFT"] = "%d searches left"
L["AUC_STATUS_BUDGET_LEFT_ONE"] = "%d search left"
-- Joins two counts.
L["AUC_STATUS_JOIN"] = "%s · %s"
L["AUC_DURATION_HOURS"] = "%d h"
L["AUC_QTY_STACKS"] = "%d (×%d)"
-- On the old auction house, where the amount is known only once the item is listed;
-- AUC_OUTCOME_DEPOSIT then names it.
L["AUC_DEPOSIT_AT_STAGING"] = "deposit charged when it lists; returned if it sells"
L["AUC_OUTCOME_DEPOSIT"] = "deposit %s"
L["AUC_LISTED_NAMED"] = "listed %s ×%d for %s"
-- The item, how many were listed, how many were wanted, and the price.
L["AUC_LISTED_PART"] = "listed %s ×%d of %d for %s"
-- All that was listed on this visit; the deposits follow.
L["AUC_LISTED_RUN"] = "listed %d items for %s"
L["AUC_POSTED_ITEM_FALLBACK"] = "Item %d"
-- ── The cancel scan ─────────────────────────────────────────────────────────
--
-- The lower-case lines follow a title and a colon.
L["AUC_CANCEL_TITLE"] = "Cancel scan"
L["AUC_CANCEL_NOTHING"] = "None of your listings is undercut."
L["AUC_CANCEL_WRONG_SCOPE"] = "these cancel tasks belong to another character or realm."
L["AUC_CANCEL_PICK"] = "pick a listing to cancel it."
L["AUC_CANCEL_PICK_FOR_LOWEST"] = "Pick this listing to read its lowest price."
L["AUC_CANCEL_BUDGET_TIP"] = "The addon looks up at most this many items on each visit to the auction house. Reopening the auction house starts a new count."
L["AUC_CANCEL_SCANNING"] = "checking the market."
-- After "Waiting for the game:", so lower case.
L["AUC_CANCEL_READING"] = "reading your auctions."
L["AUC_CANCEL_TITLE_SCANNING"] = "Checking your listings"
L["AUC_CANCEL_SELECTED"] = "%d to cancel"
L["AUC_CANCEL_LOWEST_AGE"] = "read %s"
L["AUC_CANCEL_SKIPPED"] = "Left alone"
-- How many the player cancelled on this visit, then what the list says when none is left. "Rescan"
-- is UI_BTN_RESCAN.
L["AUC_CANCEL_CANCELLED_COUNT"] = "%d cancelled"
L["AUC_CANCEL_TITLE_CLEARED"] = "Nothing left to cancel"
L["AUC_CANCEL_CLEARED"] = "The listings this scan checked are cancelled or gone."
L["AUC_CANCEL_MOVED_RESCAN"] = "that listing moved on your list, so press Rescan to check it again."
-- The item and how many.
L["AUC_CANCEL_DONE_NAMED"] = "cancelled %s ×%d, which comes back to you in the mail."
-- The same once the player has cancelled several and nothing is left to cancel: how many went.
L["AUC_CANCEL_DONE_ALL"] = "%d cancelled. They come back in the mail."
-- The same for an auction with a bid: the last %s is the fee.
L["AUC_CANCEL_DONE_NAMED_FEE"] = "Cancelled %s ×%d, which comes back to you in the mail. The cancel fee was %s."
-- A question about an auction that need not be cancelled; it follows a title such as "Lowest". The
-- button beside it cancels.
L["AUC_CANCEL_ANYWAY"] = "cancel %s ×%d anyway?"
-- The item, how many, and the fee for cancelling an auction with a bid.
L["AUC_CANCEL_FEE_NAMED"] = "cancelling %s ×%d will cost %s."
L["AUC_CANCEL_ITEM_FALLBACK"] = "Item %d"
L["AUC_CANCEL_RESCAN_REFUSED_TITLE"] = "Rescan did not run"
-- After a title. In the second, %s is the reason (AH_CANCEL_BLOCK_*).
L["AUC_CANCEL_UNKNOWN"] = "The game never said whether that listing was cancelled. Press Rescan to read your listings again."
L["AUC_CANCEL_FAILED_NEXT"] = "%s. Skip it, or press Rescan to read your listings again."
-- More words for one of the player's own auctions, in a narrow column.
L["AUC_VERDICT_CLOSE"] = "Near lowest"
L["AUC_VERDICT_AT_FLOOR"] = "At min price"
L["AUC_VERDICT_NOT_EXPIRING"] = "Not expiring"
L["AUC_VERDICT_UNCHECKED"] = "Unchecked"
-- Not offered for cancelling: it costs a fee, and the auction may still sell.
L["AUC_VERDICT_HAS_BID"] = "Has a bid"
-- The auction is no longer where the scan saw it.
L["AUC_CANCEL_MOVED"] = "Moved"
-- Results, titles and next steps of the cancel scan. The _COST_ lines follow "Cancel fee" and an
-- amount, so lower case.
L["AUC_CANCEL_HEAD_NONE"] = "Nothing to cancel"
-- Nothing to cancel, but some auctions could not be checked.
L["AUC_CANCEL_HEAD_UNCHECKED"] = "%d unchecked"
L["AUC_CANCEL_TITLE_UNSCANNED"] = "Not checked yet"
L["AUC_CANCEL_TITLE_NO_LISTINGS"] = "Nothing listed"
-- The player has no auctions up, so do not suggest a scan.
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
-- Retail and WoW Forever; %s is money. Lower case: it follows other text on its line.
L["AUC_CANCEL_LOSES_DEPOSIT"] = "cancelling loses the deposit"
L["AUC_CANCEL_LOSES_DEPOSIT_OF"] = "cancelling loses the %s deposit"

-- ── The Dashboard's cards (UI/ViewDashboard.lua) ────────────────────────────
L["UI_DASH_AUCTIONS_TITLE"] = "Your auctions"
-- The sum the player asks for his own auctions; nobody has paid it.
L["UI_DASH_AUCTIONS_ASKED"] = "Total buyout"
L["UI_DASH_AUCTIONS_NO_CLIENT"] = "Auctions are not tracked in this version of WoW."
L["UI_DASH_AUCTIONS_PENDING"] = "Visit an auctioneer to count your listings."
L["UI_DASH_RECENT_TITLE"] = "Recent sales and purchases"
-- %s is a date or a time; the second is for when it cannot be shown.
L["UI_DASH_SYNC_PLAN"] = "Task list good until %s"
L["UI_DASH_SYNC_PLAN_PLAIN"] = "Task list active"

-- ── Milling, prospecting and disenchanting (DestroyAdapter.lua) ─────────────
--
-- "destroy" is the page's word for breaking items down into materials.
L["DESTROY_VALUE_UNKNOWN"] = "unknown"
L["DESTROY_CONFIRM_VALUE"] = "this stack is worth %s; the expected gain is %s"
L["DESTROY_PROGRESS"] = "%d of %d destroyed"
-- WoW Forever, where items are only disenchanted.
L["DISENCHANT_PROGRESS"] = "%d of %d disenchanted"
L["DESTROY_COMBINE_STACKS"] = "your largest stack has %d of the %d needed for one go; combine your stacks first."
L["DESTROY_GUIDED_PLAIN"] = "do it yourself from your bags; this list updates once it is done."
-- The spell, then the item.
L["DESTROY_GUIDED_SLOT"] = "cast %s yourself, then pick the %s in your bags; this list updates once it is done."
L["DESTROY_CAST_FIRST"] = "cast %s first"
L["DESTROY_REFUSAL_ADAPTER_DISABLED"] = "destroying is switched off in the addon."
L["DESTROY_REFUSAL_ADAPTER_UNSUPPORTED"] = "the addon cannot do this, so do it yourself from your"
    .. " bags."
L["DESTROY_REFUSAL_IN_COMBAT"] = "not while you are in combat."
-- Room comes only once the desktop app has synced, not at the reload itself.
L["DESTROY_REFUSAL_THROTTLED"] = "there is no room to record this; /reload or log out, then try again once the desktop app has synced."
L["DESTROY_REFUSAL_PLAN_OUT_OF_DATE"] = "your task list is out of date; the next one from the"
    .. " desktop app can load on its own, or right away after a reload."
L["DESTROY_REFUSAL_SCHEMA_UNSUPPORTED"] = "the addon does not understand that destroy yet; update the addon."
L["DESTROY_REFUSAL_VALIDATION_FAILED"] = "that destroy failed the addon's checks, so it is not offered."
L["DESTROY_REFUSAL_WRONG_REALM"] = "that destroy belongs to another realm."
L["DESTROY_REFUSAL_WRONG_CHARACTER"] = "that destroy belongs to another character."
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
-- How many the player has, then how many one go needs.
L["DESTROY_REFUSAL_MIN_STACK_SHORT_COUNTS"] = "you have %d of this item; one go needs %d."

-- ── The Mail page's lists (MailHistory.lua) ─────────────────────────────────
--
-- "On delivery" marks a mail with cash on delivery, whose amount is a charge.
L["LOGISTICS_COLLECT_ROW_COD"] = "On delivery"
L["LOGISTICS_COLLECT_COL_GOLD"] = "Gold"

-- ── /bbb logistics and /bbb locations (Core.lua) ────────────────────────────
--
-- The words after /bbb stay in English, as do `i:2589` and `all`, because the player types them.
-- The "mail list" holds the names this addon may offer as recipients.
L["CMD_LOGISTICS_ALLOW_ADDED"] = "%s may now be offered as a mail recipient."
L["CMD_LOGISTICS_ALLOW_REMOVED"] = "%s will not be offered as a mail recipient any more."
L["CMD_LOGISTICS_ALLOW_ALREADY"] = "%s is already on this realm's mail list."
L["CMD_LOGISTICS_FORGET_ABSENT"] = "%s is not on this realm's mail list."
L["CMD_LOGISTICS_ALLOW_FULL"] = "That list already holds %d names; take one off with"
    .. " /bbb logistics forget <name> first."
-- %d is how many lists there may be, one for each realm and faction, not how many realms. Say
-- "realm", the word players know.
L["CMD_LOGISTICS_ALLOW_MARKETS_FULL"] = "All %d mail lists are in use. On a realm with one, type"
    .. " /bbb logistics forget <name> for every name."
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
-- The same where the realm has no name to show.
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

-- ── The player's own shopping lists ───────────────────────────────────────────
--
-- SHOP_LIST_REFUSE_CAP's %s is an amount, and UI_MONEY_INPUT_INVALID's an example amount, both in
-- the client's coin marks. SV_DROPPED_CACHE and _CACHES are phrases inside a /bbb status row and a
-- login line.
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

-- %s is a list or item name or an amount in coins, and in SHOP_CAP_SET_AGE the basis, then an age
-- ("3m ago"). None of these may say that a list is sent anywhere.
L["SHOP_BUY_LINE_DONE"] = "Everything on this line is bought. Raise the quantity or press Reset bought."
L["SHOP_BUY_LINE_REMOVED"] = "that item is no longer on your list, so nothing was bought"
L["SHOP_BUY_LINE_CHANGED"] = "you changed this line; check the new numbers, then press again"
L["SHOP_BUY_CAP_MISSING"] = "Set a max price for this line first."
L["SHOP_PICK_ALL_LISTS"] = "All lists"
L["SHOP_PICK_SYNCED"] = "Synced lists"
L["SHOP_PICK_ENTRY"] = "%s (%d items)"
L["SHOP_LIST_DEFAULT_NAME"] = "Shopping list"
-- The name of the list a press of the addon writes for one character where another character has the bare
-- name already (character, then CRAFT_SHOP_LIST_NAME, CRAFT_LEVEL_SHOP_LIST or WAYLAID_FAVOR): "Bankalt:
-- First Aid route". The character stands first, since the end of a long name is cut on screen.
L["SHOP_LIST_OF_CHARACTER"] = "%s: %s"
L["SHOP_LIST_NAME_PLACEHOLDER"] = "Name the list"
L["SHOP_LIST_NAME_LABEL"] = "List name"
L["SHOP_LIST_DELETE_CONFIRM"] = "Delete %s and its %d items?"
L["SHOP_LIST_DELETE_CONFIRM_ONE"] = "Delete %s and its %d item?"
L["SHOP_LIST_MOVED"] = "%s is now list %d of %d."
L["SHOP_ITEM_ADDED"] = "Added %s to %s."
L["SHOP_ITEM_ADDED_SHORT"] = "Added %s."
-- The list already held the item, so its quantity went up: the item, the list and the line's new
-- quantity. It stands on one header line: keep it as short as the English.
L["SHOP_ITEM_RAISED"] = "Added more %s to %s, making %d."
-- An amount typed for an item the list already holds: that line's quantity from now on (item, list
-- name, the quantity). One line in the header: keep it as short as the English.
L["SHOP_ITEM_AMOUNT_SET"] = "Set %s on %s to %d."
-- A list the player pasted into the box, or typed and entered: how many items went on which list, the
-- same without the list's name where the line has no room for it, and how many of its lines named no
-- item to buy (their names are on its hover). _NAME is the name such a list gets where its text has none.
L["SHOP_LIST_PASTED"] = "Added %d items to %s."
L["SHOP_LIST_PASTED_ONE"] = "Added %d item to %s."
L["SHOP_LIST_PASTED_SHORT"] = "Added %d items."
L["SHOP_LIST_PASTED_SHORT_ONE"] = "Added %d item."
L["SHOP_LIST_NOT_FOUND"] = "Not found: %d."
L["SHOP_LIST_PASTED_NAME"] = "Pasted list"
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
-- WoW Forever: gear that comes in variants ("of the Bear"), where no price is held for the one on
-- the list. The label stands in a narrow column: keep it as short as the English.
L["SHOP_ANY_VARIANT_MIN_BUYOUT"] = "Min buyout, any variant"
L["SHOP_NO_VARIANT_PRICE"] = "No price held for this variant"
L["SHOP_CAP_RATIO"] = "Your max price is %d%% of market value."
L["SHOP_CAP_BASIS_MANUAL"] = "your price"
L["SHOP_CAP_BASIS_MARKET"] = "from market value"
L["SHOP_CAP_BASIS_BUYOUT"] = "from min buyout"
L["SHOP_CAP_SET_AGE"] = "%s · set %s"
L["SHOP_EMPTY_LIST_NEXT"] = "Drag an item onto the list, or shift-click one into the box above it."
-- The same place on Retail and WoW Forever, where typing makes the list: the box over it gives the
-- example (SHOP_FIND_PLACEHOLDER).
L["SHOP_EMPTY_TYPE"] = "Type an item in the box above."
L["SHOP_PICK_A_LINE"] = "Pick an item to set its max price or buy it."
L["SHOP_PICK_A_LINE_QTY"] = "Pick an item to set its quantity and max price."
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
-- The press beside New list that opens the list's menu, on its hover, and the menu's own entries
-- beside Rename, Move and Delete: _COPY_TEXT opens a box with the list as text (_HINT under its name),
-- _TAKE_HELD takes what the player holds off every line of the list (_HINT on its hover; _NONE greyed,
-- with nothing to take). _TOOK says in the header how many lines that lowered. _EMPTY: an entry greyed
-- because nothing is on the list.
L["SHOP_LIST_MENU"] = "Rename, copy, move or delete this list, and more"
L["SHOP_LIST_COPY_TEXT"] = "Copy as text"
L["SHOP_LIST_COPY_TEXT_HINT"] = "Press Ctrl+C (Cmd+C on a Mac) to copy it. Pasted into the box above a list, it is a list again."
L["SHOP_LIST_TAKE_HELD"] = "Take off what I have"
L["SHOP_LIST_TAKE_HELD_HINT"] = "What is in your bags, bank and mail, off every line."
L["SHOP_LIST_TAKE_HELD_NONE"] = "There is nothing to take off."
L["SHOP_LIST_TOOK"] = "Took what you have off %d items."
L["SHOP_LIST_TOOK_ONE"] = "Took what you have off %d item."
L["SHOP_LIST_EMPTY"] = "This list is empty."
L["SHOP_USE_MARKET"] = "Use market value"
L["SHOP_USE_BUYOUT"] = "Use min buyout"
-- The press and its hover, which reads on from the press's words.
L["SHOP_SET_CAPS"] = "Set max prices"
L["SHOP_SET_CAPS_HINT"] = "To %d%% of market value, on lines with no max price."
-- The hover of that press while it is greyed.
L["SHOP_FILL_NONE"] = "Every line has a max price."
-- The box over the lists. It takes an item's name with how many before or after it, an item number, a
-- whole list pasted in (one item a line), or an item shift-clicked or dragged; write the example with
-- the game's own name for Linen Cloth. _SHORT stands in its place where the box is narrow: as short as you
-- can, and never the word for searching, which on this page asks the auction house. _HINT is its hover.
L["SHOP_FIND_PLACEHOLDER"] = "Add an item, like 40 Linen Cloth"
L["SHOP_FIND_PLACEHOLDER_SHORT"] = "Add an item"
L["SHOP_FIND_HINT"] = "Type an item and how many, paste several, or shift-click or drag one here."
L["SHOP_EVERY_LINE_BOUGHT"] = "Every line is bought."
-- The title once every line was tried and the auction house could not fill this many of them.
L["SHOP_LINES_SHORT"] = "%d items could not be bought in full."
L["SHOP_LINES_SHORT_ONE"] = "%d item could not be bought in full."
-- The same title where merchants sell all that is left for less.
L["SHOP_LINES_MERCHANT"] = "Merchants sell the rest."
-- A narrow column, a word or two each. _ABOUT marks an amount worked out from a held price, not a
-- search. _ONLY_LISTED and _ONLY_AT_MAX: fewer units are listed than the line wants, at any price
-- or at the player's max price.
L["SHOP_COL_COST"] = "Cost"
L["SHOP_COST_ABOUT"] = "~%s"
L["SHOP_COST_ONLY_LISTED"] = "Only %d listed"
L["SHOP_COST_ONLY_AT_MAX"] = "%d under max"
-- The same cell where a merchant sells the goods for less: %s is what the line costs there.
-- SHOP_SUM_* total the whole list; _UNPRICED's %s is the amount or its _ABOUT form.
L["SHOP_COST_MERCHANT"] = "Merchant %s"
L["SHOP_SUM_ABOUT"] = "About %s"
L["SHOP_SUM_UNPRICED"] = "%s plus %d with no price"
-- A short warning clause: why this purchase takes a second press. _DEAR: the dearest unit as a
-- percent of market value or min buyout. _HALF_GOLD: more than half the gold the player carried in.
L["SHOP_FILL_DEAR_MARKET"] = "%d%% of market value"
L["SHOP_FILL_DEAR_BUYOUT"] = "%d%% of min buyout"
L["SHOP_FILL_HALF_GOLD"] = "over half your gold"
-- In the same place where a merchant asks less: %s is his price for one. SHOP_BUY_MERCHANT is the
-- hover of the greyed Buy next.
L["SHOP_FILL_MERCHANT"] = "%s each at a merchant"
-- In that same place, on a line the crafting page put on a list, where one costs more than the craft
-- can give for it: %s is the most one may cost before the craft brings nothing. MAKE: where this
-- character can make the item for less than the listing asks, %s what one costs to make.
L["SHOP_FILL_CRAFT_STOPS"] = "the craft stops paying at %s each"
L["SHOP_FILL_MAKE_ONE"] = "you can make it for %s"
L["SHOP_FILL_MAKE"] = "you can make them for %s each"
L["SHOP_BUY_MERCHANT"] = "A merchant sells it for less."
L["SHOP_LIST_PICK_FIRST"] = "Pick a list or a line first."
L["SHOP_LIST_AT_TOP"] = "Already the first list."
L["SHOP_LIST_AT_BOTTOM"] = "Already the last list."
-- The hover of Set max prices after some lines had no price to set one from. As short as the
-- English.
L["SHOP_SET_CAPS_LEFT"] = "%d lines have no price"
L["SHOP_SET_CAPS_LEFT_ONE"] = "%d line has no price"
L["SHOP_RESET_BOUGHT"] = "Reset bought"
L["SHOP_REMOVE_LINE"] = "Remove from list"
L["SHOP_LINE_HELD"] = "A purchase on this line is not confirmed yet; check your bags and mail first."
L["SHOP_LIST_HELD"] = "A purchase on this list is not confirmed yet; check your bags and mail first."
L["SHOP_LINE_WAITING"] = "not while this line's purchase waits for the game."
L["SHOP_SLASH_ADD_USAGE"] = "Usage: /bbb shop add <item link or id> [quantity] [max price each, like 12g 40s]"
L["SHOP_SLASH_ADDED"] = "Added %d of %s to your list '%s'."
-- A press the addon adds to the game's own menu on an auction row, and its answer in chat, one short
-- line each: the item's name.
L["SHOP_HOUSE_MENU_ADD"] = "Add to shopping list"
L["SHOP_HOUSE_MENU_ADDED"] = "Added to your shopping list: %s."
L["SHOP_HOUSE_MENU_HELD"] = "Already on your shopping list: %s."
L["SHOP_HOUSE_MENU_REFUSED"] = "Not added to your shopping list: %s."
L["SHOP_SLASH_ADDED_CAP"] = "Added %d of %s to your list '%s', at up to %s each."
L["SHOP_SLASH_BAD_PRICE"] = "That max price could not be read. Type it like %s."
L["SHOP_SLASH_ADD_VARIANT"] = "%s comes in versions a shopping list cannot tell apart, so it was not added."
L["SHOP_SLASH_ADD_NEEDS_VARIANT"] = "%s comes in variants: add one by its link."
L["SHOP_BUY_DRAFT"] = "Press Enter to save your changes first."
L["SHOP_BUY_CAP_REFUSED"] = "Fix the max price in the box first."
-- Why Buy next is greyed. _PARTIAL: the search ended, but only part of the listings could be read.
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
-- A list row's status while buying is switched off for this addon release. One word.
L["SHOP_STATUS_PAUSED"] = "Paused"
-- "The auction house's own window", not a tab: its tab is called Browse in the old auction house
-- and Buy in the new one.
L["SHOP_RELEASE_OFF"] = "Buying from lists is paused for now; buy in the auction house's own window meanwhile."
L["SHOP_PICK_ENTRY_ONE"] = "%s (%d item)"
-- Why Run the list is greyed, on its hover.
L["SHOP_RUN_AT_HOUSE"] = "Open the auction house to run the list."
-- Follows the bar's title "Done:", so lower case: units bought, the item and what was paid.
L["SHOP_BOUGHT"] = "bought %d %s for %s"
L["SHOP_BOUGHT_CHARGED"] = "bought %d %s for %s; the auction house quoted %s"
-- Why Buy next is greyed when the player's Max total rules out every stack. _SAMPLE: only the
-- listings read so far were checked.
L["SHOP_BUY_OVER_CEILING"] = "No listing fits your max total for the whole purchase."
L["SHOP_BUY_OVER_CEILING_SAMPLE"] = "No listing checked so far fits your max total for the whole purchase."
-- Why Buy next is greyed where the cheapest price also holds units of the player's other
-- characters: the game does not say how many, so nothing is bought there or above it.
L["SHOP_BUY_HELD_TIER"] = "Another of your characters is selling at the cheapest price; buy in the auction house's own window or cancel that listing."
-- The bar's title where this auction house cannot do the task (a neutral goblin house, and a task
-- for the faction's). A title, not a failure.
L["SHOP_TITLE_NOT_HERE"] = "Not at this house"
-- Follows the title "Waiting for the game:", so lower case. Buy next is UI_CONFIRM_BUY_NEXT's
-- caption.
L["SHOP_BUY_PENDING"] = "the game has up to %d seconds to confirm the purchase. Buy next waits until then."
-- Why "Enable Buy next" is greyed after the game refused a purchase. Name the press by its caption
-- in this language.
L["SHOP_TRY_REFUSED"] = "The game refused Buy next on this visit; buy in the auction house's own window."
-- The press that declines a purchase whose price moved.
L["SHOP_DONT_BUY"] = "Don't buy"
-- Follows the title "Price changed:", so lower case. Complete purchase is
-- UI_CONFIRM_COMPLETE_PURCHASE's caption.
L["SHOP_QUOTE_MOVED"] = "the auction house's price moved; nothing is bought until you press Complete purchase."
-- Follows "In combat:". Buy next is UI_CONFIRM_BUY_NEXT's caption.
L["SHOP_COMBAT_BECAUSE"] = "Buy next works again when the fight ends."
L["AUC_PANE_POST_BAGS"] = "Post from your bags"
L["AUC_STATE_BAGS_EMPTY"] = "Nothing in your bags can be auctioned."
L["AUC_STATE_CHOOSE"] = "pick an item to price and post it, or price them all."
L["AUC_TITLE_CLOSED"] = "Auction house closed"
L["AUC_ROW_CHECKING"] = "Checking"
L["AUC_ROW_NEEDS_PRICE"] = "Needs price"
-- A State cell: a vendor pays more than an undercut post would bring.
L["AUC_ROW_VENDOR"] = "Vendor it"
-- A State cell: the item has no price yet, or no search can reach it on this visit. Keep it no
-- wider than AUC_ROW_REPRICE, or the column takes room from the item names.
L["AUC_ROW_NOT_SEARCHED"] = "Unsearched"
-- A State cell away from the auction house: a held price already prices the row. No wider than
-- AUC_ROW_REPRICE.
L["AUC_ROW_PRICED"] = "Priced"
-- The same row at the auction house, not searched yet: a short instruction to the player. No wider
-- than AUC_ROW_REPRICE.
L["AUC_ROW_PRICE_IT"] = "Price it"
L["AUC_FILTER_ALL"] = "All"
-- After the list's counters while the filter hides some rows.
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
-- The Price from cell where the market's price falls under the player's min price. On Retail and
-- WoW Forever it follows the source and age ("min buyout · updated 2 h ago · under your min
-- price").
L["AUC_SOURCE_BELOW_FLOOR"] = "under your min price"
-- The same cell where it is too narrow for the age. Use this tab's own words for "min buyout" and
-- "min price", and keep it short.
L["AUC_SOURCE_BUYOUT_UNDER_MIN"] = "min buyout under your min price"
L["AUC_SOURCE_LIVE_UNDER_MIN"] = "lowest listing under your min price"
L["AUC_SOURCE_OVER_MAX"] = "min price over your max"
L["AUC_SOURCE_VENDOR_MORE"] = "a vendor pays more"
-- The same, where the figure shown beside it is at or over what the vendor pays and only the
-- auction house's cut ("the cut", its share of a sale) puts a post under that. A whole phrase as short as
-- the English; a cell too narrow for it says the one above.
L["AUC_SOURCE_VENDOR_MORE_CUT"] = "a vendor pays more after the cut"
L["AUC_CHEAPER_WARNING"] = "a listing at %s each is cheaper"
L["AUC_EDIT_PRICE"] = "Price"
L["AUC_EDIT_PRICE_HINT"] = "type a price"
L["AUC_EDIT_STACK"] = "Stack"
L["AUC_EDIT_QUANTITY"] = "Quantity"
L["AUC_EDIT_STACKS"] = "Stacks"
L["AUC_EDIT_DURATION"] = "Duration"
L["AUC_EDIT_RESET"] = "Use suggested"
-- Hide takes the item off this list for good; Settings' Hidden items (UI_SETTINGS_HIDDEN) brings it
-- back.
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
-- Stand in a narrow column and read together: "Min price 95 % of min buyout", "At least 50 % of
-- value".
L["AUC_RULES_OF_BUYOUT"] = "of min buyout"
L["AUC_RULES_AT_LEAST"] = "At least"
L["AUC_RULES_VENDOR"] = "Never post below the vendor price unless typed"
-- The same rule on Retail and WoW Forever, which compares after the auction house's cut.
L["AUC_RULES_VENDOR_MORE"] = "Never post if a vendor pays more unless typed"
L["AUC_RULES_NOTE"] = "An item's value is its market value, else its min buyout, else what you last posted it at."
L["AUC_DEFAULT_REFUSED_INVALID"] = "That is not a value this setting takes. Nothing was changed."
L["AUC_DEFAULT_REFUSED_ORDER"] = "Your min price has to stay at or under your max price. Nothing was changed."
-- The same refusal, naming the caption AUC_RULES_AT_LEAST.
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
-- The hover of a bags row on Auctioning whose good came back from the auction house since it was
-- last listed: when it did (%s is an age, UI_AGE_AGO's "3 m ago" or STATUS_AGE_JUST_NOW); or, from
-- the player's own record, how many of its auctions ran out unsold (never a cancelled one) and how many sold.
L["AUC_CAME_BACK"] = "Came back %s"
L["AUC_CAME_BACK_NONE_SOLD"] = "%d auctions came back, none sold"
L["AUC_CAME_BACK_SOLD"] = "%d auctions came back, %d sold"
-- The listing's price, the undercut, then the listing's age ("3 m ago").
L["AUC_OFFER_LINE"] = "no market value to compare with · lowest listing %s, less your %s undercut · %s"
L["AUC_EDIT_ACCEPT"] = "Use this price"
L["AUC_EDIT_ACCEPT_FLOOR"] = "Use min price"
L["AUC_CANCEL_NO_LISTINGS"] = "You have nothing listed here. Post from your bags on the Auctioning tab, then scan."
L["AUC_CANCEL_UNSCANNED"] = "Press Scan my auctions to check your listings against the market."
-- The same words as SHOP_TITLE_NOT_HERE.
L["AUC_CANCEL_TITLE_NOT_HERE"] = "Not at this house"
-- The whole empty view after another search ended the scan before it checked a listing.
L["AUC_CANCEL_YIELDED"] = "Another search interrupted your scan; press Scan my auctions again."
-- Column heads, both prices for one item: the player's own and the lowest found. Short, since a
-- longer head takes room from the item names.
L["AUC_CANCEL_COL_PRICE_EACH"] = "Yours each"
L["AUC_CANCEL_COL_LOWEST_EACH"] = "Lowest each"
-- A narrow column's head: how many units other sellers ask less for. One short word.
L["AUC_COL_CHEAPER"] = "Cheaper"
L["AUC_COL_CHEAPER_TIP"] = "Units listed for less than yours."
-- In the Lowest each column where the lowest price is the player's own. One short lower-case word
-- that agrees with "price".
L["AUC_CANCEL_LOWEST_YOURS"] = "yours"
-- The same cell where others ask that very price too. One short lower-case word.
L["AUC_CANCEL_LOWEST_TIED"] = "tied"
-- A hover label beside the next seller's price for one.
L["AUC_CANCEL_NEXT_LOWEST"] = "Next lowest"
-- A hover label beside how many units others list at exactly the player's price.
L["AUC_CANCEL_OTHERS_SAME_PRICE"] = "Others at your price"
-- "One" is a price offered by the presses beside the box. Name none of them.
L["AUC_STATE_NEEDS_PRICE"] = "type a price or pick one."
L["AUC_STATE_NEEDS_PRICE_TYPED"] = "type a price above."
L["AUC_PRESS_STACK"] = "stack %d of %d"
-- Where the next press can list only part of what is left.
L["AUC_PRESS_LISTS"] = "lists %d of %d"
L["AUC_DETAIL_POST"] = "%d × %s each"
L["AUC_PLAN_TAG"] = "task list"
L["AUC_PLAN_TERMS"] = "set by your task list"
-- A press beside the My auctions title in a narrow column: one word each.
L["AUC_MY_SHOW"] = "Show"
L["AUC_MY_HIDE"] = "Hide"
L["AUC_SETTINGS_NOTE"] = "How your items are posted: the undercut, the limits you accept and the duration."
L["AUC_SKIP_FIGURES"] = "lowest listing %s · your min price %s"
L["AUC_SKIP_FIGURES_AGED"] = "lowest listing %s · %s · your min price %s"
-- The same line where the price skips the listings under the min price: the listing it undercuts
-- comes last.
L["AUC_SKIP_NEXT"] = "lowest listing %s · your min price %s · next listing %s"
-- The min price in those lines where it is a share of the min buyout: the amount, then the percent.
L["AUC_MIN_OF_BUYOUT"] = "%s (%d%% of min buyout)"
-- Not searched yet, but the held min buyout is already under the min price: the min buyout, its
-- age, the min price.
L["AUC_HELD_UNDER_MIN"] = "min buyout %s · %s · your min price %s"
L["AUC_STATE_BELOW_FLOOR"] = "use your min price or type a price to post anyway."
-- "Posting rules" must read exactly as AUC_RULES_OPEN.
L["AUC_STATE_BELOW_FLOOR_RULES"] = "use your min price from Posting rules, or type a price to post anyway."
-- The same lines where the min price is what a vendor pays. AUC_STATE_VENDOR_MORE follows the title
-- AUC_ROW_VENDOR and a colon.
L["AUC_HELD_UNDER_VENDOR"] = "min buyout %s · %s · vendor price %s"
-- The same where no min buyout is held: the market value, its age ("6 m ago") and what a vendor pays.
L["AUC_HELD_VALUE_VENDOR"] = "market value %s · %s · vendor price %s"
L["AUC_SKIP_VENDOR_AGED"] = "lowest listing %s · %s · vendor price %s"
L["AUC_STATE_VENDOR_MORE"] = "type a price to post anyway."
L["AUC_SKIP_OVER_MAX"] = "this house posts whole silver · your min price %s · your max price %s"
L["AUC_STATE_OVER_MAX"] = "use your min price or type a price."
-- Beside the price box in a narrow column while its text cannot be read. A few words, with no
-- digit.
L["AUC_EDIT_PRICE_UNREADABLE"] = "Can't read this"
-- The three %s are the client's coin marks: gold, silver, copper.
L["AUC_EDIT_PRICE_HOW"] = "Type the price as whole numbers, each followed by %s, %s or %s."
-- The bar's title after a Post press that listed nothing. The AUC_NOT_POSTED_* lines follow it and
-- a colon.
L["AUC_TITLE_NOT_POSTED"] = "Not posted"
L["AUC_NOT_POSTED_UNREADABLE"] = "The price in the box could not be read. Fix it, or empty the box to use the suggested price."
-- The price had aged, so the press checked it again instead of posting.
L["AUC_NOT_POSTED_RECHECKED"] = "The price was checked again. Press Post to post at it."
-- The press set the price the player had typed instead of posting.
L["AUC_NOT_POSTED_TYPED"] = "Your price is set now. Press Post to post at it."
-- Follows "Your move:".
L["AUC_PRICE_DRAFT"] = "press Enter to use the price you typed."
-- Follows "Not confirmed:" on Retail and WoW Forever. If the post does show in My auctions
-- (AUC_PANE_MY_AUCTIONS), the item is freed without this step.
L["AUC_UNKNOWN_WAY_OUT"] = "if the post is not in My auctions, reopen the auction house to post again"
-- The title where the bags hold less than the row has left to post.
L["AUC_TITLE_SHORTFALL"] = "Fewer in your bags"
-- The press that posts anyway: how many it lists. About 150 units wide.
L["AUC_ACCEPT_POST_COUNT"] = "Post %d"
L["AUC_DIFF_SEARCH_AGAIN"] = "Search again"
-- Follows "In combat:". Post is the press's caption.
L["AUC_COMBAT_BECAUSE"] = "Post works again when the fight ends."
-- The same on the Undercuts bar. Cancel next is UI_CONFIRM_CANCEL_NEXT's caption.
L["AUC_CANCEL_COMBAT_BECAUSE"] = "Cancel next works again when the fight ends."
-- A price the player chose under their own min price; it can still be posted.
L["AUC_TITLE_TYPED_LOW"] = "Low price"
L["AUC_TYPED_LOW_BAR"] = "Your price is under what your posting rules allow."
-- Only the vendor's price stands over the typed one. Post is UI_CONFIRM_POST_NEXT's caption.
L["AUC_TYPED_LOW_VENDOR_BAR"] = "A vendor pays more than your price nets after the cut. Post lists it as typed."
-- Follows "Low price:" where other sellers have fallen far: the min buyout held before, and its
-- age.
L["AUC_LOW_FALLEN"] = "min buyout was %s · %s"
-- After "Low price:" over any other post that brings too little (TOOLTIP_DETAIL_COST says it where
-- making one costs more): what the player paid for one on average (an amount in coins); or the
-- item's market value (an amount in coins), with its age after it.
L["AUC_LOW_PAID"] = "you paid %s each"
L["AUC_LOW_MARKET"] = "market value %s"
-- The posting bar, before the gold a post brings if it sells, the auction house's cut taken off:
-- "Linen Cloth ×20  1g 20s each  you get 22g 80s".
L["AUC_BAR_YOU_GET"] = "you get"
L["AUC_TYPED_UNDER_BOTH"] = "under your min price %s and the vendor price %s"
L["AUC_TYPED_UNDER_MIN"] = "under your min price %s"
L["AUC_TYPED_UNDER_VENDOR"] = "under the vendor price %s"
-- Where only the auction house's cut puts the price under the vendor's: what is left after the cut,
-- then what a vendor pays for one.
L["AUC_TYPED_VENDOR_NETS"] = "nets %s after the cut · a vendor pays %s"
-- %s is the item of an earlier post that the game is still listing. The player must press again
-- afterwards.
L["AUC_STILL_LISTING"] = "%s is still listing; you can post again when it finishes."
-- In order: what the bags hold, what the row has left, what this press lists.
L["AUC_DIFF_SHORT_BAGS"] = "your bags hold %d of the %d left to post; this press lists %d"
-- AUC_OFFER_LINE with no undercut to name: the listing and its age.
L["AUC_OFFER_LINE_AT"] = "no market value to compare with · lowest listing %s · %s"
-- The listing it undercuts, the undercut, and the reading's age.
L["AUC_SOURCE_LIVE_UNDERCUT"] = "lowest listing %s, less your %s undercut · %s"
-- The same where a bait listing was passed: the listing undercut, the undercut, the units skipped,
-- the percent they were lower, and the age.
L["AUC_SOURCE_LIVE_UNDERCUT_BAIT"] = "next listing %s, less your %s undercut · skipped %s listed %s%% lower · read %s"
-- Only that clause, in the same words, after a line that names the listing past the bait.
L["AUC_BAIT_PASSED"] = "skipped %s listed %s%% lower"
-- AUC_SOURCE_* name where the row's figure came from, with its age last. _CEILING_HELD: brought
-- down to the player's max price. _FLOOR_HELD: raised to their min price. _MAX_*: what the max
-- price was measured from. AUC_ACCEPT_LOW posts a task list's low price anyway.
L["AUC_SOURCE_LIVE_AT"] = "lowest listing %s · %s"
-- The listing the price matches is the player's own.
L["AUC_SOURCE_LIVE_OWN"] = "your listing · %s"
L["AUC_SOURCE_LIVE_OWN_AT"] = "your listing %s · %s"
L["AUC_SOURCE_CEILING_HELD"] = "capped at your max price"
L["AUC_SOURCE_CEILING_MARKET"] = "capped at your max price · from market value · %s"
L["AUC_SOURCE_FLOOR_HELD"] = "held to your min price"
L["AUC_SOURCE_MAX_BUYOUT"] = "your max price %s · from min buyout · %s"
L["AUC_SOURCE_MAX_MARKET"] = "your max price %s · from market value · %s"
L["AUC_SOURCE_MAX_LAST"] = "your max price %s · from your last post · %s"
L["AUC_SOURCE_ASKS"] = "over your max price"
L["AUC_STATE_ASKS"] = "type a price or pick one."
L["AUC_ACCEPT_LOW"] = "Post anyway"
-- Stands beside the bar that asks for the price, so it gives only the reason.
L["AUC_NEEDS_PRICE_UNREAD_WHY"] = "No listings could be read for this item yet."
L["AUC_NEEDS_PRICE_WHY"] = "No price for this item yet."
-- Gear in a version ("of the Bear") with no price of its own: the lowest buyout of any version, and
-- its age. Use the words of TOOLTIP_LABEL_ANY_VARIANT.
L["AUC_SOURCE_ANY_VARIANT"] = "any variant %s · %s"
L["AUC_BUDGET_TIP"] = "How many more items the addon may look up on this visit to the auction house, counted across Shopping, Auctioning and Cancel scan. Reopening the auction house starts a new count."
L["AUC_CHECK_PRICES_TIP"] = "Looks up every item in this list once, each using one of this visit's searches."
-- The same hover once the visit's searches are spent.
L["AUC_CHECK_PRICES_TIP_SPENT"] = "No searches are left on this visit, so this only reads your bags and your auctions again. Close and reopen the auction house to price the list."
-- The same hover on Retail and WoW Forever, which have no limit of searches a visit.
L["AUC_CHECK_PRICES_TIP_PLAIN"] = "Checks up to %d of the items not checked in the last few minutes."
-- %s is the item, then the count and the stack size. Name the tab as the client does: Sell in the
-- new auction house, Auctions in the old one.
L["AUC_VARIANT_SELL_TAB"] = "This search can't tell the versions of %s apart. Post it yourself in the auction house's Sell tab: %d in stacks of %d."
L["AUC_VARIANT_AUCTIONS_TAB"] = "This search can't tell the versions of %s apart. Post it yourself in the auction house's Auctions tab: %d in stacks of %d."
L["AUC_PREVIEW_TASK"] = "open the auction house to post this"
-- A narrow cell: this task's share of what the bags hold.
L["AUC_HAVE_SHARE"] = "%d of %d"
-- The shortest form of the reason, in a narrow column. A few words each.
L["AUC_SUB_POSTING_PAUSED"] = "posting paused"
L["AUC_SUB_NO_SEARCHES"] = "no searches left"
-- Follows "Your move:".
L["AUC_VARIANT_BAR_SELL"] = "post it yourself in the auction house's Sell tab."
L["AUC_VARIANT_BAR_AUCTIONS"] = "post it yourself in the auction house's Auctions tab."
-- The press set a typed stack size, stack count or duration instead of posting.
L["AUC_NOT_POSTED_CHANGED"] = "Your change is set now. Press Post to post with it."
L["AUC_NOT_POSTED_PLAN"] = "Your task list changed this task. Check what it shows now, then press Post."
-- The game was busy at the first press and can take one now.
L["AUC_NOT_POSTED_BUSY"] = "The auction house was answering another request. Press Post to post now."
-- What the bags hold, then what the task has left.
L["AUC_TASK_SHORT_BAGS"] = "%d of the %d left are in your bags"
-- Why "Enable Post" is greyed. Name the press by its caption in this language.
L["AUC_TRY_REFUSED"] = "The game refused Post on this visit; post in the auction house's own window."
-- The same for "Enable Cancel next".
L["AUC_CANCEL_TRY_REFUSED"] = "The game refused Cancel next on this visit; cancel in the auction house's own window."
-- The hover of "Enable Cancel next": the press cancels nothing itself. The last sentence is what a
-- refusal by the game looks like. Name Cancel next by its caption.
L["AUC_CANCEL_TRY_TIP"] = "This turns on Cancel next, which cancels the highlighted listing in one click. If the game blocks Cancel next, you get a blocked-action message and nothing is cancelled."
-- Follows "Your move:". The %s are the captions of "Enable Cancel next" and "Cancel next", in this
-- language's quote marks.
L["AUC_CANCEL_GUIDED_TRY"] = "to cancel this listing, press \"%s\", then \"%s\"."
-- The press that searches the item again, about 150 units wide, then the line that names it after
-- the title "Numbers out of date:".
L["AUC_CANCEL_CHECK_PRICE"] = "Check the price"
L["AUC_CANCEL_GUIDED_AGED"] = "press Check the price before you cancel this listing."
-- Follow the title "Left alone:"; %s is the item.
L["AUC_CANCEL_RECHECK_LOWEST"] = "the price was checked again, and your %s is the lowest now."
L["AUC_CANCEL_RECHECK_LEFT"] = "the price was checked again, and your %s is no longer on the list to cancel."
-- Beside the My auctions title: listings about to expire, and sales whose gold is still in the
-- mail.
L["AUC_STATUS_EXPIRING_SOLD"] = "%d expiring · %d sold"
L["AUC_STATUS_EXPIRING"] = "%d expiring"
L["AUC_STATUS_SOLD"] = "%d sold"
L["AUC_STATUS_POSTED"] = "%d posted"
-- Posting is switched off for this addon release. The same word as SHOP_STATUS_PAUSED.
L["AUC_ROW_PAUSED"] = "Paused"
-- Under the bar of the old auction house until the game has answered the addon's first Post.
-- "Auctions tab" is the game's own tab, named as in UI_GUIDED_POST_LEGACY.
L["AUC_TRY_POST_NOTE"] = "The addon lists each stack only when you press. If the game blocks it, nothing is posted and you can post in the Auctions tab."
-- Follows AUC_RULES_NOTE on Classic Era, which has no market value or min buyout. "Version" is the
-- game version.
L["AUC_RULES_ERA_NOTE"] = "On this version prices come from live listings and your last posted price."

-- ── The Crafting menu ─────────────────────────────────────────────────────────
L["CRAFT_TAB_RECIPES"] = "Recipes"
-- For one craft.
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
-- The open profession, then how many crafts (casts, not recipes) the bags cover.
L["CRAFT_QUEUE_READY"] = "%s is open · %d crafts ready."
L["CRAFT_QUEUE_READY_ONE"] = "%s is open · 1 craft ready."
L["CRAFT_QUEUE_NOT_LISTED"] = "Open %s once so the game lists this recipe."
L["CRAFT_QUEUE_OPEN_LINE"] = "Open %s to craft this."
-- What one press of the queue's Craft next makes. It is hidden where it does not fit beside the
-- bar's presses, so keep it short. The next string opens with the same words.
L["CRAFT_QUEUE_PRESS_MAKES"] = "Each press makes %d."
-- The same with how long those crafts take ("2 m"). It shares its row with four presses: keep it
-- short.
L["CRAFT_QUEUE_PRESS_MAKES_TIME"] = "Each press makes %d · %s crafting"
L["CRAFT_QUEUE_REMOVE"] = "Remove"
L["CRAFT_QUEUE_REMOVE_NONE"] = "select a row of your own to remove it."
L["CRAFT_QUEUE_CLEAR"] = "Clear queue"
L["CRAFT_QUEUE_CLEAR_YES"] = "Yes, clear"
-- Shares one line with three presses: keep it short.
L["CRAFT_QUEUE_CLEAR_CONFIRM"] = "Clear all %d recipes? Press again to confirm."
L["CRAFT_QUEUE_CLEAR_CONFIRM_ONE"] = "Clear this recipe? Press again to confirm."
L["CRAFT_QUEUE_QTY"] = "Queued"
L["CRAFT_QUEUE_REFUSE_STORE"] = "Your craft queue could not be read, so nothing was changed. Type /reload, then try again."
L["CRAFT_QUEUE_REFUSE_FULL"] = "Your craft queue holds %d recipes, the most it keeps. Remove one to add another."
L["CRAFT_QUEUE_REFUSE_QTY"] = "A queued recipe holds between 1 and %d crafts."
L["CRAFT_QUEUE_REFUSE_RECIPE"] = "That recipe cannot be queued: the game has not listed it for this character."
L["CRAFT_QUEUE_REFUSE_MISSING"] = "That recipe is not in your queue."
L["CRAFT_NO_PRICES"] = "No market prices here yet. Scan the auction house to see costs and profit."
-- These figures are always for one craft, whatever quantity is chosen, so say "per craft". The bare
-- Profit and Loss head the profession window's block.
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
-- Another of the player's own characters saw the price; that character is not the seller. %s is an
-- age ("3 d ago").
L["CRAFT_FIGURE_VENDOR_BY_OTHER"] = "vendor · seen by another character %s"
L["CRAFT_AGE_SCAN"] = "your scan · %s"
-- Before an age in a narrow cell ("scan · 2 h ago"). Lower case.
L["CRAFT_AGE_SCAN_WORD"] = "scan"
-- WoW Forever: when a delivered price was updated. Not a scan of the player's.
L["CRAFT_AGE_LAST_SCANNED"] = "updated %s"
L["CRAFT_AGE_VENDOR"] = "vendor · %s"
L["CRAFT_AGE_UPDATED"] = "updated %s"
-- A guildmate's or groupmate's name, then the age.
L["CRAFT_AGE_PEER"] = "%s's scan · %s"
-- Recipes tab: how a recipe's product stands at the auction house, in the narrow Sold/day cell where no
-- estimate of its sales does: nobody lists one now, or how many auctions of it there are (%s, digits grouped). The
-- first also ends the pane's Sells for line, and stands in a recipe item's Learn cost cell: at most 14
-- characters. Lower case; as short as the English.
L["CRAFT_NONE_LISTED"] = "none listed"
L["CRAFT_COUNT_LISTED"] = "%s listed"
L["CRAFT_SHOP_LIST_NAME"] = "Crafting materials"
L["CRAFT_SHOP_ADDED"] = "Added %d materials to your list '%s'."
L["CRAFT_SHOP_ADDED_ONE"] = "Added %d material to your list '%s'."
L["CRAFT_SHOP_ALREADY"] = "Your list '%s' already has every missing material."
-- What is missing is on the shopping list already. As short as the English.
L["CRAFT_SHOP_ON_LIST"] = "Already on your list."
L["CRAFT_SHOP_FAILED"] = "Your shopping list could not be changed. Type /reload, then try again."
L["CRAFT_NEEDS_EMPTY"] = "Queue a recipe to see what it takes."
L["CRAFT_NEEDS_EMPTY_TITLE"] = "No materials yet"
L["CRAFT_NEEDS_FOOTER"] = "%d materials · %d short"
L["CRAFT_NEEDS_FOOTER_ONE"] = "%d material · %d short"
L["CRAFT_NEEDS_NO_SELECTION"] = "Select a material to see where else you hold it."
L["CRAFT_NEEDS_HELD_NOWHERE"] = "None in your banks, your mail or on your other characters."
-- The same place while those stores are not read at all, so it must not say the player holds none.
L["CRAFT_NEEDS_NOT_COUNTED"] = "This list does not count your banks, mail or other characters."
L["CRAFT_NEEDS_SHOP"] = "Shop missing"
L["CRAFT_NEEDS_SHOP_NONE"] = "nothing on your queue is short."
L["CRAFT_NEEDS_UNPRICED"] = "plus %d with no price"
-- A recipe that only the game's own profession window can craft.
L["CRAFT_STATUS_ELSEWHERE"] = "Profession window"
L["CRAFT_NO_PRICES_OFF"] = "Prices are switched off in the addon; counts and materials still work."
L["CRAFT_NO_PRICES_NO_POOL"] = "This realm has no market prices; counts and materials still work."
L["CRAFT_NO_PRICES_NO_SCAN"] = "No market prices yet; counts and materials still work."
L["CRAFT_FIGURE_EACH_SOURCE"] = "each · %s"
L["CRAFT_FIGURE_EACH_BARE"] = "each"
-- A material the cost counts as made by the character or as bought. Lower case, inside a line
-- ("made · 16 m ago"); a click on the word switches it.
L["CRAFT_FIGURE_MADE"] = "made"
L["CRAFT_FIGURE_MADE_AGED"] = "made · %s"
L["CRAFT_FIGURE_BOUGHT"] = "bought"
-- The hover of that word. "Shop this" is CRAFT_BOM_SHOP's caption; "its" is the hovered material's.
L["CRAFT_MAKE_TIP_MADE"] = "Counted as made. \"Shop this\" lists its materials."
L["CRAFT_MAKE_TIP_DEARER"] = "The other way is cheaper."
-- The other way's price for one, then that price's source and age.
L["CRAFT_MAKE_TIP_TO_BUY"] = "Click to count it bought: %s each, %s."
L["CRAFT_MAKE_TIP_TO_MAKE"] = "Click to count it made: %s each, %s."
L["CRAFT_NEEDS_NOT_LISTED"] = "Open %s once so the game lists what your queue takes."
L["CRAFT_NEEDS_NOT_LISTED_ANY"] = "Open your profession windows once so the game lists what your queue takes."
L["CRAFT_COL_QUEUED"] = "Queued"
-- Heads a column of how many of a recipe's materials the bags hold enough of.
L["CRAFT_COL_MATS_ALL"] = "Materials"
L["CRAFT_STATUS_READY_PART"] = "Ready %d/%d"
L["CRAFT_STATUS_NEXT"] = "Next · %s"
L["CRAFT_COL_PROFESSION"] = "Profession"
L["CRAFT_PROFESSION_ALL"] = "All professions"
-- Inside the game's own profession window. The title is the addon's full name: "BootyBay" alone is
-- a goblin auction house. The CELL_ forms stand in a narrow cell, where the minus alone marks a
-- loss. _VALUE_MANY: one craft makes %d.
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
-- Retail's quality tiers: the cost uses the cheapest quality, whatever the game's window has
-- picked.
L["CRAFT_OVERLAY_CHEAPEST_TIER"] = "Cost uses the cheapest quality of each material."
-- Craft next shows only once a task is selected. %s is the open profession.
L["CRAFT_QUEUE_SELECT_TASK"] = "%s is open · select a task to craft it."
L["CRAFT_STATUS_SHORT_ONE"] = "%d material short"
-- Held, needed, then how many more it takes.
L["CRAFT_REAGENT_LINE_SHORT"] = "%s  %d / %d · short %d"
L["CRAFT_BLOCKED_ENCHANT_TARGET"] = "an enchant goes on an item you choose: cast it from the"
    .. " profession window, then click the item."
-- Crafting is switched off for this addon release.
L["CRAFT_STATUS_PAUSED"] = "Paused"
-- Where the task list says to get the item.
L["CRAFT_COL_SOURCE"] = "Source"
-- For the whole quantity, always more than one craft.
L["CRAFT_FIGURE_PROFIT_MANY"] = "Profit for %d"
L["CRAFT_FIGURE_LOSS_MANY"] = "Loss for %d"
-- The banner's sentence once the in-game prices this session showed have ended (the
-- tooltip's TOOLTIP_WINDOW_CLOSED says the same in chat): _LAPSED where a delivery brings
-- them back (every install the desktop app writes), _LAPSED_SCAN where only the player's
-- own scan does. Neither says "yet" nor implies prices can be bought; the overlay's
-- narrow block uses the first clause alone, as the banner does where neither can (a player
-- signed out of the desktop app on TBC, MoP Classic or Season of Discovery).
L["CRAFT_NO_PRICES_LAPSED"] = "Your prices have expired; the desktop app brings new ones. Counts"
    .. " and materials still work."
L["CRAFT_NO_PRICES_LAPSED_SCAN"] = "Your prices have expired. Scan the auction"
    .. " house again to refresh them."
L["CRAFT_OVERLAY_NO_PRICES_LAPSED"] = "Your prices have expired."
-- Recipes shown of recipes seen, then the profession. Another sentence follows on the same line.
L["CRAFT_BOM_LISTING_NARROWED"] = "%d of %d recipes · %s."
-- The first missing material ("3 × Mycobloom"), then how many others are short.
L["CRAFT_BOM_SHORT_MORE"] = "Short %s +%d more"
L["CRAFT_OVERLAY_OPTIONAL_UNCOSTED"] = "Cost leaves out optional materials."
L["CRAFT_QUEUE_SHARES"] = "Another row in your queue uses the same materials: crafting one"
    .. " leaves less for the other."
-- CRAFT_FIGURE_PROFIT or _LOSS, then the price's age.
L["CRAFT_OVERLAY_HEADLINE_AGED"] = "%s · %s"
-- _PART_EACH: what one of a material costs. _PART_EACH_BY adds what priced it (a vendor, market
-- value or min buyout). _PART: how many a craft takes, the item, then those words. _BASIS leads the
-- switch between market value and min buyout.
L["CRAFT_OVERLAY_PART_EACH"] = "%s each"
L["CRAFT_OVERLAY_PART_EACH_BY"] = "%s each · %s"
L["CRAFT_OVERLAY_PART"] = "%d × %s · %s"
L["CRAFT_OVERLAY_PART_UNPRICED"] = "%d × %s"
L["CRAFT_OVERLAY_BASIS"] = "Priced by"
-- Ticked is market value, unticked min buyout.
L["PREF_CRAFT_MARKET"] = "By market value"
L["PREF_CRAFT_MARKET_HINT"] = "Prices the profession window and the Crafting menu by market value,"
    .. " where an item has one, instead of min buyout."
-- Heads what is best to do now, not "most profitable": its first line may be the queue's next craft
-- or one for a skill point.
L["CRAFT_OVERLAY_BEST_TITLE"] = "Best now"
-- Presses in that strip: the queue's next craft and its count; the leveling route's step, with the
-- skill it ends at; and the way to a first route, with the skill it would reach.
L["CRAFT_OVERLAY_NEXT"] = "%s × %d"
L["CRAFT_OVERLAY_ROUTE"] = "To %d: %s × %d"
L["CRAFT_OVERLAY_ROUTE_NONE"] = "Cheapest route to %d"
-- The press under Cost per craft. _SHOP opens a small box, so never "go to Shopping"; _MANY, _ONE
-- and _NONE replace it once the recipe is queued. _COUNT asks for crafts, not pieces: one craft may
-- make several.
L["CRAFT_OVERLAY_SHOP"] = "Shop this"
L["CRAFT_OVERLAY_SHOP_MANY"] = "%d materials to buy"
L["CRAFT_OVERLAY_SHOP_ONE"] = "1 material to buy"
L["CRAFT_OVERLAY_SHOP_NONE"] = "Nothing to buy"
L["CRAFT_OVERLAY_SHOP_HINT"] = "Queues it and puts the materials you lack on your shopping list."
L["CRAFT_OVERLAY_SHOP_COUNT"] = "How many crafts?"
L["CRAFT_OVERLAY_SHOP_QUEUED"] = "%d on your queue. Click to change it; 0 takes it off."
-- The hover of a recipe's row in the game's profession window while a craft can still win a skill
-- point: how likely one is, and what one point costs in materials; _VENDORED where what a vendor
-- pays for the product is taken off it (CRAFT_LEVEL_EXPECTED's "after vendoring"), _DUST where an
-- enchanter breaks the product down and what that brings is taken off it.
L["CRAFT_OVERLAY_POINT_CHANCE"] = "Chance of a skill point"
L["CRAFT_OVERLAY_POINT_COST"] = "Cost per skill point"
L["CRAFT_OVERLAY_POINT_COST_VENDORED"] = "Cost per skill point after vendoring"
L["CRAFT_OVERLAY_POINT_COST_DUST"] = "Cost per skill point after disenchanting"
L["PREF_CRAFT_BEST"] = "Best recipes"
L["PREF_CRAFT_BEST_HINT"] = "What to craft next and which recipes pay most, under the selected"
    .. " recipe's table."
L["CRAFT_FIGURE_BASIS_AGED"] = "%s · %s"
-- Materials the bags hold enough of, for every queued craft, of how many the recipe takes.
L["CRAFT_QUEUE_MATS_ALL"] = "%d/%d for all"
-- A status word, then how many crafts the bags allow.
L["CRAFT_BOM_STATUS_MAKES"] = "%s · %d"

-- ── Vendor and Warehouse ──────────────────────────────────────────────────────
--
-- VENDOR_DOCK_NOTHING_WORTH's %d is how many times the vendor price an item must bring; a %s in
-- brackets is a price's source and age. The WAREHOUSE_POLICY_*_N and *_TEXT phrases and the
-- lower-case sentences follow a name and a colon, so they start in lower case.
L["VENDOR_ITEM_FALLBACK"] = "Item %d"
-- Chat lines while the vendor panel is not on screen; they name no price. %s is the first stack, %d
-- how many others. One chat row each. _GONE: the Buyback tab no longer holds the sale.
L["VENDOR_WARN_CHAT_ONE"] = "%s is worth more at auction."
L["VENDOR_WARN_CHAT_MANY"] = "%s and %d more are worth more at auction."
L["VENDOR_WARN_SOLD"] = "Buy back %s: worth more at auction."
L["VENDOR_WARN_SOLD_MANY"] = "Buy back %s and %d more: worth more at auction."
L["VENDOR_WARN_SOLD_GONE"] = "Sold %s: worth more at auction."
L["VENDOR_WARN_SOLD_GONE_MANY"] = "Sold %s and %d more: worth more at auction."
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
-- The empty list on Retail and WoW Forever while auction prices are held.
L["VENDOR_DOCK_WORTH_NONE"] = "Nothing you carry is worth far more at auction."
L["VENDOR_DOCK_NO_PRICES_SHORT"] = "No auction prices yet: scan the auction house."
-- "Other items" are those that need an auction price to be judged; grey items and bound gear are
-- listed without one.
L["VENDOR_DOCK_SELL_EMPTY"] = "Nothing to sell here."
L["VENDOR_DOCK_SELL_NO_PRICES"] = "No auction prices now, so other items are not listed."
-- The same line where only the player's own scan brings prices.
L["VENDOR_DOCK_SELL_NO_SCAN"] = "Other items are listed after your first scan."
L["VENDOR_DOCK_SELL_NO_POOL"] = "This realm has no auction prices, so other items are not listed."
-- Sell is VENDOR_DOCK_SELL_PRESS's caption, which is not offered while the vendor history is off.
L["VENDOR_DOCK_SELL_NO_HISTORY"] = "Sell needs the vendor history, which is off."
-- The merchant dock (Retail and WoW Forever): its tabs, the list to sell, the carried stacks the
-- auction house pays far more for, and the goods of this merchant's that the character still needs
-- to buy, each counting its list's rows (a count, never a figure; no count at zero), keep short so
-- all three fit one row in every language; the hover
-- of the press at the tabs' end, naming what it opens in Settings, a tab or a group of one
-- (UI_SETTINGS_TAB_SECTIONS, PREF_GROUP_BAGS);
-- the Sell press, and the bar's whole line while no row is selected.
L["VENDOR_DOCK_TAB_SELL"] = "To sell"
L["VENDOR_DOCK_TAB_SELL_COUNT"] = "To sell (%d)"
L["VENDOR_DOCK_TAB_WORTH"] = "Worth more"
L["VENDOR_DOCK_TAB_WORTH_COUNT"] = "Worth more (%d)"
L["VENDOR_DOCK_TAB_BUY"] = "To buy"
L["VENDOR_DOCK_TAB_BUY_COUNT"] = "To buy (%d)"
L["VENDOR_DOCK_SETTINGS_TIP"] = "Opens Settings: %s"
L["VENDOR_DOCK_SELL_PRESS"] = "Sell"
-- One press sells one stack: that stack's count, then the row's whole count ("×20 of 87"). Keep the
-- "×" and keep it short.
L["VENDOR_DOCK_STACK_OF"] = "×%d of %d"
L["VENDOR_DOCK_PICK"] = "Select an item to sell."
-- The same line once the game has refused the addon's Sell.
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
-- While a search narrows the list: the sales shown of all in the range. The first is for a range of
-- one sale.
L["VENDOR_SALES_OF_ONE"] = "%d of %d sale"
L["VENDOR_SALES_OF_MANY"] = "%d of %d sales"
L["VENDOR_COL_VENDOR_PAYS"] = "Vendor"
L["VENDOR_COL_AUCTION_DOCK"] = "Auction"
L["VENDOR_DOCK_ITEM_COUNT"] = "%s ×%d"
-- A row of the merchant panel's To buy list where the player's gold or bag room allows only a part
-- of what is needed: the item's name, how many one press of Buy next buys, and how many are
-- needed, e.g. "Weak Flux ×60 of 136". Keep the "×" and keep it short.
L["VENDOR_DOCK_ITEM_OF"] = "%s ×%d of %d"
-- The item, its whole count, then each stack's count: "Silk Cloth ×27 (20 + 7)". Keep the "×" and
-- the brackets.
L["VENDOR_DOCK_ITEM_STACKS"] = "%s ×%d (%s)"
L["VENDOR_DOCK_VISIT"] = "This visit: sold %d items in %d sales for %s."
L["VENDOR_DOCK_VISIT_ONE"] = "This visit: sold %s ×%d for %s."
L["VENDOR_DOCK_VISIT_NONE"] = "Nothing sold at this merchant yet; your sales are recorded as you make them."
L["VENDOR_DOCK_VISIT_ALL_BACK"] = "This visit: you bought back everything you sold."
L["VENDOR_BOUGHT_BACK_NOT_COUNTED"] = "Bought back, not counted: %d."
L["VENDOR_DOCK_SOURCE"] = "Auction values: min buyout or market value · %s"
L["VENDOR_DOCK_SOURCE_OLDEST"] = "Auction values: min buyout or market value · oldest price: %s"
-- Shorter forms for Retail and WoW Forever: %s is the age ("2 m ago").
L["VENDOR_DOCK_SOURCE_CUT"] = "Auction prices: %s"
L["VENDOR_DOCK_SOURCE_OLDEST_CUT"] = "Auction prices, oldest: %s"
-- The same line where the figures are after the auction house's cut. The second is the shorter form
-- and must still say that the cut is the auction house's: it stands beside a merchant.
L["VENDOR_DOCK_SOURCE_NET_CUT"] = "Auction prices after the cut: %s"
L["VENDOR_DOCK_SOURCE_NET_SHORT"] = "Prices after AH cut: %s"
L["VENDOR_WARN_WORTH"] = "%s ×%d is worth %s on the auction house"
L["VENDOR_WARN_NEXT"] = "Buy it back on the merchant's Buyback tab."
L["VENDOR_WARN_WORTH_AUCTION"] = "%s ×%d is worth %s at auction"
L["VENDOR_WARN_NEXT_BUYBACK"] = "Buy it back on the Buyback tab."
-- WoW Forever: gear whose variant ("of the Bear") has no price of its own. The item, its count, the
-- min buyout that variant was last seen at for one, and the age. The two lines after it count
-- variants with no price held, which says nothing of whether one is listed. One line each.
L["VENDOR_WARN_SEEN_AUCTION"] = "%s ×%d: last-seen min buyout %s, %s"
L["VENDOR_UNPRICED_VARIANTS_ONE"] = "No price for 1 variant you carry."
L["VENDOR_UNPRICED_VARIANTS"] = "No price for %d variants you carry."
-- In place of a figure in the narrow money column: two short words at most.
L["VENDOR_DOCK_SEEN_CELL"] = "Last seen"
-- An item the player pressed Keep on (BAG_SPACE_KEEP), in the narrow money column. One short word.
L["VENDOR_DOCK_KEPT"] = "Kept"
-- Takes the item off the kept list and sells nothing, so it must never read as selling. About 18
-- characters at most.
L["VENDOR_DOCK_STOP_KEEPING"] = "Stop keeping"
L["VENDOR_SETTINGS_UNREADABLE"] = "Your vendor settings could not be read. Nothing was changed. Type /reload, then try again."
L["VENDOR_DOCK_UNRECORDED_ONE"] = "Your vendor history is full, so this sale was not recorded; clear older sales in the Vendor section's History tab."
L["VENDOR_DOCK_UNRECORDED"] = "Your vendor history is full, so %d sales at this visit were not recorded; clear older sales in the Vendor section's History tab."
L["VENDOR_DOCK_SOLD_ONE"] = "Sold %s ×%d for %s"
L["VENDOR_DOCK_SOLD"] = "Sold %d items in %d sales for %s"
L["VENDOR_DOCK_ALL_BACK"] = "Bought back everything you sold."
L["VENDOR_DOCK_FULL_ONE"] = "History full: 1 sale not recorded; clear older sales."
L["VENDOR_DOCK_FULL"] = "History full: %d sales not recorded; clear older sales."
-- %s is the caption of one of the VENDOR_RANGE_* chips.
L["VENDOR_REFUSED_RANGE_ONE"] = "1 more was not recorded because the history is full. Choose %s above, then clear the older sales to record again."
L["VENDOR_REFUSED_RANGE"] = "%d more were not recorded because the history is full. Choose %s above, then clear the older sales to record again."
-- _FULL: the history was full and now has room.
L["VENDOR_CLEARED_ONE"] = "Cleared 1 sale."
L["VENDOR_CLEARED"] = "Cleared %d sales."
L["VENDOR_CLEARED_FULL_ONE"] = "Cleared 1 sale; new sales are kept again."
L["VENDOR_CLEARED_FULL"] = "Cleared %d sales; new sales are kept again."
-- A tab: keep it short.
L["VENDOR_TAB_TASKS_COUNT"] = "Task list (%d)"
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
-- The bank line and Warehouse. SHORT names a place, IN and OUT count units the player drags.
L["WAREHOUSE_WARBAND"] = "Warband bank"
L["WAREHOUSE_WARBAND_SHORT"] = "Warband"
-- Rule column. RESERVE adds the count left in the bank to the bag rule.
L["WAREHOUSE_WARBAND_KEEP"] = "Up to %d in bags"
L["WAREHOUSE_WARBAND_FILL"] = "Fill bags to %d"
L["WAREHOUSE_WARBAND_RESERVE"] = "%s, leave %d"
L["WAREHOUSE_WARBAND_HAND"] = "Drag Warband stacks by hand."
L["WAREHOUSE_WARBAND_OPEN"] = "Open an available Warband tab."
L["WAREHOUSE_WARBAND_ITEM"] = "Choose an item without variants."
L["WAREHOUSE_WARBAND_IN"] = "Drag %d to the Warband bank."
L["WAREHOUSE_WARBAND_OUT"] = "Drag %d from the Warband bank."
-- The Item value hover where other realms contributed only stackable goods.
L["HOLDINGS_REGIONAL"] = "Other auction houses count commodities only."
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
-- What was left to move, then what the rule wants moved now; never what the player holds. In _NAMED
-- the first %s is the item.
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
L["WAREHOUSE_ADD_FIRST_RULE"] = "Add a rule"
L["WAREHOUSE_RULE_ORDER_TIP"] = "Moves the selected rule in this list. Move all makes your rules' moves in this order."
L["WAREHOUSE_REMOVE_AGAIN"] = "Press again to remove"
-- Why the presses are greyed, a lower-case fragment.
L["WAREHOUSE_PICK_RULE"] = "pick a rule in the list first."
-- Why Move up or Move down is greyed. Fragments, as above.
L["WAREHOUSE_RULE_FIRST"] = "this rule is already first."
L["WAREHOUSE_RULE_LAST"] = "this rule is already last."
-- %s is the character the rule belongs to.
L["WAREHOUSE_SCOPE_OTHER_ONLY"] = "%s only"
-- Why that box is greyed. A fragment, as above.
L["WAREHOUSE_SCOPE_LOCKED"] = "this rule is for another character; change who it is for while playing that character."
-- Follow "In combat:", so lower case. The run does not go on after the fight, so the line names the
-- press.
L["WAREHOUSE_RUN_COMBAT_ONE"] = "the move list stopped after one stack; press Move all once the fight ends."
L["WAREHOUSE_RUN_COMBAT"] = "the move list stopped after %d stacks; press Move all once the fight ends."
L["WAREHOUSE_RUN_COMBAT_NONE"] = "the move list stopped before moving anything; press Move all once the fight ends."
-- The same stop once the fight is over.
L["WAREHOUSE_RUN_COMBAT_OVER_ONE"] = "the move list stopped for the fight after one stack;"
    .. " press Move all to finish."
L["WAREHOUSE_RUN_COMBAT_OVER"] = "the move list stopped for the fight after %d stacks; press"
    .. " Move all to finish."
L["WAREHOUSE_RUN_COMBAT_OVER_NONE"] = "the move list stopped for the fight before moving"
    .. " anything; press Move all to start."
-- The player's own rules are met, but the task list still has moves.
L["WAREHOUSE_DOCK_RULES_MET"] = "Nothing here to move for your rules."
L["WAREHOUSE_DOCK_TASKS_ONE"] = "Your task list has 1 more move, in the Warehouse section."
L["WAREHOUSE_DOCK_TASKS"] = "Your task list has %d more moves, in the Warehouse section."
-- The item, the rule, then the character. Keep that order.
L["WAREHOUSE_PREVIEW_OTHER_NAMED"] = "%s: %s. This rule is for %s, so nothing moves here."
L["MOVE_REFUSAL_RULE_SATISFIED"] = "your bags already hold what this rule asks for."
L["LOGISTICS_WAREHOUSE_OPEN_BANK"] = "Nothing goes to the bank right now; open your bank to see what your rules would bring to your bags."
L["LOGISTICS_WAREHOUSE_NO_RULES"] = "Tell the warehouse what to keep in your bags: open the Rules tab and add a rule."
L["LOGISTICS_WAREHOUSE_OPEN_BANK_ONE"] = "Open your bank to make this move."
L["LOGISTICS_WAREHOUSE_OPEN_BANK_MOVES"] = "Open your bank to make these %d moves."
L["LOGISTICS_WAREHOUSE_RUNNING"] = "Moving stacks. Stop ends it after the current stack."
L["LOGISTICS_NOTE_COVERED_ONE"] = "%d task-list move is skipped: your own rule for that item wins."
L["LOGISTICS_NOTE_COVERED_MANY"] = "%d task-list moves are skipped: your own"
    .. " rules for those items win."
-- _NONE: the desktop app never delivered a task list. _STANDALONE: an install without the desktop
-- app. _NO_SYNC_LANE: a game version with no task lists.
L["LOGISTICS_STATE_NO_PLAN_NONE"] = "Rows from a task list appear here once the desktop app delivers one."
L["LOGISTICS_DESTROY_NO_PLAN"] = "A task list from the desktop app fills this."
L["LOGISTICS_DESTROY_STANDALONE"] = "Task lists from the desktop app fill this. On your own, cast from your spellbook."
L["LOGISTICS_DESTROY_NO_SYNC_LANE"] = "Task lists, which put stacks to destroy here, are not available on this version of WoW. Cast the spell from your spellbook instead."
L["LOGISTICS_RELOAD_AFTER_FIGHT"] = "In combat: reload once the fight ends."
-- %s is the item; _ITEM's %d counts the moves.
L["LOGISTICS_NOTE_COVERED_ITEM_ONE"] = "The task list's move of %s is skipped:"
    .. " your own rule for it wins."
L["LOGISTICS_NOTE_COVERED_ITEM"] = "%d task-list moves of %s are skipped:"
    .. " your own rule for it wins."
-- Paused for this addon version. The pause can end without an update, so say "for now" and never
-- promise an update. _ROW and LOGISTICS_ROW_PAUSED stand in the list's rows.
L["LOGISTICS_PAUSED_WAREHOUSE"] = "Moving stacks between your bags and bank is paused for now. Drag them yourself meanwhile."
L["LOGISTICS_PAUSED_MAIL"] = "Sending mail from this list is paused for now. Use the mailbox's own window meanwhile."
L["LOGISTICS_PAUSED_VENDOR"] = "Selling and buying from this list is paused for now. Use the merchant's own window meanwhile."
L["LOGISTICS_PAUSED_VENDOR_SELL"] = "Selling from this list is paused for now. Use the merchant's own window meanwhile."
L["LOGISTICS_PAUSED_VENDOR_BUY"] = "Buying from this list is paused for now. Use the merchant's own window meanwhile."
L["LOGISTICS_PAUSED_DESTROY"] = "Destroying from this list is paused for now. Cast the spell from your spellbook meanwhile."
-- WoW Forever, where items are only disenchanted.
L["LOGISTICS_PAUSED_DISENCHANT"] = "Disenchanting from this list is paused for now. Cast the spell from your spellbook meanwhile."
L["LOGISTICS_PAUSED_ROW"] = "this is paused for now."
L["LOGISTICS_ROW_PAUSED"] = "Paused"
-- Fragments after a row's state word, lower case.
L["LOGISTICS_REASON_TASK_LIST"] = "task list"
L["LOGISTICS_REASON_COMBINE"] = "combine stacks"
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
-- What one mailbox visit brought in, joined with commas: "84g 20s from 17 sales, 3 bought, 8
-- returned." _SOLD's gold is what the letters held, after the cut and with the deposit back, not
-- the sale price. _FULL counts the letters still in the mailbox; _LAST's %s is the joined line.
L["MAIL_VISIT_SOLD"] = "%s from %d sales"
L["MAIL_VISIT_SOLD_ONE"] = "%s from 1 sale"
L["MAIL_VISIT_BOUGHT"] = "%d bought"
L["MAIL_VISIT_BOUGHT_ONE"] = "1 bought"
L["MAIL_VISIT_RETURNED"] = "%d returned"
L["MAIL_VISIT_RETURNED_ONE"] = "1 returned"
L["MAIL_VISIT_FULL"] = "Bags full, %d letters left."
L["MAIL_VISIT_FULL_ONE"] = "Bags full, 1 letter left."
L["MAIL_VISIT_LAST"] = "Last visit: %s"
-- Who each kind of crafting material goes to. EVERY_KIND and SELLS_TOO are ticks for the character
-- picked next. PICK and TICKS follow "Your move:"; PICK names the To column (UI_COL_TO). GUIDED:
-- the player sends the mail on the Send tab of the game's own window. SENT follows "Done:".
L["MAIL_LOCAL_CHIP"] = "To send"
L["MAIL_LOCAL_HEADING"] = "Mail to send"
L["MAIL_LOCAL_AUCTION"] = "For auction"
-- A row of greens that another of the player's characters can disenchant.
L["MAIL_LOCAL_DISENCHANT"] = "To disenchant"
L["MAIL_LOCAL_CHOOSE"] = "Choose"
L["MAIL_LOCAL_SEVERAL"] = "Several"
-- A good another of the player's characters is short of, under To: "Averys needs 40". The first %s is
-- the character, the second how many.
L["MAIL_LOCAL_NEEDS"] = "%s needs %s"
-- The hover of a good with a number of stacks typed in: %s is how many of it are not sent.
L["MAIL_LOCAL_STAYS"] = "Stays in your bags: %s"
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
-- Follows "Not done:".
L["MAIL_LOCAL_NOT_ATTACHED"] = "the game would not attach %s."
-- Follows "Not done:" on the bar and on the row's hover, and the game's own sentence may follow it
-- ("Cannot find mail recipient."). %s is the character's name.
L["MAIL_LOCAL_REFUSED"] = "the mail to %s was not sent."
L["MAIL_HISTORY_ITEM_FALLBACK"] = "Item %d"
L["MAIL_HISTORY_ITEM_QTY"] = "%s ×%d"
L["MAIL_ITEM_VERSION"] = "%s (version %d)"
L["MAIL_HISTORY_ITEMS_ONE"] = "1 item"
L["MAIL_HISTORY_ITEMS"] = "%d items"
L["MAIL_HISTORY_ITEMS_MORE"] = "%s +%d"

-- ── The Dashboard ─────────────────────────────────────────────────────────────
--
-- Short words: most stand in a tile, a card title or a table head. UI_DASH_KPI_SINCE is a signed
-- percent and a date ("+8.0% since Sep 18"). CMD_DASHBOARD_RANGE_NET is a chat line: the range, the
-- gold change, the net, then the three sums behind the net.
L["UI_DASH_SCOPE_ALL"] = "All characters"
-- The Gold tile and chart include gold in the mail; the Characters table's Gold column does not.
L["UI_DASH_GOLD"] = "Gold"
-- How much that gold rose or fell over the range, signed.
L["UI_DASH_KPI_CHANGE"] = "Change"
-- That tile's hover on Retail and WoW Forever: where the gold came from and went, a signed amount beside each,
-- with UI_DASH_PART_AUCTIONS for the auction house. _QUESTS is quest rewards and looted coin, _MAIL gold in
-- letters and in trades with other players, _OTHER what none of them explains. _SINCE stands under them where
-- the chosen days began before these were recorded: %s a short date ("Dec 23").
L["UI_DASH_SOURCE_MERCHANTS"] = "Merchants"
L["UI_DASH_SOURCE_QUESTS"] = "Quests and loot"
L["UI_DASH_SOURCE_MAIL"] = "Mail and trade"
L["UI_DASH_SOURCE_OTHER"] = "Other"
L["UI_DASH_SOURCE_SINCE"] = "Recorded since %s"
-- Sales less purchases and fees, signed. Not a profit figure.
L["UI_DASH_KPI_PROFIT"] = "Net"
-- What the items in bags, bank, auctions and mail are worth.
L["UI_DASH_KPI_VALUE"] = "Item value"
-- The Dashboard's title row, at its right: gold and item value together, %s the sum in coins.
L["UI_DASH_GOLD_ITEMS"] = "Gold and items %s"
-- The Dashboard's gold goal (Retail and WoW Forever), set by a click on its Gold tile: the empty box's own word,
-- a whole number of gold; the last line of the tile's hover; then the tile's own third line, joined to
-- "39g to go · about 5 d": what is missing (%s an amount in words), how long that takes at the pace of the
-- chosen days (%s a time such as "5 d"), and what stands there once the gold is there.
L["UI_DASH_GOAL"] = "Gold goal"
L["UI_DASH_GOAL_HINT"] = "Click to set a gold goal."
L["UI_DASH_GOAL_LEFT"] = "%s to go"
L["UI_DASH_GOAL_ABOUT"] = "about %s"
L["UI_DASH_GOAL_REACHED"] = "Goal reached"
L["UI_DASH_KPI_CHARS_ONE"] = "%d character"
L["UI_DASH_KPI_CHARS_MANY"] = "%d characters"
-- How many characters the total counts, of how many there are.
L["UI_DASH_KPI_CHARS_OF"] = "%d of %d characters"
L["UI_DASH_KPI_SINCE"] = "%s since %s"
L["UI_DASH_KPI_SINCE_PLAIN"] = "since %s"
-- Used only where the client does not give its own decimal mark.
L["UI_DASH_DECIMAL_MARK"] = "."
L["UI_DASH_KPI_NO_HISTORY"] = "No history yet"
-- Every balance in the range is older than %d days, so there is no figure.
L["UI_DASH_KPI_PAST_HORIZON"] = "Balance over %d days old"
L["UI_DASH_KPI_TRADES"] = "%d sold · %d bought"
L["UI_DASH_KPI_UNPRICED"] = "%d without a price"
L["UI_DASH_KPI_MAIL"] = "incl. %s in mail"
L["UI_DASH_VALUE_OFF"] = "Prices are switched off in the addon"
-- The first where the desktop app delivers prices, the second where only the player's own scan
-- does.
L["UI_DASH_VALUE_CLOSED"] = "No prices right now: they arrive from the desktop app"
L["UI_DASH_VALUE_CLOSED_SCAN"] = "No prices right now: scan the auction house"
L["UI_DASH_VALUE_EMPTY"] = "Nothing counted yet"
L["UI_DASH_VALUE_TOP"] = "Largest holdings"
L["UI_DASH_ITEM_FALLBACK"] = "Item %d"
L["UI_DASH_PART_BAGS"] = "Bags"
L["UI_DASH_PART_BANK"] = "Bank"
L["UI_DASH_PART_AUCTIONS"] = "Auctions"
L["UI_DASH_PART_MAIL"] = "Mailbox"
-- In place of its worth on the item value's hover: a place (one of the four parts above) nobody has
-- opened yet for the addon to read, "Bank   Not read yet".
L["UI_DASH_PART_UNREAD"] = "Not read yet"
L["UI_DASH_GOLD_CARRY"] = "Each character's last known gold counts for up to %d days."
-- In place of the chart.
L["UI_DASH_GOLD_PAST_HORIZON"] = "The chart leaves out balances older than %d days."
L["UI_DASH_FLOW_TITLE"] = "Sales and purchases"
-- Three narrow columns. The fees may take a shorter word ("auction costs") if UI_LEDGER_SUM_FEES
-- uses the same one.
L["UI_DASH_SOLD"] = "Sales"
L["UI_DASH_SPENT"] = "Purchases"
L["UI_DASH_FEES"] = "Fees and deposits"
L["UI_DASH_SPENT_FEES"] = "Purchases and fees"
L["UI_DASH_TOP_TITLE"] = "Top items"
L["UI_DASH_TOP_NONE"] = "The items you sell and buy are ranked here."
-- A saved summary of another character was cut short. The totals still count those trades.
L["UI_DASH_TOP_PARTIAL"] = "Some of the oldest sales and purchases are not in this list."
L["UI_DASH_START_TITLE"] = "Start here"
-- _OPENS: the scan starts as the auction house opens. _PRESS: the player presses Scan now, named by
-- its caption (UI_DOCK_SCAN_NOW). A narrow column: four lines at most.
L["UI_DASH_START_SCAN_OPENS"] = "Visit an auctioneer: the house is scanned when it opens, and"
    .. " tooltips then show prices."
-- _OPENS on Retail and WoW Forever (FirstOpen.lua): the player waits there until the scan is
-- over (as LOGIN_NOTE_SCAN_WAIT says).
L["UI_DASH_START_SCAN_WAIT"] = "Visit an auctioneer and wait for the scan: tooltips then show prices."
L["UI_DASH_START_SCAN_PRESS"] = "Visit an auctioneer and press Scan now: tooltips then show prices."
-- Only on an install that the desktop app writes.
L["UI_DASH_START_HOVER"] = "Hover over any item: its tooltip shows the price the desktop app"
    .. " delivered."
-- Any price source may have brought the price, so name none.
L["UI_DASH_START_HOVER_PRICE"] = "Hover over any item to see its price."
L["UI_DASH_START_VISIT"] = "Visit an auctioneer to count the auctions you have listed."
L["UI_DASH_START_LISTS"] = "Make a shopping list of the items you want to buy."
L["UI_DASH_START_RULES"] = "Set warehouse rules for what stays in your bags and what goes to"
    .. " the bank."
-- Retail and WoW Forever show this in place of UI_DASH_START_RULES. Pricing works anywhere, posting
-- only at the auction house. Four lines at most.
L["UI_DASH_START_SELL"] = "Price your bag items anywhere, then post them at the auction house."
L["UI_DASH_OPEN_LEDGER"] = "Open ledger"
-- The Ledger holds only the character being played, so the press names them while the page shows
-- others. %s may be a first and last name. A button: keep it short.
L["UI_DASH_OPEN_LEDGER_OF"] = "Open %s's ledger"
L["UI_DASH_AUC_LISTED"] = "Listed"
L["UI_DASH_AUC_SOLD"] = "Sold in range"
L["UI_DASH_AUC_SHORT"] = "Ending soon"
L["UI_DASH_TODO_TITLE"] = "To do"
L["UI_DASH_STATUS_TITLE"] = "Prices and sync"
L["UI_DASH_STATUS_PRICES"] = "Price data"
-- Stands under "Price data", whose age is that of the prices, not of the player's scan.
L["UI_DASH_STATUS_SCAN"] = "Your own scan"
-- Also a press on an item's page in the Market, which shows the app's address: keep it short.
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
-- Switched off in this build of the addon: no setting turns it on.
L["CMD_DASHBOARD_ITEMS_OFF"] = "Items: prices are switched off in the addon."
L["CMD_DASHBOARD_ITEMS_CLOSED"] = "Items: no prices right now."
L["CMD_DASHBOARD_ITEMS_NONE"] = "Items: nothing counted yet."
L["CMD_DASHBOARD_TODO"] = "to do: %s"
L["CMD_DASHBOARD_TODO_NONE"] = "To do: nothing is waiting."
-- The desktop app has written this install; it may not be running now.
L["UI_DASH_STATUS_APP_ON"] = "Set up"
L["UI_DASH_STATUS_APP_VERSION"] = "v%s"
L["UI_DASH_AUC_READ"] = "read %s"
L["UI_DASH_TODO_MORE"] = "… and %d more"
-- _VALUE_OLDEST and _MIXED wrap a price's age ("updated 3h ago"). The UI_DASH_LEDGER_* lines say
-- why the net shows no figure.
L["UI_DASH_VALUE_NO_POOL"] = "No prices for this realm"
L["UI_DASH_VALUE_NOT_HERE"] = "Not priced at this auction house"
L["UI_DASH_VALUE_NOT_HERE_N_ONE"] = "%d character not priced here"
L["UI_DASH_VALUE_NOT_HERE_N_MANY"] = "%d characters not priced here"
L["UI_DASH_VALUE_OLDEST"] = "oldest price: %s"
L["UI_DASH_VALUE_MIXED"] = "mixed sources · oldest price: %s"
L["UI_DASH_BLOCK_UNREADABLE"] = "Could not be read"
L["UI_DASH_LEDGER_OFF"] = "Transaction recording is off"
L["UI_DASH_LEDGER_UNPLAYED"] = "Shown after you next play this character"
L["UI_DASH_AUC_PARTIAL"] = "part of the list"
L["CMD_DASHBOARD_PROFIT_UNPLAYED"] = "Profit: shown after you next play this character."
L["CMD_DASHBOARD_ITEMS_NO_POOL"] = "Items: there are no prices for this realm."
L["CMD_DASHBOARD_ITEMS_NOT_HERE"] = "Items: not priced at this auction house."
L["CMD_DASHBOARD_ITEMS_UNREADABLE"] = "Items: could not be read."
L["CMD_DASHBOARD_GOLD_UNREADABLE"] = "Gold: could not be read."

-- ── Without the desktop app: the Ledger ───────────────────────────────────────
--
-- An install with no desktop app keeps its ledger on this computer and uploads nothing. _RETAINED:
-- rows kept, the most kept, and the days a row is kept. _FULL: rows a full ledger could not record,
-- which the banner says too.
L["UI_LEDGER_FOOTER_LOCAL_RETAINED_ONE"] = "%d row of %d kept on this computer. Rows older than"
    .. " %d days are removed."
L["UI_LEDGER_FOOTER_LOCAL_RETAINED_MANY"] = "%d rows of %d kept on this computer. Rows older"
    .. " than %d days are removed."
L["UI_LEDGER_FOOTER_LOCAL_FULL_ONE"] = "The Ledger is full: %d entry was not recorded."
L["UI_LEDGER_FOOTER_LOCAL_FULL_MANY"] = "The Ledger is full: %d entries were not recorded."
L["UI_LEDGER_FOOTER_STANDALONE"] = "Running without the desktop app: nothing is shared."
L["UI_LEDGER_FOOTER_LOCAL_HISTORY_ONE"] = "%d row is from before the desktop app was connected."
L["UI_LEDGER_FOOTER_LOCAL_HISTORY_MANY"] = "%d rows are from before the desktop app was connected."
-- Rows from when the desktop app was connected. The %d stands at the end so that one sentence fits
-- every count.
L["UI_LEDGER_FOOTER_APP_HISTORY"] = "Rows recorded while the desktop app was connected also stay"
    .. " on this computer: %d."
-- Beside "Desktop app" on one line: about as short as "Not connected".
L["UI_DASH_STATUS_STANDALONE"] = "Not in use"
-- The Ledger's clear press, its second press (AGAIN) and why it is greyed. "All" is
-- UI_LEDGER_RANGE_ALL; "row" is the footer's word for one transaction.
L["UI_LEDGER_LOCAL_CLEAR_ALL_ONE"] = "Clear the 1 row"
L["UI_LEDGER_LOCAL_CLEAR_ALL"] = "Clear all %d rows"
L["UI_LEDGER_LOCAL_CLEAR_AGAIN_ONE"] = "Press again to clear 1 row"
L["UI_LEDGER_LOCAL_CLEAR_AGAIN_MANY"] = "Press again to clear %d rows"
-- The second press where only the rows from before a day go; %s is that day.
L["UI_LEDGER_LOCAL_CLEAR_AGAIN_BEFORE_ONE"] = "Press again to clear 1 row from before %s"
L["UI_LEDGER_LOCAL_CLEAR_AGAIN_BEFORE"] = "Press again to clear %d rows from before %s"
L["UI_LEDGER_LOCAL_CLEAR_NONE_OLDER"] = "No older rows"
L["UI_LEDGER_LOCAL_CLEAR_NONE_WHY"] = "Every row kept is inside this range. Choose a"
    .. " shorter range to clear the older ones."
L["UI_LEDGER_LOCAL_CLEAR_TIP"] = "Clears the rows older than the range chosen above and"
    .. " keeps the ones listed. With All chosen, it clears them all."
-- After "Show them" lists every row: the press beside it names a day and clears only the rows before it.
L["UI_LEDGER_LOCAL_CLEAR_TIP_DATED"] = "Keeps the rows from that day on."
-- %s is the range's first day ("Oct 2").
L["UI_LEDGER_LOCAL_CLEAR_BEFORE"] = "Clear %d rows from before %s"
L["UI_LEDGER_LOCAL_CLEAR_BEFORE_ONE"] = "Clear 1 row from before %s"
-- Lists the rows that the press beside it would clear. A short button.
L["UI_LEDGER_LOCAL_CLEAR_SHOW"] = "Show them"
-- Percent full, rows kept, the most kept, then the days a row is kept. "It" is the ledger.
L["UI_LEDGER_LOCAL_NEARLY_FULL"] = "The ledger on this computer is %d%% full (%d of %d rows). Once"
    .. " full, it records no new rows until you clear old ones or rows older than %d days are"
    .. " removed."
-- After "%d sold · %d bought", so lower case. The figure above leaves these trades out.
L["UI_DASH_LEDGER_FULL_ONE"] = "%d trade not recorded: the ledger is full"
L["UI_DASH_LEDGER_FULL_MANY"] = "%d trades not recorded: the ledger is full"
-- In the same place. "%d%%" is the number and the percent sign.
L["UI_DASH_LEDGER_NEARLY_FULL"] = "the ledger is %d%% full"
-- %s is a character whose balance the chart's newest point leaves out; _MANY adds how many more.
L["UI_DASH_GOLD_LEFT_OUT_ONE"] = "%s's gold is too old to count."
L["UI_DASH_GOLD_LEFT_OUT_MANY"] = "%s and %d more have gold too old to count."
-- The chart's hover where a character starts or stops being counted. No gold was earned or lost, so
-- never use a word for money arriving. No full stop, and no longer than the English. "Too old to
-- count" as in UI_DASH_GOLD_LEFT_OUT_*.
L["UI_DASH_GOLD_JOINS_ONE"] = "%s joined the total"
L["UI_DASH_GOLD_JOINS_MANY"] = "%s and %d more joined the total"
L["UI_DASH_GOLD_LEAVES_ONE"] = "%s's gold is too old to count"
L["UI_DASH_GOLD_LEAVES_MANY"] = "%s and %d more have gold too old to count"
-- Another character's row opens nothing: the Ledger shows only the character being played.
L["UI_DASH_RECENT_OTHER"] = "Shown in the Ledger when you play %s."
L["UI_DASH_VALUE_UNPRICED_HEAD"] = "Without a price"
L["UI_DASH_SCOPE_NOTE"] = "All characters on this game version."
L["UI_DASH_SCOPE_HINT"] = "Click to show only %s."
-- Forget leaves the character (a deleted one) out of every list and total; nothing changes in the
-- game.
L["UI_DASH_SCOPE_FORGET_HINT"] = "Click to show only %s, right-click to forget."
L["UI_DASH_FORGET"] = "Forget"
L["UI_DASH_FORGET_AGAIN"] = "Press again to forget"
-- WoW Forever: the realm type as players of this language shorten it, then the faction ("Bankalt ·
-- RP Alliance"). RP PvP is a type of its own.
L["OWN_SIDE_PVE"] = "PvE %s"
L["OWN_SIDE_PVP"] = "PvP %s"
L["OWN_SIDE_RP"] = "RP %s"
L["OWN_SIDE_RPPVP"] = "RP PvP %s"
-- Four lines at most.
L["UI_DASH_START_HOVER_LATER"] = "Once the desktop app delivers prices, hover over any item to"
    .. " see its price."
-- _OFF: prices are switched off in this build. _NO_POOL: the realm has none. Four lines at most.
L["UI_DASH_START_VISIT_OFF"] = "Visit an auctioneer to count your auctions. Prices are switched"
    .. " off in the addon."
L["UI_DASH_START_VISIT_NO_POOL"] = "Visit an auctioneer to count your auctions. This realm has no"
    .. " market prices."
-- Under the gold chart. No gold moved at such a line.
L["UI_DASH_GOLD_RULES"] = "A vertical line marks where a character joins or leaves the total."
-- ── Without the desktop app: scans and status ─────────────────────────────────
--
-- "Uploaded" is what the desktop app does with scans; scans shared with the guild travel in the
-- game. Retail has no guild sharing. _PACKAGED: BootyBayBroker Data also prices the realm.
L["STATUS_STANDALONE"] = "Running without the desktop app: prices come from your scans and your guild's, and nothing is uploaded"
L["STATUS_STANDALONE_PACKAGED"] = "Running without the desktop app: prices come from BootyBayBroker Data, your scans and your guild's, and nothing is uploaded"
L["STATUS_STANDALONE_RETAIL"] = "Running without the desktop app: prices come from your own scans, and nothing is shared"
L["STATUS_STANDALONE_NO_SCAN"] = "Running without the desktop app: nothing is shared"
L["CMD_CHAR_STANDALONE_GOLD"] = "This list keeps each character's gold on this computer;"
    .. " bags and auctions join it only while the desktop app is in use."
L["CMD_BMAH_STANDALONE"] = "Black Market data is recorded only when the desktop app is in use, and this install runs without it."
-- Lower case and no full stop, like CMD_TASKS_NONE_HERE; Shopping, Auctioning and Crafting are the
-- sidebar's words. Two lines at the smallest window: about as short as the English.
L["CMD_TASKS_NONE_STANDALONE_HERE"] = "No task list is on this computer. The desktop app"
    .. " delivers them; your own lists are in Shopping, Auctioning and Crafting."
L["UI_STATE_ERROR_NEXT_STANDALONE"] = "Reload to read it again."
-- "It" is what was just read. Nothing is uploaded here.
L["SCANMSG_SAVE_HINT_STANDALONE"] = "/reload or log out to keep it."
-- The readings that the command just took are saved then. Never say that anything is lost or sent.
L["SCANMSG_SAVE_HINT_JUST_READ"] = "/reload or log out to save."

-- ── Scans shared with guild and group ─────────────────────────────────────────
--
-- %s is the other player's name, except in PEER_ASK_WAIT (a wait) and PEER_STATUS_HOLDING
-- (TOOLTIP_PEER_AGED's line). _ASK_HELD: the game takes no addon messages for a while. _TIMED_OUT:
-- nothing new arrived for a while. _TOO_SLOW: past its time limit. Do not name the website: sharing
-- goes from player to player in the game, and a scan received this way is never uploaded.
L["PEER_STATUS"] = "Sharing auction scans with your guild and group is on."
L["PEER_STATUS_OFF"] = "Sharing auction scans with your guild and group is off."
L["PEER_STATUS_HOLDING"] = "In use here: %s"
L["PEER_ASKED"] = "Asked your guild and group for a newer scan of this auction house."
L["PEER_ASK_WAIT"] = "You asked a moment ago; ask again in %s."
L["PEER_ASK_NOBODY"] = "Join a guild or a group to ask for a scan."
L["PEER_ASK_HELD"] = "The game does not let the addon ask right now; try again later."
L["PEER_NO_OFFERS"] = "No newer scan in your guild or group."
L["PEER_RECEIVED"] = "Got %s's scan: %s items."
L["PEER_RECEIVED_ONE"] = "Got %s's scan: 1 item."
L["PEER_REFUSED"] = "%s's scan was not used: it did not check out."
L["PEER_TIMED_OUT"] = "%s's scan stopped arriving."
L["PEER_TOO_SLOW"] = "%s's scan took too long."
L["PEER_UNAVAILABLE_HERE"] = "Sharing auction scans is not available in this version of WoW."
-- No setting turns prices on in such a release.
L["PEER_UNAVAILABLE_OFF"] = "This addon version shows no prices, so auction scans are not shared."
L["PEER_UNAVAILABLE_NO_POOL"] = "Sharing auction scans is not available for this game version or region."
L["TOOLTIP_PEER_AGED"] = "%s's scan · updated %s"
L["CMD_HELP_MEANING_PEERS"] = "share auction scans with your guild and group; /bbb peers on, off or ask"
-- Said once a session, to whom a scan first goes. Keep "/bbb peers off" exactly as typed.
L["PEER_SENDING"] = "Sharing your scan with %s. /bbb peers off stops it."
-- A player's name, then a time ("40 s" or "3 m").
L["PEER_GETTING"] = "Getting %s's scan, which takes about %s."
-- WoW Forever: the game does not let trial and Veteran accounts send addon messages.
L["PEER_TRIAL_ACCOUNT"] =
    "The game does not let this account send addon messages, so it cannot share or receive scans."
-- ── Live updates and paste ────────────────────────────────────────────────────
--
-- The desktop app's updates load without a /reload, through a fixed number of slots that each load
-- once in a session. _RELOAD_NEEDED: the app made the slots after this session began, so the game
-- sees them only after a /reload. _EXHAUSTED: every slot is used.
L["LIVE_RELOAD_NEEDED"] = "Live updates from the desktop app begin after your next /reload."
L["LIVE_SLOTS_EXHAUSTED"] = "Live updates are used up for this session; /reload resets them."
-- A fragment of a /bbb status line: when the newest update loaded ("12 m ago"), how many are left,
-- how long until the next ("3 m").
L["LIVE_STATUS"] = "live updates: last loaded %s, %d left this session; the next in %s"
L["LIVE_STATUS_WAITING"] = "live updates: none loaded yet, %d left this session; the first in %s"
L["LIVE_SYNC_LOADED"] = "Loaded the desktop app's newest data."
-- The same where the client runs no timer. Keep "/bbb" and the window's name as written.
L["LIVE_STATUS_DUE"] = "live updates: last loaded %s, %d left this session; the next loads when you open the auction house or the BootyBayBroker window (/bbb)"
L["LIVE_STATUS_WAITING_DUE"] = "live updates: none loaded yet, %d left this session; the first loads when you open the auction house or the BootyBayBroker window (/bbb)"
-- The desktop app's button is named in English and in quotes, as the app shows it. "Import" is
-- PASTE_IMPORT.
L["PASTE_TITLE"] = "Paste prices"
L["PASTE_HELP"] = "In the desktop app, press \"Copy prices for /bbb paste\". Paste here, then press Import."
L["PASTE_IMPORT"] = "Import"
-- _WRONG_INSTALL: copied for another install, or no desktop app writes this one. _IMPORTED_ONE's %s
-- is the prices' age.
L["PASTE_REFUSED"] = "Those prices could not be imported; copy them again from the desktop app."
L["PASTE_WRONG_KIND"] = "That text carries a scan rather than the desktop app's prices, so nothing was imported."
L["PASTE_WRONG_INSTALL"] = "That text was copied for another install of the desktop app, so nothing was imported."
L["PASTE_IMPORTED_NONE_HERE"] = "Those prices are for other realms; nothing changed for this one."
L["PASTE_OLDER"] = "Those prices are older than the ones this realm already has; nothing changed."
L["PASTE_IMPORTED_ONE"] = "Prices imported for 1 realm, updated %s."
-- _SYNC_LIVE replaces CMD_HELP_MEANING_SYNC where live updates are in use.
L["CMD_HELP_MEANING_SYNC_LIVE"] = "load the desktop app's newest data if a live update is due, then write"
    .. " your collected data to disk; the UI reloads"
L["CMD_HELP_MEANING_PASTE"] = "paste the prices the desktop app copied for this game, without a reload"
L["CMD_CLOSED_PASTE_OFF"] = "Prices are switched off in the addon, so there is nothing to paste."
L["CMD_CLOSED_PASTE_STANDALONE"] = "Paste needs prices copied from the desktop app, which this install does not use."


-- ── The Market ────────────────────────────────────────────────────────────────
--
-- Column heads: keep them short.
L["MARKET_COL_BUYOUT"] = "Min buyout"
L["MARKET_COL_MARKET"] = "Market value"
L["MARKET_COL_AUCTIONS"] = "Auctions"
L["MARKET_COL_UPDATED"] = "Updated"
L["MARKET_COL_PRICE"] = "Price"
-- %s is a grouped number. _FILTERED: shown of all ("312 of 4,179"). _NAMES: item names the game has
-- still to send.
L["MARKET_META_COUNT"] = "%s items"
L["MARKET_META_COUNT_ONE"] = "%s item"
L["MARKET_META_FILTERED"] = "%s of %s items"
L["MARKET_META_FILTERED_ONE"] = "%s of %s item"
L["MARKET_META_NAMES"] = "%s names loading"
L["MARKET_META_NAMES_ONE"] = "%s name loading"
L["MARKET_TOKEN_NAME"] = "WoW Token"
L["MARKET_TOKEN_SOURCE"] = "In game (region)"
-- Heads the hover that lists each source with its count and age.
L["MARKET_STAMP_HEAD"] = "Where these prices come from"
-- Labels, so each opens with a capital. "BootyBayBroker Data" is an addon's name: never translate
-- it. _PEER's %s is a guildmate's name.
L["MARKET_SOURCE_DELIVERED"] = "Delivered"
L["MARKET_SOURCE_PACKAGED"] = "BootyBayBroker Data"
L["MARKET_SOURCE_SCAN"] = "Your scan"
L["MARKET_SOURCE_PEER"] = "%s's scan"
-- Two ages with no verb ("2 m ago"). Lower case.
L["MARKET_STAMP_SPAN"] = "newest %s, oldest %s"
L["MARKET_UNPRICED"] = "%s items have no price to show."
L["MARKET_UNPRICED_ONE"] = "%s item has no price to show."
-- A class and its subclass in the game's words ("Trade Goods: Cloth"); also a section of the game's
-- key bindings and a row in it.
L["MARKET_CATEGORY_ALL"] = "All categories"
L["MARKET_CATEGORY_SUB"] = "%s: %s"
-- _COUNT: items read of all, as UI_DOCK_SCAN_READING says it.
L["MARKET_READING_TITLE"] = "Reading prices"
L["MARKET_READING_COUNT"] = "Read %s of %s."
L["MARKET_STATE_OFF_TITLE"] = "No prices to show"
L["MARKET_STATE_OFF"] = "Prices are switched off in the addon."
L["MARKET_STATE_NO_POOL_TITLE"] = "No prices for this realm"
L["MARKET_STATE_NO_POOL"] = "No price source covers this realm, so there is nothing to browse."
-- No price is held right now. _APP: the desktop app delivers them. _NEXT_LIVE: they load without a
-- step of the player's. _NEXT_RELOAD: the player must type /reload.
L["MARKET_STATE_CLOSED_TITLE"] = "No prices right now"
L["MARKET_STATE_CLOSED_APP"] = "Prices arrive from the desktop app."
L["MARKET_STATE_CLOSED_APP_SCAN_NEXT"] = "They show here as they arrive, or after your next scan."
-- A realm the desktop app has only just learned of. No time is promised.
L["MARKET_STATE_CLOSED_APP_SCAN_FLUSH"] = "They arrive after a /reload or logout, or with your next scan."
L["MARKET_STATE_CLOSED_APP_NEXT_LIVE"] = "They show here within minutes while it is running."
L["MARKET_STATE_CLOSED_APP_NEXT_RELOAD"] = "Type /reload once it has written them."
L["MARKET_STATE_CLOSED_SCAN"] = "Prices here come from your own scan of the auction house."
L["MARKET_STATE_CLOSED_SCAN_NEXT"] = "Scan it at an auctioneer."
-- A search or a category that leaves no row, said by what emptied it: a search nothing
-- matches, anywhere or in one category. Each %s in an `_IN` key is a category in the game's
-- words. While item names are still arriving, how many (a grouped count) and when to look
-- again; the first of the two also in the Ledger's Holdings and in chat, after /bbb find. The
-- press: Show all clears every filter.
L["MARKET_NO_MATCH"] = "No item with a price matches your search."
L["MARKET_NO_MATCH_IN"] = "No item in %s matches your search."
-- A category with no search typed. %s is the category in the game's words.
L["MARKET_NO_MATCH_CATEGORY_EMPTY"] = "No item in %s has a price at this auction house."
L["MARKET_NO_MATCH_LOADING"] = "No item name matches yet: %s names are still loading."
L["MARKET_NO_MATCH_LOADING_ONE"] = "No item name matches yet: %s name is still loading."
L["MARKET_NO_MATCH_LOADING_NEXT"] = "Matches appear here as the names arrive."
L["MARKET_SHOW_ALL"] = "Show all"
-- Under the table with nothing selected, and for an item that no longer has a price.
L["MARKET_PICK"] = "Select an item to see its prices and how many you have, or add it to a shopping list."
-- The same where the realm's prices carry each item's market value of the last two weeks, which the
-- band draws as a line.
L["MARKET_PICK_HISTORY"] = "Select an item to see its price history."
L["MARKET_GONE"] = "No price for this item right now."
-- Beside the name of gear that comes in variants ("of the Bear"), in the Market's panel and on the item's page:
-- its figures are the cheapest variant's. The words TOOLTIP_ANY_VARIANT_MIN_BUYOUT ends on.
L["MARKET_ANY_VARIANT"] = "any variant"
-- In MARKET_ANY_VARIANT's place, or before it, where the variant the player asked for has no price:
-- "of the Bear: no price".
L["MARKET_VARIANT_NO_PRICE"] = "%s: no price"
-- The last line of such gear's hover in the Market's list, under the prices the tooltip shows: the
-- variant the player has in mind may cost more. Never that they hold for every variant.
L["MARKET_HOVER_ANY_VARIANT"] = "These are the cheapest variant's prices."
-- Labels: the buyout last seen where the newest scan did not list the item, how many the player
-- holds, and the min buyout as a share of market value ("%%" is one percent sign).
L["MARKET_LABEL_LAST_SEEN"] = "Last seen"
L["MARKET_LABEL_HAVE"] = "You have"
L["MARKET_LABEL_PERCENT"] = "%% of market value"
L["MARKET_PERCENT"] = "%d%%"
L["MARKET_HAVE_BOTH"] = "%d in bags, %d in the bank"
-- %s is a shopping list's name, as the player typed it.
L["MARKET_ON_LIST"] = "On your list: %s"
L["MARKET_ON_LISTS"] = "On %d of your lists"
L["MARKET_ADDS_TO"] = "Adds to '%s'"
-- The band's presses: put the item on the player's shopping list (the Market stays open),
-- then, once it is on one, go to it; and go to Auctioning while the player carries some.
-- Shopping and Auctioning are the sidebar rows' own names. "Show in Shopping" is also the press
-- under a price alert whose max price the player typed on a shopping list.
L["MARKET_ADD"] = "Add to shopping list"
L["MARKET_SHOW_SHOPPING"] = "Show in Shopping"
L["MARKET_SHOW_AUCTIONING"] = "Show in Auctioning"
-- The right-click menu's entry on an item some farm gives: the Farm routes page (UI_NAV_FARM_ROUTES,
-- the sidebar row's own name) holding only the farms that give it.
L["MARKET_SHOW_FARMS"] = "Show in Farm routes"
-- %s is the list's name.
L["MARKET_MENU_ADD_TO"] = "Add to '%s'"
-- /bbb market categories: whether the Market's categories equal the auction house's own. _MATCH's
-- %s is how many were compared.
L["MARKET_CATEGORIES_MATCH"] = "The Market's %s categories match the auction house's."
L["MARKET_CATEGORIES_UNREAD"] = "Open the auction house first: its categories are read there."
L["MARKET_CATEGORIES_UNCOMPARED"] = "The Market's categories could not be compared with the auction house's here."
-- Used only where the client has no words of its own. "Filter" is the new auction house's press and
-- "Filters" the old one's.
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
-- %s is a category or a filter in the game's words, and in the last four a count of items whose
-- tooltips are still being read.
L["MARKET_NO_MATCH_FILTERS"] = "No item matches these filters."
L["MARKET_NO_MATCH_FILTERS_IN"] = "No item in %s matches these filters."
L["MARKET_NO_MATCH_FILTER"] = "No item matches the filter %s."
L["MARKET_NO_MATCH_FILTER_IN"] = "No item in %s matches the filter %s."
L["MARKET_FILTER_READING"] = "Checking %s items for you…"
L["MARKET_FILTER_READING_ONE"] = "Checking %s item for you…"
L["MARKET_FILTER_PENDING"] = "%s items still being checked"
L["MARKET_FILTER_PENDING_ONE"] = "%s item still being checked"

-- ── Retail and WoW Forever: words read in place of a shared key ───────────────
--
-- Replaces UI_SETTINGS_VENDOR_NOTE. "This much" is the amount in the box, "the cut" the auction
-- house's share.
L["UI_SETTINGS_VENDOR_NOTE_WORTH_MORE"] = "An item is worth more at auction if it sells for at least this much above the vendor price, after the cut."
-- The section that finds the player's undercut auctions: replaces the words for Cancel scan, which
-- read as "stop the scan". A tab and a sidebar row: short.
L["UI_NAV_UNDERCUTS"] = "Undercuts"
L["UI_DOCK_TAB_UNDERCUTS"] = "Undercuts"
-- How many of the player's auctions are undercut.
L["UI_DOCK_TAB_UNDERCUTS_COUNT"] = "Undercuts (%d)"
L["AUC_UNDERCUTS_TITLE"] = "Undercuts"
L["AUC_BUDGET_TIP_UNDERCUTS"] = "How many more items the addon may look up on this visit to"
    .. " the auction house, counted across Shopping, Auctioning and Undercuts. Reopening the"
    .. " auction house starts a new count."
-- Name the check as UI_DOCK_TAB_UNDERCUTS does. The first is a clause after a press's name, so
-- lower case.
L["AHCANCEL_DISABLED_UNDERCUTS"] = "the Undercuts check is switched off"
L["CMD_CANCELSCAN_CLOSED_UNDERCUTS"] = "Open the auction house first. Undercuts checks the"
    .. " listings in front of you."
L["CMD_CANCELSCAN_UNAVAILABLE_UNDERCUTS"] = "The Undercuts check did not start, and the reason"
    .. " could not be read."
-- The desktop app has written this install. A state, never an instruction.
L["UI_DASH_STATUS_APP_CONNECTED"] = "Connected"
-- The chat line at an account's first login: 100 characters at most.
L["LOGIN_NOTE_PRICED"] = "Hover over any item to see its price. /bbb opens the window."
-- The same line before any price has arrived. _LIVE: prices load without a step of the player's.
L["LOGIN_NOTE_APP_LIVE"] = "Prices load within minutes while the desktop app runs. /bbb opens the window."
L["LOGIN_NOTE_APP_RELOAD"] = "Prices load at your next /reload. /bbb opens the window."
-- /bbb status's first line: the realm, then the age of its newest price ("3 m ago") or
-- TOOLTIP_DELIVERY_FETCHED_AGED's words.
L["CMD_STATUS_VERDICT_PRICED"] = "Prices for %s are loaded, newest %s."
L["CMD_STATUS_VERDICT_PRICED_NO_AGE"] = "Prices for %s are loaded."
L["CMD_STATUS_VERDICT_PRICED_DELIVERED"] = "Prices for %s are loaded, %s."
-- The same line where no price shows; %s is the realm. _SCAN_PRESS quotes UI_DOCK_SCAN_NOW's
-- caption in this language's quote marks. _LIVE: the update loads without a step of the player's.
-- _NO_LANE: prices are never delivered to that realm.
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
L["CMD_STATUS_VERDICT_FOREVER_REGION"] = "No prices for %s yet. None are delivered in this"
    .. " region, so they come only from your own scans."
L["CMD_STATUS_VERDICT_FOREVER_HARDCORE"] = "WoW Forever hardcore realms have no prices yet."
L["CMD_STATUS_VERDICT_NO_LANE"] = "Prices are not delivered to %s. They reach supported Retail,"
    .. " TBC, MoP Classic, Season of Discovery and WoW Forever realms."
-- "/bbb help all" is typed as written.
L["CMD_HELP_MEANING_HELP_SHORT"] = "these commands; /bbb help all lists every one"
-- Reload is UI_STATE_RELOAD's caption. The second is for a realm that a scan can price too.
L["MARKET_STATE_CLOSED_APP_NEXT_PRESS"] = "Press Reload once it has written them."
L["MARKET_STATE_CLOSED_APP_SCAN_PRESS"] = "Reload once it has written them, or scan the auction house."
L["MARKET_COL_BUYOUT_HINT"] = "The cheapest buyout listed for one, when the auction house was"
    .. " last read."
L["MARKET_COL_MARKET_HINT"] = "A typical price for one, steadier than any single listing."
L["MARKET_COL_PRICE_HINT"] = "The min buyout for one, or the market value where none is"
    .. " listed."

-- ── Watch (WoW Forever) ───────────────────────────────────────────────────────
--
-- Watch searches the player's Watch list and opens a listing at or under the max price. It never
-- buys: each purchase is the player's own press on Buy next, and no sentence may suggest otherwise.
-- "Watch" is the mode's name: one word everywhere, with its verb where English has a verb. An entry
-- is an "item", never a "line". Name presses by their captions.
L["SHOP_WATCH_LIST_NAME"] = "Watch"
-- The box that finds an item to add. Write "of the Bear" as your client names that suffix, in your
-- quote marks. _ADD, _LISTED, _FULL and _VARIANTS stand at the right of a row: one or two short
-- words. "Variant" is the word of the tooltip's "any variant" rows. _NONE stands alone, or over the
-- row that offers to watch for the words typed. Keep all of these as short as the English.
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
-- A phrase to watch, such as "of the Bear": the last row under the finder's matches, "watch" as the
-- verb and %s the words typed, in your language's quotation marks. It goes on the list as one entry
-- that finds any item whose name holds the words, gear or not, but for goods that stack. _NEEDS_CAP: it
-- has no max price yet, which it needs. _PANE: the addon stands in a window of its own, where it cannot
-- look. _SEARCH: the greyed search press, since only Watch looks for it. _FOUND stands over a listing
-- found for it.
L["SHOP_WATCH_PHRASE"] = "Watch \"%s\""
L["SHOP_WATCH_PHRASE_NEEDS_CAP"] = "Type a max price to watch it."
L["SHOP_WATCH_PHRASE_PANE"] = "Watch looks for it only inside the auction house's own window."
L["SHOP_WATCH_PHRASE_SEARCH"] = "Start watching and Watch looks for items with these words."
L["SHOP_WATCH_PHRASE_FOUND"] = "Found for \"%s\"."
L["SHOP_WATCH_EMPTY"] = "Add an item with the box above."
-- The hint line under an item's max price, and why Watch refuses something: one short clause each.
-- SHOP_WATCH_ANY_PRICE stands in the empty price box: an item with no max price is watched at any
-- price. _NEEDS_VARIANT: "it" is gear that was added without its variant ("of the Bear").
L["SHOP_WATCH_ANY_PRICE"] = "Any price"
-- The same place on a line the leveling route's Shop missing wrote, under the empty max price box: what one
-- unit costs in that route's own reckoning (%s an amount in coins), a figure to compare the listings with and
-- no limit. The age of that price may follow after " · ".
L["SHOP_ROUTE_EXPECTS"] = "Your route expects %s"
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
-- SHOP_BUY_LINE_CHANGED, SHOP_LINE_HELD and SHOP_LINE_WAITING, said of an item.
L["SHOP_WATCH_ITEM_CHANGED"] = "you changed this item; check the new numbers, then press again"
L["SHOP_WATCH_ITEM_HELD"] = "A purchase of this item is not confirmed yet; check your bags and mail first."
L["SHOP_WATCH_ITEM_WAITING"] = "not while this item's purchase waits for the game."
-- A narrow status column: one or two short words each. _READY: watched from the next Start. _FOUND:
-- Watch opened a listing of it. _OUT: Watch stopped watching it since Start.
L["SHOP_STATUS_WATCH_READY"] = "Ready"
L["SHOP_STATUS_WATCHING"] = "Watching"
L["SHOP_STATUS_WATCH_FOUND"] = "Found"
L["SHOP_STATUS_WATCH_CANNOT"] = "Can't watch"
L["SHOP_STATUS_WATCH_OUT"] = "Not watched"
-- No listing at any price.
L["SHOP_STATUS_NONE_LISTED"] = "Nothing listed"
-- Max spend is the most the items could cost at the player's own max prices, not a price that was
-- found.
L["SHOP_WATCH_READY_TITLE"] = "Watch %d items"
L["SHOP_WATCH_READY_TITLE_ONE"] = "Watch 1 item"
L["SHOP_WATCH_SPEND"] = "Max spend: %s"
L["SHOP_WATCH_SPEND_HINT"] = "What it costs to buy everything still on this list at its max price."
L["SHOP_WATCH_START"] = "Start watching"
L["SHOP_WATCH_STOP"] = "Stop watching"
-- Why Start watching is greyed. Run the list is SHOP_RUN_START's caption.
L["SHOP_WATCH_NEEDS_HOUSE"] = "Open the auction house to start Watch."
L["SHOP_WATCH_NONE_MARKED"] = "Add an item above to start Watch."
L["SHOP_WATCH_AFTER_RUN"] = "Watch can start once Run the list on the Shopping tab ends."
-- _BARRED holds until a /reload or the next login.
L["SHOP_WATCH_NONE_WATCHABLE"] = "No item can be watched yet: select one to see why."
L["SHOP_WATCH_BARRED"] = "Watch stays off until you type /reload or log in again."
L["SHOP_WATCH_RUNNING_TITLE"] = "Watching %d items"
L["SHOP_WATCH_RUNNING_TITLE_ONE"] = "Watching 1 item"
L["SHOP_WATCH_GATE"] = "Waiting for the auction house."
-- Watch pauses and goes on by itself. One short clause each, also after "Waiting:" in /bbb watch.
-- "Settled": the game said whether the purchase went through. _PAGE: the auction house's own Browse
-- or Buy page.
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
-- The listing that Watch opened. _FAR_BELOW asks the player to look before pressing; it is no
-- verdict. _DISMISS passes over this listing. _CHAT_HIT's %s is the item's link.
L["SHOP_WATCH_FAR_BELOW"] = "Far below the market price the addon holds for this item. Check the"
    .. " listing before you buy."
L["SHOP_WATCH_HIT_NO_MARKET"] = "No market value held to compare."
L["SHOP_WATCH_DISMISS"] = "Not this one"
L["SHOP_WATCH_CHAT_HIT"] = "Watch found %s."
-- A key bound to the auction bar's press (BINDING_NAME_BBB_PRESS_AUCTION_BAR) does not buy while
-- the mouse wheel is bound to it too. Buy next is the press's caption.
L["SHOP_WATCH_WHEEL_KEY"] = "Keys bound with the mouse wheel won't buy, so a scroll can't. Click"
    .. " Buy next."
-- Stands under the title "Watch stopped", so give the reason alone; "it" is Watch, except in _GATE
-- ("reopen it": the auction house). Keep the numbers. _KILL: the addon's own switch. _SLOW: the
-- auction house kept asking for fewer searches. _NOT_SENT: the game held the searches back.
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
-- The in-game Settings page: Watch's tick under Sound and its row under Chat. Each _LABEL is the
-- mode's name alone. Under Sound that name is the tick's own word, on the line "Alerts"
-- (PREF_GROUP_ALERTS) with "Price alerts" and "Sales" after it, and the sentence below it is the
-- tick's hover; under Chat the sentence beside the name is the switch.
L["PREF_WATCH_SOUND_LABEL"] = "Watch"
L["PREF_WATCH_SOUND"] = "Play a sound when Watch finds a listing"
L["PREF_WATCH_SOUND_HINT"] = "Watch also flashes the game's icon when it finds a listing."
L["PREF_CHAT_WATCH_LABEL"] = "Watch"
L["PREF_CHAT_WATCH"] = "Say in chat when Watch finds a listing"
-- The line NOTICE_UPDATED says in chat. Two or three short words.
L["PREF_CHAT_NEWS_LABEL"] = "Updates"
L["PREF_CHAT_NEWS"] = "Addon updates"
L["PREF_CHAT_NEWS_HINT"] = "One line in chat after an update."
-- One or two words each. Name the Sounds switch and the page as PREF_SOUND_LABEL and
-- UI_NAV_SETTINGS do.
L["SHOP_WATCH_SWITCH_SOUND"] = "Sound"
L["SHOP_WATCH_SWITCH_CHAT"] = "Chat line"
L["SHOP_WATCH_SOUND_NEEDS"] = "Turn on Sounds on the Settings page first."
-- Lower case; "/bbb watch stop" is typed as written.
L["CMD_HELP_MEANING_WATCH"] = "what Watch is doing and how fast the auction house answers it;"
    .. " /bbb watch stop ends it"
-- Counts since Start, except _TRAFFIC's first figure (the last minute). _COUNTS: "given up" had no
-- results within 3 seconds; the bracket counts those that the auction house had confirmed.
-- _MEMORY_HITS: results the game already held. _OUT_*'s %s is an item, _LAST_STOP's and _HELD's a
-- sentence from above. _DATA_BUILD: the build the gear data was made from, then this game's.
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
-- ── Leveling (WoW Forever) ────────────────────────────────────────────────────

-- The route raises a profession's skill, not the character's level. "Route" is the one word for it.
L["UI_NAV_LEVELING"] = "Leveling"
L["UI_NAV_HINT_LEVELING"] = "The cheapest route to the skill you choose, counting your crafting time, at your prices."

-- Fragments of one line ("9 steps · about 214 crafts · 11 m crafting"). The crafts are an expected
-- count, so "about". _CASTING's %s is a time.
L["CRAFT_LEVEL_STEPS"] = "%s steps"
L["CRAFT_LEVEL_STEPS_ONE"] = "1 step"
L["CRAFT_LEVEL_CRAFTS"] = "about %s crafts"
L["CRAFT_LEVEL_CRAFTS_ONE"] = "about 1 craft"
L["CRAFT_LEVEL_CASTING"] = "%s crafting"

-- _SKILL: the skill and the cap ("147 / 300"). _TRAINED_TO, a fragment: the rank trained. _TO_RANK
-- is a small press ("to 150"). _TO_BUY: the gold to bring. _EXPECTED: after selling what is made to
-- a vendor. _NINETY: the cost stays under this nine times out of ten. _FROM_BAGS: what materials
-- already carried are worth.
L["CRAFT_LEVEL_SKILL"] = "%s / %s"
L["CRAFT_LEVEL_SKILL_TO"] = "%s /"
L["CRAFT_LEVEL_TARGET_HINT"] = "The skill the route ends at."
L["CRAFT_LEVEL_TRAINED_TO"] = "trained to %d"
L["CRAFT_LEVEL_TO_RANK"] = "to %d"
L["CRAFT_LEVEL_TO_RANK_HINT"] = "Extends the route to the end of the next rank."
L["CRAFT_LEVEL_EXPECTED"] = "Expected cost after vendoring"
-- The same figure for a character who disenchants some of what the route makes: net of both, what a vendor
-- pays and what the dust brings.
L["CRAFT_LEVEL_EXPECTED_DUST"] = "Expected cost after resale"
L["CRAFT_LEVEL_NINETY"] = "Cost if unlucky"
L["CRAFT_LEVEL_TO_BUY"] = "To buy"
L["CRAFT_LEVEL_FROM_AUCTION"] = "From the auction house"
L["CRAFT_LEVEL_FROM_MERCHANTS"] = "From merchants"
L["CRAFT_LEVEL_FROM_TRAINERS"] = "Trainer fees"
L["CRAFT_LEVEL_SPARES"] = "Spares for bad luck"
L["CRAFT_LEVEL_FROM_BAGS"] = "From your bags"
L["CRAFT_LEVEL_ONE_OFF_UNSEEN"] = "plus %d trainer fees not known yet"
L["CRAFT_LEVEL_ONE_OFF_UNSEEN_ONE"] = "plus 1 trainer fee not known yet"
-- The same where a book with no known price is among them.
L["CRAFT_LEVEL_ONE_OFF_UNSEEN_BOOK"] = "plus %d costs not known yet"
L["CRAFT_LEVEL_ONE_OFF_UNSEEN_BOOK_ONE"] = "plus 1 cost not known yet"
L["CRAFT_LEVEL_BACK"] = "What a vendor pays for what you make"
-- The next line of the same hover, for a character who knows Disenchant: what the materials of the
-- products worth more disenchanted than a vendor pays bring at auction.
L["CRAFT_LEVEL_BACK_DUST"] = "What disenchanting brings"
L["CRAFT_LEVEL_YOU_CARRY"] = "You carry"
L["CRAFT_LEVEL_TOTALS_HOVER"] = "Where the cost goes"
L["CRAFT_LEVEL_CHOOSER_HINT"] = "Choose which profession's route to show."
-- A heading over the professions not learned, a column head, and a clause on a preview of one of
-- them.
L["CRAFT_LEVEL_NOT_LEARNED"] = "Not learned"
L["CRAFT_LEVEL_COL_ENDS"] = "Ends at"
L["CRAFT_LEVEL_PREVIEW"] = "A preview: you have not learned this profession."

-- The crafts made so far against the points the odds promised. The counts are the fragments below.
L["CRAFT_LEVEL_TALLY"] = "So far: %s gave %s (%s expected)."
L["CRAFT_LEVEL_TALLY_SLOW"] = "Points are coming slower than expected: %s gave %s, not %s."
L["CRAFT_LEVEL_N_CRAFTS"] = "%s crafts"
L["CRAFT_LEVEL_N_CRAFTS_ONE"] = "1 craft"
L["CRAFT_LEVEL_N_POINTS"] = "%s points"
L["CRAFT_LEVEL_N_POINTS_ONE"] = "1 point"

-- One warning line, at most two clauses. _BANNER_NO_FIGURES is joined by a no-prices clause below.
L["CRAFT_LEVEL_BANNER_NO_FIGURES"] = "Route kept from your last prices."
L["CRAFT_LEVEL_RANK_CEILING"] = "Train the next rank to pass %d."
-- No trainer teaches the next rank (First Aid, Cooking and Fishing past 150). %s is the book, in
-- this language's quotes, and %d the skill where the present rank stops. Lower case: the addon sets
-- the capital where they stand alone.
L["CRAFT_LEVEL_RANK_BOOK"] = "read \"%s\" to pass %d."
L["CRAFT_LEVEL_RANK_BOOK_UNNAMED"] = "a book gives the next rank."
L["CRAFT_LEVEL_RANK_QUEST"] = "a quest gives the next rank."
L["CRAFT_LEVEL_GAP_VEINS"] = "Points %d to %d come from mining veins."
L["CRAFT_LEVEL_GAP_NONE"] = "No recipe gives points %d to %d."
L["CRAFT_LEVEL_GAP_UNPRICED"] = "No recipe with a price gives points %d to %d."
L["CRAFT_LEVEL_LEFT_OUT"] = "%s recipes left out: no price for %s."
L["CRAFT_LEVEL_LEFT_OUT_ONE"] = "1 recipe left out: no price for %s."
-- These join the route once the player opens a trainer's window that lists them.
L["CRAFT_LEVEL_LEFT_OUT_TRAINER"] = "%s recipes are left out until you see them at a trainer."
L["CRAFT_LEVEL_LEFT_OUT_TRAINER_ONE"] = "1 recipe is left out until you see it at a trainer."
L["CRAFT_LEVEL_NAMES_TWO"] = "%s and %s"
L["CRAFT_LEVEL_NAMES_THREE"] = "%s, %s and %s"

-- Titles where there is no route to show. "Open %s once" names the profession.
L["CRAFT_LEVEL_NONE_TITLE"] = "Nothing to level by crafting"
L["CRAFT_LEVEL_UNREAD_TITLE"] = "Open %s once"
-- Where the press that opens that window opened none; %s is the profession.
L["CRAFT_LEVEL_UNREAD_BY_HAND"] = "In the Professions window, click %s."
L["CRAFT_LEVEL_NO_PRICES_TITLE"] = "No prices for a route yet"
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

-- The route's list: heads, spans and Status words, all in narrow columns. _CHANCE: the chance of a
-- skill point.
L["CRAFT_LEVEL_COL_SKILL"] = "Skill"
L["CRAFT_LEVEL_COL_CRAFTS"] = "Crafts"
L["CRAFT_LEVEL_COL_CHANCE"] = "Chance"
L["CRAFT_LEVEL_COL_COST"] = "Cost"
L["CRAFT_LEVEL_SPAN"] = "%d – %d"
L["CRAFT_LEVEL_CHANCE"] = "%d%%"
L["CRAFT_LEVEL_CHANCE_RANGE"] = "%d – %d%%"
L["CRAFT_LEVEL_MARK_KNOWN"] = "Known"
L["CRAFT_LEVEL_MARK_LEARN"] = "Learn"
-- Keep it as short as "Learn" allows: the column is narrow.
L["CRAFT_LEVEL_MARK_LEARN_AT"] = "Learn at %d"
L["CRAFT_LEVEL_MARK_RECIPE"] = "Buy recipe"
L["CRAFT_LEVEL_MARK_STATION"] = "Place station"
-- Also what a line of the selected step's card opens with, before " · " and the trainer's name.
L["CRAFT_LEVEL_MARK_RANK"] = "Train rank"
-- Where a book or a quest gives the next rank.
L["CRAFT_LEVEL_MARK_RANK_BOOK"] = "Read book"
L["CRAFT_LEVEL_MARK_RANK_QUEST"] = "Do quest"
L["CRAFT_LEVEL_GAP_ROW_VEINS"] = "Mining veins: nothing to craft"
L["CRAFT_LEVEL_GAP_ROW"] = "No recipe gives these points"
L["CRAFT_LEVEL_GAP_ROW_UNPRICED"] = "No recipe with a price gives these points"

-- _OFFER: the money saved, then the steps that change. _QUICKER: the crafting time saved ("12 m"),
-- then what it costs more. _OFFER_STEP: the points, the new recipe, the one it replaces.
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
-- _MADE_SINCE counts crafts since the last skill point. _TOOL_MADE_AT: a tool that an earlier step
-- makes. _REMOVED_MORE follows a sentence that says what was added or lowered.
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
-- The route was planned on guessed fees until the player visited a trainer.
L["CRAFT_LEVEL_REPLACED_SHOWN"] = "Your route changed: the trainer's fees are known now."
L["CRAFT_LEVEL_REPLACED_OTHER"] = "Your route changed: a step could no longer be followed."
L["CRAFT_LEVEL_REPLACED_LIST"] = "Your shopping list still holds the old route's materials."

-- The selected step's card: a figure line's name, then its source (a lower-case
-- fragment after the figure). LEARN_ABOUT is LEARN_TRAINER for a recipe no trainer has shown
-- the player yet: the skill is a guess. A slow step is one whose last point takes four
-- crafts or more on average.
L["CRAFT_LEVEL_GAP_HEAD"] = "Points %d – %d"
L["CRAFT_LEVEL_LONG_SHOT"] = "Slow step: near %d, each point takes about %d crafts."
L["CRAFT_LEVEL_LEARN_TRAINER"] = "Learn at a trainer from skill %d"
L["CRAFT_LEVEL_SEEN_AT_TRAINER"] = "seen at a trainer · %s"
L["CRAFT_LEVEL_LEARN_ABOUT"] = "Learn at a trainer from about skill %d"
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
-- What selling the first %d to a vendor brings; the second %d is kept for later steps. Together
-- they are the Makes count.
L["CRAFT_LEVEL_SOLD_BACK_USED"] = "selling %d to a vendor, %d for later steps"
-- The two for a product worth more disenchanted than a vendor pays, on a character who knows Disenchant:
-- the figure is what the materials of %d of them bring at auction, and the price's age follows.
L["CRAFT_LEVEL_DUST"] = "from disenchanting %d"
L["CRAFT_LEVEL_DUST_USED"] = "from disenchanting %d, %d for later steps"
L["CRAFT_LEVEL_NEXT_BEST"] = "Next best: %s"
L["CRAFT_LEVEL_NEXT_BEST_MORE"] = "more for these points"
L["CRAFT_LEVEL_NEXT_BEST_SAME"] = "costs the same for these points"
L["CRAFT_LEVEL_NEXT_BEST_LESS"] = "less for these points, but slower"
-- How the next best recipe compares over the whole route: the difference, then one reason after " ·
-- ".
L["CRAFT_LEVEL_EXACT_MORE"] = "more in all"
L["CRAFT_LEVEL_EXACT_LESS"] = "less in all"
L["CRAFT_LEVEL_EXACT_SAME"] = "costs the same in all"
L["CRAFT_LEVEL_WHY_MATERIALS"] = "its materials cost more"
L["CRAFT_LEVEL_WHY_BACK"] = "what it makes brings back less"
L["CRAFT_LEVEL_WHY_FEE"] = "it has a fee or recipe to buy"
L["CRAFT_LEVEL_WHY_CRAFTS"] = "%s crafts against %s"
L["CRAFT_LEVEL_WHY_SLOWER"] = "slower"
-- Materials the player holds that the route leaves unused: how many, the item, the recipe that
-- would use it, then the change in cost and time.
L["CRAFT_LEVEL_UNUSED_MORE"] = "Using your %s %s on %s would cost %s more."
L["CRAFT_LEVEL_UNUSED_LESS"] = "Using your %s %s on %s would cost %s less."
L["CRAFT_LEVEL_UNUSED_SLOWER"] = "Using your %s %s on %s would save %s but take %s longer."
-- The recipe, how many, the leftover item, then the saving.
L["CRAFT_LEVEL_LEFTOVER"] = "Crafting %s first with your %s %s saves %s."
L["CRAFT_LEVEL_LEFTOVER_STEP"] = "%s: %s first, then your route"

-- A step's row hover: the Crafts figure (a fragment), where the player's gold ends on it what the
-- route takes up to that step's end beside the gold carried (GOLD_ENDS, two money figures), and one
-- sentence per thing the step needs; FEE labels a trainer's fee, there and on the selected step's card.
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

-- The route's materials. _HAVE_NEED: in the bags, then needed ("0 / 210"). _SPARE: bought on top
-- for unlucky skill-ups ("+31"). _PRICED_BY: market value, min buyout or a vendor. _BASIS_CHANGED:
-- how many items are priced by the other figure than the rest.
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
-- The hovers of the Market value and Min buyout chips; _ITEM's %s is the item. The last three say
-- why a chip is greyed: lower-case clauses.
L["CRAFT_LEVEL_BASIS_HINT_ALL"] = "Prices every material by this figure."
L["CRAFT_LEVEL_BASIS_HINT_ITEM"] = "For %s only; click its row again for every material."
L["CRAFT_LEVEL_BASIS_SAME"] = "it has the same price either way."
L["CRAFT_LEVEL_BASIS_MERCHANT"] = "a merchant sells it for less."
L["CRAFT_LEVEL_BASIS_UNPRICED"] = "nothing prices it yet."
-- "Changed" means priced by the other figure than the rest, as CRAFT_LEVEL_BASIS_CHANGED says it.
L["CRAFT_LEVEL_BASIS_CAP"] = "Only %d materials can be changed. Change one back first."

-- _SHOP_LIST names the list ("Tailoring route"). "Spares" are extra materials, never a higher
-- price. The reasons for a greyed press are lower-case clauses.
L["CRAFT_LEVEL_SHOP_HINT"] = "Adds what the route still needs to your list '%s', plus spares for"
    .. " bad luck."
L["CRAFT_LEVEL_SHOP_LIST"] = "%s route"
L["CRAFT_LEVEL_SHOP_NONE"] = "you hold everything the route needs."
-- Goods a merchant never runs out of go on the list too; the ones he sells in limited numbers stay
-- off it, and the player buys them there. _MERCHANT_MORE follows another sentence and counts those
-- left off: kinds, not units.
L["CRAFT_LEVEL_NEEDS_PRICES"] = "the route needs prices first."
L["CRAFT_LEVEL_SHOP_MERCHANT"] = "the %s materials still short are sold by a merchant."
L["CRAFT_LEVEL_SHOP_MERCHANT_ONE"] = "the 1 material still short is sold by a merchant."
L["CRAFT_LEVEL_SHOP_MERCHANT_MORE"] = "Buy %s other materials from merchants."
L["CRAFT_LEVEL_SHOP_MERCHANT_MORE_ONE"] = "Buy 1 more material from a merchant."
L["CRAFT_LEVEL_SHOP_ALREADY"] = "Your list '%s' already has it all."
-- The menu of how far Shop missing buys, and what the press then says. "In the mail" is bought and
-- not collected yet.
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
-- Why the Craft press is greyed: lower-case clauses.
L["CRAFT_LEVEL_QUEUE_LEARN_FIRST"] = "learn %s first."
L["CRAFT_LEVEL_QUEUE_RANK_FIRST"] = "train the next rank to pass %d."
L["CRAFT_LEVEL_QUEUE_GAP"] = "nothing to craft for these points."
L["CRAFT_LEVEL_QUEUE_NO_ROUTE"] = "there is no route yet."
-- _STEPS_SUM stands before the steps' sum, _HELD_BINDS says why the expected cost is higher.
L["CRAFT_LEVEL_USE_RECIPE"] = "Use %s from your bags"
L["CRAFT_LEVEL_STEPS_SUM"] = "The steps add up to"
L["CRAFT_LEVEL_HELD_BINDS"] = "Expected cost is higher because unlucky skill-ups can use up your"
    .. " materials and make you buy more."
-- The same refusals as whole sentences, said after a press.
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
L["CRAFT_LEVEL_SOLVING_TITLE"] = "Working out your route"
L["CRAFT_LEVEL_SOLVING_COMBAT"] = "Paused in combat."
-- A material the route makes itself. After the name stands "about 12 crafts", then one of these
-- notes. _QUEUED_SIDE is part of the Craft press's hover.
L["CRAFT_LEVEL_MAKE_FIRST"] = "Make %s first"
L["CRAFT_LEVEL_MAKE_FIRST_LEARN"] = "%s · learn it first"
L["CRAFT_LEVEL_MAKE_LEFT"] = "%s · %d left over"
L["CRAFT_LEVEL_MAKE_WITH"] = "%s · with %s"
L["CRAFT_LEVEL_MAKE_FROM"] = "from %s %s"
L["CRAFT_LEVEL_QUEUED_SIDE"] = "%s crafts of %s"
L["CRAFT_LEVEL_QUEUED_SIDE_ONE"] = "1 craft of %s"
-- The route's options (LevelingView.lua's Route options press and its menu): the press on
-- a step's row that leaves its recipe out, the menu's titles and the lines that put a
-- recipe back (_ONE while the game has not loaded its name) or let the route make an item
-- again, the leave-out column's head that puts every one back (its hover names them), a side
-- craft's Buy it and a bought material's Make it with their hovers, a gap only left-out
-- recipes would fill, and the two caps LevelingObserve.lua refuses past.
L["CRAFT_LEVEL_ROUTE_OPTIONS"] = "Route options"
L["CRAFT_LEVEL_LEAVE_OUT"] = "Leave out"
L["CRAFT_LEVEL_LEFT_OUT_COUNT"] = "Left out: %d"
L["CRAFT_LEVEL_PUT_BACK"] = "Put back %s"
L["CRAFT_LEVEL_PUT_BACK_ONE"] = "Put back 1 recipe"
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
-- _PACE_VS: the difference in money, then in crafting time. "Green" is the recipe colour that
-- rarely gives a point.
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
-- The check under it: a route on which the player buys no recipe item, from the auction house or a
-- merchant (one already in the bags still counts).
L["CRAFT_LEVEL_OPT_NO_RECIPES"] = "No recipes to buy"
-- _STANDING: the client's standing word, then its faction. Merchant's Favor is a currency.
-- _FAVOR_REFUSED: the merchant does not sell it to this character yet.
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
-- A narrow cell: the count and one short word for the currency ("240 Favor").
L["CRAFT_LEARN_FAVOR_CELL"] = "%s Favor"
-- CRAFT_LEVEL_FAVOR_COST's words, with the gold it comes to beside them ("240 Merchant's Favor,
-- about", then "9g 20s").
L["CRAFT_LEARN_FAVOR_ABOUT"] = "%s, about"
L["CRAFT_LEARN_SIDE_ALLIANCE"] = "Only the Alliance can learn it."
L["CRAFT_LEARN_SIDE_HORDE"] = "Only the Horde can learn it."

-- ── Bag space (Retail and WoW Forever) ────────────────────────────────────────
--
-- A small window that offers stacks to delete when the bags are full. "Bag space" is its name.
-- Short words. No sentence may promise that a deleted item can be brought back. BAG_SPACE_KEEP also
-- stands on the vendor panel and, by itself, on the first row of a kept item's tooltip.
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
-- it sits in the reagent bag, or, where nothing else could go, what the character uses it as:
-- food, a potion, a bandage or the like, arrows or shot, or a reagent its class's spells take (not
-- a crafting reagent: players mix it up with the reagent bag, so keep "class" in it).
L["BAG_SPACE_VENDOR_PRICE"] = "vendor price"
L["BAG_SPACE_AN_ITEM"] = "an item"
L["BAG_SPACE_OVER_LOOT"] = "not worth dropping"
L["BAG_SPACE_REAGENT_ROW"] = "reagent bag"
L["BAG_SPACE_SUPPLY_CONSUMABLE"] = "consumable"
L["BAG_SPACE_SUPPLY_AMMUNITION"] = "ammunition"
L["BAG_SPACE_SUPPLY_REAGENT"] = "class reagent"
L["BAG_SPACE_REAGENT_HOVER"] = "Frees room for reagents only."
-- The first %s is the item, the second its value, the third that value's source and age.
-- _LEAVE_IT's "slot" is a bag slot. _COMBINE: two part stacks fit into one.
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
-- _COMBINE_ROW: the two stacks' counts and the item.
L["BAG_SPACE_COMBINE_ROW"] = "Combine %d + %d %s"
L["BAG_SPACE_PERMANENT"] = "Deleting is permanent."
L["BAG_SPACE_KEPT_EMPTY"] = "Nothing kept"
L["BAG_SPACE_DONE_LOOT"] = "A slot is free."
L["BAG_SPACE_DONE"] = "Deleted %d %s."
L["BAG_SPACE_COMBINED"] = "Combined."
L["BAG_SPACE_FAILED"] = "Not deleted: it is still in your bags."
L["BAG_SPACE_COMBINE_FAILED"] = "Not combined."
L["BAG_SPACE_UNKNOWN"] = "The game has not confirmed the delete. Check your bags."
L["BAG_SPACE_COMBINE_UNKNOWN"] = "The game has not confirmed the combine. Check your bags."
-- Stands in place of the press while something stops it. _LATCHED: the game refused the addon's
-- press once.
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
L["BAG_SPACE_FAIL_CURSOR_BUSY"] = "Your cursor is holding something."
L["BAG_SPACE_FAIL_CURSOR"] = "Nothing changed: the cursor did not hold that stack."
L["BAG_SPACE_FAIL_MOVED"] = "That stack changed. Pick it again."
L["BAG_SPACE_FAIL_LATE"] = "The game did not take the press. Press again."
L["BAG_SPACE_CLEARED"] = "That stack changed, so nothing is picked."
L["BAG_SPACE_CLEARED_PRICE"] = "Its price changed. Pick it again."
-- The vendor panel says these two as well.
L["BAG_SPACE_KEPT_FULL"] = "Kept list is full (%d)."
L["BAG_SPACE_KEEP_FAILED"] = "Could not save that."
-- Each count reads on its own line, and one stack is common on the vendor panel.
L["BAG_SPACE_LEFT_OUT"] = "%d left out"
L["BAG_SPACE_OUT_QUEST_ONE"] = "%d quest item"
L["BAG_SPACE_OUT_QUEST"] = "%d quest items"
L["BAG_SPACE_OUT_TOOL_ONE"] = "%d tool"
L["BAG_SPACE_OUT_TOOL"] = "%d tools"
L["BAG_SPACE_OUT_BOUND_ONE"] = "%d bound"
L["BAG_SPACE_OUT_BOUND"] = "%d bound"
L["BAG_SPACE_OUT_KEPT"] = "%d kept"
-- The food, potions, bandages, ammunition and class reagents the character uses itself.
L["BAG_SPACE_OUT_SUPPLY"] = "%d for your own use"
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
-- bought from this merchant at this visit;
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
L["VENDOR_OUT_BOUGHT_HERE"] = "%d bought here"
L["VENDOR_OUT_JUNK_BAG"] = "%d in a bag whose junk you keep"
-- Lower case, like every help meaning.
L["CMD_HELP_MEANING_SPACE"] = "what costs least to give up when your bags are full"
L["PREF_BAGS_SPACE_LABEL"] = "Bag space"
L["PREF_BAGS_SPACE"] = "Bags full: show what to give up"
L["PREF_BAGS_SPACE_HINT"] = "Lists what costs least to give up. Nothing is deleted unless you press Delete."
-- A row's label; its press opens the address of a form, ready to copy.
L["UI_SETTINGS_REPORT"] = "Report a problem"
-- Shopping: a synced task's greyed Buy next, and the buy lane's refusal, once "Reduce remaining
-- to what I have" leaves none still wanted; Crafting: a greyed Shop this over a recipe whose materials the
-- bags lack and a bank or another character holds. One short clause.
L["SHOP_BUY_STOCK_COVERS"] = "You already have enough."
-- AUC_SOURCE_BUYOUT with an undercut of 0.
L["AUC_SOURCE_BUYOUT_MATCH"] = "min buyout · %s"
-- The hover of the Undercut box.
L["AUC_RULES_UNDERCUT_TIP"] = "0 matches the lowest listing's price."
-- The press's caption, bare and with the number of stacks it sells.
L["VENDOR_DOCK_SELL_ALL"] = "Sell all"
L["VENDOR_DOCK_SELL_ALL_N"] = "Sell all (%d)"
-- The press under the list To buy, over all the lines lit in it: %d is how many goods those are. As short as
-- Sell all.
L["VENDOR_DOCK_BUY_ALL_N"] = "Buy all (%d)"
-- Sells the bound gear the character has outgrown, which Sell all never takes. As short as Sell
-- all.
L["VENDOR_DOCK_SELL_GEAR"] = "Sell gear"
L["VENDOR_DOCK_SELL_GEAR_N"] = "Sell gear (%d)"
L["VENDOR_DOCK_GEAR_TOTAL"] = "%s in total"
-- Before the vendor's total: how many stacks the press sells, of how many listed.
L["VENDOR_BATCH_STACK_ONE"] = "1 stack"
L["VENDOR_BATCH_STACKS"] = "%d stacks"
L["VENDOR_BATCH_STACKS_OF"] = "%d of %d stacks"
-- "Buyback" is the merchant's tab.
L["VENDOR_BATCH_TIP_ROOM"] = "One press sells only what fits on the Buyback tab."
-- Follow the bar's title, so lower case. The first names the item whose stack changed; the second
-- ends in another clause that says why.
L["VENDOR_BATCH_STOPPED_ITEM"] = "sold %d of %d; %s changed."
L["VENDOR_BATCH_STOPPED"] = "sold %d of %d; %s"
-- The game sold fewer stacks than it was handed.
L["VENDOR_BATCH_PARTIAL"] = "%d of %d sold; the rest are still in your bags."
-- ── Waylaid Crates and Craftsman's Writs on tooltips (WoW Forever) ────────────
--
-- Above the rows of what fills a crate, each with its cost at the right.
L["WAYLAID_FILL_LEAD"] = "BootyBayBroker · fill with"
-- %s is a row's words in the game's own language ("20 Tin Ore").
L["WAYLAID_CHEAPEST"] = "%s · cheapest"
L["WAYLAID_BASIS_MARKET"] = "%s · market value"
-- What a merchant charged this character.
L["WAYLAID_BASIS_VENDOR"] = "%s · vendor"
-- The currency, used where the game cannot name it.
L["WAYLAID_FAVOR"] = "Merchant's Favor"
-- "5 Merchant's Favor, each", with the price of one Favor at the right: it must not read as the
-- price of all five.
L["WAYLAID_FAVOR_EACH"] = "%d %s, each"
-- The same row (%s) as it mostly stands: the crate's own price is in that cost too, also for a player
-- who holds the crate already ("5 Merchant's Favor, each · crate included"). Two words, as on a price tag.
L["WAYLAID_WITH_CRATE"] = "%s · crate included"
-- The crate itself has no price, so the cost is what fills it alone.
L["WAYLAID_FILL_ONLY"] = "%s · fill only"
-- In place of a price. Two or three words.
L["WAYLAID_NONE_LISTED"] = "None listed"
-- At the end of the crate's age row where no cost for each Favor stands over it: the coins it pays
-- when handed in, beside the Favor ("2s 50c back").
L["WAYLAID_COINS_BACK"] = "%s back"
-- The most a writ's reward can hold. Keep "up to": it is no promise.
L["WAYLAID_COINS_UP_TO"] = "up to %s back"
-- In their place where that cost stands: the sum it is worked out from, what the crate and the goods for
-- it are worth together (the first %s), then the coins handing it in pays back, which are taken off
-- ("74s in all, less 2s 50c back"). A sum and no bill: the player may hold all of it already, so never
-- "costs". The second is a writ's, whose reward holds that much at most, so it is named and not taken
-- off; the third, where nobody knows what comes back, says so after a dot. A line of its own, or the
-- words at a line's right end.
L["WAYLAID_SUM_BACK"] = "%s in all, less %s back"
L["WAYLAID_SUM_UP_TO"] = "%s in all, up to %s back"
L["WAYLAID_SUM_UNKNOWN"] = "%s in all · coins back: not known"
L["WAYLAID_WRIT_LEAD"] = "BootyBayBroker · ordered item"
-- %d is the reputation the writ pays; the cost of one point stands at the right.
L["WAYLAID_PER_REP"] = "per reputation (%d)"
-- The writ itself has no price.
L["WAYLAID_PER_REP_ITEM"] = "per reputation (%d), item only"
-- Each character can hand a writ in once.
L["WAYLAID_WRIT_DONE"] = "Already done"
-- The last line on a writ: which of the player's own characters (%s, one name or several with commas)
-- have handed it in, then after a dot which have not yet ("Anna done · Brenna, Cora not yet"). Either
-- may stand alone. A language whose word would have to agree with the names puts it before them.
L["CRAFT_FAVOR_WHO_DONE"] = "%s done"
L["CRAFT_FAVOR_WHO_WAITS"] = "%s not yet"
-- %s is the place and its zone in the client's words.
L["WAYLAID_HAND_IN"] = "Hand in at %s"
-- The camp stands beside the place named, not in it.
L["WAYLAID_HAND_IN_NEAR"] = "Hand in near %s"
-- Both once the player has handed one in, so the person there is known: the person's name, then the
-- place and its zone ("Hand in to Marcy Baker at Three Corners, Redridge Mountains").
L["WAYLAID_HAND_IN_TO"] = "Hand in to %s at %s"
L["WAYLAID_HAND_IN_TO_NEAR"] = "Hand in to %s near %s"
-- ── Crafting's Favor tab (WoW Forever) ────────────────────────────────────────
--
-- Use the nouns of the client's own item names.
L["CRAFT_FAVOR_CRATES"] = "Crates"
L["CRAFT_FAVOR_WRITS"] = "Writs"
-- One of them; also in "Short 1 × Crate".
L["CRAFT_FAVOR_CRATE"] = "Crate"
L["CRAFT_FAVOR_WRIT"] = "Writ"
-- Each stands before an item's name that cannot be inflected ("with Copper Ore", "or Tin Ore").
-- Where "with" would bend the name, say "and".
L["CRAFT_FAVOR_WITH"] = "with"
L["CRAFT_FAVOR_OR"] = "or"
-- The three ranks as the client words them on a writ.
L["CRAFT_FAVOR_RANK"] = "Rank"
L["CRAFT_FAVOR_RANK_1"] = "Journeyman"
L["CRAFT_FAVOR_RANK_2"] = "Expert"
L["CRAFT_FAVOR_RANK_3"] = "Artisan"
-- Heads of the last column, a price: what each Merchant's Favor costs with that crate and the
-- cheapest way to fill it, less the coins it pays back, and what each point of reputation costs with
-- that writ. Not "please".
L["CRAFT_FAVOR_EACH"] = "Per Favor"
L["CRAFT_FAVOR_POINT"] = "Per reputation"
-- The bags hold all it takes. A count may follow ("Ready · 2").
L["CRAFT_FAVOR_READY"] = "Ready"
-- The game's own text no longer lists what the addon's table does, or has not loaded yet.
L["CRAFT_FAVOR_CHANGED"] = "Changed"
L["CRAFT_FAVOR_CHANGED_WHY"] = "The game changed what fills this crate."
L["CRAFT_FAVOR_UNREAD"] = "The game has not shown what fills this crate yet."
L["CRAFT_FAVOR_SHOP_HELD"] = "You hold everything it takes."
-- %s is the shopping list's name.
L["CRAFT_FAVOR_ON_LIST"] = "On your list '%s'."
-- Writs handed in, of all.
L["CRAFT_FAVOR_DONE"] = "%d of %d done"
-- %s is another of the player's characters.
L["CRAFT_FAVOR_DONE_BY"] = "Done by %s"
-- A rank, its reputation, and the most coins its reward holds.
L["CRAFT_FAVOR_RANK_PAYS"] = "%s: %d reputation, up to %s"
-- The same without the coins, on a writ's hover under the line that says them ("23s 1c in all, up to 1g
-- back").
L["CRAFT_FAVOR_RANK_REPUTATION"] = "%s: %d reputation"
-- _PAYS's %s is the number of Favor. In _AT and _NEAR the first %s is one of the two sentences
-- above, the second the place and zone in the client's words.
L["CRAFT_FAVOR_PAYS"] = "Pays %s Merchant's Favor"
L["CRAFT_FAVOR_PAYS_COINS"] = "Pays %s Merchant's Favor and %s"
L["CRAFT_FAVOR_PAYS_AT"] = "%s at %s"
L["CRAFT_FAVOR_PAYS_NEAR"] = "%s near %s"
L["CRAFT_FAVOR_NONE_TITLE"] = "No writs left"
L["CRAFT_FAVOR_NONE"] = "This character has done them all. Crates still pay Merchant's Favor."
-- Settings, In game tab, Item tooltips group: the switch for the crate and writ rows, a row of
-- its own: its label in the tab's label column, what it shows ("them" is the label's crates) beside
-- the box, and its hover, which opens on the label.
L["PREF_TOOLTIP_CRATES_LABEL"] = "Crates"
L["PREF_TOOLTIP_CRATES"] = "Show what fills them"
L["PREF_TOOLTIP_CRATES_HINT"] = "On a Waylaid Crate: what each bundle that fills it costs, the cheapest marked, and the cost per Merchant's Favor. On a Craftsman's Writ: the ordered item and the cost per reputation point."
-- Settings, In game tab, Item tooltips group, Retail and WoW Forever: the tick, on another switch's line where
-- it has room, its label then standing down, that shows what an item costs at auction over a copy nobody can
-- auction too. PREF_TOOLTIP_BOUND is its words beside the box, which title the hover; in the hover "them" is
-- those auction prices, and %s the keys that bring them meanwhile (TOOLTIP_DETAIL_KEY). Keep the first two
-- short; the hover names both kinds, soulbound and conjured, in the game's own words.
L["PREF_TOOLTIP_BOUND_LABEL"] = "Bound items"
L["PREF_TOOLTIP_BOUND"] = "Auction prices on bound items"
L["PREF_TOOLTIP_BOUND_HINT"] = "When this is off, a soulbound or conjured item shows them only while you hold %s."
-- Where a learn cost comes from; %s is an age ("2 h ago"). Lower case.
L["CRAFT_FIGURE_TRAINER"] = "trainer"
L["CRAFT_FIGURE_TRAINER_AGED"] = "trainer · seen %s"
-- A list cell: how many crafts pay for the recipe. %s is two or more; _NEVER where a craft earns
-- nothing.
L["CRAFT_LEARN_PAYBACK_ONE"] = "1 craft"
L["CRAFT_LEARN_PAYBACK"] = "%s crafts"
L["CRAFT_LEARN_PAYBACK_NEVER"] = "Never"
-- Rows on a recipe item's tooltip, lower case like the price rows above them.
L["TOOLTIP_RECIPE_PROFIT"] = "profit per craft"
L["TOOLTIP_RECIPE_LOSS"] = "loss per craft"
-- %s is the item of a camp station the player has none of ("Loom"); its price stands at the row's
-- end.
L["TOOLTIP_RECIPE_STATION"] = "needs %s"
-- In their place where the product binds when picked up, so there is no profit to show.
L["TOOLTIP_RECIPE_COST"] = "cost per craft"
L["TOOLTIP_RECIPE_PAYBACK_ONE"] = "pays for itself on the first craft"
L["TOOLTIP_RECIPE_PAYBACK"] = "pays for itself in %s crafts"
-- The player's other characters with that profession, joined on one line: "Brenna can learn it ·
-- Cora needs skill 185 · +1".
L["TOOLTIP_RECIPE_CAN_LEARN"] = "%s can learn it"
L["TOOLTIP_RECIPE_NEEDS_SKILL"] = "%s needs skill %d"
L["TOOLTIP_RECIPE_KNOWS"] = "%s knows it"
-- A profession trainer's window (WoW Forever). _ROW_PROFIT stands under a lesson's price, so never
-- the bare amount: it would read as a second price. The route is the profession's, not a
-- character's. _WITH_STATION: TOOLTIP_RECIPE_PAYBACK's sentence, then the station.
L["TRAINER_ROW_PROFIT"] = "Profit %s"
L["TRAINER_HOVER_ROUTE"] = "Your route needs it from %d to %d."
L["TRAINER_HOVER_ROUTE_RANK"] = "Your route needs it to pass %d."
L["TRAINER_HOVER_WITH_STATION"] = "%s, %s included"
-- Why a press on the next lesson learned nothing. _REFUSED: the lesson to pick, then the caption of
-- the trainer window's own button.
L["TRAINER_LEARN_GONE"] = "The trainer does not offer it now."
L["TRAINER_LEARN_ROUTE"] = "Your route no longer needs it."
L["TRAINER_LEARN_FEE"] = "It costs %s now."
L["TRAINER_LEARN_REFUSED"] = "The game blocked this. Pick %s in the trainer's window, then press %s."
-- Settings, In game tab, Item tooltips group: the switch for those tooltip rows, a row of its
-- own: its label in the tab's label column, what it shows (TOOLTIP_RECIPE_PROFIT's words) beside
-- the box, and its hover, which opens on the label. Keep the first two short.
L["PREF_TOOLTIP_RECIPE_LABEL"] = "Recipe items"
L["PREF_TOOLTIP_RECIPE"] = "Show profit per craft"
L["PREF_TOOLTIP_RECIPE_HINT"] = "Shows the profit per craft and how many crafts pay for the recipe, also at a trainer, and which of your characters can learn it."
-- %s is an estimate of units sold a day ("~2", "<1"). A narrow column: keep it as short as the
-- English.
L["AUC_SUB_SOLD"] = "%s sold/day"
-- A column head, the short form of TOOLTIP_SOLD_PER_DAY.
L["UI_COL_SOLD"] = "Sold/day"
-- The loot window (Retail and WoW Forever): a small readout of what the character looted since
-- logging in or pressing Reset, left open while farming; PREF_LOOT_SESSION names it. _RATE is its
-- title line, %s an amount of money: what that loot and the coin come to in an hour of play. _LOOTED
-- stands there for the first five minutes, %s what was looted so far. _TIME, _ITEMS and _COIN label
-- its rows, a figure at the right of each: _ITEMS is what the looted items are worth, _COIN the money
-- picked up from corpses and chests (not a currency). Keep the three as short as the English.
L["LOOT_SESSION_RATE"] = "%s an hour"
L["LOOT_SESSION_LOOTED"] = "Looted %s"
L["LOOT_SESSION_TIME"] = "Time"
L["LOOT_SESSION_ITEMS"] = "Items"
L["LOOT_SESSION_COIN"] = "Coin"
-- Its two presses, on one line: the first starts the count before the first loot, stops it and lets it
-- go on (while it is stopped neither time nor loot counts, and _PAUSED stands where the time or the
-- rate does); the second starts the count over, and for two minutes after takes that back. Each a
-- verb, one word where your language has it.
L["LOOT_SESSION_START"] = "Start"
L["LOOT_SESSION_PAUSE"] = "Pause"
L["LOOT_SESSION_RESUME"] = "Resume"
L["LOOT_SESSION_PAUSED"] = "Paused"
L["LOOT_SESSION_RESET"] = "Reset"
L["LOOT_SESSION_UNDO"] = "Undo"
-- After the title line and " · " while the window is folded to that line and the bags are nearly full:
-- how many bag slots are free.
L["LOOT_SESSION_SLOT_FREE"] = "1 slot free"
L["LOOT_SESSION_SLOTS_FREE"] = "%d slots free"
-- The last row of the list once all of it is shown: a click puts the long list away again.
L["LOOT_SESSION_FEWER"] = "Show fewer"
-- A click on an item's row opens a menu of the ways it can count, the one in force marked: at what the
-- auction house brings, at what a vendor pays (BAG_SPACE_VENDOR_PRICE's words), at what its materials
-- bring once disenchanted, or not at all. _CHOOSE, on the row's hover, says so.
L["LOOT_SESSION_CHOOSE"] = "Click: choose its price"
L["LOOT_SESSION_AUCTION_PRICE"] = "Auction price"
L["LOOT_SESSION_DISENCHANT_VALUE"] = "Disenchant value"
L["LOOT_SESSION_LEAVE_OUT"] = "Leave out"
-- The character's finished farming runs, each one stretch of farming with its hourly rate: the heading
-- over five of them on the title's hover, and the one entry of the menu a click on such a row opens.
L["LOOT_SESSION_LAST_RUNS"] = "Last runs"
L["LOOT_SESSION_REMOVE_RUN"] = "Remove this run"
-- Notes under an item's figure. The second: a gear version with no price of its own is priced as
-- any version of the item.
L["LOOT_SESSION_AFTER_CUT"] = "After the auction house's cut"
L["LOOT_SESSION_ANY_VARIANT"] = "Any variant: this one has no price of its own"
L["LOOT_SESSION_REFUSED"] = "Not counted: %d more (the list is full)"
-- The Time row's hover: what is no part of the time.
L["LOOT_SESSION_TIME_HINT"] = "Long waits, flights, death and time at a merchant, mailbox, bank or auction house are left out."
L["CMD_HELP_MEANING_LOOT"] = "what you looted this session, its worth and gold per hour"
-- Settings, In game tab, Bags group: the switch for the loot window, on the line of
-- the bag space switch (PREF_BAGS_SPACE) where it has room, its label then standing down;
-- its label in the label column otherwise, its words beside the box, its hover. The words
-- also title the window until something is looted. Keep them as short as the English.
L["PREF_LOOT_SESSION_LABEL"] = "Loot"
L["PREF_LOOT_SESSION"] = "Loot and gold per hour"
L["PREF_LOOT_SESSION_HINT"] = "Adds up the value of your loot and coin this session."
-- The switch for the coin on the quest reward that sells for most and, in the words of
-- PREF_QUEST_BOTH on WoW Forever, for the green arrow on rewards better than what is worn. Its
-- words have half a line: keep the verb, and leave "quest" to the hover where it does not fit. The
-- label is one short word, since it sets the width of the label column.
L["PREF_QUEST_COIN_LABEL"] = "Quests"
L["PREF_QUEST_COIN"] = "Mark the quest reward worth the most"
L["PREF_QUEST_COIN_HINT"] = "Puts a gold coin on the reward that brings the most, from a vendor or at auction after the cut."
L["PREF_QUEST_BOTH"] = "Mark the best quest rewards"
L["PREF_QUEST_BOTH_HINT"] = "Puts a gold coin on the reward that brings the most, from a vendor or at auction after the cut, and a green arrow on any better than what you wear."
L["PREF_PANEL_VENDOR_BOUND"] = "Offer bound gear"
L["PREF_PANEL_VENDOR_BOUND_HINT"] = "Lists soulbound white and green weapons and armor below the"
    .. " item level you wear in that slot, at vendor price. Never lists gear with a Use effect,"
    .. " gear in an equipment set, or profession tools."
-- Two chips that switch the list between the recipes known and those to learn. Short.
L["CRAFT_LEARN_KNOWN"] = "Known"
L["CRAFT_LEARN_TO_LEARN"] = "To learn"
-- Column heads: keep them short.
L["CRAFT_COL_LEARN"] = "Learn cost"
L["CRAFT_COL_PAYBACK"] = "Pays back"
-- A line's name, then what stands for a fee no trainer has shown yet (lower case).
L["CRAFT_LEARN_TRAINER_FEE"] = "Trainer fee"
L["CRAFT_LEARN_UNSEEN"] = "not seen yet"
-- Shown only where the Pays back column had no room.
L["CRAFT_LEARN_SAID_ONE"] = "Pays for itself on the first craft."
L["CRAFT_LEARN_SAID"] = "Pays for itself in %s crafts."
-- %s is a camp station's item ("Loom"), whose price Pays back (CRAFT_COL_PAYBACK's words) counts
-- too.
L["CRAFT_LEARN_STATION"] = "Pays back includes %s"
-- _TRAINER's %d is the skill needed, _ITEM's %s the item that teaches it.
L["CRAFT_LEARN_FROM_TRAINER"] = "Trainer at %d"
-- The same where no trainer has shown the recipe yet, so the skill is a guess.
L["CRAFT_LEARN_FROM_TRAINER_ABOUT"] = "Trainer, about %d"
L["CRAFT_LEARN_FROM_ITEM"] = "Taught by %s"
L["CRAFT_LEARN_NO_FEE"] = "Fee not seen yet"
L["CRAFT_LEARN_NO_PRICE"] = "No price for it"
L["CRAFT_LEARN_FOOTER_ONE"] = "1 to learn"
L["CRAFT_LEARN_FOOTER"] = "%d to learn"
-- What follows that count, or CRAFT_LEARN_FOOTER_KNOWN, after a " · ": the skill at which the next recipe can be
-- learned (%d), _ABOUT where that is a guess; or the profession whose window the player has to open once
-- before its recipes are listed (%s its name). Lower case, and short: they share the page's title row.
L["CRAFT_LEARN_FOOTER_NEXT"] = "next at %d"
L["CRAFT_LEARN_FOOTER_NEXT_ABOUT"] = "next at about %d"
L["CRAFT_LEARN_FOOTER_OPEN"] = "open %s once"
-- An empty To learn view: its title, then one line (at most 100 characters). WoW Forever: _FIRST where no
-- profession's recipes were read yet, one being enough for most characters; _UNREAD where some were and
-- another profession still has to be opened. _RETAIL: no profession window opened
-- this session; _EMPTY: nothing left to learn at the character's skill.
L["CRAFT_LEARN_EMPTY_UNREAD_TITLE"] = "Nothing to list yet"
L["CRAFT_LEARN_EMPTY_FIRST"] = "Open one of your professions once to list what you can learn."
L["CRAFT_LEARN_EMPTY_UNREAD"] = "Open each profession once to list what you can learn."
L["CRAFT_LEARN_EMPTY_RETAIL"] = "Open a profession window to list its recipes."
L["CRAFT_LEARN_EMPTY_TITLE"] = "Nothing to learn"
L["CRAFT_LEARN_EMPTY"] = "Every recipe your skill reaches is learned."
-- WAYLAID_WRIT_LEAD where the writ asks for more than one: %d is how many, and the price at the
-- right is for all of them.
L["WAYLAID_WRIT_LEAD_COUNT"] = "BootyBayBroker · ordered items (%d)"
-- A row's words, then carried of needed ("20 Copper Ore · 12/20"). The price at the right is for
-- the rest alone.
L["WAYLAID_HAVE"] = "%s · %d/%d"
-- In place of the price where nothing is left to buy. One word.
L["WAYLAID_CARRIED"] = "Carried"
-- Making it from a known recipe costs less than buying it.
L["WAYLAID_BASIS_MADE"] = "%s · made"
-- Where the recipe item that teaches a recipe is, when the character has it already and learning costs
-- nothing: on a To learn row's hover, as the source of its cost and in its Learn cost cell, which is as wide as an
-- amount of money: at most 14 characters each.
L["CRAFT_LEARN_HELD"] = "In your bags"
L["CRAFT_LEARN_BANKED"] = "In your bank"
L["CRAFT_LEARN_MAILED"] = "In your mail"
-- In that cell where the recipe item binds as it is picked up, so it is never sold. At most 14 characters:
-- the game's own word for soulbound where "bind on pickup" is longer.
L["CRAFT_LEARN_BINDS"] = "Bind on pickup"
-- The third chip, beside Known and To learn. Short.
L["CRAFT_LEARN_ALL"] = "All"
-- The All view's Status cell: where a recipe stands for this character. _SKILL's %d is the
-- skill it is learned at, _SKILL_LEFT the same with how many skill points are still missing (1 as well, so
-- no word that changes with the number), where the
-- cell has room for it; _GATED a recipe item whose own requirement the character does not
-- meet; _NONE a recipe nothing in the game teaches any more. Keep them short: a list cell.
L["CRAFT_LEARN_STATE_KNOWN"] = "Known"
L["CRAFT_LEARN_STATE_NOW"] = "Can learn now"
L["CRAFT_LEARN_STATE_ITEM"] = "Needs recipe item"
L["CRAFT_LEARN_STATE_SKILL"] = "Needs skill %d"
L["CRAFT_LEARN_STATE_SKILL_LEFT"] = "Needs skill %d, %d to go"
L["CRAFT_LEARN_STATE_GATED"] = "Can't learn yet"
L["CRAFT_LEARN_STATE_NONE"] = "No source"
L["CRAFT_LEARN_NONE_ITEM"] = "No recipe item for it is left in the game."
L["CRAFT_LEARN_NONE_TRAINER"] = "Your trainer's list leaves it out."
-- The same hover where the Status cell says "Needs skill 205" alone: how many skill points are missing.
L["CRAFT_LEARN_SKILL_LEFT"] = "%d points to go"
L["CRAFT_LEARN_SKILL_LEFT_ONE"] = "1 point to go"
-- The skills at which the recipe turns yellow, then grey.
L["CRAFT_LEARN_BAND"] = "Yellow at %d · grey at %d"
L["CRAFT_RANK_ROUTE"] = "Route"
L["CRAFT_RANK_TARGET"] = "Goal"
L["CRAFT_RANK_OPEN"] = "Open recipe"
L["CRAFT_RANK_FIRST"] = "First craft"
L["CRAFT_RANK_GAIN"] = "Gain"
L["CRAFT_RANK_EMPTY"] = "No repeatable skill gains found"
L["CRAFT_RANK_WINDOW"] = "Open one of your crafting professions to see your learned recipes."
L["CRAFT_RANK_COMPARE"] = "Select Known to compare recipes without prices."
L["CRAFT_RANK_CHANCE"] = "Skill gains vary. Only the cost per attempt is known."
L["CRAFT_RANK_LIMIT"] = "Known recipes with prices only reach skill %d."
-- The title row's count on the All view: the recipes known (%d), then how many there are, over the
-- professions in view; and on the Known list how many recipes it holds.
L["CRAFT_LEARN_FOOTER_KNOWN"] = "Known %d of %d"
L["CRAFT_LEARN_FOOTER_ALL_ONE"] = "1 recipe"
L["CRAFT_LEARN_FOOTER_ALL"] = "%d recipes"
L["CRAFT_LEARN_EMPTY_FILTERED_TITLE"] = "Hidden by your filters"
-- WoW Forever, the To learn view's filters over its list: three chips for how a recipe is
-- taught (any way, by a trainer, by a recipe item), then a check that hides recipes whose
-- product binds when picked up, with its hover; _HIDDEN at the row's end counts the rows they
-- hide. Keep them short. _TRAINER also stands in a row's Learn cost cell where no trainer has shown his fee.
L["CRAFT_LEARN_FILTER_ANY"] = "Any source"
L["CRAFT_LEARN_FILTER_TRAINER"] = "Trainer"
L["CRAFT_LEARN_FILTER_ITEM"] = "Recipe item"
L["CRAFT_LEARN_FILTER_BOUND"] = "Hide bind on pickup"
L["CRAFT_LEARN_FILTER_BOUND_TIP"] = "Hides recipes whose product binds when picked up, and recipe items that bind and have no price."
L["CRAFT_LEARN_HIDDEN"] = "%d hidden"
-- Puts the recipe item on the shopping list.
L["CRAFT_LEARN_SHOP"] = "Shop recipe"
-- The recipe is sold for Merchant's Favor alone, so the press opens the Favor tab. In the two lines
-- after it %s is the item or the list, in each sentence's order.
L["CRAFT_LEARN_GET_FAVOR"] = "Get Favor"
L["CRAFT_LEARN_SHOP_ADDED"] = "Added %s to your list '%s'."
L["CRAFT_LEARN_SHOP_ALREADY"] = "Your list '%s' already has %s."
-- "typed" stands where a price's source would ("each · typed"), lower case.
L["CRAFT_FIGURE_TYPED"] = "typed"
L["CRAFT_TYPED_HINT"] = "Click to type your own price for one."
L["CRAFT_TYPED_CLEAR"] = "Clear typed prices"
L["CRAFT_TYPED_REFUSE_STORE"] = "Your typed prices could not be read, so nothing changed."
L["CRAFT_TYPED_REFUSE_RECIPES"] = "Typed prices are kept for %d recipes at most."
L["CRAFT_TYPED_REFUSE_PRICES"] = "A recipe keeps %d typed prices at most."
L["CRAFT_TYPED_REFUSE_LOW"] = "Type at least 1 copper."
-- A vendor pays more than the auction house brings after its cut. A fragment after other words,
-- lower case.
L["CRAFT_FIGURE_TO_VENDOR"] = "to a vendor"
-- The same places where it brings most broken down, for a character who can disenchant (WoW Forever):
-- the figure is what its materials bring on average.
L["CRAFT_FIGURE_DISENCHANTED"] = "disenchanted"
-- What one craft brings by each way to sell. _COUNTED marks the one that the figures use.
L["CRAFT_OUTLET_AUCTION"] = "At auction after the cut: %s"
L["CRAFT_OUTLET_VENDOR"] = "To a vendor: %s"
L["CRAFT_OUTLET_DISENCHANT"] = "Disenchanted: %s"
L["CRAFT_OUTLET_FACE"] = "Face to face, no cut: %s"
L["CRAFT_OUTLET_COUNTED"] = "%s · counted"
L["CRAFT_OUTLET_PER_HOUR"] = "About %s an hour of crafting"
-- How many of the recipe's product the bags hold.
L["CRAFT_BOM_CARRIED"] = "%d in bags"
-- Puts the recipe item on Watch's list; "Watch" is that mode's name.
L["CRAFT_LEARN_WATCH"] = "Watch"
L["CRAFT_LEARN_WATCH_ADDED"] = "Added %s to Watch's list."
L["CRAFT_LEARN_WATCH_ALREADY"] = "Watch's list already has %s."
-- A listing the player looked at; %s is an age ("2 m ago"). Matches TOOLTIP_YOU_SAW_AGED.
L["TOOLTIP_SEEN"] = "seen at the auction house · %s"
-- A Settings switch: keep the words as short as the English. A short form that players use for the
-- auction house is fine.
L["PREF_TOOLTIP_SEEN_LABEL"] = "Seen prices"
L["PREF_TOOLTIP_SEEN"] = "Seen at the house"
L["PREF_TOOLTIP_SEEN_HINT"] = "Listings you looked at in the auction house this session, and your page-by-page scans. Never uploaded."
-- The switch for TOOLTIP_MERCHANT's row.
L["PREF_TOOLTIP_MERCHANT_LABEL"] = "Merchants"
L["PREF_TOOLTIP_MERCHANT"] = "Show a merchant's price"
L["PREF_TOOLTIP_MERCHANT_HINT"] = "Shown where a merchant asks less than the min buyout."
-- %s is an age; "page scan" as in SCANMSG_START_PAGED. Keep it short: the tooltip is narrow.
L["TOOLTIP_PAGE_SCAN"] = "your page scan · %s"
-- Items, not listings. %s is a grouped number.
L["ITEM_COUNT_ONE"] = "%s item"
L["ITEM_COUNT"] = "%s items"
-- Scan now's hover on the Scan tab while the account's whole-market scan is spent (Retail and
-- WoW Forever): the same press reads the auction house page by page meanwhile. What it reads,
-- then when the whole market can be scanned again (%d whole minutes; nothing starts by itself
-- then).
L["UI_DOCK_SCAN_TIP_WALK"] = "Reads every item's min buyout page by page. A whole-market scan is available in %d min."
-- The Scan tab while and after it reads page by page: the title of a read that reached the
-- end, then the line under the title (%s ITEM_COUNT's phrase). _READING: the count so far,
-- still growing; _HELD: paused for the auction house's own work; _HELD_WATCH: paused for
-- Watch (UI_DOCK_TAB_WATCH); _DONE: read to the end; _STOPPED: ended early with what it read
-- kept. Their second sentence: the item tooltip shows a read item's min buyout only beside a
-- price the item already has. _STOPPED_NONE: ended before anything was read (the player's
-- other prices stand); _STOPPED_SEARCH: the same, ended by a new search.
L["UI_DOCK_SCAN_STATE_WALKED"] = "Read page by page"
L["UI_DOCK_SCAN_WALK_READING"] = "Read %s so far."
L["UI_DOCK_SCAN_WALK_HELD"] = "Paused while the auction house is busy."
L["UI_DOCK_SCAN_WALK_HELD_WATCH"] = "Paused while Watch searches."
L["UI_DOCK_SCAN_WALK_DONE"] = "Read %s. Your tooltips show their min buyout beside the prices you already have."
L["UI_DOCK_SCAN_WALK_STOPPED"] = "Stopped after %s. Your tooltips show their min buyout beside the prices you already have."
L["UI_DOCK_SCAN_WALK_STOPPED_NONE"] = "Stopped early; nothing was kept."
L["UI_DOCK_SCAN_WALK_STOPPED_SEARCH"] = "Stopped by a new search. Nothing from this scan was kept."
L["UI_DOCK_SCAN_FOREIGN"] = "Read from another addon's whole-market scan."

-- Why Buy next bought nothing: lower-case clauses. "Vendor" is the game's merchant, "minimum
-- profit" the player's own setting.
L["AH_BUY_DEAL_UNPRICED"] = "the vendor's price for this item is not known yet"
L["AH_BUY_DEAL_SHORT"] = "this listing no longer makes your minimum profit at a vendor"
-- Settings, Auction house tab, Retail and WoW Forever: the group for the Market's Deals and
-- Watch's. _HEADING is the group's title, the Market's own word (MARKET_CHIP_DEALS); _GAIN its
-- one row, the least a deal must earn, typed as money (the same term as
-- UI_SETTINGS_VENDOR_GAIN); _NOTE the box's hover, saying what the amount decides.
L["UI_SETTINGS_DEALS_HEADING"] = "Deals"
L["UI_SETTINGS_DEALS_GAIN"] = "Minimum profit"
L["UI_SETTINGS_DEALS_NOTE"] = "A deal must earn you at least this much."

-- Why Watch waits: name the three presses by their captions.
L["SHOP_WATCH_HELD_PRESS"] = "Watch waits while a Post, Buy next or Cancel next is ready."
L["SHOP_WATCH_HELD_SHOPPING"] = "Watch waits while an item is selected in Shopping."
-- Deals finds listings a vendor (the game's merchant) pays more for than they cost; it never buys.
-- _MODE_LIST is the player's own Watch list. _FIXED: the hover of what cannot change while Watch
-- runs.
L["SHOP_DEALS_MODE_LIST"] = "My list"
L["SHOP_DEALS_MODE_DEALS"] = "Deals"
L["SHOP_DEALS_MODE_HINT"] = "Listings a vendor pays more for than they cost."
L["SHOP_DEALS_FIXED"] = "Stop Watch to change this."
L["SHOP_DEALS_PROFIT"] = "Minimum profit"
L["SHOP_DEALS_PROFIT_HINT"] = "What a vendor pays, less the listing's price."
-- _STOPPED_PANE: the auction lists moved to a window of their own.
L["SHOP_DEALS_READY_TITLE"] = "Watch for deals"
L["SHOP_DEALS_RUNNING_TITLE"] = "Watching for deals"
L["SHOP_DEALS_NONE_TICKED"] = "Tick a category to start."
L["SHOP_DEALS_STOPPED_PANE"] = "Deals runs only inside the auction house's window."
L["SHOP_DEALS_UNREADABLE"] = "Your Watch settings could not be read. Type /reload, then try again."
-- _VENDOR_PAID's %s is the date of the player's own sale ("Nov 18"). _VENDOR_DATA: the figure comes
-- from the game's item data.
L["SHOP_DEALS_VENDOR"] = "Vendor pays"
L["SHOP_DEALS_PROFIT_ROW"] = "Profit"
L["SHOP_DEALS_VENDOR_PAID"] = "What a merchant paid you for one, %s."
L["SHOP_DEALS_VENDOR_DATA"] = "The game's own figure."
-- _COUNTS: pages read, categories read to their last page of all category reads finished, listings
-- checked with a search of their own, deals found. Give the second and third no noun: either can be
-- 1.
L["CMD_WATCH_DEALS_RUNNING"] = "Watching for deals in %d categories."
L["CMD_WATCH_DEALS_RUNNING_ONE"] = "Watching for deals in 1 category."
L["CMD_WATCH_DEALS_COUNTS"] = "Pages read: %d. Times a category was read to its last page: %d of"
    .. " %d. Possible deals checked: %d. Deals found: %d."
L["CMD_WATCH_DEALS_PASSED"] = "Items skipped: %d not loaded yet."
L["CMD_WATCH_DEALS_TOO_DEAR"] = "Deals that cost more than you have: %d."
L["CMD_WATCH_DEALS_ASKS"] = "Item-data asks: %d. Item-key reads counted: %d."
-- How long the presses took to be ready again. _LINE: the press's caption, presses, the median and
-- worst seconds, clicks while greyed, clicks the game refused. Name the presses by their captions.
L["CMD_HELP_MEANING_PRESSES"] = "how long Post, Buy next and Cancel next took to be ready again; /bbb presses reset clears the times"
L["CMD_PRESSES_LINE"] = "%s — presses: %d · ready again in %s s (median), %s s (worst) · clicks while greyed: %d · refused: %d"
L["CMD_PRESSES_LINE_UNTIMED"] = "%s — presses: %d · clicks while greyed: %d · refused: %d"
L["CMD_PRESSES_NONE"] = "No presses recorded this session."
L["CMD_PRESSES_CLEARED"] = "Press timings cleared."
-- The label stands beside a small chart: about as short as the English. _NONE is the hover of a day
-- with no figure. _APP stands under the label in the chart's place, on an item's page of a player who
-- never used the desktop app, over the press UI_DASH_STATUS_APP.
L["MARKET_LABEL_BY_DAY"] = "Market value by day"
L["MARKET_BY_DAY_NONE"] = "No price that day"
L["MARKET_BY_DAY_APP"] = "This chart needs the desktop app."
-- WoW Forever, the Leveling page's selected step: where a trainer of the profession stands, on one
-- line beside a press. TRAVEL_WHERE joins the trainer's name and the zone, both the client's own
-- words; TRAVEL_YARDS is the distance from the player in whole yards (%s the grouped number), after
-- a " · ". TRAVEL_GO is the press that hands the trip to Ferryman: one or two words, and not the word
-- the page uses for the leveling route. TRAVEL_REFUSED stands in the line's place when Ferryman did
-- not take the trip (most often over a trip the player set there): one short clause.
L["TRAVEL_WHERE"] = "%s, %s"
L["TRAVEL_YARDS"] = "%s yd"
L["TRAVEL_GO"] = "Directions"
L["TRAVEL_REFUSED"] = "Ferryman refused the trip"
-- _TEACHES: a player saw the trainer teach it. _NEAREST: only the nearest trainer, who may not. Both are
-- labels, before his name or, until the game has named him, before his zone alone. _PIN sets the game's
-- own map pin, here and on the Farm routes page: one or two words. _PIN_REFUSED: a place and its map
-- coordinates.
L["TRAVEL_TEACHES"] = "Teaches it: %s"
L["TRAVEL_NEAREST"] = "Might teach it: %s"
L["TRAVEL_PIN"] = "Map pin"
L["TRAVEL_PIN_REFUSED"] = "No map pin here: %s"
-- The same line for an item a merchant sells, there, on the Recipes tab and on hovers: the merchant
-- (%s his name, zone and distance, as above); his price ("8s") may follow after a " · ", then TRAVEL_FEW
-- where he had only a few of it, or TRAVEL_SOLD_OUT in the price's place where he had none left when one
-- of the player's characters met him. Both lower case. A line too short for TOOLTIP_MERCHANT, where he
-- has no name yet, says VENDOR_COL_MERCHANT and his zone.
L["TRAVEL_SELLS"] = "Sold by %s"
L["TRAVEL_FEW"] = "limited stock"
L["TRAVEL_SOLD_OUT"] = "sold out"
-- In that line's place where no trainer who teaches it is known: the game's city guards tell where
-- each profession's trainer stands; _SHORT is the same where the line has no room for it. The press
-- TRAVEL_MARKS stands beside it, which switches on the game's own marks of trainers on the minimap
-- (one or two words); _HINT is that press's hover, and TRAVEL_MARKED what it leaves behind: the
-- minimap shows only the trainers nearby.
L["TRAVEL_ASK"] = "Ask a city guard for a trainer"
L["TRAVEL_ASK_SHORT"] = "Ask a city guard"
L["TRAVEL_MARKS"] = "Show trainers"
L["TRAVEL_MARKS_HINT"] = "Show trainers on the minimap"
L["TRAVEL_MARKED"] = "Trainers near you now show on the minimap"
L["CRAFT_LEVEL_ALSO_HERE_ONE"] = "1 more of this route's recipes can be learned here"
L["CRAFT_LEVEL_ALSO_HERE"] = "%d more of this route's recipes can be learned here"

-- ── The Destroy page's Bags tab (Retail and WoW Forever) ──────────────────────
--
-- Tabs: keep them short.
L["DESTROY_TAB_BAGS"] = "Bags"
L["DESTROY_TAB_TASKS"] = "Task list"
L["DESTROY_TAB_TASKS_COUNT"] = "Task list (%d)"
-- Chips: keep them short. Held back: stacks only the player's own pick can break down.
L["DESTROY_VIEW_LISTED"] = "Ready (%d)"
L["DESTROY_VIEW_HELD"] = "Held back (%d)"
-- _BEST heads the one way that brings most for a held-back stack (vendor, auction or disenchant)
-- with its sum ("Auction 5g 70s"), so use no word for selling. _DISENCHANT_TIP's %s is the player's
-- minimum profit, and "bright" the figure's colour in its row.
L["DESTROY_COL_METHOD"] = "Method"
L["DESTROY_COL_AUCTION"] = "Auction"
L["DESTROY_COL_AUCTION_TIP"] = "After the auction house's cut."
L["DESTROY_COL_DISENCHANT_TIP"] = "What its materials bring on average, after the auction house's cut. It is bright only when it pays at least a fifth and %s more."
L["DESTROY_COL_BEST"] = "Best"
L["DESTROY_COL_WHY"] = "Why"
L["DESTROY_PER_CAST"] = "Per cast"
L["DESTROY_BATCH_TIP"] = "Each price covers one cast."
L["DESTROY_AVERAGE"] = "Avg. yield"
L["DESTROY_AVERAGE_TIP"] = "Average value of the materials after auction fees. Results vary."
L["DESTROY_SALE"] = "Sale"
L["DESTROY_SAMPLE"] = "Average per cast · frequency over %s casts"
L["DESTROY_LOSS"] = "Est. loss %s"
L["DESTROY_PROFIT"] = "Est. profit %s"
L["DESTROY_RECIPE_PICK"] = "Select a stack to see its recipe."
L["DESTROY_RECIPE_HAND"] = "Professions · %s uses %d per cast."
L["DESTROY_NEW_ESTIMATE"] = "Check the estimate again."
-- The game's three ways to break an item down. Short cells.
L["DESTROY_METHOD_DISENCHANT"] = "Disenchant"
L["DESTROY_METHOD_MILL"] = "Mill"
L["DESTROY_METHOD_PROSPECT"] = "Prospect"
-- _CANCEL drops a spell that waits on the cursor. As short as the English.
L["DESTROY_PRESS_DISENCHANT"] = "Disenchant next"
L["DESTROY_PRESS_CANCEL"] = "Cancel spell"
-- Bag space is BAG_SPACE_TITLE's window.
L["DESTROY_KEEP_TIP"] = "Every version of this item stays off this list and off Bag space."
-- A narrow cell that may join several with commas: keep them short. _WORN: its item level is not
-- below what is worn in a slot it fits.
L["DESTROY_WHY_RARE"] = "Rare"
L["DESTROY_WHY_EPIC"] = "Epic"
L["DESTROY_WHY_TRINKET"] = "Trinket"
L["DESTROY_WHY_USE"] = "Has a use"
L["DESTROY_WHY_EQUIP"] = "Equip effect"
L["DESTROY_WHY_ENCHANT"] = "Enchanted or gemmed"
L["DESTROY_WHY_ITEM_SET"] = "Set piece"
L["DESTROY_WHY_WORN"] = "Could be an upgrade"
-- _SHORT groups short stacks by the recipe’s minimum.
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
-- _UNKNOWN: the game did not say whether the stack was broken down. _BY_HAND's %s is the spell's
-- name, and "it" is the item.
L["DESTROY_PRESS_COMBAT"] = "In combat."
L["DESTROY_PRESS_UNKNOWN"] = "Not confirmed. Check your bags."
L["DESTROY_PRESS_CURSOR"] = "A spell is waiting on your cursor."
L["DESTROY_BY_HAND"] = "Cast %s, then click it in your bags."
-- While nothing is marked. _REST_SELL, _ALL_SELL and _ONE_SELLS: selling brings more than
-- disenchanting.
L["DESTROY_PICK"] = "Pick one to disenchant."
L["DESTROY_PICK_NO_PRICE"] = "No auction price: pick one to start."
L["DESTROY_REST_SELL"] = "The rest sell for more."
L["DESTROY_ALL_SELL"] = "These sell for more."
L["DESTROY_ONE_SELLS"] = "This sells for more."
-- Why a press did nothing: one clause each. _PRICE: the new figure, then the one shown.
L["DESTROY_STOP_CHANGED"] = "That stack changed."
L["DESTROY_STOP_LEFT_OUT"] = "No longer listed."
L["DESTROY_STOP_PRICE"] = "Its price changed: %s, was %s."
L["DESTROY_STOP_CURSOR"] = "Your cursor is holding something."
L["DESTROY_STOP_BAGS_FULL"] = "Your bags are full."
L["DESTROY_STOP_IDENTITY"] = "The game would not name that stack."
-- _ONE where the game has Disenchant alone. _OTHER_CAN stands under _TITLE and names another of the
-- player's characters.
L["DESTROY_NO_SPELL_ONE"] = "This character cannot disenchant."
L["DESTROY_NO_SPELL_ALL"] = "This character cannot disenchant, mill or prospect."
L["DESTROY_NO_SPELL_TITLE"] = "This character cannot disenchant"
L["DESTROY_OTHER_CAN"] = "%s can."
-- WoW Forever, where Disenchant is the only way to break items down.
L["DISENCHANT_NONE_TITLE"] = "Nothing to disenchant"
-- ── The item lock (Retail and WoW Forever) ────────────────────────────────────
--
-- The addon never sells, posts, mails, destroys or moves away a stack the player locked. Use the
-- word players know for "Locked" everywhere.
L["TOOLTIP_ITEM_LOCK"] = "Locked"
-- %d is the most locks kept.
L["ITEM_LOCK_CHAT_CAP"] = "%d items locked. Unlock one first."
-- The locks still hold; only an update of the addon can change them.
L["ITEM_LOCK_CHAT_READ_ONLY"] = "Locked items were saved by a newer version. Update to change them."
-- None of the locks hold.
L["ITEM_LOCK_CHAT_UNREADABLE"] = "Locked items could not be read. Lock them again."
-- "For now": it tries again at a sort a minute later, but says this once a session.
L["ITEM_LOCK_CHAT_RETURN_BREAKER"] = "Something keeps re-sorting your bags. Locked items stay where they land for now."
-- The addon stops trying for the session.
L["ITEM_LOCK_CHAT_RETURN_REFUSED"] = "The game refused to move a locked item. Locked items stay where they land."
-- Beside a refused row.
L["ITEM_LOCK_REASON"] = "Locked"
L["ITEM_LOCK_OTHER_STACK"] = "Another stack is locked."
-- The game picks which stack a post takes, so the locked one must leave the bags first.
L["ITEM_LOCK_OTHER_STACK_TIP"] = "Bank the locked stack to post the rest."
L["ITEM_LOCK_THIS_STACK"] = "This item is locked."
-- Sold in a way the addon could not stop, and still on the merchant's Buyback tab. %s is the item's
-- link.
L["ITEM_LOCK_SOLD_BUYBACK"] = "Buy back %s: it was locked."
-- The same once it can no longer be bought back.
L["ITEM_LOCK_SOLD"] = "Sold %s: it was locked."
-- The player sold an item marked Keep (BAG_SPACE_KEEP's caption). %s is its link.
L["VENDOR_KEPT_SOLD_BUYBACK"] = "Buy back %s: it's marked Keep."
L["VENDOR_KEPT_SOLD"] = "Sold %s: it's marked Keep."
-- On the game's own Sell All Junk button. "Sell all" is VENDOR_DOCK_SELL_ALL's caption.
L["ITEM_LOCK_JUNK_KEPT"] = "Sell all in BootyBayBroker skips it."
-- The player sold something the character still needs. _BUYBACK: more than one thing needs it. The
-- last: it can no longer be bought back. %s is the item's link.
L["VENDOR_NEEDED_SOLD_QUEUE"] = "Buy back %s: your craft queue needs it."
L["VENDOR_NEEDED_SOLD_ROUTE"] = "Buy back %s: your leveling route needs it."
L["VENDOR_NEEDED_SOLD_QUEST"] = "Buy back %s: a quest needs it."
L["VENDOR_NEEDED_SOLD_CRATE"] = "Buy back %s: a crate needs it."
L["VENDOR_NEEDED_SOLD_BUYBACK"] = "Buy back %s: you still need it."
L["VENDOR_NEEDED_SOLD"] = "Sold %s: you still need it."
L["UI_SETTINGS_ITEM_LOCK"] = "Locked items"
-- "Lock items" is ITEM_LOCK_MODE's caption.
L["UI_SETTINGS_ITEM_LOCK_HOW"] = "Press Lock items above, then click an item in your bags."
L["UI_SETTINGS_ITEM_LOCK_RELEASE"] = "Unlock"
-- %d may be 1.
L["UI_SETTINGS_ITEM_LOCK_RELEASE_AWAY"] = "Unlock %d not in bags"
L["UI_SETTINGS_ITEM_LOCK_RELEASE_ALL"] = "Unlock all"
-- The same presses after their first press. The press is as wide as its longer caption: keep these
-- near the English length.
L["UI_SETTINGS_ITEM_LOCK_AGAIN_ALL"] = "Press again to unlock %d"
L["UI_SETTINGS_ITEM_LOCK_AGAIN_AWAY"] = "Press again to unlock %d not in bags"
-- A narrow column. _AWAY: banked, worn, mailed or sold.
L["UI_SETTINGS_ITEM_LOCK_PLACE_BAGS"] = "Bags"
L["UI_SETTINGS_ITEM_LOCK_PLACE_AWAY"] = "Not in bags"
L["PREF_BAGS_LOCK_ENABLED"] = "Lock items in your bags"
L["PREF_BAGS_LOCK_ENABLED_HINT"] = "Applies to all your characters. While off, locked items are treated like any other. Your locks are kept."
-- "Clean Up" is the game's button that sorts the bags.
L["PREF_BAGS_LOCK_RETURN"] = "Return locked items to their slots after Clean Up"
-- The hover title of the padlock button on the game's bag window.
L["ITEM_LOCK_MODE"] = "Lock items"
-- The same hover while choosing: "here" is that button.
L["ITEM_LOCK_MODE_ON"] = "Click items to lock or unlock them. Click here when done."
-- Promise no more than this: another addon, or the player by other means, can still sell a locked
-- item. "Clean Up" is the game's button.
L["ITEM_LOCK_MODE_HINT"] = "They keep their slot after Clean Up. A mouse click won't sell them, and the addon never sells, posts or mails them."
-- "Your bag addon" is whichever addon replaces the game's bag window.
L["ITEM_LOCK_SORT_FOREIGN"] = "Your bag addon's own sort can move them, still locked."
L["ITEM_LOCK_HOVER_ONLY"] = "Your bag addon shows the padlock only under the pointer."
-- Why choosing cannot start.
L["ITEM_LOCK_MODE_COMBAT"] = "Not in combat."
L["ITEM_LOCK_MODE_MUTED"] = "Not with an auction house, mailbox or trade open."
L["ITEM_LOCK_MODE_GAMEPAD"] = "Not with the gamepad interface."
L["ITEM_LOCK_MODE_CURSOR"] = "Not with something on the cursor."
-- One chat line of at most 100 characters; "/bbb lock" is typed as written.
L["ITEM_LOCK_CHAT_MODE"] = "Click items to lock or unlock them. Type /bbb lock again when done."
L["ITEM_LOCK_DONE"] = "Done"
-- /bbb lock trace records what the game did with locked items. _ON: entries kept, then how many
-- more bag sorts (the game's Clean Up) it records in full.
L["ITEM_LOCK_TRACE_ON"] = "Lock trace is on, with %d entries kept. It will record the next %d bag sorts."
L["ITEM_LOCK_TRACE_OFF"] = "Lock trace is off, with %d entries kept."
L["ITEM_LOCK_TRACE_PAUSED"] = "Lock trace is paused while the item lock is off, with %d entries kept."
-- At most 100 characters.
L["ITEM_LOCK_TRACE_READ_ONLY"] = "The lock trace was saved by a newer version and stays as it is."
-- Lower case, like every help meaning.
L["CMD_HELP_MEANING_LOCK"] = "click items to lock or unlock them; type it again when done"
-- %s is a material: the game picks which stacks a craft uses, so a locked one stops the press. Keep
-- it short.
L["CRAFT_LOCKED_ITEM"] = "Locked: %s"
-- "The game's own window" is the profession window, where the player crafts by hand.
L["CRAFT_LOCKED_TIP"] = "Unlock it, or craft in the game's own window."
-- A fragment after a badge's word ("Blocked · locked"), lower case.
L["LOGISTICS_REASON_LOCKED"] = "locked"
-- %s is an attached item that may hold units of a locked one.
L["MAIL_SEND_BLOCK_LOCKED_ITEM"] = "Locked: %s"
L["CMD_REALM_FORGOTTEN"] = "This character's realm record is cleared."
-- ── What the addon knows of the realm and character ───────────────────────────
--
-- Sales, invoices and gold are still kept in the game: only sync stops, in the Dashboard's word for
-- it. _UNRESOLVED and _PARTIAL pauses end without a step of the player's.
L["IDENTITY_CHAT_UNRESOLVED"] = "Prices and sync are paused until the game names your realm."
L["IDENTITY_CHAT_UNCONFIRMED"] = "Your realm cannot be confirmed, so sync is paused."
L["IDENTITY_CHAT_PARTIAL"] = "Sync is paused until the game gives your character's details."
-- The missing detail (region or faction) keeps prices away too.
L["IDENTITY_CHAT_PARTIAL_PRICES"] = "Prices and sync are paused until the game gives your"
    .. " character's details."
-- An install without the desktop app syncs nothing, so only prices are named.
L["IDENTITY_CHAT_UNRESOLVED_STANDALONE"] = "Prices are paused until the game names your realm."
L["IDENTITY_CHAT_PARTIAL_PRICES_STANDALONE"] = "Prices are paused until the game gives your"
    .. " character's details."
-- %s is a version ("0.77.0") that the desktop app installed while the game ran.
L["NOTICE_ADDON_ON_DISK"] = "Version %s is installed. Type /reload to load it."
-- An addon manager put the packaged AppData.lua over the desktop app's own. The app may be running
-- already, so the player waits for its next sync.
L["NOTICE_APPDATA_REPLACED"] = "The desktop app's settings file was replaced. Open the app; /reload"
    .. " after its next sync."
-- The version now running ("0.98.0"), then a link: UI_SETTINGS_NEWS in square brackets.
L["NOTICE_UPDATED"] = "Updated to %s. %s"
-- /bbb status's first line, in the words of the chat lines above.
L["CMD_STATUS_VERDICT_IDENTITY"] = "Prices and sync are paused until the game names your realm."
L["CMD_STATUS_VERDICT_IDENTITY_UNCONFIRMED"] = "Your realm cannot be confirmed, so sync is"
    .. " paused until it is confirmed."
-- %s lists the missing parts, from IDENTITY_PART_*.
L["CMD_STATUS_VERDICT_IDENTITY_PARTIAL"] = "Sync is paused until the game gives the rest of your"
    .. " character's details (%s)."
L["CMD_STATUS_VERDICT_IDENTITY_PARTIAL_PRICES"] = "Prices and sync are paused until the game gives"
    .. " the rest of your character's details (%s)."
-- The same on an install without the desktop app, which syncs nothing.
L["CMD_STATUS_VERDICT_IDENTITY_STANDALONE"] = "Prices are paused until the game names your realm."
L["CMD_STATUS_VERDICT_IDENTITY_PARTIAL_PRICES_STANDALONE"] = "Prices are paused until the game"
    .. " gives the rest of your character's details (%s)."
L["IDENTITY_PART_REALM"] = "realm"
L["IDENTITY_PART_REGION"] = "region"
L["IDENTITY_PART_FACTION"] = "faction"
L["IDENTITY_PART_NAME"] = "name"
-- In place of the realm's name inside a sentence.
L["STATUS_REALM_UNKNOWN"] = "realm unknown"
-- The same where the player's own scan prices a realm not known by name.
L["STATUS_REALM_HERE"] = "this realm"
-- The same where it stands first in a status row.
L["STATUS_REALM_HERE_ROW"] = "this realm"
-- Addon version, then game version.
L["CMD_STATUS_IDENTITY_NO_REALM"] = "v%s · %s · realm unknown"
-- Short facts with no full stop.
L["STATUS_COLLECTION_REALM_UNREADABLE"] = "Realm not read yet: sync is paused"
L["STATUS_COLLECTION_REALM_UNCONFIRMED"] = "Realm not confirmed: sync is paused"
L["STATUS_COLLECTION_IDENTITY"] = "Character details not read yet: sync is paused"
L["UI_DASH_STATUS_IDENTITY_REALM"] = "Realm"
L["UI_DASH_STATUS_IDENTITY_CHARACTER"] = "Character"
L["UI_DASH_STATUS_IDENTITY_UNREADABLE"] = "Unreadable"
L["UI_DASH_STATUS_IDENTITY_UNCONFIRMED"] = "Unconfirmed"
L["UI_DASH_STATUS_IDENTITY_PARTLY"] = "Partly read"
L["UI_DASH_IDENTITY_TIP_MISSING"] = "Unreadable"
L["UI_DASH_IDENTITY_TIP_SINCE"] = "Since"
-- While the realm is not known; each _PARTLY or _PARTIAL twin where only the region or faction is
-- missing.
L["UI_DASH_STATUS_REALM_UNKNOWN"] = "Realm unknown"
L["UI_DASH_STATUS_CHARACTER_PARTLY"] = "Character partly read"
L["UI_DASH_VALUE_IDENTITY"] = "No prices: realm not read yet"
L["UI_DASH_VALUE_IDENTITY_PARTLY"] = "No prices: character details not read yet"
L["CRAFT_NO_PRICES_IDENTITY"] = "No prices load until the game names this character's realm."
L["CRAFT_NO_PRICES_IDENTITY_PARTIAL"] = "No prices until the game gives this character's full"
    .. " details."
-- UI_LEDGER_KIND_RECOVERED marks a row's kind (%s) as rebuilt; UI_LEDGER_RECOVERED_HOVER explains
-- the star.
L["SCANMSG_IDENTITY_NOT_ASKED"] = "Not scanned: realm or faction could not be read."
L["UI_LEDGER_KIND_RECOVERED"] = "%s*"
L["UI_LEDGER_RECOVERED_HOVER"] = "Rebuilt from the mail history."
L["UI_LEDGER_PRICE_NOT_RECORDED"] = "Price not recorded."

-- ── The Ledger's Holdings and Bought views (UI/ViewHoldings.lua; Retail and WoW Forever) ──
-- The two chips beside the ranges: everything every character holds, and what this one bought at
-- auction and still holds (UI_LEDGER_KIND_SALE_BUYER's word).
L["UI_LEDGER_HOLDINGS"] = "Holdings"
L["UI_LEDGER_BOUGHT"] = "Bought"
-- How many of an item are held: a column head of both.
L["UI_LEDGER_COL_HELD"] = "Held"
-- Bought's four other column heads (Item is the shared catalog's) and its strip's two other
-- captions (Invested is the column's word): each short for its column.
L["UI_LEDGER_COL_AVG_COST"] = "Avg cost"
L["UI_LEDGER_COL_INVESTED"] = "Invested"
L["UI_LEDGER_COL_NOW"] = "Now"
L["UI_LEDGER_COL_GAIN"] = "Gain"
L["UI_LEDGER_SUM_WORTH"] = "Worth now"
L["UI_LEDGER_SUM_REALISED"] = "Realised"
-- Units held beyond the purchases on record. Invested and Gain leave them out.
L["UI_LEDGER_HOLD_UNCOSTED"] = "Held with no cost on record: %d"
-- Items that both Invested and Worth now leave out, so that the two compare the same items.
L["UI_LEDGER_HOLD_UNPRICED"] = "%d items with no price are left out"
L["UI_LEDGER_HOLD_UNPRICED_ONE"] = "%d item with no price is left out"
L["UI_LEDGER_HOLD_NO_GAIN"] = "%d items with no gain shown are left out"
L["UI_LEDGER_HOLD_NO_GAIN_ONE"] = "%d item with no gain shown is left out"
-- Units used, traded or sold with no record. They still count in the average cost.
L["UI_LEDGER_HOLD_UNRECORDED"] = "There is no record of where %d of these went."
-- %s is the price's age.
L["UI_LEDGER_HOLD_OLDEST"] = "Oldest price: %s"
-- WoW Forever: the row does not know which version of the item is held, so it shows no price.
L["UI_LEDGER_HOLD_VERSIONS"] = "Each version has its own price."
-- The Realised tile's hover: the gain on goods bought at the auction house that were sold since. Loot, crafts
-- and goods bought from merchants are not in it; the Profit view counts everything.
L["UI_LEDGER_HOLD_EARNED"] = "What you earned by selling goods you bought at auction."
-- The empty states: Holdings' title, and what fills Bought.
L["UI_LEDGER_HOLD_EMPTY_TITLE"] = "No holdings yet"
L["UI_LEDGER_HOLD_EMPTY"] = "Items you bought at auction show here while they are in your bags or bank."
-- Under either list before the bank was ever read: what it holds is not counted yet.
L["UI_LEDGER_HOLD_BANK"] = "Bank not counted yet: open it once."
-- Holdings (Holdings.lua). _COL_WHERE heads who holds an item and where ("Bankalt 40 · your bank
-- 28", or "your bank" alone, so _YOUR_* stand with and without a count after them), _COL_WORTH what
-- all of it is worth together, on the Dashboard's Top items too while its chart shows the item value;
-- _SUM is the whole list's, at the right end of the title line (%s coins).
L["UI_HOLDINGS_COL_WHERE"] = "Where"
L["UI_HOLDINGS_COL_WORTH"] = "Worth"
L["UI_HOLDINGS_SUM"] = "Worth %s"
L["UI_HOLDINGS_YOUR_BAGS"] = "your bags"
L["UI_HOLDINGS_YOUR_BANK"] = "your bank"
L["UI_HOLDINGS_YOUR_MAILBOX"] = "your mailbox"
L["UI_HOLDINGS_YOUR_AUCTIONS"] = "your auctions"
-- A row's hover: how many of the held are soulbound (%s, a grouped number), with what they count for
-- at the right; and, for an item that comes in variants, that its price is not this one's own.
L["UI_HOLDINGS_SOULBOUND"] = "%s soulbound"
L["UI_HOLDINGS_ANY_VERSION"] = "The price is for any variant."
L["UI_HOLDINGS_EMPTY"] = "Play a character once, and what it holds shows here."
-- UI_LEDGER_HOLD_BANK for other characters: %s their names, "Bankalt, Mirabelle".
L["HOLDINGS_BANK_UNREAD"] = "Bank not counted yet on %s: open it once."
-- "/bbb find linen" in chat: a line an item found, _ROW its name, then who holds it, joined by " · "
-- ("Linen Cloth: 40 on Bankalt · 28 in your bank"; TOOLTIP_WHO_HOLDS and _BANK, and here the other
-- places of the one playing, %s the count). _NONE: %s the words as typed; while names are still
-- loading MARKET_NO_MATCH_LOADING answers in its place, and where nothing could be read
-- CMD_DASHBOARD_ITEMS_UNREADABLE. _HOW answers the bare command.
L["CMD_FIND_ROW"] = "%s: %s"
L["CMD_FIND_BAGS"] = "%s in your bags"
L["CMD_FIND_MAIL"] = "%s in your mailbox"
L["CMD_FIND_AUCTIONS"] = "%s in your auctions"
L["CMD_FIND_NONE"] = "Nobody has %s."
L["CMD_FIND_HOW"] = "Type /bbb find and the name of an item."
-- What /bbb find is for, on its row of /bbb help all; put a word an item's name holds in your
-- language in place of "linen".
L["CMD_HELP_MEANING_FIND"] = "which of your characters hold an item: /bbb find linen"

-- ── Farm routes (WoW Forever) ─────────────────────────────────────────────────
--
-- A route is a mining loop ridden on a mount; a farm is a place.
L["UI_NAV_FARM_ROUTES"] = "Farm routes"
L["RF_MIXED"] = "Herbs and ore"
L["RF_SKIN"] = "Skinning"
L["RF_FISH"] = "Fishing"
L["RF_DUNGEON"] = "Solo dungeon"
L["RF_RAID"] = "Solo raid"
L["RF_DAILY"] = "Daily reset"
L["RF_WEEKLY"] = "Weekly reset"
L["RF_REPEAT"] = "Repeatable"
L["RF_ALL_SKILL"] = "All skills"
L["RF_ALL_TOOL"] = "All tools"
L["RF_NONE"] = "No tool"
L["RF_EXPANSION"] = "Expansion %d"
L["RF_DIFFICULTY"] = "Difficulty %d"
L["RF_SAMPLE"] = "%d runs on %d days"
L["RF_REGION"] = "Region"
L["RF_RUN"] = "Gold per run"
L["RF_RUNS"] = "Runs"
L["RF_MIDDLE"] = "Middle 50%"
L["RF_NET"] = "Estimates after auction fees."
L["RF_PIN"] = "Pin %d/%d"
L["RF_NO_MAP"] = "This map could not be opened."
L["RF_LOOP"] = "Loop · %s"
L["RF_FLY"] = "%s flying"
L["RF_CLEAR"] = "%s per run"
L["RF_PARTIAL"] = "Partial estimate"
L["RF_STAMP"] = "Estimates updated %s"
L["RF_MAP"] = "Open map"
L["RF_PIN_HINT"] = "Moves your map pin to this spot, then selects the next one."
L["RF_HINT"] = "Compare gold per hour or per solo run."
L["RF_SWITCH"] = "Show or hide farm routes with /bbb farms on or off"
L["UI_NAV_HINT_FARM_ROUTES"] = "Farms and mining routes, ranked by gold an active hour."
-- _NAME: the zone, then the minutes of a lap. _SPOTS tells two routes of one zone and length apart.
-- _LINE: a route's words, then its centre in map percent.
L["FARM_ROUTE_NAME"] = "%s · %d-min route"
L["FARM_ROUTE_MINUTES"] = "%d-min route"
L["FARM_ROUTE_SPOTS"] = "%d spots"
L["FARM_ROUTE_LINE"] = "%s · around %d, %d"
-- A route's figure is the best case, with no one else mining there. FARMS_UP_TO_LEAD is
-- FARMS_UP_TO's words alone, in front of a figure.
L["FARMS_UP_TO"] = "Up to %s"
L["FARMS_UP_TO_LEAD"] = "Up to"
L["FARM_ROUTE_GOLD_TIP"] = "What you earn if no one else mines this route, at your prices."
L["FARM_ROUTE_MEASURED"] = "Players mining in %s make about %s an active hour."
L["FARM_ROUTE_UNMEASURED"] = "No mining measured in %s."
-- A route's press, and a mining farm's whose zone has a route: ride it, or stop the one ridden or
-- led to (the Now line's press too).
L["FARM_ROUTE_RIDE"] = "Ride"
L["FARM_ROUTE_STOP"] = "Stop"
-- Follow the route's name and a dot: why the arrow is not leading. One lower-case clause each.
L["FARM_ROUTE_WAIT_FAR"] = "too far from the route"
L["FARM_ROUTE_WAIT_POSITION"] = "waiting for your position"
L["FARM_ROUTE_WAIT_DEAD"] = "paused while dead"
L["FARM_ROUTE_WAIT_TAXI"] = "paused while flying"
L["FARM_ROUTE_WAIT_INSTANCE"] = "paused in an instance"
L["FARM_ROUTE_WAIT_HELD"] = "another addon holds the arrow"
L["FARM_ROUTE_WAIT_REFUSED"] = "no way back to the route"
-- The same where the game gives the addon no timer or clock; Ride then starts nothing.
L["FARM_ROUTE_NO_TIMER"] = "the game gave no timer"
L["FARM_ROUTE_NO_CLOCK"] = "the game gave no clock"
-- Why routes are hidden. "Ferryman" is an addon's name. _VERSION names no step, since the player
-- can do nothing. Keep them short.
L["FARM_ROUTE_WITHHELD_MISSING"] = "Routes need Ferryman. Install it from the desktop app, then /reload."
L["FARM_ROUTE_WITHHELD_OFF"] = "Routes need Ferryman. Turn it on in the AddOns list, then /reload."
L["FARM_ROUTE_WITHHELD_OLD"] = "Routes need a newer Ferryman. Update it in the desktop app, then /reload."
L["FARM_ROUTE_WITHHELD_VERSION"] = "Routes made for another Ferryman version are hidden."
L["FARM_ROUTE_WITHHELD_DATA"] = "Routes wait for fresh farm data. Open the desktop app, then /reload."
-- What a lap's time counts.
L["FARM_ROUTE_LAP_TIP"] = "Riding, mining and fights included."
L["FARM_ROUTE_STRIP_BARE"] = "Riding %s"
-- The line beside the page's title. _WAIT: the ride's words, then why it waits. _YOURS: the ride's
-- words, then FARMS_KPI_LOOTED's or FARMS_KPI_YOURS's.
L["FARMS_NOW_LEADING"] = "Leading you to %s"
L["FARMS_NOW_AT"] = "At %s"
L["FARMS_NOW_ENDED"] = "Trip ended: %s"
L["FARMS_NOW_FAILED"] = "Trip failed: %s"
L["FARMS_NOW_WAIT"] = "%s · %s"
L["FARMS_NOW_YOURS"] = "%s · %s"
L["FARMS_NOW_ROW_TIP"] = "Select it in the list."
-- Lower case; "/bbb route stop" is typed as written.
L["CMD_HELP_MEANING_ROUTE"] = "the farms that pay you best an active hour; /bbb route stop ends a ride or a trip"
-- /bbb route stop's answers.
L["CMD_ROUTE_STOPPED"] = "Farm route stopped."
L["CMD_ROUTE_TRIP_STOPPED"] = "Trip stopped."
L["CMD_ROUTE_IDLE"] = "No farm route or trip is running."
-- Lower case; the commands are typed as written.
L["CMD_HELP_MEANING_FARMS"] = "show or hide farm routes and chests; /bbb farms on or off sets it"
L["CMD_FARMS_ON"] = "Farms on."
L["CMD_FARMS_OFF"] = "Farms off."
L["CMD_MINIMAP_ON"] = "Minimap button shown."
L["CMD_MINIMAP_OFF"] = "Minimap button hidden."
-- %s lists game functions that gave no usable answer, each with its state in brackets. Their names
-- stay as they are.
L["FARMS_STATUS_UNREAD"] = "Farm routes: not read %s"
-- A game build's number, then the functions whose answer differs from that build's.
L["FARMS_STATUS_CHANGED"] = "Changed since build %s: %s"
-- /bbb status: which part of the farm data, then which copy is in use. Days are written YYYY-MM-DD.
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
-- The day is that of the data the routes were made from, not of the delivery.
L["CMD_STATUS_FARM_ROUTES_DELIVERED"] = "%d delivered, from data of %s"
-- A row, then lines left out as unreadable, or a code for why a delivered copy was refused. _HELD:
-- that part is switched off; do not mention the off list, which the player never sees by name.
L["CMD_STATUS_FARM_DROPPED"] = "%s · dropped: %d"
L["CMD_STATUS_FARM_REFUSED"] = "%s · refused: %s"
L["CMD_STATUS_FARM_HELD"] = "Farm %s: switched off"
-- The same row for the shared list of trainers and vendors, which is no farm data.
L["CMD_STATUS_FARM_SERVICES"] = "Trainers and vendors: %s"
L["FARMS_KIND_ALL"] = "All"
L["FARMS_KIND_KILLS"] = "Kills"
L["FARMS_KIND_MINING"] = "Mining"
L["FARMS_KIND_HERBALISM"] = "Herbalism"
L["FARMS_KIND_DUNGEONS"] = "Dungeons"
L["FARMS_ZONE_ALL"] = "All zones"
-- As short as the bar's room at the smallest window; its hover says what it hides.
L["FARMS_FITS"] = "Fits me"
L["FARMS_FITS_TIP"] = "Hides farms above your level, skill or class."
-- The stamp line under the title: how many rows the list shows (FARMS_STAMP_ROWS alone, %d), or
-- FARMS_STAMP_SHOWN, the same after other words (%s): the item the list is held to, by its name, or
-- that only what a vendor pays and the coin count, or which of the realm, region and faction the
-- game did not answer (%s those words, joined). FARMS_STAMP_THEN joins two of those, and puts the
-- warning that the character is not read last. How many farms and routes are listed stands on its
-- hover, the two counts joined by FARMS_STAMP_BOTH. FARMS_STAMP_OLDEST is a hover's line, on the
-- stamp, a row and a figure: the age of the oldest price behind what it dates (%s, "22 m ago").
L["FARMS_STAMP_ONE"] = "1 farm"
L["FARMS_STAMP_COUNT"] = "%d farms"
L["FARMS_STAMP_ONE_ROUTE"] = "1 route"
L["FARMS_STAMP_ROUTES"] = "%d routes"
L["FARMS_STAMP_BOTH"] = "%s, %s"
L["FARMS_STAMP_OLDEST"] = "Oldest price: %s"
L["FARMS_STAMP_VENDOR"] = "Vendor value only"
L["FARMS_STAMP_UNREAD"] = "Vendor value only: %s not read"
L["FARMS_STAMP_SHOWN"] = "%s · %d shown"
L["FARMS_STAMP_ROWS"] = "%d shown"
L["FARMS_STAMP_THEN"] = "%s · %s"
L["FARMS_MISSING_REALM"] = "realm"
L["FARMS_MISSING_REGION"] = "region"
L["FARMS_MISSING_FACTION"] = "faction"
L["FARMS_MISSING_LEVEL"] = "level"
L["FARMS_AND"] = "%s and %s"
-- _TABLE's %s is a short date ("Nov 21"). _FOR: the realm as the game names it, then the faction.
L["FARMS_STAMP_TABLE"] = "Measured to %s"
L["FARMS_STAMP_FOR"] = "Prices for %s, %s"
L["FARMS_FACTION_ALLIANCE"] = "Alliance"
L["FARMS_FACTION_HORDE"] = "Horde"
-- The game does not say the level, faction or a profession, so every farm is listed. The hover's %s
-- names what.
L["FARMS_FIT_UNKNOWN"] = "Cannot read your character"
L["FARMS_FIT_UNKNOWN_TIP"] = "Not read: %s."
-- Column heads. "Main drop" is the item the farm is worked for. _GOLD_RUNS stands over dungeons alone,
-- whose hour has its resets in it.
L["FARMS_COL_FARM"] = "Farm"
L["FARMS_COL_LEAD"] = "Main drop"
L["FARMS_COL_NEEDS"] = "Needs"
L["FARMS_COL_GOLD"] = "Gold an active hour"
L["FARMS_COL_GOLD_RUNS"] = "Gold an hour"
L["FARMS_COL_GOLD_TIP"] = "Valued at your prices. A route's figure assumes no one else mines it."
-- _NAME: the zone, then the creature killed most, or the main drop or FARMS_LEAD_COIN until the
-- game has named it; in the kill area's hover, a creature, then its share of the kills. _BAND adds
-- a level band, and _COORDS the centre in map percent, where names would repeat. _PICK stands
-- beside the kill farm's "Kills": one or two words.
L["FARMS_NAME"] = "%s · %s"
L["FARMS_NAME_BAND"] = "%s (%s)"
L["FARMS_NAME_COORDS"] = "%s · %d, %d"
L["FARMS_NAME_PICK"] = "Pickpocketing"
L["FARMS_BAND"] = "%d–%d"
-- Under the selected kill area's name, where the game names none of its creatures or they do not
-- fit the character, else on that line's hover: their level band (%s).
L["FARMS_LEVELS"] = "Levels %s"
L["FARMS_LEAD_COIN"] = "Coin, vendor goods"
L["FARMS_ZONE_UNREAD"] = "Unnamed zone"
L["FARMS_ITEM_UNREAD"] = "Item %d"
-- An estimate, rounded to two significant figures.
L["FARMS_ABOUT"] = "About %s"
-- A row's hover under its name: up to three drops, each its name (%s) and how many an active
-- hour (%s), on a dungeon row how many an hour with its resets (FARMS_DROP_LINE_RUNS, in
-- FARMS_HERO_HOUR_RUNS's words), then what the row's figure is and its oldest price
-- (FARMS_STAMP_OLDEST), then the clause of each mark it wears: the glyph tinted over elite
-- creatures, and after the figure "?" (FARMS_MARK_UNPRICED_TIP) or "~" (FARMS_THIN_LOWERED).
L["FARMS_DROP_LINE"] = "%s · %s an active hour"
L["FARMS_DROP_LINE_RUNS"] = "%s · %s an hour, resets included"
L["FARMS_KIND_FARM_TIP"] = "What players earn here, at your prices."
L["FARMS_DUNGEON_TIP"] = "Measured from players who farm it alone. Your class may not manage it."
L["FARMS_DUNGEON_PICK_TIP"] = "Measured from players who farm it alone."
L["FARMS_MARK_ELITE_TIP"] = "Elite creatures."
L["FARMS_MARK_UNPRICED_TIP"] = "Some drops have no price here."
-- Why a farm does not fit the character.
L["FARMS_UNFIT_LEVEL_TIP"] = "Above your level."
L["FARMS_UNFIT_ELITE_TIP"] = "Elite creatures too strong for your level."
L["FARMS_UNFIT_FACTION_TIP"] = "Your faction cannot fight here."
L["FARMS_UNFIT_PROFESSION_TIP"] = "You have not learned this profession."
L["FARMS_UNFIT_SKILL_TIP"] = "Needs more skill than you have."
L["FARMS_UNFIT_ROGUE_TIP"] = "Pickpocketing needs a Rogue."
L["FARMS_UNFIT_UNREAD_TIP"] = "Your level or class could not be read."
-- The farm still fits; this is only a warning.
L["FARMS_DANGER_TIP"] = "Creatures here are above your level."
-- The list's own states, where no row shows: one sentence each, with no title over it, and
-- where a filter hid every row the one press that shows them again ("Fits me" off; every kind
-- and every zone). FARMS_SHOW_ALL is also the hover of the small cross after the item a list is
-- held to, which lists every farm again.
L["FARMS_NO_FARMS"] = "No farm data."
L["FARMS_NO_FIT"] = "No farm fits this character."
L["FARMS_SHOW_ALL_FARMS"] = "Show all farms"
L["FARMS_NO_MATCH"] = "Nothing matches these filters."
L["FARMS_SHOW_ALL"] = "Show all"
L["FARMS_SWITCHED_OFF"] = "Farms are off."
L["FARMS_TURN_ON"] = "Turn on"
-- The pane under the list, the selected row alone. Its head band: the figure (FARMS_ABOUT's
-- coins) and after it, small, FARMS_HERO_HOUR and how old its oldest price is; under the name, up to
-- two more creatures of a kill area, or its level band, and how far it lies, joined by FARMS_FACTS.
-- FARMS_THIN_LOWERED is the figure's hover where few runs lowered it (%d the percent; "%%" is one
-- percent sign).
L["FARMS_HERO_HOUR"] = "an active hour"
L["FARMS_HERO_HOUR_RUNS"] = "an hour, resets included"
L["FARMS_FACTS"] = "%s · %s"
L["FARMS_GOLD_TIP"] = "What players earn here, at your prices."
L["FARMS_BOUND_ENCHANTING_TIP"] = "Bound drops count at disenchant value."
L["FARMS_BOUND_VENDOR_TIP"] = "Bound drops count at vendor price."
L["FARMS_THIN_LOWERED"] = "Few runs: lowered %d%%."
-- Where, under the name that says the zone: how far it is (TRAVEL_YARDS), or, for a farm the player
-- would have to sail or fly to, FARMS_PLACE_FAR; where the game does not say where the player is, and
-- on the hover, FARMS_WHERE, the centre in whole map percent, across and down.
L["FARMS_WHERE"] = "Around %d, %d"
L["FARMS_PLACE_FAR"] = "On another continent"
-- The press in the head band that hands the travel addon a trip to the farm's centre, offered
-- while the player is away from it: one or two words. FARMS_TRIP_REFUSED is the Now line where
-- the travel addon did not take a trip to the row named (%s): one short clause, the press that
-- tries again beside it. FARMS_NOW_PINNED is that line where the game's map pin was set on the row
-- named (%s) and the map could not be opened on it, in a fight above all: one short clause.
L["FARMS_DIRECTIONS"] = "Directions"
-- Its hover, Ride's and Map pin's (TRAVEL_PIN): what each press does, in a few words. The player has
-- one map pin in the game, and it moves.
L["FARMS_DIRECTIONS_TIP"] = "The arrow leads you to this farm."
L["FARM_ROUTE_RIDE_TIP"] = "The arrow leads you round this route."
L["FARMS_PIN_TIP"] = "Puts your map pin on this farm."
L["FARMS_TRIP_REFUSED"] = "Trip refused: %s"
L["FARMS_NOW_PINNED"] = "Map pin set: %s"
-- The named route can no longer be read and has left the list.
L["FARM_ROUTE_GONE"] = "Route not available: %s"
-- Short labels, each over a value. _NEEDS_SKILL: a profession, then its skill.
L["FARMS_DETAIL_EACH_KILL"] = "Each looted kill"
L["FARMS_DETAIL_EACH_PICK"] = "Each pickpocket"
L["FARMS_DETAIL_EACH_NODE"] = "Each node visit"
L["FARMS_KPI_KILLS"] = "Kills an active hour"
L["FARMS_KPI_KILLS_RUNS"] = "Kills an hour"
L["FARMS_KPI_PICKS"] = "Pickpockets an hour"
L["FARMS_KPI_NODES"] = "Nodes an active hour"
L["FARMS_KPI_ABOUT"] = "About %d"
-- The hover of the hourly pace: which pauses still count as active time.
L["FARMS_PACE_KILL_TIP"] = "Gaps of up to 5 minutes between kills count as active time."
L["FARMS_PACE_NODE_TIP"] = "Gaps of up to 15 minutes between nodes count as active time."
L["FARMS_PACE_RUN_TIP"] = "The hour includes runs, resets and breaks of up to 20 minutes."
L["FARMS_KPI_NEEDS"] = "Needs"
L["FARMS_NEEDS_SKILL"] = "%s %d"
L["FARMS_NEEDS_LEVEL"] = "Level %d"
L["FARMS_NEEDS_LEVEL_ROGUE"] = "Level %d, Rogue"
L["FARMS_NEEDS_UNKNOWN_TIP"] = "Some nodes have no known skill."
L["FARMS_KPI_CHESTS"] = "Chests nearby"
-- _LAP_VALUE: a lap's minutes, then its spots.
L["FARM_ROUTE_KPI_LAP"] = "A lap"
L["FARM_ROUTE_LAP_VALUE"] = "%d min · %d spots"
L["FARM_ROUTE_LAP_SECONDS"] = "%d s · %d spots"
L["FARM_ROUTE_KPI_CHESTS"] = "Chests along it"
-- What the player looted on the row's map: the money, then the active minutes.
L["FARMS_KPI_SESSION"] = "This session"
L["FARMS_KPI_LOOTED"] = "Looted %s · %d min"
L["FARMS_KPI_YOURS"] = "Yours %s an active hour"
L["FARMS_YOURS_TIP"] = "Your loot here this session at your prices; waits over 15 minutes left out."
L["FARMS_YOURS_TIP_KILL"] = "Your loot here this session at your prices; waits over 5 minutes left out."
-- Before the first loot of a session: what this character made on the last run it finished in the zone of
-- the farm shown (at any farm of it), in FARMS_KPI_LOOTED's or FARMS_KPI_YOURS's words under this label,
-- which has the word the loot window's list of finished runs has (LOOT_SESSION_LAST_RUNS). On its
-- hover: its active minutes (%d) and when it ended (%s, "2 d ago").
L["FARMS_KPI_LAST"] = "Last run in this zone"
L["FARMS_LAST_TIP"] = "%d active minutes, %s, at that day's prices."
-- What the figure is made of. _SOURCE_* fragments stand beside ages, so lower case. _DISENCHANT: a
-- bound drop counted at the material it breaks down into. _ROW_OTHER: the drops that got no row of
-- their own. FARMS_COL_COUNT also heads the farm list's own column while it is held to one item, with
-- _COUNT_TIP_ROUTES on its hover while a route is listed, _COUNT_TIP_RUNS over dungeons alone and
-- _COUNT_TIP_MIXED over dungeons and other farms.
L["FARMS_COL_COUNT"] = "Count"
L["FARMS_COL_COUNT_TIP"] = "How many an active hour."
L["FARMS_COL_COUNT_TIP_ROUTES"] = "How many an active hour. A route's count assumes no one else mines it."
L["FARMS_COL_COUNT_TIP_RUNS"] = "How many an hour, resets included."
L["FARMS_COL_COUNT_TIP_MIXED"] = "How many an hour."
L["FARMS_COL_ITEM_GOLD"] = "Gold"
L["FARMS_COL_ITEM_GOLD_TIP"] = "Count times each."
L["FARMS_SOURCE_VENDOR"] = "vendor"
L["FARMS_SOURCE_DISENCHANT"] = "disenchanted: %s"
L["FARMS_SOURCE_OTHER"] = "%s · %s"
L["FARMS_ROW_COIN"] = "Coin"
L["FARMS_ROW_GOODS"] = "Vendor goods"
L["FARMS_ROW_OTHER"] = "%d more drops"
-- A drop, then its price's source and age.
L["FARMS_ROW_OTHER_LINE"] = "%s · %s"
-- One in %d kills or visits; what a vendor pays.
L["FARMS_RARE_DROPS"] = "Rare drops"
L["FARMS_RARE_ODDS"] = "1 in %d"
L["FARMS_RARE_VENDOR"] = "Vendor %s"
L["FARMS_ROUTES_IN"] = "Routes in %s"

-- ── Farming in Settings (WoW Forever) ─────────────────────────────────────────
L["PREF_GROUP_FARMING"] = "Farming"
-- The switch of the travel addon (Ferryman). Off, its map buttons and trips leave the game.
L["PREF_TRAVEL_LABEL"] = "Travel planner"
L["PREF_TRAVEL"] = "Plan trips anywhere"
-- The switch for the Farm routes page and the chest marks together. Its words add only what the
-- label does not say.
L["PREF_FARMS_LABEL"] = "Farms"
L["PREF_FARMS"] = "Routes and chests"
L["PREF_CHESTS_LABEL"] = "Chests"
L["PREF_CHESTS"] = "On the map"
-- A chest moves among several places, so a mark promises none.
L["PREF_CHESTS_HINT"] = "Places where players have found chests; one is not always there."
-- Footlockers and strongboxes that only a character who picks locks can open. In the map's menu the
-- label stands alone.
L["PREF_CHESTS_LOCKED_LABEL"] = "Locked chests"
L["PREF_CHESTS_LOCKED"] = "Show them too"

-- ── What the character still needs (Retail and WoW Forever) ───────────────────
--
-- Over a stack that is kept from sale. The last %s is how many are needed, those carried included;
-- the first is the route's profession.
L["TOOLTIP_KEEP_ROUTE"] = "%s route needs %s"
-- Routes of more than one profession.
L["TOOLTIP_KEEP_ROUTES"] = "Leveling routes need %s"
-- Crafts on the Crafting section's Queue tab.
L["TOOLTIP_KEEP_QUEUE"] = "Craft queue needs %s"
L["TOOLTIP_KEEP_QUEST"] = "Quest needs %s"
-- A Waylaid Crate in the bags.
L["TOOLTIP_KEEP_CRATE"] = "Crate needs %s"
-- More than one of these.
L["TOOLTIP_KEEP_ANY"] = "You need %s"
-- The same over a merchant's goods: how many are still to buy.
L["TOOLTIP_BUY_ROUTE"] = "%s route needs %s more"
L["TOOLTIP_BUY_ROUTES"] = "Leveling routes need %s more"
L["TOOLTIP_BUY_QUEUE"] = "Craft queue needs %s more"
L["TOOLTIP_BUY_QUEST"] = "Quest needs %s more"
L["TOOLTIP_BUY_CRATE"] = "Crate needs %s more"
L["TOOLTIP_BUY_ANY"] = "You need %s more"
L["PREF_LEVELING_KEEP_LABEL"] = "Leveling"
-- Keeps what the character still needs off every list that sells.
L["PREF_LEVELING_KEEP"] = "Keep needed items"
-- Its hover on WoW Forever, then on Retail, which has no leveling routes.
L["PREF_LEVELING_KEEP_HINT"] = "Only extras are offered for sale, never what your leveling routes, craft queue, quests or crates need."
L["PREF_NEEDS_KEEP_HINT"] = "Only extras are offered for sale, never what your craft queue or quests need."
-- Stacks a list leaves out because the character still needs them.
L["BAG_SPACE_OUT_ROUTE"] = "%d you still need"
L["DESTROY_OUT_ROUTE"] = "%d you still need"
-- ── /bbb errors (ErrorReport.lua) ───────────────────────────────────────────
-- The command opens a box with a report the player copies and sends us, and says one line in chat:
-- how many errors the addon met this session. "The box" is that small window.
L["ERRORS_COPY_NONE"] = "No errors this session. Copy the report from the box."
L["ERRORS_COPY_ONE"] = "1 error this session. Copy the report from the box."
L["ERRORS_COPY_MANY"] = "%d errors this session. Copy the report from the box."
-- In the box, under the report and over the address of our website's form ("this web page"), which
-- stands in a field of its own. Two rows at most.
L["ERRORS_BOX_HINT"] = "Copy the report with Ctrl+C (Cmd+C on a Mac). Paste it on this web page and say what happened:"
-- Chat, once a session: the game blocked something and named this addon as the cause, where its own
-- line "Interface action failed because of an AddOn" names none. At most 100 characters.
L["ERRORS_ACTION_BLOCKED"] = "An action failed because of this addon. /reload usually fixes it; to report it, type /bbb errors."
L["ERRORS_CLEARED"] = "Error list cleared."

-- ── Sections, list columns and what's new (Retail and WoW Forever) ────────────
--
-- A "section" is a row of the window's sidebar (Dashboard, Market, Mail and so on).
L["UI_SETTINGS_TAB_SECTIONS"] = "Sections"
-- Labels the choice of the section that the window opens on.
L["UI_SETTINGS_NAV_OPEN"] = "Opens on"
-- Also the first choice of the auction house's default tab: do not make it agree with either noun.
L["UI_SETTINGS_NAV_OPEN_LAST"] = "Where you left it"
-- Labels the switches that keep a section in the sidebar.
L["UI_SETTINGS_NAV_SHOWN"] = "In the sidebar"
-- The hover of the last switch left on.
L["UI_SETTINGS_NAV_KEEP"] = "One section besides Settings stays in the sidebar."
-- The tabs that the addon adds inside the auction house.
L["PREF_GROUP_DOCK_TABS"] = "Auction house tabs"
-- A noun, not "Opens on": beside the Auctioning tab that reads as starting to post.
L["UI_SETTINGS_DOCK_TABS_OPEN"] = "Default tab"
-- The order of those tabs.
L["UI_SETTINGS_DOCK_TABS_ORDER"] = "Order"
L["UI_SETTINGS_DOCK_TABS_LEFT"] = "Move left"
L["UI_SETTINGS_DOCK_TABS_RIGHT"] = "Move right"
-- Why those presses are greyed.
L["UI_SETTINGS_DOCK_TABS_PICK"] = "Pick a tab first."
L["UI_SETTINGS_DOCK_TABS_FIRST"] = "Already the first tab."
L["UI_SETTINGS_DOCK_TABS_LAST"] = "Already the last tab."
-- %s is a section.
L["CMD_SECTION_HIDDEN"] = "%s is hidden; show it again in Settings, Sections."
-- The title of a menu that shows or hides a list's columns.
L["UI_LIST_COLUMNS"] = "Columns"
-- The lines below it come from several versions, so it names none.
L["CMD_NEW_HEADER"] = "New in recent versions:"
-- A version ("0.93.0"), then one of the sentences below.
L["WHATS_NEW_LINE"] = "%s: %s"
-- Stands after a version, as those sentences do.
L["WHATS_NEW_FIXES"] = "Fixes only."
-- Lower case. "Recent versions", since the lines come from up to three of them.
L["CMD_HELP_MEANING_NEW"] = "what recent versions added"
-- A heading, a link in chat and a hover: name no version.
L["UI_SETTINGS_NEWS"] = "What's new"
-- What recent versions added. Name every section, tab and press by the translation it has on the
-- screen.
-- WoW Forever. The app brings a list of where other players met them.
L["WHATS_NEW_SHARED_SERVICES"] = "With the desktop app, find trainers and vendors before you visit."
-- Retail. "Farm routes" is UI_NAV_FARM_ROUTES.
L["WHATS_NEW_RETAIL_FARMS"] = "In Farm routes, hover over loot to see item details."
L["WHATS_NEW_RETAIL_CRAFT"] = "Choose reagent grades and check Concentration before you craft."
L["WHATS_NEW_RETAIL_MARKET"] = "Market prices gear by item level and caged pets by breed."
L["WHATS_NEW_HARDCORE"] = "Hardcore realms open on February 4, with prices of their own."
L["WHATS_NEW_REGIONAL_DATA"] = "BootyBayBroker Data can show prices for Korea and Taiwan."
-- WoW Forever. The prices are the auction house's; Korea and Taiwan are two regions of the game.
L["WHATS_NEW_KOREA_TAIWAN"] = "The desktop app now brings prices to Korea and Taiwan too."
-- The addon's own words can be Korean.
L["WHATS_NEW_KOREAN"] = "BootyBayBroker now speaks Korean."
-- "Buy next" is UI_CONFIRM_BUY_NEXT, "Buy all" VENDOR_DOCK_BUY_ALL_N without its count, both presses of the merchant
-- panel. A player's first merchant has Buy next alone.
L["WHATS_NEW_BUY_ALL"] = "Once Buy next has bought several stacks at once, merchants show Buy all."
-- "To buy" is VENDOR_DOCK_TAB_BUY, a tab of the merchant panel, "Buy next" UI_CONFIRM_BUY_NEXT.
L["WHATS_NEW_MERCHANT_BUY"] = "At a merchant, To buy lists what you still need: press Buy next."
-- "Post" is UI_CONFIRM_POST_NEXT.
L["WHATS_NEW_POST_SEVERAL"] = "One press of Post lists every identical ring, bag or weapon you carry."
-- "Deals" is UI_DOCK_TAB_DEALS, "Buy next" UI_CONFIRM_BUY_NEXT.
L["WHATS_NEW_DEALS_TAB"] = "The auction house has a Deals tab: Buy next buys one deal after another."
-- WoW Forever. "Upgrades" is UI_DOCK_TAB_UPGRADES.
L["WHATS_NEW_UPGRADES_TAB"] = "The auction house has an Upgrades tab: gear for sale that beats yours."
-- "Dashboard" is UI_NAV_DASHBOARD.
L["WHATS_NEW_DASHBOARD_NOW"] = "The Dashboard opens on what earns you gold: click a line to go there."
-- "Shopping" is UI_NAV_SHOPPING. "Linen Cloth" is the game's own name for the item, and "Enter" the key's.
L["WHATS_NEW_TYPED_LIST"] = "Shopping: type 40 Linen Cloth and press Enter, or paste a whole list."
-- A note is the small window that comes up by itself, as for a sale.
L["WHATS_NEW_CAP_ALERT"] = "Type a max price on a list, and a note tells you when it is reached."
-- "Ledger" is UI_NAV_LEDGER, "Holdings" UI_LEDGER_HOLDINGS.
L["WHATS_NEW_HOLDINGS_ALL"] = "The Ledger's Holdings covers all your characters' bags, banks and mail."
-- "Ready" is AUC_ROW_READY, "Post" UI_CONFIRM_POST_NEXT.
L["WHATS_NEW_FIRST_PICKED"] = "The auction house opens with your first Ready item picked: press Post."

-- The route is the Leveling page's, which raises a profession's skill. In the hover "this window"
-- is the addon's own. _CHECK shares a row with Route options: keep it short. _FEE is a trainer's
-- fee; _OFFER points to CRAFT_LEVEL_OFFER on the page.
L["PREF_LEVELING_BANNER"] = "Leveling step banner"
L["PREF_LEVELING_BANNER_HINT"] = "Shows the current step of your profession leveling route and its"
    .. " buttons, even when this window is closed."
L["CMD_HELP_MEANING_STEP"] = "your leveling route's current step on a banner"
L["CRAFT_LEVEL_BANNER_PREV"] = "Previous step"
L["CRAFT_LEVEL_BANNER_NEXT"] = "Next step"
-- The heading over up to three steps in the hover on the step's words, under its materials; with one step
-- left the hover says CRAFT_LEVEL_BANNER_NEXT.
L["CRAFT_LEVEL_BANNER_AHEAD"] = "Next steps"
L["CRAFT_LEVEL_BANNER_CHECK"] = "Step banner"
L["CRAFT_LEVEL_BANNER_FEE"] = "Fee: %s"
L["CRAFT_LEVEL_BANNER_OFFER"] = "The Leveling page has a better route."
-- A chat line: the material, then the recipe, both in the client's words. Keep it to one row: the
-- two names may run to 76 characters.
L["CRAFT_LEVEL_RAN_OUT_CHAT"] = "Not enough %s for %s."
-- A chat line of one row at most: the profession, then the skill where its rank stops. _BOOK's last
-- %s is the book. _STOPS ends in CRAFT_LEVEL_RANK_BOOK_UNNAMED or CRAFT_LEVEL_RANK_QUEST.
L["CRAFT_LEVEL_CHAT_RANK"] = "%s stops at %d until you train the next rank."
L["CRAFT_LEVEL_CHAT_BOOK"] = "%s stops at %d until you read \"%s\"."
L["CRAFT_LEVEL_CHAT_STOPS"] = "%s stops at %d: %s"
-- A short label; the names of the player's other characters follow in the next cell.
L["CRAFT_LEARN_KNOWN_BY"] = "Known by"
-- Another of the player's characters saw the fee; %s is an age. The second also stands under a
-- merchant's price that another character was asked.
L["TRAINER_FEE_SEEN_BY_OTHER"] = "seen by another character · %s"
L["TRAINER_FEE_BY_OTHER"] = "seen by another character"
-- ── Starred items and price alerts ────────────────────────────────────────────
L["ALERTS_REFUSE_MARKET"] = "Your realm is not known yet, so nothing changed."
L["ALERTS_REFUSE_STORE"] = "Your starred items could not be read, so nothing changed."
L["ALERTS_REFUSE_FULL"] = "You have %d starred items here, the most kept. Unstar one first."
L["ALERTS_REFUSE_MARKETS"] = "Stars are kept on %d realms at most. Unstar everything on another first."
-- "Alert below" and "Alert above" are MARKET_ITEM_ALERT_BELOW and MARKET_ITEM_ALERT_ABOVE.
L["ALERTS_REFUSE_LINES"] = "Alert below must be lower than Alert above."
L["ALERTS_REFUSE_ITEM"] = "That item cannot be starred."
L["ALERT_TOAST_TITLE"] = "Price alert"
L["ALERT_TOAST_TITLE_MANY"] = "%d price alerts"
-- _YOUR_PRICE answers "Alert below", _OVER answers "Alert above". %s is that figure in coins.
L["ALERT_TOAST_YOUR_PRICE"] = "Your price: %s"
L["ALERT_TOAST_OVER"] = "Over %s"
-- In that line's place where an item on Watch has no max price: nobody was selling it, now somebody is.
L["ALERT_TOAST_LISTED"] = "Now listed"
L["ALERT_TOAST_MORE"] = "%d more"
L["ALERT_TOAST_SHOP"] = "Add to Shopping"
-- The same press for an item on Watch's own list: it goes to the Watch tab (UI_DOCK_TAB_WATCH), as
-- MARKET_SHOW_SHOPPING goes to Shopping.
L["ALERT_TOAST_SHOW_WATCH"] = "Show in Watch"
-- That press's hover while it is greyed: the game's own buy or post dialog is up at the auction house, and
-- our tab would close it. One short clause in lower case, like the other reasons a press waits.
L["ALERT_TOAST_HELD"] = "finish your purchase or post first."
-- The same hover while Watch searches for deals (SHOP_DEALS_RUNNING_TITLE): its list is not on screen then.
L["ALERT_TOAST_HELD_DEALS"] = "stop watching for deals first."
L["ALERT_TOAST_ADDED_TO"] = "Added to %s"
L["ALERT_TOAST_ADDED"] = "Added to Shopping"
-- A note that a craft's long cooldown ended (a transmute, Mooncloth). _ON's %s is another of the
-- player's characters. _SHOW opens the recipe and _STOP ends these notes for good: keep both short
-- and with no word in common, or they read as one question. _SHOW may name the recipe instead ("To
-- the recipe"). "Settings" is UI_NAV_SETTINGS, "Sections" UI_SETTINGS_TAB_SECTIONS.
L["COOLDOWN_CARD_TITLE"] = "Cooldown ready"
L["COOLDOWN_CARD_TITLE_MANY"] = "%d cooldowns ready"
L["COOLDOWN_CARD_SHOW"] = "Show"
L["COOLDOWN_CARD_ON"] = "On %s"
L["COOLDOWN_CARD_BANK"] = "Materials in your bank"
L["COOLDOWN_CARD_STOP"] = "Stop these notes"
L["COOLDOWN_CARD_STOP_HINT"] = "Turn them back on in Settings, Sections."
-- The heading over the switches below, and under Sound the label of the line with a tick for each
-- alert that makes a sound: "Watch", "Price alerts", "Sales".
L["PREF_GROUP_ALERTS"] = "Alerts"
L["PREF_ALERTS_LABEL"] = "Price alerts"
-- Settings' Price alerts switch and its hover: a note when an item's price crosses the Alert below
-- or Alert above figure set on its Market page (MARKET_ITEM_ALERT_BELOW/_ABOVE), or comes down to
-- a max price the player typed on a shopping list or on Watch's list.
-- The switch's words stand whole on its row at the shipped window in every language: keep
-- them short. The hover says where the note shows (on screen) and where the prices are set; name
-- the two figures and the Market as this language's Market page names them.
L["PREF_ALERTS"] = "Show a note when an item reaches your price"
L["PREF_ALERTS_HINT"] = "Shows a note on screen when an item's price crosses the Alert below or Alert above you"
    .. " set on its Market page, or comes down to a max price you typed on a list."
-- The hover of the tick "Price alerts" on the line "Alerts" under Sound: its title, then why a note
-- can come up without a sound.
L["PREF_ALERTS_SOUND"] = "Play a sound when an item reaches an alert you set"
L["PREF_ALERTS_SOUND_HINT"] = "A max price on a list makes no sound."
-- These words must fit on one row too.
L["PREF_COOLDOWNS_LABEL"] = "Cooldowns"
L["PREF_COOLDOWNS"] = "Show a note when a craft's cooldown ends"
L["PREF_COOLDOWNS_HINT"] = "For crafts that cool down for 20 hours or more, on all your characters."
-- ── The Market's Deals and Starred views and its item page ────────────────────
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
-- The Deals list's last column, a figure such as "173%", and its hover.
L["MARKET_COL_PROFIT_PERCENT"] = "Profit %"
L["MARKET_COL_PROFIT_PERCENT_HINT"] = "The profit as a percentage of the min buyout."
L["MARKET_DEAL_FLIP"] = "Flip"
L["MARKET_DEAL_VENDOR"] = "Vendor"
-- The third kind of deal (WoW Forever, for a player one of whose characters can disenchant),
-- beside Flip and Vendor on the row's second line; _MATERIALS labels what the piece breaks into
-- on the row's hover, and _DISENCHANT_HINT says what the kind's profit is.
L["MARKET_DEAL_DISENCHANT"] = "Disenchant"
L["MARKET_DEAL_MATERIALS"] = "Materials"
L["MARKET_DEAL_FLIP_HINT"] = "Market value after the house's cut, less the min buyout."
-- Before a price on a deal's hover, where the player's own scan tells what most of the item's auctions ask
-- (WoW Forever and Retail): the words of MARKET_DEAL_ONE_CHEAP_HINT, since MARKET_COL_MARKET stands under it
-- for the delivered figure. _FLIP_SCAN_HINT is MARKET_DEAL_FLIP_HINT for such a deal.
L["MARKET_DEAL_USUAL"] = "Usual price"
L["MARKET_DEAL_FLIP_SCAN_HINT"] = "Usual price after the house's cut, less the min buyout."
L["MARKET_DEAL_VENDOR_HINT"] = "What a merchant pays, less the min buyout."
L["MARKET_DEAL_DISENCHANT_HINT"] = "What its materials bring on average after the house's cut, less the min buyout."
-- After a cheap good's kind and age on its second line ("Flip · 2 m ago · up to 65s 80c for 20"):
-- %s is what a full stack would earn, %d how many units that is. "Up to", since fewer may stand at
-- the price.
L["MARKET_DEAL_STACK"] = "up to %s for %d"
L["MARKET_DEAL_ONE_CHEAP"] = "one cheap listing"
-- _ONE_CHEAP: a single listing far below the usual price. _UNPROVEN: the character has never sold
-- the item to a merchant, so its vendor price is not confirmed. "Shop these" is MARKET_SHOP_THESE's
-- caption.
L["MARKET_DEAL_ONE_CHEAP_HINT"] = "One listing is far below the usual price and may already be gone."
L["MARKET_DEAL_UNPROVEN"] = "unconfirmed"
L["MARKET_DEAL_UNPROVEN_HINT"] = "Sell one to a merchant to confirm its vendor price. \"Shop these\" adds only one unconfirmed deal at a time."
L["MARKET_DEALS_READING"] = "Finding deals"
L["MARKET_DEALS_NONE_TITLE"] = "No deals right now"
L["MARKET_DEALS_NONE_PLAIN"] = "Nothing pays your minimum profit."
L["MARKET_DEALS_NONE"] = "Nothing pays your minimum profit of %s."
-- The empty Deals list's one press, under MARKET_DEALS_NONE: it lists the %s items that earn
-- something under the player's minimum profit. _ONE is for a single one.
L["MARKET_DEALS_SHOW_LESS"] = "Show %s that pay less"
L["MARKET_DEALS_SHOW_LESS_ONE"] = "Show 1 that pays less"
L["MARKET_DEALS_STALE_TITLE"] = "No fresh deals"
L["MARKET_DEALS_STALE"] = "Deals need listings from the last hour."
L["MARKET_DEALS_STALE_HOUSE"] = "Scan the auction house."
-- The same step at a goblin house, or one the addon cannot name: a scan there brings no deals.
L["MARKET_DEALS_STALE_FACTION"] = "Scan your faction's auction house."
L["MARKET_DEALS_SCAN_TAB"] = "Go to Scan"
L["MARKET_SHOP_LEFT"] = "Left out: Shop these adds one unconfirmed deal at a time."
L["MARKET_STARRED_EMPTY_TITLE"] = "No starred items"
L["MARKET_STARRED_EMPTY"] = "Star an item from its row menu or its page."
L["MARKET_STAR"] = "Star"
L["MARKET_UNSTAR"] = "Unstar"
-- The row menu's entry under MARKET_STAR: it opens the item's page with the cursor in Alert below
-- (MARKET_ITEM_ALERT_BELOW), where a price is typed that the player wants to hear of.
L["MARKET_SET_ALERT"] = "Set alert"
-- The Starred list's last column, the price of MARKET_ITEM_ALERT_BELOW or _ABOVE, and its hover.
L["MARKET_COL_ALERT"] = "Alert"
L["MARKET_COL_ALERT_HINT"] = "The price you asked to hear of."
-- The hover of the number beside Market in the sidebar: how many price alerts were reached since the
-- player last opened Starred. _ONE is for a single one.
L["MARKET_BADGE_ALERTS_ONE"] = "1 price alert reached"
L["MARKET_BADGE_ALERTS"] = "%d price alerts reached"
L["MARKET_DEALS_COUNT_ONE"] = "%s deal"
L["MARKET_DEALS_COUNT"] = "%s deals"
L["MARKET_DEALS_STALE_COUNT"] = "%s stale"
L["MARKET_DEALS_LIST_NAME"] = "Deals"
L["MARKET_ITEM_OWN_BUYOUT"] = "Your own min buyout"
L["MARKET_ITEM_VENDOR"] = "Vendor pays"
-- The item page's row of the neutral goblin auction house, which players call Blackwater: what it asked
-- the player's last look or scan there. Name that house as players of your language do. _KEEPS is the
-- row's hover: %s is what a sale at that price leaves after that house's %d%% cut, the last %s how many
-- units stood listed there. The deposit there is not known, so it is only named.
L["MARKET_ITEM_BLACKWATER"] = "Blackwater"
L["MARKET_ITEM_BLACKWATER_KEEPS"] = "%s after the %d%% cut, before the deposit. %s listed there."
L["MARKET_ITEM_COST"] = "Average cost"
-- Under the average cost, from the player's own sales: the item's last auction sale ("1s 90c each · 3 d
-- ago", %s the price and its age), and of the units they auctioned how many sold and how many expired.
L["MARKET_ITEM_LAST_SOLD"] = "Last sold"
L["MARKET_ITEM_LAST_SOLD_AT"] = "%s each · %s"
L["MARKET_ITEM_OWN_AUCTIONS"] = "Your auctions"
L["MARKET_ITEM_SOLD_EXPIRED"] = "%d sold, %d expired"
L["MARKET_ITEM_YOU"] = "you"
-- The item page's line on WoW Forever: the professions with a recipe that takes the item, each with how
-- many, the most first ("Used in: Tailoring 24, Leatherworking 3").
L["MARKET_ITEM_USED_IN"] = "Used in: %s"
-- The press under the item page's first ten variants: it lists every one (%d of them).
L["MARKET_RETAIL_LEVEL"] = "ilvl %d"
L["MARKET_RETAIL_QUALITY"] = "Quality %d"
L["MARKET_RETAIL_RANK_SHORT"] = "Q%d"
L["MARKET_RETAIL_PET_SHORT"] = "L%d · Q%d · B%d"
L["MARKET_RETAIL_PET"] = "Level %d · %s · breed %d"
L["MARKET_RETAIL_VARIANTS"] = "Choose a variant"
L["MARKET_RETAIL_NEXT"] = "Next page"
L["PREF_RETAIL_SELL_SLOT"] = "Match the variant's min buyout"
L["MARKET_ITEM_ALL_VARIANTS"] = "Show all %d"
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
-- %s is the lowest of any version. Written into chat after the item's link, for strangers to read.
L["MARKET_ITEM_SHARE_ANY"] = "any variant: %s"
-- Why Share is greyed: only the player's own prices go into chat, never a guildmate's. _VARIANT:
-- for the version linked ("of the Bear").
L["MARKET_ITEM_SHARE_NONE"] = "You have no price of your own for this item."
L["MARKET_ITEM_SHARE_NONE_VARIANT"] = "You have no price of your own for this variant."
L["MARKET_ITEM_KNOWN_BY"] = "Known by: %s"

-- ── Sales and mail ────────────────────────────────────────────────────────────
--
-- A chat line of at most 100 characters. _ONE: units, the item, the price each, and what the sale
-- brings after the cut. The SALE_DUE_* words say when sale gold reaches the mailbox, and end
-- UI_LAUNCHER_COMING.
L["SALE_LINE_ONE"] = "Sold %d %s at %s each, %s after the cut"
L["SALE_LINE_SINGLE"] = "Sold %s for %s, %s after the cut"
-- The game does not say how much of the stack sold: %d is the stack's size.
L["SALE_LINE_UP_TO"] = "Sold up to %d %s at %s each"
L["SALE_LINE_MANY"] = "Sold %d auctions, %s after the cut"
-- Several sales whose sum is not known, because a stack was among them.
L["SALE_LINE_COUNT"] = "Sold %d auctions"
L["SALE_DUE_IN"] = "in %s"
L["SALE_DUE_ABOUT"] = "in about %s"
L["SALE_DUE_NOW"] = "any moment"
L["PREF_CHAT_SALES_LABEL"] = "Sales"
L["PREF_CHAT_SALES"] = "Say in chat what sold and what came in the mail"
L["PREF_CHAT_SALES_HINT"] = "Sales only when the addon can tell the price."
-- The hover of the tick "Sales" (PREF_CHAT_SALES_LABEL) on the line "Alerts" under Sound, that word
-- its title.
L["PREF_SALES_SOUND_HINT"] = "Play a sound when one of your auctions sells."
-- A chat line at login of at most 100 characters: a character, then one of the MAIL_ENDS_WHEN
-- words.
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
-- The Dashboard's To do card on Retail and WoW Forever (UI/DashboardTodo.lua): what the character can
-- earn now, each a press to its own page. A recipe's name, an amount, then _PROFIT small after it
-- ("Craft Mooncloth Bag  2g 10s profit each"); a farm's name, then its gold and FARMS_HERO_HOUR
-- ("Farm Arathi Highlands · 7-min route  Up to 25g an active hour"). As short as the English: a line
-- holds the name, the amount and the words after it.
L["UI_DASH_NOW_CRAFT"] = "Craft %s"
L["UI_DASH_NOW_PROFIT"] = "profit each"
L["UI_DASH_NOW_FARM"] = "Farm %s"
L["UI_LAUNCHER_COMING"] = "Gold on the way: %s, next %s"
-- The minimap button's hover, between that gold and its click hints: how many of the player's
-- auctions are undercut; then a line a craft with a long cooldown, `%s (%s)` the item it makes
-- and the character ("Mooncloth (Bankalt): ready in 1 d 4 h", the last `%s` the time left), and
-- how many more crafts there are. That one also ends the last line of a step's card on the Leveling
-- page in a small window: how many more materials the step takes.
L["UI_LAUNCHER_UNDERCUT_ONE"] = "Undercut: 1 auction"
L["UI_LAUNCHER_UNDERCUT"] = "Undercut: %d auctions"
L["UI_LAUNCHER_COOLDOWN_READY"] = "%s (%s): ready"
L["UI_LAUNCHER_COOLDOWN_IN"] = "%s (%s): ready in %s"
L["UI_LAUNCHER_COOLDOWN_MORE"] = "+%d more"
-- After those: what this character earned in the last seven days (%s, "+12g 34s 56c").
L["UI_LAUNCHER_PROFIT"] = "Profit, 7 days: %s"
L["UI_NAV_MY_AUCTIONS"] = "My auctions"
L["UI_NAV_HINT_MY_AUCTIONS"] = "Your listings as the auction house last showed them, and sale gold on its way."
L["MYAUC_EMPTY_TITLE"] = "No auctions read yet"
L["MYAUC_EMPTY"] = "Visit an auctioneer and your listings show here."
L["MYAUC_NONE_TITLE"] = "Nothing listed"
L["MYAUC_NONE"] = "As of your last visit to the auction house."
L["MYAUC_READ"] = "Read %s"
L["MYAUC_TIME_UP_TO"] = "up to %s"
-- When a sale's gold reaches the mailbox ("40 m", or "~40 m" for an estimate). A narrow cell.
L["MYAUC_GOLD_IN"] = "gold in %s"
-- Part of a stack sold and the rest is still listed; the auction's time ran out. A word or two.
L["MYAUC_SOME_SOLD"] = "Some sold"
L["MYAUC_ENDED"] = "Ended"
-- My auctions, the line of another character of the player's, which opens to its auctions:
-- "Bankalt · read 9 h ago · 4 undercut · 2 ended" (the age is UI_DASH_AUC_READ). How many of them
-- another seller undercuts, and how many ran out. Short: the line is one row.
L["MYAUC_WHO_UNDERCUT"] = "%d undercut"
L["MYAUC_WHO_ENDED"] = "%d ended"
-- The hover of the number on the sidebar's My auctions row.
L["MYAUC_BADGE"] = "%d auctions are undercut"
L["MYAUC_BADGE_ONE"] = "%d auction is undercut"
-- TOOLTIP_SHOP_MAX labels a max price from a shopping list. SHOP_STEP_* mark price steps in a
-- narrow column, a word or two each: a few cheap units as bait, the player's own, over the max
-- price, a price the addon does not buy at. AUC_STEPS_LEAD stands before prices to match.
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
-- Units others list at that price, never the stack being posted. Two or three of these share a
-- line: keep it short.
L["AUC_STEP_UNITS"] = "%d listed"
L["AUC_STEP_PICK"] = "Post at %s each, matching %d listed."

-- ── Bank worth and guild prices ───────────────────────────────────────────────
--
-- Keep the way BAG_TOTAL_LABEL joins its parts.
L["BAG_BANK_TOTAL_LABEL"] = "BootyBayBroker · bank value: %s"
L["BAG_BANK_HOVER_TITLE"] = "Bank value"
-- Follows PREF_BAGS_HINT where the bank has such a line too.
L["PREF_BAGS_HINT_BANK"] = "Another under the bank window: what the items in your bank would sell for."
-- The switch for scans shared with the guild (PREF_PEERS).
L["PREF_PEERS_PRICES"] = "Prices from your guild's scans"
-- The Ledger's Profit view (Retail and WoW Forever): what this character's trading earned over the
-- chosen range, each sale matched to what its goods cost. Its four tiles are one sum, left to right:
-- what the goods sold for, less what they cost, less the deposits lost, is the profit. "the cut" is
-- the auction house's share of a sale; a "deposit" is what posting an auction costs, lost when the
-- auction ends unsold; "Watch" and "Deals" name the addon's Watch tab and its Deals mode; "Game's
-- window" is the game's own auction house window. UI_PROFIT_SHARE_LINE goes in the chat box for the
-- player to send and must stay under 100 characters with the longest date span and gold figure: keep
-- it as short as the English.
L["UI_PROFIT_CHIP"] = "Profit"
L["UI_PROFIT_SHARE"] = "Share"
L["UI_PROFIT_SHARE_TIP"] = "Puts this line in your chat box to send."
L["UI_PROFIT_SHARE_NO_CHAT"] = "Open your chat box, then press again."
L["UI_PROFIT_SHARE_NOTHING"] = "No sale in this period has a cost on record."
-- The first tile and the list's column of the same figure: the gold the sales brought. Never a word
-- that could be read as "bought".
L["UI_PROFIT_SOLD_FOR"] = "Sold for"
-- Under that tile, small: the figure is what was left after the house took its cut.
L["UI_PROFIT_AFTER_CUT"] = "after the house's cut"
L["UI_PROFIT_LOST"] = "Deposits lost"
-- How many of a good's auctioned units came back because nobody bought them: a narrow column's head,
-- and under the tile above "Came back: 12". One or two short words.
L["UI_PROFIT_CAME_BACK"] = "Came back"
L["UI_PROFIT_TILE_PROFIT"] = "Profit"
-- Under the Profit tile, small: the gold (%s) of goods whose cost is not on record, which the profit
-- leaves out.
L["UI_PROFIT_NOT_COUNTED"] = "%s not counted"
-- The tiles' hovers. TIP_CUT's %s is the gold the auction house kept of the sales; TIP_BEFORE says the
-- profit (its second %s) of the same time before the one shown (its first: "7 days before that: +3g").
L["UI_PROFIT_TIP_CUT"] = "The house kept %s."
L["UI_PROFIT_TIP_COST"] = "What the goods you sold had cost you. Looted goods cost nothing."
L["UI_PROFIT_TIP_LOST"] = "What the house kept for auctions that ran out or were cancelled."
L["UI_PROFIT_TIP_BEFORE"] = "%s before that: %s"
L["UI_PROFIT_TIP_PROFIT"] = "What your sales brought, less what the goods cost you and the deposits lost."
L["UI_PROFIT_TIP_UNMATCHED"] = "Not counted: %s from goods with no cost on record."
-- Units used, destroyed, mailed or traded away, so they book no profit.
L["UI_PROFIT_TIP_USED"] = "Units gone with no sale: %d"
L["UI_PROFIT_EMPTY_TITLE"] = "No sales in this period"
L["UI_PROFIT_EMPTY"] = "Sales show here once their mail is read at a mailbox."
L["UI_PROFIT_META_ONE"] = "%s · %d sale"
L["UI_PROFIT_META_MANY"] = "%s · %d sales"
-- Where the records reach back over the range only from a later day: the meta line above (%s, the
-- range and its sales) and that day (%s, as UI_DASH_DATE_* writes it).
L["UI_PROFIT_META_FROM"] = "%s · records from %s"
L["UI_PROFIT_SPAN"] = "%s – %s"
L["UI_PROFIT_SHARE_LINE"] = "BootyBayBroker · %s: %s profit, %s return"
L["UI_PROFIT_SHARE_LINE_PLAIN"] = "BootyBayBroker · %s: %s profit"
L["UI_PROFIT_COL_SOLD"] = "Sold"
L["UI_PROFIT_COL_FROM"] = "From"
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

-- Profit per craft as a percent of its cost.
L["CRAFT_COL_MARGIN"] = "Margin"
L["CRAFT_COL_MARGIN_HINT"] = "Profit each as a share of cost each."
-- A whole number, with a minus for a loss. "%%" is one percent sign.
L["CRAFT_MARGIN_PERCENT"] = "%s%%"
-- Recipes that make more than they cost, of those with a profit figure, then the middle one of
-- their margins. _BEST heads the five that make the most.
L["CRAFT_OVERVIEW_HEAD"] = "%d of %d pay · median margin %s"
L["CRAFT_OVERVIEW_HEAD_BARE"] = "%d of %d pay"
L["CRAFT_OVERVIEW_BEST"] = "Best"
-- An estimate of units sold a day ("~38", "<1"). As short as the English: up to five stand on a
-- line.
L["CRAFT_OVERVIEW_SOLD"] = "%s/day"
L["CRAFT_OVERVIEW_HINT"] = "Of the listed recipes with a profit figure, how many make more than they cost. Margin is profit each over cost each."

-- Why Shop these left out what the player picked.
L["MARKET_SHOP_LEFT_HELD"] = "Left out: your deals list already holds one unconfirmed deal."
L["MARKET_SHOP_GONE"] = "No longer a deal."
-- After a press of Shop these, over the deals list in Shopping or on the Market's band: what an earlier press
-- left on that list and a fresh listing shows to pay no more was taken off it. _ONE is for a single one;
-- _SHORT stands where the sentence does not fit the one line over the list.
L["MARKET_SHOP_OLD_ONE"] = "Took off 1 old deal that no longer pays."
L["MARKET_SHOP_OLD"] = "Took off %d old deals that no longer pay."
L["MARKET_SHOP_OLD_SHORT"] = "Old deals taken off: %d."
-- The auction house's Deals tab. While the player buys one deal after another, a row that turned out
-- to be no deal is passed, and the bar says so over the next one (%s is the item): _GONE where nobody
-- lists it any more, _LESS where its listings no longer pay the player's minimum profit.
L["HOUSE_LEFT_GONE"] = "%s is gone."
L["HOUSE_LEFT_LESS"] = "%s is no longer a deal."
-- The hover of Not this one (SHOP_WATCH_DISMISS) there: the item leaves the list and comes back once
-- it is listed for less than now.
L["HOUSE_NOT_THIS_HINT"] = "Hidden until it gets cheaper."
-- Beside the listings, the words before what the whole purchase earns: %d is how many units it buys
-- ("Profit on 20"). SHOP_DEALS_PROFIT_ROW is the same for a single one.
L["HOUSE_DEAL_PROFIT_OF"] = "Profit on %d"
-- MARKET_DEAL_UNPROVEN's hover there (Retail): its first sentence alone, since no Shop these stands there.
L["HOUSE_DEAL_UNPROVEN_HINT"] = "Sell one to a merchant to confirm its vendor price."
-- The Deals tab at a goblin auctioneer, under UI_DOCK_SCAN_STATE_NEUTRAL: the prices the addon holds are
-- those of the player's own faction's house, which are not this one's.
L["HOUSE_DEALS_NEUTRAL"] = "Deals are only listed at your faction's auction house."
-- The same on the Upgrades tab (WoW Forever), which lists the gear for sale that makes a character
-- better in its role.
L["HOUSE_UPGRADES_NEUTRAL"] = "Upgrades are only listed at your faction's auction house."
-- The list's column beside the item: how many percent more damage, healing or tanking the piece gives
-- ("+4.2%"), and its hover. HOUSE_COL_NET is the last column: what the piece costs in the end, since
-- a merchant buys it back. Column heads: as short as the English.
L["HOUSE_COL_GAIN"] = "Gain"
L["HOUSE_COL_GAIN_HINT"] = "How much better it makes the character in this role."
L["HOUSE_COL_NET"] = "Net cost"
L["HOUSE_COL_NET_HINT"] = "The min buyout, less what a vendor pays for it."
-- Beside the listings: the piece the character wears in that slot (_WORN, _NOTHING for an empty slot),
-- the stats the new one adds (_WON, "+12 Agility, +5 Stamina") and those it costs (_LOST). Short words
-- before a figure. The character may be another one than the player's own.
L["HOUSE_UP_WORN"] = "Worn now"
L["HOUSE_UP_NOTHING"] = "Nothing"
L["HOUSE_UP_WON"] = "Gains"
L["HOUSE_UP_LOST"] = "Loses"
-- As HOUSE_LEFT_GONE there: the cheap listing is gone and %s, the item, now costs more than the next row.
L["HOUSE_LEFT_DEARER"] = "%s costs more now."
-- The same in the pane, with that row still up: picked again, it can be bought at its new price.
L["HOUSE_UP_DEARER"] = "Costs more now. Pick it again to buy it."
-- As HOUSE_LEFT_DEARER, where what the character wears or has bought moved while the row stood: %s, the item, makes
-- it no better now; and in the pane and the row, with that row still up.
L["HOUSE_LEFT_UPGRADE"] = "%s is no longer an upgrade."
L["HOUSE_UP_LESS"] = "No longer an upgrade."
-- The empty Upgrades list: _READING while it looks through what is for sale; _NONE_TITLE with nothing
-- found, over one of _NONE (every piece was compared), _UNJUDGED (_ONE for a single one; %d pieces for
-- sale have an effect or a stat the addon does not weigh) or _WORN_LEFT (something worn has one, so
-- nothing can be set against it); _LEVEL and _TALENTS where the character's spec cannot be weighed.
L["HOUSE_UP_READING"] = "Finding upgrades"
L["HOUSE_UP_NONE_TITLE"] = "No upgrades right now"
L["HOUSE_UP_NONE"] = "Nothing for sale beats what you wear."
-- The same for another of the player's characters: %s is its name.
L["HOUSE_UP_NONE_OTHER"] = "Nothing for sale beats what %s wears."
L["HOUSE_UP_UNJUDGED"] = "%d pieces for sale could not be compared."
L["HOUSE_UP_UNJUDGED_ONE"] = "%d piece for sale could not be compared."
L["HOUSE_UP_WORN_LEFT"] = "Something worn cannot be compared: point at the spec above."
-- And where pieces of a lighter armor type than the character wears are for sale: those are left out unweighed.
L["HOUSE_UP_LIGHTER"] = "Lighter armor for sale was not compared."
L["HOUSE_UP_LEVEL"] = "Your level is still too low for this spec."
-- The same where the menu above the list holds another of the player's characters whose gear can be compared.
L["HOUSE_UP_LEVEL_PICK"] = "This level is too low to compare gear. Pick another character above."
L["HOUSE_UP_TALENTS"] = "Spend a talent point, or pick a spec above."
-- Before the menu above the list, which chooses the spec gear is weighed for: the word players use for a talent tree
-- and its role. _PICK stands in the menu while the addon cannot tell the spec from the talents.
L["HOUSE_UP_SPEC"] = "Spec"
L["HOUSE_UP_SPEC_PICK"] = "Pick one"
-- In that menu, behind the name of a character that has not been played since the addon keeps what each one
-- wears ("Averys · Log in once."); and in the empty list once it is picked, %s its name.
L["HOUSE_UP_LOG_IN_ONCE"] = "Log in once."
L["HOUSE_UP_LOG_IN"] = "Log in to %s once. Then its gear can be compared."
-- The hover of the spec over the Upgrades list: the worn slots nothing is compared with, a line
-- each ("Waist: part of a set"), under this head; _SET, _EFFECT, _STAT and _UNREAD are the reasons.
L["HOUSE_UP_NOT_COMPARED"] = "Not compared:"
L["HOUSE_UP_LEFT_SET"] = "part of a set"
L["HOUSE_UP_LEFT_EFFECT"] = "has an effect"
L["HOUSE_UP_LEFT_STAT"] = "has a stat that is not weighed"
L["HOUSE_UP_LEFT_UNREAD"] = "not read yet"
L["HOUSE_UP_BY_LEVEL"] = "Higher item level than equipped"
L["HOUSE_UP_ITEM_LEVEL"] = "Item level"
L["HOUSE_UP_LEVEL_GAIN"] = "+iLvl"
L["HOUSE_UP_NO_GEAR"] = "No current prices for gear by item level."
L["HOUSE_UP_UNREAD"] = "Some equipped gear could not be read."
L["HOUSE_UP_CHANGE"] = "%d to %d (+%d)"
-- %s is the list that already held the item; nothing was added.
L["ALERT_TOAST_ALREADY_ON"] = "Already on %s"
-- WoW Forever: the item, its count, and the price of the item in any version, not of this one.
L["VENDOR_WARN_WORTH_AUCTION_ANY_VARIANT"] = "%s ×%d: %s at auction, any variant"
-- The wait is for the player to sign in, not for a sync. No full stop, like
-- STATUS_POLICY_UNWRITTEN.
L["STATUS_POLICY_NOT_SIGNED_IN"] = "The desktop app has not been signed in yet; sign in to it, then /reload"
-- Heads the names of items whose price choice the player changed and the shown route does not use.
L["CRAFT_LEVEL_BASIS_OFF_ROUTE"] = "Changed, not on this route"
-- Only this character's banks are counted here, so it must not say that nothing is held elsewhere.
L["CRAFT_NEEDS_BANK_ONLY"] = "None in your banks. This list does not count your mail or other characters."
-- The first listing above a bait listing. Not "lowest": AUC_BAIT_PASSED follows.
L["AUC_SOURCE_LISTING_AT"] = "next listing %s · %s"
-- AUC_OFFER_LINE's forms for the listing above a bait listing, and for the player's own listing.
L["AUC_SOURCE_OFFER_LISTING"] = "no market value to compare with · next listing %s, less your %s undercut · %s"
L["AUC_SOURCE_OFFER_LISTING_AT"] = "no market value to compare with · next listing %s · %s"
L["AUC_SOURCE_OFFER_OWN_AT"] = "no market value to compare with · your listing %s · %s"
-- The min price is a vendor's price lifted to whole silver, because this auction house takes no
-- copper. Never call it a min price that the player set.
L["AUC_HELD_UNDER_VENDOR_SILVER"] = "min buyout %s · %s · vendor price rounded up to %s"
L["AUC_SOURCE_BELOW_VENDOR_SILVER"] = "under the vendor price in whole silver"
-- Under the Dashboard's item value chart.
L["UI_DASH_VALUE_PRICED_THEN"] = "Each point is what the items were worth at that time's prices."
-- Beside it where a character was not played since.
L["UI_DASH_VALUE_CARRY"] = "A character counts at its last recorded item value until it is played again."
L["UI_DASH_VALUE_NO_HISTORY"] = "No item value recorded yet: it is kept hour by hour from now on."
-- The chart's hover where a character is first counted: %s is its name.
L["UI_DASH_VALUE_JOINS_ONE"] = "%s's items added"
-- A name, then how many more.
L["UI_DASH_VALUE_JOINS_MANY"] = "Items added for %s and %d more"
L["UI_DASH_VALUE_RULES"] = "A vertical line marks where a character's items are first counted."
-- Hover notes on one point of the chart, joined on one line.
L["UI_DASH_VALUE_NO_BANK"] = "Bank not read yet"
L["UI_DASH_VALUE_NO_MAIL"] = "Mailbox not fully read"
L["UI_DASH_VALUE_SOME_UNPRICED"] = "Some items have no price"
-- The value changed because prices arrived, not because an item moved.
L["UI_DASH_VALUE_REPRICED"] = "New prices arrived"
-- Prices from the BootyBayBroker Data addon are never saved, so no total made from them is. Keep
-- the reason first, or the line reads as a fault.
L["UI_DASH_VALUE_NOT_KEPT"] = "Prices from BootyBayBroker Data are not saved, so no item value is kept while they price your items."
-- Bound: soulbound or account-bound.
L["UI_DASH_VALUE_BOUND"] = "Bound items count at vendor price, or at their disenchant value where that is known and higher."
-- Under it: a click on the tile opens the Ledger's Holdings, the list this value is the sum of.
L["UI_DASH_VALUE_LIST_HINT"] = "Click to see every item."
-- The Net tile's hover: a click on it opens the Ledger's Profit view, what is left of that net once
-- the goods' own cost is taken off.
L["UI_DASH_NET_PROFIT_HINT"] = "Click to see your profit."
-- A label beside BAG_HOVER_AUCTION and BAG_HOVER_VENDOR: what the bound items bring when
-- disenchanted.
L["BAG_HOVER_DISENCHANT"] = "Disenchant"
-- Shopping's editor, beside a deals line's max price: the Market's Shop these wrote it, the most
-- the deal still pays at.
L["SHOP_CAP_BASIS_DEAL"] = "from a deal"
L["UI_DOCK_SCAN_STATE_WALKING"] = "Reading page by page"
-- %s is ITEM_COUNT's phrase. The first two sentences are UI_DOCK_SCAN_WALK_DONE's. The player may
-- scan the whole market again, but nothing starts without a press.
L["UI_DOCK_SCAN_WALK_HANDED_BACK"] = "Read %s. Your tooltips show their min buyout beside the prices you already have. You can scan the whole market again."
L["LOGISTICS_SKIP_SESSION"] = "Skipped for this session; it is saved once this realm can be read."
-- %s is the name as the player typed it.
L["CMD_LOGISTICS_ALLOW_SESSION"] = "%s may be offered as a mail recipient this session; it is saved once this realm can be read."
-- "Vendor price plus AH cut" is the least price that still brings the vendor's price after the
-- auction house's cut, so it is higher than the vendor's price. _HELD: the player's max price was
-- raised to it; never call it the player's own. The last two are the vendor's price itself (Classic
-- clients).
L["AUC_SOURCE_VENDOR_CUT"] = "vendor price plus AH cut · %s"
L["AUC_SOURCE_VENDOR_HELD"] = "max price raised to vendor price plus AH cut"
L["AUC_SOURCE_OVER_MAX_VENDOR_SILVER"] = "this house posts whole silver · vendor price plus AH cut rounds up to %s, over your max price %s"
L["AUC_SOURCE_VENDOR_PRICE"] = "vendor price · %s"
L["AUC_SOURCE_VENDOR_PRICE_HELD"] = "held to vendor price"
-- The figure was raised to that price, in whole silver where the auction house takes no copper. The
-- last line follows "Your move:"; "the min price" is the one AUC_EDIT_ACCEPT_FLOOR takes.
L["AUC_SOURCE_VENDOR_CUT_SILVER"] = "vendor price plus AH cut, in whole silver · %s"
L["AUC_SOURCE_VENDOR_RAISED"] = "raised to vendor price plus cut"
L["AUC_SOURCE_VENDOR_RAISED_SILVER"] = "raised to vendor price plus AH cut, in whole silver"
L["UI_GUIDED_AUC_VENDOR_MIN"] = "use the min price, set by the vendor price, or type a price."

-- ── Key bindings ──────────────────────────────────────────────────────────────
--
-- Globals, not L entries: the client reads these names from _G for its key binding list.
_G.BINDING_HEADER_BOOTYBAYBROKER = "BootyBayBroker"
_G.BINDING_NAME_BBB_TOGGLE_WINDOW = "Toggle the BootyBayBroker window"
-- Presses Buy next, Post or Cancel next, whichever the bar under the BootyBayBroker tab shows.
_G.BINDING_NAME_BBB_PRESS_AUCTION_BAR = "Press the auction bar's button"
