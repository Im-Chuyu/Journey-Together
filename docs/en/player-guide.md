# Companion field guide

[Project home](README.md) · [简体中文](../player-guide.md)

## Installation and controls

**Steam Workshop.** [Subscribe on Steam](https://steamcommunity.com/sharedfiles/filedetails/?id=3802676080), wait for the download to finish and enable Journey Together under **Server Mods**.

**Manual installation.** Open the [latest release](https://github.com/Im-Chuyu/Journey-Together/releases/latest). Under Assets, download the ZIP whose name starts with `Journey-Together-` and extract it into the game's `mods/` directory. Check that `mods/my_friends/modinfo.lua` and `modmain.lua` are in the same folder. Keep your own `AssistantAPI.json` and local assistant data when updating. Enable only one copy of the mod.

The server and all players need the same version. Update and enable the mod on both the forest and cave shards. Restart the server and any running assistant before rejoining.

Your first companion is Wendy, usually near the Florid Postern or another world entrance. An existing world restores its saved companion. You can choose a vanilla character or one supplied by another loaded mod. Compatibility depends on the character's custom inventory, equipment and actions.

Press `Alt+R` for the wheel and right-click a slot to change its command. Alt + right-click the companion for the inventory panel. Both interfaces support optional function keys and HUD buttons. Chat keywords use the selected companion language. Chinese has custom voice lines, while English and Russian use native character sounds.

## Friendship and orders

Affinity is personal to each player. It usually starts at 20 and grows through company, gifts and feeding. Attacking your companion lowers it. Following takes **at least 25** and work orders take **more than 50**. Within a priority tier, the latest valid follow request gets the lead. A request from someone at 90 or above has priority. Taking items, renaming and swapping characters or bodies have additional checks.

Use the companion's current name and a keyword in the same message. “Wendy, plant trees” uses seeds she carries around the spot where **she** received the order. “Wendy, this is home” marks the spot where **you** are standing. Wheel and chat orders have the same requirements. When she asks about rock fruit, Jellybeans or pickup permission, answer the question directly, without her name.

To end a fishing order, add **Stop Fishing** to a wheel slot and use it while your companion is fishing.

## Disconnecting during a body exchange

After a body exchange, you play the companion’s character while the AI plays yours. Reconnect with the same account within **15 real-time minutes** to continue the exchange. The host can set the grace period to 5, 15, 30 or 60 minutes. A running deadline survives a world save and restart.

After the grace period, the companion finishes her current action and returns to her own body. Another player can then swap with her. If you swapped from Wilson into Wendy, Wendy keeps what she was carrying after you logged out. When you rejoin, you get Wilson back with whatever he had at the handover. Anything dropped at logout stays on the ground. A body that died still needs to be revived.

Travel between the forest and caves and character selection at the portal preserve the exchange. If the two bodies are on different shards when time expires, both servers must be connected to finish the handover.

## Life at camp

A base covers a radius of 48 units. Your companion remembers nearby cookpots, ice boxes, salt boxes and chests. Marking camp lets you carry on travelling together. Once off duty she may rest on a free chair.

“Wendy, stay here” or **Hold Position** on the wheel marks where she is standing and keeps your camp in memory. She can step away for safety, food or a rescue and return when it’s safe. Say “Wendy, follow me” to leave together. For a short pause, the built-in “Wendy, wait for me” order lasts about five seconds.

With the model connected, ask her to do the chicken dance or blow a kiss. You can also name the gesture in your request, such as `/chicken` or `/kiss`. Petting a beefalo requires riding it, and tipping a hat requires wearing one.

- **Equipment.** At a player-designated base, a companion short of protection can use accessible materials to make a Football Helmet and Ham Bat, or try a Log Suit and Spear. Normal crafting requirements apply.
- **Food and weather.** A hungry companion looks for food their character can eat and can collect a finished dish when safe. Warly can cook at low hunger if he has no suitable carried food. Below 65% hunger, Wortox prefers pocket souls above a reserve of ten. Companions also use equipment to keep warm or dry.
- **Storage.** When idle, your companion puts spare supplies, gems, gears and trinkets in nearby chests. She prefers matching stacks and can use accessible chests throughout a camp you marked. She keeps provisions, useful gear and character essentials. Items you put in her inventory get eight minutes of protection. A tidy order makes room for ground loot by putting away excess supplies first.
- **From a distance.** On the same shard, you can ask Wickerbottom to read or ask your companion to use a Lazy Deserter while you are away. She checks nearby towers first, then searches the camp if she is at home. She needs a clear route to the target.
- **Character abilities.** Ask Wickerbottom to read a book by name. She can dismount and open a nearby bookcase or one at base. A book read from its shelf stays there. Wortox heals nearby injured players and releases one soul at a time to heal himself when safe and missing at least 20 health. Wigfrid can craft and charge an Elding Spear with the materials she carries.

## Combat and revival

The companion assists her current leader, chooses armour and tries to dodge incoming attacks. With poor equipment and low health, she may retreat. Issue Follow again to call her away from a fight.

A companion with a usable revival item or ability can help a dead player within 20 units, even while waiting or working independently. If the companion dies, her ghost calls for help twice. “Wendy, portal respawn” sends her to a portal. “Wendy, revive” or the wheel's Revive command searches for a resurrection point within 16 units.

If you become a ghost, your companion waits nearby. Ask her to follow in chat or use Follow on the wheel to travel together again. The usual 25 affinity minimum applies. If you float over water she cannot cross, she waits for you to return to a reachable spot.

## Board games

At 20 affinity, open the panel and choose **Games**. Play the companion, invite a player on the same shard, or select yourself to play both sides. An invitation expires after 45 seconds. Minimize the board to keep the game open. The world keeps running.

| Game | Rules |
| --- | --- |
| Gomoku | 15×15, Black moves first. Five or more in a row wins. No forbidden moves |
| Go | 19×19, Black first, area scoring and 7.5 komi to White. Two passes or an accepted count request opens scoring. Mark dead groups and confirm on both sides, or resume play |
| Chinese Chess | Red first. Select a piece and then its destination. Checkmate and stalemate both lose. Repetitions use simplified perpetual-check rules |

The companion accepts takebacks. Other players must agree. Disconnecting or changing shards ends the match. Match history records players and results separately for the forest and caves. Boards and chats are not archived.

## Optional local assistant

Enable model mode in the mod settings and match the six-digit game pairing code to the assistant (initially `321151`). Normal companion commands work with model mode off.

Give the whole job in one request, such as “Chop down 20 nearby trees and leave the logs on the ground.” If you need a specific yield, ask for “20 logs delivered to me.” The companion can split stacks to collect an exact quantity. You may hear a short acknowledgment before the final report. After an interruption, ask the companion to finish the remaining work.

- **Windows API.** Launch `StartVoice.vbs` from the mod folder. Enter your own DeepSeek API key in model settings, save and restart. The key holder pays for requests. Voice is optional. Hold `F9` to record and release to transcribe.
- **Windows browser.** Load `tools/companion_bridge/browser_extension` as an unpacked extension in Chrome or Edge. Sign in to a supported DeepSeek or Doubao chat page, refresh it and pair the extension using the assistant's **web connection code**.
- **Linux dedicated server.** Copy `AssistantAPI.example.json` to `AssistantAPI.json`, set the key and pairing code, choose regular pairing on both shards, and run `sh ./StartAssistantLinux.sh` with Python 3.10 or later. Admin-client mode can instead relay through an online administrator's Windows assistant.

The assistant can collect ingredients first, then decide how to cook and deliver the dish based on what the companion actually picked up. The current step appears above the input box. Open 发言选项 for private chat and speech options.

Offline Whisper detects the language of each utterance. The assistant asks the companion to reply in the language you used. On Windows, the mod’s Chinese language setting takes priority when normalizing simplified and traditional text.

For a building job, name the structure and say whether the companion may use nearby storage. The companion can check technology, fetch materials and refine common ingredients before building.

You can chat while the companion works or add a follow-up such as “Put the logs in storage when you’re done.” The companion may gather the drops and build a chest with spare materials unless you specify otherwise.

The assistant’s nearby view (附近现场) lists visible entities within 32 units at the last model decision. Search by name or prefab and double-click for details. The companion checks storage on demand. Open the action log (动作记录) to check what was picked up or delivered.

Choose 玩家 to see players and ghosts near the companion. A player speaking from another shard will be heard in public chat but won't appear on this list. Chat stays available even if both of you become ghosts. Death stops the companion's current task. You can give new orders after revival.

In public game chat, address the companion by name. Typed or spoken input in the assistant needs no name. Public messages can cross connected shards, while giving an item, reviving someone or following a player requires the same shard. After updates, restart the assistant and re-enter the world. Browser users should also reload the extension and refresh the chat page. [Assistant reference in Chinese](../../tools/companion_bridge/README.md)

### Model requests and privacy

DeepSeek API mode sends requests to DeepSeek. Browser mode enters them in the paired DeepSeek or Doubao chat. Requests can contain the command, recent messages, in-game player names or identifiers, the companion’s inventory and surroundings, and results of in-game actions or storage searches. Each provider handles and retains this data under its own terms.

Offline Whisper and Windows speech recognition transcribe audio on your computer. The assistant sends the transcript when you submit voice input. Keep API keys and pairing codes private, and redact them along with player identifiers and private chat before sharing logs or screenshots. [Security policy](../../SECURITY.md)

## Troubleshooting

For cave-enabled worlds, compare the forest, caves and client logs. Login timeouts such as `CURL ERROR (28)` and `ValidateGameSessionTokenResponse Network Failure` point to the server's connection to Klei. For repeated `PANIC: missing required prefab` errors in a new world, try creating a separate medium-sized world with default generation settings. Include the mod version, server type, character, reproduction steps and complete Lua stack trace when [reporting a problem](https://github.com/Im-Chuyu/Journey-Together/issues).
