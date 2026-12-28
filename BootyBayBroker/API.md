# BootyBayBroker for other addons

BootyBayBroker publishes one global table, `BootyBayBrokerAPI`, on Retail and WoW Forever.
Through it another addon can show the price BootyBayBroker holds for an item, learn when to
ask again, and leave alone the items a player locked in their bags. Every call answers about
one item or one bag slot. The other clients BootyBayBroker runs on do not have the table, so
test for it before you use it.

| Call | Answers |
|---|---|
| `GetItemPrice(item)` | one item's value in copper, where the figure came from and how old it is, or nil |
| `PricesReady()` | whether BootyBayBroker has read its prices for this session |
| `RegisterForPriceUpdate(owner, callback)` | calls `callback` when those answers may have changed |
| `UnregisterForPriceUpdate(owner)` | stops those calls |
| `IsPlayerLocked(bag, slot)` | whether the player locked the item in that bag slot |
| `VERSION` | `1` |

Call each with a dot, not a colon. A colon call raises nothing: `IsPlayerLocked` answers it as
the dot call, and the other calls answer it with nil or false. No call raises an error, prints to
chat or changes saved data. The table is read-only: assigning to it raises an error.

The game can hide values from addons. Check `issecretvalue` before comparing a value or using
it in arithmetic.

## Finding the table

The table exists once BootyBayBroker's files have loaded. List BootyBayBroker in your TOC and
it is there when your own files run:

    ## OptionalDeps: BootyBayBroker

Without that line, the table is there from BootyBayBroker's own `ADDON_LOADED` on; its prices
are ready only after login (`PricesReady`). A BootyBayBroker from before these
calls were added has `GetItemPrice` and `VERSION` alone, so test for any other call before
you use it:

```lua
local api = BootyBayBrokerAPI
if api and api.RegisterForPriceUpdate then
    -- this BootyBayBroker tells you when its prices change
end
```

## GetItemPrice

```lua
local copper, source, ageSeconds = BootyBayBrokerAPI.GetItemPrice(item)
```

### Arguments

`item` is an item id, as a whole number or as a string of its digits alone (`2589` or
`"2589"`); an item link as the game hands it, with or without its colour
(`|Hitem:2589:...|h[Linen Cloth]|h`); or an item string that is the whole argument
(`"item:2589"`, with or without its further fields). A string with anything else around one of
these, such as a chat line with a link in it, answers nil.

On WoW Forever a link that names one version of a piece of gear, such as a green "of the
Bear", answers that version's own figure, or nil where BootyBayBroker holds none for that
version. Pass the item id instead to get the item's own figure, which covers all its versions
together (such as the cheapest listing of any version); it is not this version's price. On
Retail, and on WoW Forever for any link that names no single version, a link answers exactly as
its item id does.

### Answers

It answers three values:

- `copper`: what one of the item is worth, in copper, a whole number above zero: the min
  buyout; on WoW Forever, where the min buyout from the player's own scan is far under that
  scan's usual level, that level instead; or the market value where no min buyout is held or
  the held one is not a fair reading of the item's worth. It is BootyBayBroker's value rule,
  never applied to another player's shared scan (see When it answers nil). BootyBayBroker's own
  bag value also counts what a vendor pays, so it can differ from a sum of these answers, and
  its tooltip can lead with another figure: the cheapest listing as the auction house showed
  it, or one another player shared.
- `source`: where the figure came from, one of two words:
  - `"delivered"`: the prices the BootyBayBroker desktop app delivers into the game, and where
    the desktop app holds no current prices for the realm, the prices that came with
    BootyBayBroker Data, an addon of ours installed beside BootyBayBroker. Its age is the
    reading's own, often a day or more. A market value is always this word.
  - `"scan"`: a reading of this realm's auction house taken in this game client:
    BootyBayBroker's own scan, or another auction addon's whole-market scan that
    BootyBayBroker read.
- `ageSeconds`: how old the figure is, in whole seconds, or nil where that is not known. On
  Retail a `"delivered"` figure's age counts from when the BootyBayBroker website took the
  reading in, so it can be younger than the time since the auction house was read.

Take the three with one assignment of the call alone. Lua keeps only the first answer of a
call written after `and` or before `or`:
`local c, s, a = api and api.GetItemPrice(item)` leaves `s` and `a` nil.

### When it answers nil

It answers a single nil, and nothing else, when:

- BootyBayBroker holds no figure for the item on this realm;
- the argument is not one of the shapes under Arguments;
- BootyBayBroker's in-game prices are switched off in that BootyBayBroker release (the player's
  own display switches do not reach these calls), or none are open for this realm;
- BootyBayBroker has not read its prices yet: `PricesReady()` answers false;
- the only figure held came from another player's scan, shared over guild or group.
  BootyBayBroker shows such a figure in its own tooltip, with that player's name, and does
  not pass it on.

`PricesReady()` tells the not-yet case apart; nothing tells the others from an item with no
figure.

## PricesReady

```lua
local ready = BootyBayBrokerAPI.PricesReady()
```

True once BootyBayBroker has read this realm's prices for the session. From then on a nil
from `GetItemPrice` means BootyBayBroker holds no figure for that item now. While it is false
every `GetItemPrice` answers nil, and that nil means "not yet": keep nothing from it.

It is false while the game loads, at `PLAYER_LOGIN` if your handler runs before
BootyBayBroker's, and on WoW Forever until the game has named the realm, which can be a while
after login. It can turn false again while the realm or its ruleset is read again; no update says
so, and one follows when it turns true. It says nothing about whether any price is held, and
where BootyBayBroker's in-game prices are switched off in that release it answers true: every
answer is nil and stays nil.

## Price updates

```lua
local registered = BootyBayBrokerAPI.RegisterForPriceUpdate(owner, callback)
local removed = BootyBayBrokerAPI.UnregisterForPriceUpdate(owner)
```

- `owner`: your addon's name, a string of 1 to 64 bytes. One callback for each owner:
  registering the same owner again replaces its callback.
- `callback`: a function, called with no arguments when an answer of `GetItemPrice` or
  `PricesReady` may have changed, other than `PricesReady` turning false. Ask again for what
  you show.
- `RegisterForPriceUpdate` answers true, or false for an owner or a callback of another kind
  and for a 65th owner. The 64 places are shared by every addon, and `UnregisterForPriceUpdate`
  frees one. Where it answers false you get no calls, so ask each time instead of keeping
  answers. `UnregisterForPriceUpdate` answers true where it removed a callback.

The callback is called after:

- BootyBayBroker reads its prices for the session, soon after login, and again whenever the
  realm or its ruleset is read again;
- prices arrive from the desktop app while you play, or are taken away;
- BootyBayBroker Data's prices are read, soon after login;
- an auction house scan is read: the player's own, or another addon's whole-market scan;
- a price's time runs out: on Retail, and on WoW Forever about a week after BootyBayBroker
  Data's prices were built;
- a data setting opens or closes a source.

It is called on a later frame than the change, each callback at most once a frame however many
changes came before it, never from inside one of your calls into BootyBayBroker, never while
`PricesReady()` is false and never during combat: a change made in combat is told once combat
ends. It carries nothing: no item, no price and no reason, and a call does not promise that
any answer changed. It is not called as figures grow older, or when another player shares
prices.

Registering makes no call by itself, so if `PricesReady()` is already true, ask now. An error
in your callback goes to the game's error handler; the other callbacks still run, and yours
stays registered.

## Locked bag slots

```lua
local locked = BootyBayBrokerAPI.IsPlayerLocked(bag, slot)
```

True where the player locked the item in that slot of the bags they carry, with
BootyBayBroker's item lock. BootyBayBroker never sells, posts, mails or destroys such an
item, and an addon that sells, mails or deletes items for the player should leave it alone
too. This is not the game's own "locked", which means an item in use.

It also answers true where BootyBayBroker cannot tell a stack from a locked one, such as a stack
split from or merged with a locked one, or a slot it cannot read while a lock is in the bags,
so a seller errs toward keeping. It answers false where there is no lock, where the player has
the item lock switched off, for an empty slot and for a bag the character does not carry. The
bags the character carries are the backpack (0), bags 1 to `NUM_BAG_SLOTS` and the reagent bag
where the client has one; every bank container, warband tab and the keyring answers false, open
or not. It answers false until BootyBayBroker has read the player's locks for the session,
which it does as the game logs in, before any merchant, mailbox or bank can open; and for an
argument that is not a whole number, so pass the game's own bag and slot numbers.

Ask at the moment you act. It answers one slot at a time: no call lists or counts locked
items. The game may take the units of a post or a craft from another stack of the same item,
so an addon that posts or crafts should leave an item alone while any carried stack of it is
locked.

## One at a time

Each call answers about one item or one bag slot. No call lists items, prices or locks, and
none searches. Ask for the items you are about to show, when you show them. `GetItemPrice`
builds no table, so pricing every slot of a bag makes no garbage, and `IsPlayerLocked` builds
one only for a slot that holds an item the player has locked.

## VERSION

`BootyBayBrokerAPI.VERSION` is `1`. It rises only when an existing call changes what it takes or
answers, or the source words above change; a caller written for 1 uses the calls only while
`VERSION` is 1. A call added later leaves it at 1: test for the call itself, as under Finding
the table.

## Recipes

### Price an item when you show it

```lua
local function AuctionValue(item)
    local api = BootyBayBrokerAPI
    if api and api.GetItemPrice then
        return api.GetItemPrice(item) -- copper, source, ageSeconds, or nil
    end
end
```

### Keep a cache that refreshes

Put this in a file of an addon that lists BootyBayBroker under `## OptionalDeps`. Cache only
while `RegisterForPriceUpdate` has answered true: without it nothing tells you a cached answer
has gone stale, so ask each time.

```lua
local ADDON_NAME = ...
local cache = {}
local told = false

local function CachedValue(item)
    local api = BootyBayBrokerAPI
    if not (api and api.GetItemPrice) then return nil end
    if not told then return (api.GetItemPrice(item)) end
    -- A nil before BootyBayBroker has read its prices means "not yet": keep nothing.
    if not api.PricesReady() then return nil end
    local held = cache[item]
    if held == nil then
        held = api.GetItemPrice(item) or false
        cache[item] = held
    end
    return held or nil
end

local function OnPricesUpdated()
    cache = {}
    -- repaint whatever shows these values
end

if BootyBayBrokerAPI and BootyBayBrokerAPI.RegisterForPriceUpdate then
    told = BootyBayBrokerAPI.RegisterForPriceUpdate(ADDON_NAME, OnPricesUpdated) == true
end
```

### Add a line to a tooltip of your own

Adding a line to the game's item tooltip works too, but BootyBayBroker already draws a price
there whose leading figure can differ from this answer: label yours so the two are not mistaken
for one another.

```lua
local function AddPriceLine(tooltip, item)
    local api = BootyBayBrokerAPI
    if not (api and api.GetItemPrice) then return end
    local copper, source, ageSeconds = api.GetItemPrice(item)
    if not copper then return end
    local label = "BootyBayBroker (" .. source .. ")"
    if ageSeconds then
        label = label .. " " .. math.floor(ageSeconds / 60) .. " min ago"
    end
    tooltip:AddDoubleLine(label, GetCoinTextureString(copper))
end
```

### Leave locked items alone

A BootyBayBroker whose table lacks `IsPlayerLocked` may already hold locks and cannot say
which: leave every item alone there.

```lua
local function MaySell(bag, slot)
    local api = BootyBayBrokerAPI
    if not api then return true end
    if not api.IsPlayerLocked then return false end
    return not api.IsPlayerLocked(bag, slot)
end
```

## The older call

Before this table existed, some addons read BootyBayBroker's prices by calling
`addon:ItemUnitValue(itemID)` (a colon call) on the addon object, reached with
`LibStub("AceAddon-3.0"):GetAddon("BootyBayBroker")`. That call keeps working as it does, and
its first answer stays one item's value in copper. It is not this contract: it names no
source and no age, it may answer a figure from another player's scan, and it does not wait
for `PricesReady()`. New code should call `BootyBayBrokerAPI.GetItemPrice`.

## What is not the contract

Nothing else on BootyBayBroker's addon object and nothing in its saved variables is kept
stable for other addons: both change between releases without notice.
