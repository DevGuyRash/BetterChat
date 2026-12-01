# BetterChat engine

The client loads the global `BetterChat`. A UI can require `BetterChat/Engine` to subscribe to composition changes early. Use the game-dependent calls after the client has loaded. All API calls below use dot syntax.

## Compose and send

`composition()` returns a copy of the current draft. Pass the complete table to `setComposition({stream="whisper", recipient="Bob Smith", message="hello"})`. Keep the exact username in the model. `BetterChatComposer.quote(name)` formats a display label. `subscribe(function(draft) ... end)` subscribes to composition changes and returns an unsubscribe function. The vanilla row already uses this model. Its unsubmitted text, including an unfinished quoted name, survives losing focus. A completed whisper keeps its recipient for the next message. An unknown stream, including `command`, returns `false, "unknown-stream"` and preserves the draft.

Call `setInputMode("segmented")` for the chip and segmented layouts, and `setInputMode("classic")` for a slash-prefixed row. A segmented message box holds only the body and preserves its destination when cleared. A leading stream prefix from vanilla’s stream table selects that stream as soon as its separating space is typed or pasted. For example, `/f meet at base` selects Faction and leaves `meet at base` in the entry. A bare stream shortcut also selects its stream on Enter. A whisper prefix replaces any previous recipient. A pasted `/w "Bob Smith" hi` fills all three fields. For an unfinished whisper recipient, `subscribe(function(draft, focus) ... end)` receives `focus == "recipient"`, even when the new draft equals the old one. Synchronize the fields from the draft, then focus the recipient box on that hint. Other updates omit the hint. Unrecognized slash commands stay in the entry for the stock local command handler on Enter. In segmented mode, picking a stream or whisper recipient preserves a pending command and sets the destination for the next chat message. If vanilla’s newline handling would turn a local command into a stream send, Enter retains the text and shows the `invalid-command` halo through `reasonText`. Clear or submit a pending command before switching layouts. Check the mode setter's boolean result before changing the layout.

Open faded chat with `ISChat.instance:focus()` before focusing a custom field. Unfocus the custom field when dismissing it. The engine handles the game's Tab event only while the vanilla message entry itself has focus.

`streams()` returns rows with `name`, `available` and an optional `reason`. A stream on another vanilla tab reports `wrong-tab`. Select the appropriate tab before sending. `canSend()` returns a boolean and an optional reason. `send()` rechecks policy, then returns a boolean, an outcome or rejection reason, and a local attempt ID if dispatch began. Only a successful handoff clears the message. Outcomes include `handed-to-game`, `parser-rejected` and `outcome-unknown`. A rejection keeps the draft. Empty Enter releases chat focus. Other rejected submissions retain the draft and use vanilla wrong-tab or slow-mode feedback, or a player halo showing the reason. The Enter handler also sets `lastResult`. Server commands typed into the vanilla row retain their stock handler. The typed send API accepts chat streams only.

Up and Down use the current vanilla tab’s command log. In segmented mode each recalled chat line restores its stream, recipient and body together. An unprefixed vanilla history line uses that tab’s default stream. A recalled local command stays a command. The first Up saves the draft for that tab. Down past the newest line restores the original stream, exact recipient, and unsent text, including a pending local command. Recall never requests recipient focus.

`history(stream)` returns the last 50 attempted sends on that stream, oldest first. Each row holds the original composition, attempt ID, attempt time (`at`, game timestamp in milliseconds) and outcome. For outgoing whisper conversations use the recorded recipient. A later chat event has no established recipient.

## Names and observations

`roster(prefix, order)` returns one row per exact name, with `name`, `lastSeen`, and a `sources` map of source name to observation time in milliseconds from the game's clock. Prefix matching is literal and case-insensitive. The default sort is by name. Pass `"recent"` to sort most recently seen first. Nearby and scoreboard replies each replace their own snapshot (up to 256 entries). Looking up candidates refreshes nearby players at most once a second and requests the scoreboard at most once per 30 seconds. A timestamp describes when the client saw a name. A server can withhold its scoreboard. Recent chat contributes up to 128 author strings, which can include non-player authors. The UI should label each source and allow a manually entered name.

`candidates(fragment)` returns exact usernames in cycle order. Recently handed-off whisper partners come first, followed by recent sightings with alphabetical ties. Save the fragment from the field's last typing event and call `resetCycle()` on a new edit. Pass that saved fragment to `cycle(fragment, 0)` for the next forward preview, `cycle(fragment, 1)` for Tab or `cycle(fragment, -1)` for Shift+Tab. Keep the saved fragment when inserting the selected name. All three operations share a snapshot. The classic row resolves an unquoted recipient to the longest complete roster match. If Bob and Bob Smith are both listed, quote Bob explicitly to send him a message that begins with “Smith”. Quote an unlisted multiword name explicitly, or enter it directly in the segmented recipient box.

`messages(afterId)` returns retained observations newer than an optional numeric cursor, oldest first. Save the last row's `id` to ask for new observations. The engine keeps 200. Each has `author`, `message`, `at`, the vanilla `tab`, `classification`, `rawType` when available, and the four raw flags `isLocal`, `serverAuthor`, `serverAlert`, and `fromDiscord`. Muted authors are skipped. Treat unknown messages as unclassified. The confirmed classifications are `say`, `shout`, and `general`. Unconfirmed types retain their raw value for inspection. Message history lives in memory for this connection. `mention` is true for a literal, case-insensitive, whole-word occurrence of the local username, full character name or a registered term. Letters, digits and underscores count as part of a word. Call `setMentionWords(words)` with an array on settings load and change. It replaces the extra terms for subsequent observations and accepts up to 32 entries of up to 128 characters each.

The UI owns preference persistence through the game’s Mod Options.

## Build and exercise

From the repository root with stagehand and unzip on PATH, run the following commands. Packaging creates the stagehand mod ZIP and manifest under `dist/` and assembles the unpacked Workshop folder at `dist/Workshop/BetterChat/` with its top-level `workshop.txt`. No Workshop ID has been assigned.

```sh
taskset -c 0,1 cargo xtask package
taskset -c 0,1 cargo xtask lint
taskset -c 0,1 cargo xtask test
taskset -c 0,1 env __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json LIBGL_ALWAYS_SOFTWARE=1 stagehand scenario --attempts 1 --software-gl --clients 3 --server-ini ChatMessageSlowModeTime=1 --mod Contents/mods/BetterChat --evidence ".lab/whisper-$(date +%s)" tests/lab/composer.toml tests/lab/types.toml tests/lab/whisper.toml
```

The environment in the scenario command selects Mesa for Xvfb and the clients on this host. The first two clients reached gameplay. The machine guard stopped the third during startup at its 8 GiB available-memory threshold. A successful whisper receipt also needs the game to initialize its chat nickname to the connected account. [Recorded game facts](game-facts.md)

Stagehand creates a separate cache per process and assigns the admin account to client zero. The scenario uses ordinary clients one and two, drives the vanilla row and checks receipt of the fixture body and author at the other client. Its response includes the observed type string and flags. Stagehand assigns usernames itself. Its CLI cannot create a client account with a space in its name. The row integration fixture exercises that case in kahlua-rs.
