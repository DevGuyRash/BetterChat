# Driving the relay companion

The desktop window and the interactive CLI each hold one `betterchat_companion::Core`. The core owns the relay thread, provider workers, file exchange, private SQLite ledger and OS lock for the canonical exchange path. Closing the last owner joins its workers. Keep the same owner alive when the user explicitly chooses to keep running after closing the window.

## Setup and controls

| User action | Core call | What the window displays |
|---|---|---|
| Set up this exchange for the first time | `Core::initialize(exchange_directory)` | Creates the exchange and a separate private state directory. Setup refuses to overwrite existing private state. |
| Open an existing setup | `Core::open(exchange_directory)` | A new process starts paused. Show an already-running or unavailable-ledger error when returned. |
| Enter a token | Move the entry buffer into `credentials::Secret::new(string)`, then call `core.store_credential(key, secret)` | Check `OsCredentialStore.status(key)` through the `CredentialStore` trait. Display missing, locked/access-denied or unavailable distinctly. Exclude entry buffers from persistence and logging. |
| Connect an account | `core.connect(service)` | Poll `core.status()?.providers` for the verified installation, reconnect delay or redacted failure. Use a background UI task for credential-store calls. Slack requires both app and bot credentials. |
| Pair a controller | `core.begin_pairing(service)`, then poll `core.controller_binding(service)` | Show the returned code with “Send this code in a private message to your bot.” Clear it once the binding arrives or five minutes elapse. Starting again replaces the earlier code. |
| Allow this game session only | `core.confirm_session(&grant)` | Available for the currently observed server and account. The grant expires on game incarnation change, heartbeat loss or companion exit. |
| Confirm a route | `core.confirm(&grant)` | Show the exact server, account, service installation, conversation, controller, stream, target, export mode and permission to speak before confirmation. `core.grants(&session)` returns previously approved routes. |
| Start or stop | `core.resume()`, `core.pause()` | Show `status.phase` and `status.paused`. The game acknowledges stopping on a fresh challenge. Without a live game, the stop can remain unacknowledged. |
| Send a provider test | `core.test_message(&session, grant_id)` | Match the returned job id in `status.recent_transfers`. The fixed test text can be sent after explicit resume to a confirmed, connected destination even while game capabilities await verification. |
| Revoke a route | `core.revoke(grant_id)` | For an active attachment, show the stop request until `status.stop_acknowledged` records the game echo. An active relay negotiates a new attachment for any remaining routes. |
| Inspect a phone request | `core.command_status(command_id)` | Show the durable queued, expired, rejected, cancelled, handed-to-game or unknown decision while retained. A new request following an unknown outcome could repeat the message. |

`core.capabilities()` exposes the reviewed build gates. Both the Rust and Lua production tables currently disable live game relay. The eligibility checks intersect those gates, the exact private grant and the current in-game selection. Notification-only mode exports the author and timing. A whisper route can grant all correspondents explicitly or one exact correspondent. Every published observation and every reply mapping still identifies one actual counterpart. Faction and safehouse always require an exact target.

Private state is under the platform's per-user local application data directory, in a subdirectory keyed by the canonical exchange directory. The application locks that subdirectory before opening its ledger. Each provider account needs its own confirmed installation and conversation identifiers. The Discord and Telegram installation keys are bot ids. Slack uses the authenticated workspace and bot ids joined with a colon. OS credential entries use the service name `org.betterchat.companion`. Credential entry, setup and grants run unelevated.

The pairing result supplies the provider-authenticated `installation`, `controller` and private `conversation` IDs. Use the first two fields for either audience. For `Audience::Personal`, use the returned conversation as well. For `Audience::Shared`, obtain the intended shared conversation separately and show its identity before confirmation. The core rejects a shared grant pointing at the paired private conversation with `shared_destination_required`. A stale controller or installation yields `controller_binding_changed`. Pairing proves control of the sending account. Confirming the grant authorizes a particular destination and set of rights. Reconfirming the same rights or resuming an already running relay preserves the attachment and its pending requests. A connection or credential replacement clears pending pairing and its in-memory result. Existing JSON grants without an audience load as shared. Rust callers constructing a `Grant` supply its `audience` field.

Confirmed Discord guild routes can receive a reply with an empty content field. The companion informs the approved controller that content was unavailable and suggests mentioning the bot or using a confirmed DM. Rejection feedback contains the request identifier and reason. It can be sent while game relay is paused. Provider outage or queue saturation can still prevent a rejection from reaching the phone.

## Identity and grant decisions

Label `status.identity` “reported by the game” and ask the player to check the server and account they joined, because even a fresh echo can be fabricated by a mod with read/write access to the exchange. Enable both approval actions only when `status.identity_fresh` is true. This requires a heartbeat from the same incarnation echoing the current companion challenge within the last five seconds. All approval calls recheck under the relay lock. A missing, expired or different live session returns `session_changed`. An observed identity without a fresh echo returns `identity_unverified`.

Submit all rows selected in one click with `core.confirm_batch(&grants, lifetime)`, where `grants` is a slice of 1–16 grants with distinct IDs for the live session and `lifetime` is a `state::GrantLifetime`. A rejected row rolls back the entire batch. On success all rows have the requested rights and lifetime, and a changed batch retires the old attachment once. For `grant_saved_stop_failed`, count every row as saved and show the stop warning separately. An identical batch preserves the attachment. The single-route calls use the same transaction path.

Read `core.saved_grants(&session)` for a sorted list of `state::SavedGrant { grant, lifetime }`. The lifetime is `state::GrantLifetime::Remembered` or `Session`, including for existing entries and arbitrary CLI IDs. The older `grants` method still returns plain grant records. Key a window cache on the core instance, `status.identity` and `status.grants_generation`. Compare the counter for inequality. It advances when approvals change, a revoke commits, session approvals expire, or a failed grant-list read recovers. A grant-list error means the list is unavailable.

An existing ID names one server, account, service, installation, controller, audience, conversation, stream, exact target (including unrestricted whisper), and lifetime. The caller may update export mode and speaking permission under that ID. Reconfirming identical rights preserves the attachment. Reusing the ID for another route or lifetime returns `grant_id_conflict`. Different IDs covering overlapping destinations return `grant_overlap`, including a session-only route followed by Remember. Revoke the existing route explicitly before replacing it. `grant_capacity` means the installation-wide or per-session limit was reached. A rejected change preserves existing permissions. A corrupt stored grant returns `ledger`. Direct ledger callers receive `StateError::GrantIdConflict` for an occupied ID, `StateError::OverlappingGrant` for overlapping routes, `StateError::Capacity` for a full ledger and `StateError::GrantAbsent` for revocation of an absent ID.

| Operation result | Window action |
|---|---|
| Confirm returns `Ok(())` | Show the route as approved with the requested lifetime. |
| Confirm returns `grant_saved_stop_failed` | Count the route as saved. Show a separate warning that stopping the old attachment encountered an error. |
| Revoke returns `Ok(())` | Remove the route. Track any game-side stop separately. |
| Revoke returns `grant_absent` | The route was already absent. |
| Revoke returns `ledger` | Revocation failed. Keep the route visible and allow the user to retry. |
| Revoke returns `grant_revoked_stop_failed` | The route was removed. Show the stop warning separately. |

Grant changes retire pending commands and clear reply mappings in the same transaction as the permission change. Game acknowledgement is asynchronous. A request already exposed to the game can have an unknown outcome.

## Polling and Pause

`status`, `controller_binding`, `grants` and `saved_grants` read bounded in-memory snapshots. `core.pause()` closes admission for new relay work and wakes the worker without waiting for file or ledger I/O. Its success means the request was accepted. A request received during an earlier Pause attempt remains pending for the next attempt, including a retry after a ledger error. At counter exhaustion the call returns `pause_capacity`. Feedback to the approved controller (rejections, `queued` and outcome notices) is not cancelled by a Pause, whether it is queued or already being sent, and no Pause interrupts a notice in flight. Ending the approval (revoke, resume, game or heartbeat loss, disconnect) refuses a queued notice before any attempt. The ledger marks an outcome reported before submitting its notice. If the send never started, the relay reopens the outcome, including when a worker stops or is replaced with the notice still queued. The relay submits it again while the approval and an attached game still allow it. The outcome stays reported once the worker starts the provider send operation. This boundary includes provider preparation such as connecting or checking identity, even if the provider has yet to make a message request. This can leave the controller without a notice if the send ends ambiguously or the provider rejects it. The relay records those completion events as `outcome_unknown` or `rejected` when it receives them. A Pause also retires the attachment, so the outcomes of commands that the Pause itself retired are reported after the next confirmed attachment, within the ledger retention, and not while paused. A `rejected` or `queued` reply that is refused unsent is not repeated. A game command skipped before publication is cancelled when retired. Once the ledger records possible exposure the snapshot write is in flight and can still complete. Other mutations and `command_status` can perform I/O and belong off the rendering thread.

| Status | Meaning |
|---|---|
| `pause_requested` | The worker still needs to finish applying Pause. Show “Stopping”. A concurrent resume may return `pause_pending`. |
| `pause_error` is present | Applying Pause encountered the named error. Report it and allow another Pause. A completed Pause attempt replaces the error and a successful resume clears it. |
| `paused` | The local relay is paused. Use this flag to choose the Resume control. |
| `stop_pending` | The current game-side stop awaits acknowledgement, including when `identity` is absent. |
| `stop_acknowledged` | The game echoed the current challenge with no attachment. A newer echo reporting an attachment reopens the stop request. When `paused` is false, remaining approved routes may reattach. |
| Both stop flags are false | There is no outstanding stop request or current game acknowledgement. At startup the local relay is paused in this state. |

## CLI

Build with `taskset -c 0,1 cargo build --manifest-path companion/Cargo.toml -j 2` on Linux. Run `betterchat-companion init EXCHANGE` once, then `betterchat-companion run EXCHANGE`. The interactive process accepts commands on stdin and continues polling between commands. EOF and `quit` shut down the core. For a disposable test, point `EXCHANGE` and `XDG_DATA_HOME` at separate scratch directories.

Wait for a fresh game-reported identity matching the server and account in the grant. Connect the service, then run `pair telegram`. Send the displayed code from your own account in a private chat with the bot. Run `binding telegram` to read the verified controller, installation and private conversation. The example below assumes those IDs are 9, 7 and 8 respectively. Replace them with the returned values. Use `confirm-session` in place of `confirm` to limit approval to the currently observed game session.

```text
credential telegram-bot
connect telegram
status
pair telegram
binding telegram
confirm {"audience":"personal","id":"whisper-notice","session":{"server":"server-id","account":"account-id"},"service":"telegram","installation":"7","conversation":"8","controller":"9","stream":"whisper","target":"Exact User","mode":"notice","speak":true}
resume
test ["server-id","account-id","whisper-notice"]
status
pause
quit
```

Use Discord's Gateway and bot setup documentation, Slack's Socket Mode setup and Telegram's Bot API documentation for provisioning. Keep a Telegram webhook installation separate from a polling bot. BetterChat refuses to replace an existing webhook. [Discord Gateway](https://docs.discord.com/developers/events/gateway) · [Slack Socket Mode](https://docs.slack.dev/apis/events-api/using-socket-mode/) · [Telegram Bot API](https://core.telegram.org/bots/api#getupdates)

## Storage and limits

A transaction assigns an accepted provider action to one command and attachment before it can enter a snapshot. A second durable step records possible game exposure before the file replacement. Restart converts unpublished work to cancelled and exposed work to outcome unknown. Terminal transitions clear pending bodies. A terminal notification can be claimed once under the original grant, including after restart. A provider or process failure after that claim can lose the notification. The CLI and window can still read the retained command outcome.

The default private limits are eight pending game sends, 2,048 mappings, 8,192 action records, 256 grants overall and 16 grants per server/account. At mapping capacity, a successful provider post appears in activity as `posted_without_reply_mapping`. Existing reply destinations keep their mappings. Mappings and terminal decisions are retained for up to 24 hours of active maintenance. When admission reaches a capacity limit, the ledger retains the greatest rejected provider timestamp. Accepted duplicates keep their original decision. Once space is available, a new action must be strictly newer than that timestamp. Each provider admits at most 64 outstanding send jobs and bounds receive recovery to five attempts and 60 seconds of backoff. Provider posts and game attempts with ambiguous outcomes are never automatically retried. The recent-transfer view holds 64 metadata entries.

## Verification before enabling live relay

1. On stock Build 42.22.2 multiplayer clients with ordinary roles, record the connection identity, account id and local-player incarnation across death, reconnect, server switch, account switch and adapter reload. Verify that fresh challenges invalidate old attachments and queued replies.
2. Observe each stream, with remote authors, local authors, muted authors, server alerts and server Discord integration represented. Check the actual Lua type strings and message flags. Verify incoming whisper counterparts and outgoing send-path annotations with interleaved conversations, names with spaces and pattern characters, and self echoes. Verify faction and safehouse target identity survives only while the original group remains addressable.
3. Exercise the bounded reader in a live client. Test an oversized file, a long line without a newline, torn writes and Unicode through the cache files. Verify the game rejects or caps the read before an unbounded allocation. Measure poll cost with full slots. A post-read length check on `readLine()` cannot establish this capability.
4. Drive the shared send gate with two ordinary players. Interleave phone replies with manual whispers during slow mode, then pause, revoke, disconnect, die and change membership immediately before dispatch. Verify the exact counterpart and at most one attempt, including when only one client uses BetterChat.
5. With real credentials in private test conversations, run each provider separately through setup, a test post, a notification, an authorized reply and an unauthorized reply. Verify mention/preview behavior, identity, reconnect and duplicate handling. Independently exercise the platform credential store in missing, locked and available states and snapshot replacement while the game holds a reader open, especially on Windows.

Record each successful build-specific probe alongside the corresponding entries in `BuildEvidence.lua` and the companion's `BUILD_EVIDENCE`. The engine owns the event hooks and the send-gate binding described in the [engine contract](bridge-engine.md). The frame and operation rules are in the [protocol specification](protocol.md).

## Running the checks

Run the Rust suite on Linux with `taskset -c 0,1 cargo test --manifest-path companion/Cargo.toml --locked -j 2 -- --test-threads=1`. The round-trip test uses `lua5.1` from PATH and a loopback HTTP listener. The CLI test supplies its own private application-data directory. Provider tests use fixture credentials and loopback servers.

From the repository root, run `lua5.1 tests/protocol.lua` and `lua5.1 tests/protocol-lifecycle.lua` for the shared corpus. Set `BETTERCHAT_TEST_DIR` to an empty disposable directory before running `lua5.1 tests/bridge-engine.lua`. The pure Kahlua checks in `tests/unit/test_bridge_state.lua` follow the engine workspace's stagehand discovery convention. Run `cargo test --workspace` from the repository root to include the companion and window.

The Rust CI matrix exercises contention on two spellings of the same canonical path, an independent exchange, and reopening after the lock owner exits without cleanup. On macOS and Windows it also checks alternate case when the volume resolves both spellings. On Linux, bind mounts and case-folded directory names can yield different canonical paths to the same directory. Use the same canonical path and private data root for every companion accessing it. The snapshot test holds a native reader across a relay poll. On macOS and Linux it expects the open reader to finish the old snapshot while a fresh reader sees the replacement. On Windows it uses OpenJDK's read/write sharing flags, expects the old snapshot to survive a failed replacement and checks both recovery on the next poll and a durable pause after three consecutive failures. [OpenJDK Windows file opening](https://github.com/openjdk/jdk21u/blob/master/src/java.base/windows/native/libjava/io_util_md.c)

The native credential tests use fixture values on disposable runners. The Linux job exercises an unlocked GNOME Secret Service in a private D-Bus session. The CLI test also checks the unavailable state with an unreachable D-Bus socket. A unit test covers the Linux storage-access error mapping. These tests do not exercise a live Linux unlock prompt. The macOS job locks a temporary default keychain with prompts disabled, unlocks it, and then runs a fresh probe as an account without a default keychain. The Windows job checks the runner's Credential Manager and impersonates a network logon, which has no credential set. All three jobs check missing entries, creation, replacement and idempotent deletion. Generic Windows credentials have no per-entry lock operation. An interactive workstation lock is outside this coverage. [Microsoft CredReadW](https://learn.microsoft.com/en-us/windows/win32/api/wincred/nf-wincred-credreadw)
