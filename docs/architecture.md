# Architecture

BetterChat is two independently useful parts: a Project Zomboid Build 42 client mod written in Lua, and an optional desktop companion written in Rust that relays chat to Discord, Slack or Telegram. Every in-game feature works without the companion.

**Status: accepted for implementation (2026-12-01).** The owner's policy decisions are settled. Relay enablement remains conditional on the relevant real-game probes and protocol acceptance tests. Failed or inconclusive verification leaves the affected capability disabled; it never permits inferred identities, guessed classification, weaker authorisation or automatic retry of ambiguous sends.

## Owner decisions

These supersede earlier proposals, including the first plan to paste tokens into the mod's settings.

- Services: Discord, Slack and Telegram, all two-way. WhatsApp is out because its API delivers incoming messages only to a public HTTPS webhook.
- The relay runs in a separate companion program, Rust-first, in this repository; the mod stays Lua.
- Tokens are entered in the companion and kept in the OS credential store, never in the game.
- Relay is off by default, with separate opt-ins per stream, per (server, account) grants and a notification-only mode.
- Ambiguous remote sends are never retried automatically.
- The companion is a desktop window with an optional tray icon over a core shared with a command-line interface.

## Fixed points

- The mod is Lua, because the game runs no other language for mods. It ships through a plain Steam Workshop subscription. BetterChat contains client-side Lua only. On stock multiplayer clients, the server must list BetterChat for it to load. No BetterChat server scripts, server-side relay or relay credentials are required. Each player independently chooses whether to use the optional companion.
- Mod Lua has no network access (no exposed class offers HTTP, sockets or process execution), so anything that leaves the game goes through the companion.
- Everything outside the game is Rust: the companion, the build and the test tooling.

## Trust boundaries

The shared Lua directory (`<LuaCacheDir>/BetterChat/`, normally `~/Zomboid/Lua/BetterChat/`) is an **untrusted message transport**. Every installed mod can read and write it. It is never a credential store, never the authority for where chat may go, and never proof that a record came from BetterChat. A current challenge echo establishes freshness for a game-reported server and account, but a mod that can read and write the exchange can impersonate that peer.

| Where | What lives there |
|---|---|
| Shared Lua exchange directory | Bounded message batches, acknowledgements, session identifiers, non-secret status, settings the player requests in game |
| Companion-private state | Approved controller identities, destinations, maximum relay permissions per (server, account), routing maps, transfer ledger, short-lived pending messages |
| OS credential store | Bot and app tokens (Windows Credential Manager, macOS Keychain, Secret Service). An unavailable or locked store is a visible condition, never a silent plaintext fallback. |

- **Credentials never enter Lua.** They are entered in the companion.
- **The effective relay policy is the companion's grant intersected with the in-game selection.** In-game settings can narrow what is relayed; widening it (a new destination, another stream, a new server or account, a different controlling account) needs confirmation in the companion. The companion's pause is the authoritative stop.
- **Grants are scoped to a (server, account) pair, and this is mandatory.** The pair is keyed on the real connection identity and account identifier available to Lua (established by an in-game probe), never on display names. An unrecognised or ambiguous pair inherits nothing: the companion asks again or allows a session-only approval. Aliases and identity changes are never merged automatically. Approval comes before content capture: until then only the metadata that identifies the connection is exchanged, and nothing private waits in an outbox for consent. A remembered grant reuses permissions, never a previous attachment's queued commands or reply mappings.
- **A grant names destinations, streams and directions.** Permission to export chat and permission to speak as the player are separate. "Export this faction" never becomes "export any faction I later join"; a pending reply to a faction or safehouse conversation is rejected when the original destination can no longer be established.
- **The protocol carries typed chat operations only**: no generic HTTP request, file read, shell command, executable path, provider method or server command. Remote input never reaches vanilla `onCommandEntered` (which forwards unknown slash commands to the server).
- **Remote control is accepted only from the controller's authenticated account id on each service**, in an approved conversation. Display names, quoted labels and forwarded text are not authorisation. Replies route by the companion's stored mapping from the external message to the original game session and player.
- **Relayed text is untrusted presentation data**: mentions disabled (`allowed_mentions` on Discord, no auto-parse on Slack), formatting escaped, link previews suppressed where possible.
- **Transport errors are redacted** before logs or status files (a Telegram Bot API URL contains the token).
- **What this cannot do**, stated plainly: a hostile co-installed mod can fabricate records or a heartbeat in the shared directory; the companion cannot authenticate one Lua mod against another. Credentials and external authority are restricted; game-originated content is trusted only as far as the installed mod environment.

## Privacy

- Relay starts **off**. Enabling it shows what will leave the game and where it will appear.
- Whispers, faction, safehouse and admin chat each need their own opt-in; personal and shared destinations are distinct. Optional correspondent restrictions for whispers. A notification-only mode sends "new whisper from X" without the body (the name and timing are still exported metadata).
- Nothing is captured while export is off; pre-activation history is never replayed.
- Turning a stream or destination off cancels pending exports and replies that no longer fit the policy. Copies already sent cannot be recalled.
- Transfer queues, diagnostic logs and optional chat history are separate stores with separate retention. Logs carry operation ids, decisions, error categories and outcomes, never tokens and not message bodies by default.
- A client mod cannot verify other players' consent. The setting says what it does and that it must follow the server's rules; nothing is labelled "consent verified".

## File protocol

Files only, because they are the one channel available. Lua can create, append and truncate files with the extensions `ini`, `cfg`, `txt`, `log` or `json`, but cannot delete, rename or list them. Lua writes and reads UTF-8.

- **Fixed batch slots, single writer per file.** Lua owns two outgoing slots (`outbox-0.log`, `outbox-1.log`). A published batch carries protocol version, attachment, generation, sequence range, record count and explicit completion framing with an integrity check over the payload, and stays unchanged until the companion acknowledges that exact attachment, generation and range; only then does Lua truncate and reuse the slot. The companion never truncates Lua's files.
- **Inbound snapshot.** The companion publishes a snapshot of still-pending commands by writing a temporary file and replacing the snapshot. A replacement keeps every unacknowledged command. Lua only reads it.
- **Control records** (heartbeats, acknowledgements) are published independently of data slots so they advance even when the slots are full; Lua-written control snapshots alternate framed generations to detect torn writes.
- **Why explicit framing**: `BufferedReader.readLine()` returns a final line at end of file whether or not the writer finished it, so a received line does not prove a complete record.
- **Attachments.** A relay attachment binds one running game connection and local-player incarnation. Reconnecting, changing server or account, or restarting either side invalidates pending game-send authority. Liveness must advance; a recent-looking file is not enough. Identifiers prevent accidental replay and cross-session routing; they do not authenticate.
- **Bounds.** Maximum file bytes, records, JSON depth, pending messages, message age, retained mappings and work per poll are specified, with visible overflow behaviour: outgoing observations are dropped with a count; new remote commands are rejected rather than displacing accepted ones.
- Opaque service ids travel as strings (Lua numbers are exact only to 2^53).
- Polling targets about once a second, throttled on the game thread and measured.

## Delivery guarantees

- **One accepted external action has one stable internal command identity, assigned to at most one attachment and never reassigned after interruption.** Providers redeliver (Slack documents Events API retries), so before publishing a command to Lua the companion durably records the provider's canonical action identity (installation or account, conversation and message) against the command and its attachment. Redelivery consults that record; a restart does not erase the decision. Message edits are not executed as new sends. Deduplication records are not evicted while their action could still be accepted as fresh; retention, freshness rejection and high-water marks are designed together. A lost or corrupt ledger stops remote sending rather than starting empty.
- **Lua marks a command's attempt consumed after validation and immediately before invoking the game function.** An error after invocation begins is an uncertain outcome. Restarting the Lua adapter invalidates the attachment instead of recovering old commands into a fresh deduplication table.
- **Remote chat into the game: at most one automatic send attempt per attachment, never retried after an ambiguous interruption.** The phone sees an honest state: queued, rejected, expired, handed to the game, or outcome unknown. "Delivered" is never claimed without a game acknowledgement. A user retry is a new request, with a warning when the earlier outcome was unknown.
- **Acknowledgements say exactly what they mean**: ingested by the companion, posted to the provider, or handed to the game are three different states.
- Provider sends use provider duplicate suppression where it exists (Discord `nonce` with `enforce_nonce`, which only covers a few minutes).

## Operational rules

- **Pause and revocation are acknowledged transitions**, not instant cancellation. The companion stops scheduling new external sends at once but cannot recall a request already in flight or a command Lua has already read. Revocation is published, permission and attachment are rechecked immediately before game dispatch, and "stop requested" is distinguished from "game-side sending stopped". Resuming never resurrects work cancelled by the pause.
- **One companion core per canonical exchange path and private data root.** The window and CLI lock the private state for that path. Use the same path for both when a directory is reachable through a bind mount or a case-folded Linux alias. **One game producer per exchange directory** is the supported arrangement in the first version; the companion's lock does not enforce exclusivity among game-side writers.
- **Version mismatch disables only the bridge.** The protocol has an explicit compatibility rule; an unsupported version or a missing required policy field produces a clear incompatible state, never guessed defaults. In-game chat features keep working.
- **Reads are not bounded by the API.** If `BufferedReader.readLine()` is the only usable read, a hostile mod rewriting the exchange files can make a read allocate without limit before any length check. Unless an in-game probe finds a bounded read, this is stated as a known limitation; fixed slots bound BetterChat's own writes, not a hostile writer.

## The mod

- **One composition model** holds stream, recipient and message separately. The classic single-line input and the segmented input (stream chip, recipient, message) are two views over it, not two parsers.
- **Exact usernames internally.** Display quoting and wire encoding are separate: the recipient box shows the name plainly; the send adapter writes `Bob hi` or `"Bob Smith" hi`, because the game's whisper parser (`("[^"]*\s+[^"]*"|[^"]\S*)\s(.+)`) accepts a quoted recipient only when it contains whitespace. Names the parser cannot represent are refused with a reason, not escaped by invention.
- **Tab depends on context**: cycling literal-prefix recipient matches while editing a recipient; otherwise switching streams without losing the draft. A failed match never changes the destination.
- **The roster is not an online oracle.** It merges the scoreboard (only when the server grants it), `getOnlinePlayers()` (players the client knows about) and recent chat authors, keeps source and freshness, and always allows manual entry. Addressing uses usernames, not display names.
- **Pure modules** (composition, completion, quoting, roster ordering, serialization, protocol state, send policy) take plain tables and never call the game. **Small effect adapters** do: chat observation, chat dispatch, roster, files, UI hooks. Every Java method used is checked against the installed jar.
- **One send gate** for local and remote messages rechecks connection, stream availability (`checkPlayerCanUseChat`), recipient representation, the message limit and the shared slow-mode state immediately before dispatch. An unavailable destination is never silently replaced by general chat.
- **Lifecycle.** BetterChat installs on the existing chat instance if there is one, otherwise after the vanilla chat is created; installing twice is a no-op. It accounts for callbacks vanilla already registered by function identity (`SwitchChatStream`, `OnAddMessage`, key handlers), for vanilla focus restoring the last command and unfocus clearing the entry, and for tab id not being stream identity (say, yell, whisper, faction, safehouse and general share a tab).
- **Message classification** uses `ChatMessage:getChat():getType()` (`general`, `whisper`, `say`, `shout`, `faction`, `safehouse`, `radio`, `admin`, `server`), mapping only explicitly recognised string forms confirmed by an in-game probe. Unknown classification is not exported. Muted authors are filtered before export. What `isLocal()`, `isServerAuthor()`, `isServerAlert()` and `isFromDiscord()` mean is established by observation before any of them is relied on; `isLocal()` is not assumed to mean "authored by this player", and `getDatetime()` is presentation metadata, never an identifier or an expiry clock.
- **The send path is authoritative for an outgoing whisper's recipient**, never the later chat event. Dispatch records the exact recipient and a local operation id (an attempt, not a delivery); the recipient is never reconstructed from the composer, the last whisper partner or a matching body. The locally annotated attempt is the one canonical export, and the matching self-authored echo is excluded once that classification is proven. An outgoing whisper sent outside BetterChat's send path is unrouteable unless a verified source supplies its counterpart.
- **Loop suppression uses BetterChat's own origin metadata**, kept separate from the game's flags; `isFromDiscord()` is not "came from the companion".
- **Send functions as Lua sees them** (`@LuaMethod` names): `processSayMessage`, `processShoutMessage`, `proceedPM`, `proceedFactionMessage`, `processSafehouseMessage`, `processGeneralMessage`, `processAdminChatMessage`.
- **Bounded work and memory.** Vanilla's `chatMessages` list grows without limit; BetterChat's own history and search are capped.

## The companion

- A small desktop window (egui/eframe) with an optional tray icon, over the same core as a command-line interface: setup, credential entry, controller and destination confirmation, connection status, a test message and a prominent pause.
- The window is the reliable control surface; the tray is an enhancement. Tray backends are chosen through Cargo features on purpose (on Linux the default `tray-icon` backend pulls in GTK and AppIndicator; KSNI avoids them), since a runtime option does not remove compiled-in dependencies. A failed tray icon never leaves an invisible relay running.
- Closing the window means exit unless the player enabled "keep running". The relay core runs independently of repainting, visibility and minimisation.
- Credential-entry buffers are excluded from eframe persistence and from `Debug`/diagnostic formatting. `keyring` is pinned with explicit backends, and locked, unavailable and missing-entry states are tested.
- Provider adapters normalise to the same events and typed send requests; the game never sees provider details.
  - **Discord**: Gateway for incoming events, HTTP API for sending. Direct messages with the app do not need the privileged Message Content intent.
  - **Slack**: Socket Mode (app-level token plus bot token), no public endpoint. Envelope acknowledgement is separate from game delivery.
  - **Telegram**: `getUpdates` long polling with offset confirmation; refuses to run while a webhook is configured rather than removing someone's webhook; rejects updates older than the attachment (Telegram keeps pending updates up to 24 hours).
- Runs unelevated, touches only the exchange directory and its own state, and never cleans up outside them.
- Released for Windows, macOS and Linux from GitHub Releases. The mod links to the release page and to each service's own setup documentation.

## Verification

| Layer | Covers |
|---|---|
| Rust tests | Protocol parsing, authorisation, routing, queue state, provider retries, expiry, crash recovery, filesystem fault injection |
| Lua unit tests (stagehand on kahlua-rs) | Composition, quoting, completion, roster ordering, serialization, protocol state, send policy |
| Shared fixture corpus | The same protocol cases, with independently specified expected results, run by both Rust and Lua: malformed and truncated frames, duplicates, stale sessions, oversized input, identifier precision, unknown versions |
| Real-game stagehand scenarios | Chat behaviour, event lifecycle, capabilities, slow mode, several clients, reconnects; ordinary non-admin players, restricted scoreboards, names with spaces and pattern characters, remote replies interleaved with manual chat under slow mode, death or disconnect with a queued reply, a server change before a phone reply arrives, two clients where only one uses BetterChat |
| Platform and application tests | File replacement on Windows, macOS and Linux, credential-store failure, startup and shutdown, the desktop window, real provider smoke tests |

Before any relay stream is enabled, in-game probes establish connection and account identity, message classification and whisper counterparts, the meaning of the message flags, and whether a bounded read exists; tests cover provider redelivery, crashes around dispatch, attachment changes and revocation. Streams and providers are enabled one at a time as their evidence arrives; an unverified one stays disabled without blocking the others.

kahlua-rs runs are fast feedback, not the game's own interpreter; behaviour is confirmed in the real game. stagehand's game sessions are Linux; they say nothing about Windows or macOS behaviour of the companion.
