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
- **Who is online**: `getOnlinePlayers()` on a client returns `GameClient.instance.getPlayers()` (players the client currently knows about, typically nearby). The full list comes from `scoreboardUpdate()` → `Events.OnScoreboardUpdate(usernames, displayNames, steamIDs, pings)`. The server answers that request only for roles with the `SeePlayersConnected` capability (or `GetSteamScoreboard` with the `SteamScoreboard` option) and honours `DisableScoreboard`/`HideAdminsInPlayerList`. So a complete roster is not guaranteed for ordinary players.
- Mod options API: `media/lua/client/PZAPI/ModOptions.lua` (attached). Its text entries display in plain text.

## Message objects

- `ChatMessage` exposes `getChat()`, `getAuthor()`, `getText()`, `getTextWithPrefix()`, `getDatetime()`, `isServerAlert()`, `isServerAuthor()`, `isFromDiscord()`, `isLocal()`, `isShowInChat()`, `getTextColor()`, `getCustomTag()`, `getRadioChannel()` and `isScramble()`.
- `ChatBase` (from `getChat()`) exposes `getType()`, `getID()`, `getTabID()`, `getTitleID()`, `getColor()`, `getRange()` and `isEnabled()`.
- `getType()` returns `zombie.network.chat.ChatType` with values `notDefined`, `general`, `whisper`, `say`, `shout`, `faction`, `safehouse`, `radio`, `admin`, `server`. The enum class is not in the exposed class list, so Lua sees an opaque value; its string form must be confirmed in game before classification relies on it.
- The meaning of `isLocal()`, `isServerAuthor()`, `isServerAlert()` and `isFromDiscord()` for each case is not established by their names; observe before relying on them.
