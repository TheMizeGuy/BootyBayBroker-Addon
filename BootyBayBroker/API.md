# BootyBayBroker prices for other addons

BootyBayBroker publishes one global table, `BootyBayBrokerAPI`, so that another addon can
show the price BootyBayBroker holds for an item. It answers one question at a time: what
one of this item is worth on this realm's auction house, where that figure came from, and
how old it is.

The table exists on Retail and WoW Forever. The other clients BootyBayBroker runs on do not
have it, so test for it before you call it.

## GetItemPrice

```lua
local copper, source, ageSeconds = BootyBayBrokerAPI.GetItemPrice(item)
```

Call it with a dot, not a colon.

### Arguments

`item` is an item id, as a whole number or as a string of its digits alone (`2589` or
`"2589"`); an item link as the game hands it, with or without its colour
(`|Hitem:2589:...|h[Linen Cloth]|h`); or an item string that is the whole argument
(`"item:2589"`, with any of its fields). A string that only holds one of these, such as a
chat line with a link in it, answers nil.

On WoW Forever a link that names one version of a piece of gear, such as a green "of the
Bear", answers that version's own figure, or nil where BootyBayBroker holds none for that
version; pass the item id instead to get the item's figure in any version. Any other link
answers exactly as its item id does.

### Answers

It answers three values:

- `copper`: what one of the item is worth, in copper, a whole number above zero. It is the
  figure BootyBayBroker's own bag value and menus use: the min buyout, or the market value
  where no min buyout is held or the held one is not a fair reading of the item's worth.
- `source`: where the figure came from, one of two words:
  - `"delivered"`: the prices the BootyBayBroker desktop app delivers into the game.
  - `"scan"`: the player's own auction house scan, made with BootyBayBroker.
- `ageSeconds`: how many seconds ago the auction house was read for this figure, a whole
  number, or nil where its age is not known.

## When it answers nil

It answers a single nil, and nothing else, when:

- BootyBayBroker holds no figure for the item on this realm;
- the argument is not one of the shapes under Arguments;
- BootyBayBroker's in-game prices are switched off, or none are open for this realm;
- BootyBayBroker has not yet read its prices for the session, or a delivery that has just
  arrived: it answers nil until it has, so ask again after `PLAYER_LOGIN`;
- the only figure held came from another player's scan, shared over guild or group.
  BootyBayBroker shows such a figure in its own tooltip, with that player's name, and does
  not pass it on.

It never raises an error, prints nothing to chat and changes no saved data.

## One item at a time

Each call reads one item. There is no call that lists items or prices, no search, and no
event or callback. Ask for the items you are about to show, when you show them.

## VERSION

`BootyBayBrokerAPI.VERSION` is `1`. It is a whole number that rises only when a call's
contract changes: what it takes, what it answers or the source words above. A release that
keeps every version 1 caller working leaves it at 1.

## Example

```lua
local function auctionValue(itemLink)
    if BootyBayBrokerAPI and BootyBayBrokerAPI.GetItemPrice then
        local copper, source, ageSeconds = BootyBayBrokerAPI.GetItemPrice(itemLink)
        if copper then return copper, source, ageSeconds end
    end
end
```

## The older call

Before this table existed, some addons read BootyBayBroker's prices by calling
`ItemUnitValue(itemID)` on the addon object, reached with
`LibStub("AceAddon-3.0"):GetAddon("BootyBayBroker")`. That call keeps working as it does,
and its first answer stays one item's value in copper. It is not this contract: it names
no source and no age, and it may answer a figure from another player's scan. New code
should call `BootyBayBrokerAPI.GetItemPrice`.
