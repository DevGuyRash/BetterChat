# BetterChat engine

The client loads the global `BetterChat`. A UI can require `BetterChat/Engine` to register settings and composition listeners early. Use the game-dependent calls after the client has loaded. All API calls below use dot syntax.

## Compose and send

`composition()` returns a copy of the current draft. Pass the complete table to `setComposition({stream="whisper", recipient="Bob Smith", message="hello"})`. Keep the exact username in the model. `BetterChatComposer.quote(name)` formats a display label. `subscribe(function(draft) ... end)` subscribes to composition changes and returns an unsubscribe function. The vanilla row already uses this model. Its unsubmitted text, including an unfinished quoted name, survives losing focus. A completed whisper keeps its recipient for the next message.

`streams()` returns rows with `name`, `available` and an optional `reason`. A stream on another vanilla tab reports `wrong-tab`. Select the appropriate tab before sending. `canSend()` returns a boolean and an optional reason. `send()` rechecks policy, then returns a boolean, an outcome or rejection reason, and a local attempt ID if dispatch began. Only a successful handoff clears the message. Outcomes include `handed-to-game`, `parser-rejected` and `outcome-unknown`. A rejection keeps the draft. The vanilla Enter handler sets `lastResult` for a UI that wants to explain its outcome. Server commands typed into the vanilla row retain their stock handler. The typed send API accepts chat streams only.

`history(stream)` returns the last 50 attempted sends on that stream, oldest first. Each row holds the original composition, attempt ID and outcome. For outgoing whisper conversations use the recorded recipient. A later chat event has no established recipient.

## Names and observations

`roster(prefix, order)` returns one row per exact name, with `name`, `lastSeen`, and a `sources` map of source name to observation time in milliseconds from the game's clock. Prefix matching is literal and case-insensitive. The default sort is by name. Pass `"recent"` to sort most recently seen first. Nearby and scoreboard replies each replace their own snapshot (up to 256 entries). Looking up candidates refreshes nearby players at most once a second and requests the scoreboard at most once per 30 seconds. A timestamp describes when the client saw a name. A server can withhold its scoreboard. Recent chat contributes up to 128 author strings, which can include non-player authors. The UI should label each source and allow a manually entered name.

`cycle(prefix)` returns the next exact name from a snapshot of prefix matches, or nil. Call `resetCycle()` when beginning a new edit with the same prefix. The vanilla row supports Tab while typing a whisper name, including an unfinished opening quote for a multiword prefix. Repeated Tab rotates through those matches. An unmatched fragment keeps its destination. Tab in message context rotates through usable streams on the current tab and keeps the message.

`messages(afterId)` returns retained observations newer than an optional numeric cursor, oldest first. Save the last row's `id` to ask for new observations. The engine keeps 200. Each has `author`, `message`, `at`, the vanilla `tab`, `classification`, `rawType` when available, and the four raw flags `isLocal`, `serverAuthor`, `serverAlert`, and `fromDiscord`. Muted authors are skipped. Treat unknown messages as unclassified. The confirmed classifications are `say`, `shout`, and `general`. Unconfirmed types retain their raw value for inspection. Message history lives in memory for this connection.

## Player settings

Register each key with `registerSetting("theme", "default")`. Read its value with `setting("theme")`. Write with `setSetting("theme", "night")`, which returns false if there is no player, the key is unregistered, or the value has the wrong type. Defaults can be strings, booleans or numbers. Values live in the current character's saved mod data. A new character starts with defaults. Use this store for ordinary preferences only.

## Build and exercise

From the repository root with stagehand and unzip on PATH, run the following commands. Packaging creates the stagehand mod ZIP and manifest under `dist/` and assembles the unpacked Workshop folder at `dist/Workshop/BetterChat/` with its top-level `workshop.txt`. No Workshop ID has been assigned.

```sh
taskset -c 0,1 cargo xtask package
taskset -c 0,1 cargo xtask lint
taskset -c 0,1 cargo xtask test
taskset -c 0,1 env __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json LIBGL_ALWAYS_SOFTWARE=1 stagehand scenario --attempts 1 --software-gl --clients 3 --mod Contents/mods/BetterChat --evidence ".lab/whisper-$(date +%s)" tests/lab/types.toml tests/lab/whisper.toml
```

The environment in the scenario command selects Mesa for Xvfb and the clients on this host. The first two clients reached gameplay. The machine guard stopped the third during startup at its 8 GiB available-memory threshold. A successful whisper receipt also needs the game to initialize its chat nickname to the connected account. [Recorded game facts](game-facts.md)

Stagehand creates a separate cache per process and assigns the admin account to client zero. The scenario uses ordinary clients one and two, drives the vanilla row and checks receipt of the fixture body and author at the other client. Its response includes the observed type string and flags. Stagehand assigns usernames itself. Its CLI cannot create a client account with a space in its name. The row integration fixture exercises that case in kahlua-rs.
