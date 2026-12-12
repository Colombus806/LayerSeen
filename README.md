# LayerSeen

A small World of Warcraft add-on (Forever, Classic Era, TBC Anniversary) that remembers which layers you stood on in each zone. After every layer move it tells you whether the layer is **new** or one you **already saw** a few minutes ago. This helps you visit each layer of a zone once.

It reads creature GUIDs from the game itself. It does not read, call or change any other add-on.

## What you see

- A small window you can move, with:
  - the current layer number and its status: `NEW`, `ALREADY SEEN 6 min ago`, or `same layer as before the swap`;
  - how many different layers you saw in this zone during the window (15 min by default);
  - the list of those layers and when you left each of them.
- After each layer move, a raid-warning message. When the layer is not new, a warning sound plays as well.

## Commands

| Command | Effect |
| --- | --- |
| `/lseen` | Show or hide the window |
| `/lseen list` | Print the layers seen in this zone |
| `/lseen 20` | Count a layer as "already seen" for 20 minutes |
| `/lseen reset` | Clear the history |

## How it reads the layer

A creature GUID looks like `Creature-0-SERVER-INSTANCE-ZONEUID-NPCID-SPAWNUID`. On Forever, the `SERVER` part changes from one layer to another. After a move, LayerSeen waits a few seconds and ignores the creatures it saw before the move. It then needs two creatures that agree. If only one creature is around, it trusts that creature after 8 seconds and marks the reading with `?`. Pets and other summons controlled by players are ignored.

## Limits

- The game sometimes keeps the old number after a real move. In that case LayerSeen reports "same layer as before the swap".
- After a world refresh, old numbers may no longer mean the same layers. Use `/lseen reset` to start over.
