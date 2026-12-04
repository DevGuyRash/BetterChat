# Game facts (Build 42.22.2)

Each fact below was read from the installed game's own files: the shipped Lua, or `javap` disassembly of `projectzomboid.jar`.

## Mod Lua has no network access

- The game exposes about 1,000 Java classes and the `LuaManager$GlobalObject` static functions to Lua. None of them offers HTTP, sockets, or process execution. A bytecode scan of every exposed class for `java.net.URL`/`HttpURLConnection`/`Socket`/`java.net.http` found only incidental references (resource lookup in `java.lang.Class`, `File.toURI` in logging and script loading). Nothing gives Lua a caller-controlled network request.
- The only outward-facing calls are `openURl(String)` (opens the system browser) and `activateSteamOverlayToWebPage(String)`. Both open a page for the user to see; neither sends data programmatically in a usable way.
- A Steam Workshop item cannot ship native code that the game runs automatically.
- The game's built-in Discord integration (`ServerOptions` Discord token/channel) is server-side only and relays general chat; a client mod cannot use it.

## File access from Lua

- `getFileWriter(path, createIfNull, append)` and `getFileReader(path, createIfNull)` resolve relative to `LuaManager.getLuaCacheDir()` (normally `~/Zomboid/Lua/`, or `<cachedir>/Lua` with `-cachedir`). Paths with `..` are refused.
- `getFileWriter` only allows these extensions: `ini`, `cfg`, `txt`, `log`, `json` (`LuaManager.ALLOWED_FILE_EXTENSIONS`). `.jsonl` is not allowed.
- Writer: `FileOutputStream(file, append)` wrapped in an `OutputStreamWriter` with UTF-8. Reader: `InputStreamReader` with UTF-8, wrapped in `BufferedReader` (exposed `readLine`).
- No file deletion, rename or directory listing for arbitrary files is exposed to Lua (only save/role/database deletion functions). Lua can create, append and truncate (append=false) files.
- Any other installed mod can read and write the same `~/Zomboid/Lua/` directory.

## Chat internals

- `media/lua/client/Chat/ISChat.lua` is attached in full. Streams: say `/s`, yell `/y`, whisper `/w`, faction `/f`, safehouse `/sh`, general `/all`, admin `/a` (admin tab). Sends go through the Lua globals `processSayMessage`, `processShoutMessage`, `proceedPM`, `proceedFactionMessage`, `processSafehouseMessage`, `processGeneralMessage` and `processAdminChatMessage`. These are the `@LuaMethod(name=...)` names; several Java method names differ in case (`ProceedFactionMessage`, `ProcessSafehouseMessage`, `ProcessAdminChatMessage`), so always check the annotation. `checkPlayerCanUseChat(command)` says whether a stream is usable. Incoming lines arrive via `Events.OnAddMessage(ChatMessage, tabID)`; tabs via `OnTabAdded`/`OnTabRemoved`/`OnSetDefaultTab`; Tab key fires `Events.SwitchChatStream`.
- Server options in play: `ChatMessageCharacterLimit`, `ChatMessageSlowModeTime` (slow mode, bypassed by the `IgnoreChatSlowMode` capability), `EmptyLinesInChat` capability.
- **Tab-completion bug (vanilla `ISChat.onSwitchStream`)**: splits the input on spaces, then `string.match(string.lower(username), string.lower(lastWord))`. The typed fragment is used as a Lua pattern (names containing `-`, `.`, `(`, `[`, `%` misbehave or error); it matches anywhere in the name, not as a prefix; it always picks the first match and never cycles; names containing spaces cannot be completed; it only runs when the input has more than one word.
- **Whisper parsing (`proceedPM`, Java)**: trims, then matches `("[^"]*\s+[^"]*"|[^"]\S*)\s(.+)`. A quoted recipient is only accepted when it contains whitespace; `"Bob" hi` fails while `Bob hi` and `"Bob Smith" hi` work. Quotes are stripped, then `ChatManager.sendWhisperMessage(name, text)`. `ChatManager` itself is not exposed to Lua.
- **Who is online**: `getOnlinePlayers()` on a client returns `GameClient.instance.getPlayers()` (players the client currently knows about, typically nearby). The full list comes from `scoreboardUpdate()` → `Events.OnScoreboardUpdate(usernames, displayNames, steamIDs, pings)`. The server answers every client (`ScoreboardUpdatePacket.processServer`): a role without the `SeePlayersConnected` capability gets every fully connected player except admins hidden by `HideAdminsInPlayerList` (roles with `HideFromSteamUserList`), and, when `DisableScoreboard` is on, only itself; a role with `SeePlayersConnected` gets everyone. So a reply proves someone offline only when it is the whole list, and a reply holding one name may be the player alone.
- **Whisper to someone not online**: the game answers itself, with a server chat line `Player "%1" not found` (`ChatManager`, `UI_chat_whisper_player_not_found_error`).
- Mod options API: `media/lua/client/PZAPI/ModOptions.lua` (attached). Its text entries display in plain text.

## Message objects

- `ChatMessage` exposes `getChat()`, `getAuthor()`, `getText()`, `getTextWithPrefix()`, `getDatetime()`, `isServerAlert()`, `isServerAuthor()`, `isFromDiscord()`, `isLocal()`, `isShowInChat()`, `getTextColor()`, `getCustomTag()`, `getRadioChannel()` and `isScramble()`.
- `ChatBase` (from `getChat()`) exposes `getType()`, `getID()`, `getTabID()`, `getTitleID()`, `getColor()`, `getRange()` and `isEnabled()`.
- `getType()` returns `zombie.network.chat.ChatType` with values `notDefined`, `general`, `whisper`, `say`, `shout`, `faction`, `safehouse`, `radio`, `admin`, `server`. The enum class is not in the exposed class list, so Lua sees an opaque value; its string form must be confirmed in game before classification relies on it.
- The meaning of `isLocal()`, `isServerAuthor()`, `isServerAlert()` and `isFromDiscord()` for each case is not established by their names; observe before relying on them.

## Live BetterChat observations (42.22.2, Linux)

A disposable stagehand session exercised the vanilla row and compared controlled sends against `OnAddMessage`. Say produced `say`, yell produced `shout`, and general produced `general` from `tostring(message:getChat():getType())`. For all three self-authored echoes, `isLocal()`, `isServerAuthor()`, `isServerAlert()`, and `isFromDiscord()` were false. The same flags were false when a second client received a general message from an ordinary player. In particular, `isLocal()` cannot identify the player's own sends. The classifier recognizes only these three type strings.

An ordinary player completed a literal prefix in the vanilla whisper row to a quoted username. Unfocusing and refocusing retained the recipient and body. The native parser returned the exact username. A separate probe with `"Spaced Lab Name"` reached the dedicated server with all three words in the recipient field. Stagehand did not log in an account of that name.

The ordinary player's private-chat handshake identified its sender as `Bob` on the connection for `labplayer1`. The server's chat log explicitly rejected the mismatch and the client's chat log recorded a timeout creating the whisper chat. BetterChat's handoff succeeded before that failure. In the installed jar, `ChatManager.init` caches the player's `username` field in `myNickname`. The private-chat creation packet takes its sender from that cached field. Ordinary stream sends instead read `player.getUsername()` at dispatch. This run establishes the display and wire encoding and leaves received-whisper classification open. See `tests/lab/whisper.toml` for the receipt check and `tests/lab/types.toml` for the type and flag probe.

## Stagehand whisper account setup

The private-chat server handshake checks the sender string against the authenticated connection before it looks up either participant. In 42.22.2, `GameLoadingState$1.runInner` fires `OnGameTimeLoaded` after `IsoWorld.init` and before its call to `ChatManager.init`. The gameplay initialization packet also calls `ChatManager.init`, which takes the player's raw username. `IsoPlayer:setUsername` sets that field and `getClientUsername()` reads the connected account. Changing the player field after chat initialization cannot refresh the already cached nickname.

For a Stagehand regression fixture, assign the connected account with `player:setUsername(getClientUsername())` at `OnGameTimeLoaded` in the disposable client only. Include the local player's `OnCreatePlayer` hook for the later network initialization path. Keep this setup in Stagehand's client fixture. To cover a spaced recipient within two clients, give Stagehand per-client username and role inputs so client zero can use an ordinary account while the dedicated server retains a separate console admin. The game's `ServerWorldDatabase.isValidUserName` rejects several punctuation characters and enforces a trimmed length, and allows an interior space. Run the roster completion, handoff and peer receipt checks using the exact account string. Verify both players' roles and capture the received message's author, type and flags.

A follow-up session changed only the disposable client-zero connection file to log in as `Lab Friend One` and loaded the two identity hooks as a lab-only mod. On Linux 42.22.2, `Lab Friend One` reached gameplay, and both clients logged the expected account at `OnGameTimeLoaded`. Client zero also logged the account at `OnCreatePlayer`. The Stagehand machine guard stopped the run at 7.9 GiB available during client one's startup. The scenario had yet to check roles, submit a whisper or inspect a peer receipt. Whisper observations retain their raw type and remain unclassified.
