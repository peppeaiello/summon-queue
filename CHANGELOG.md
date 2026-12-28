# Changelog

## 1.1.0

- New ON/OFF switch in the options (also `/sq on` and `/sq off`). Off: the keyword is ignored, no whispers, no sound, and the queue is emptied. The choice is saved for each character.
- The minimap icon is grey while the addon is off.
- Several keywords, with a comma between them (for example `123, summon`). Text after the keyword is fine: `123 pls`.
- Group members can also whisper you the keyword.
- New option, off at first: tell the group whom you are summoning, so that they click the portal.
- The queue window shows your Soul Shards, in red when they are too few for the queue.
- Fixed: the addon answered the keyword on characters that cannot summon. It now works only on a warlock who knows Ritual of Summoning.
- Fixed: pressing the key again during the ritual could mix up the players in the queue. The button now stays on the same player until the cast ends.

## 1.0.0

- First release.
- Group members who type the keyword (default `123`) in party, raid or instance chat join the summon queue.
- One button, key binding or macro targets the next player who still needs a summon and casts Ritual of Summoning.
- Players who come near you, leave the group, or get summoned leave the queue; offline and dead players are skipped.
- Minimap button (works with minimap button collectors) and an options window, also in Options > AddOns.
