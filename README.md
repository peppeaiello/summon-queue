# Warlock Summon Queue QoL

A summon queue for warlocks on **WoW Forever**.

Your group mates type **123** in party or raid chat. They join a queue, in order. You press **one key**: it targets the next player in the queue and casts **Ritual of Summoning** on them. No more scrolling the chat to see who asked first.

## How it works

1. A group member types `123` in party, raid or instance chat.
2. The Summon Queue window opens with their name and place in the queue. They get a whisper with their number (you can turn it off).
3. Press the button, your key binding or the "Summon Next" macro: it targets the first player who can be summoned and starts the ritual.
4. When the ritual starts, that player leaves the queue. If it fails or is interrupted, they go back to the front.

The queue keeps itself tidy:
- Players who come near you (they are already here) or leave the group are removed.
- Offline and dead players stay in the queue but are skipped until they can be summoned.
- Right-click a name to remove it.

## Options

Left-click the minimap button, or open Options > AddOns > Summon Queue:
- Whisper players their place in the queue
- Play a sound when someone joins
- Keep the queue window shown when empty
- Lock the queue window in place
- Show the minimap button
- Change the keyword (default `123`)
- Create macro, Add target, Clear queue

The minimap button works with minimap button collectors such as MinimapButtonButton. Right-click it to show or hide the queue window.

## Commands

| Command | What it does |
| --- | --- |
| `/sq` | Show or hide the queue window |
| `/sq options` | Open the options |
| `/sq add` | Add your target to the queue |
| `/sq clear` | Empty the queue |
| `/sq macro` | Create the "Summon Next" macro |
| `/sq whisper` | Whispers on or off |
| `/sq sound` | Join sound on or off |
| `/sq minimap` | Show or hide the minimap button |
| `/sq keyword <text>` | Change the keyword |

Key binding: Options > Keybindings > AddOns > Summon Queue.

## Good to know

- The game does not let any addon cast a spell by itself: every summon still needs your key press.
- In combat the button cannot change target (a game rule). The window tells you who it still aims at; it updates as soon as combat ends.
- Ritual of Summoning still needs two other group members to click the portal.

## License

GPL-3.0
