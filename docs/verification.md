# What has been verified

This page records what has actually been exercised, how, and what has not. A test passing in one place says nothing about another: a run in kahlua-rs is not the game's interpreter, a Linux game session says nothing about Windows or macOS, and a scripted window run is not a person using it.

## In the game

Two lab sessions ran the mod in Build 42.22.2 on Linux, each with one headless client on a disposable dedicated server (stagehand, December 2026):

- The mod loaded and the client reached gameplay with no BetterChat Lua errors in the client log.
- The UI attached to the vanilla chat in the segmented layout. Stream availability for an admin account matched the game: Say, Shout, Whisper and All available; Faction and Safehouse unavailable without a faction or safehouse; Admin on its own chat tab.
- The relay's build evidence kept relaying from the game switched off, as designed.
- A screenshot showed the stream chip, the quoted recipient box and the message box. It also showed a bug: the message box's frame was drawn past the chat window.

A later run of the single-player suite (`cargo xtask lab player`, one ordinary client) passed 22 of its 23 steps in the game:

- The UI attached; the segmented and classic layouts laid out as expected; mention words set in Options reached the engine; a focused whisper draft survived; the character counter reached the server's limit; a second Enter during slow mode was refused with a countdown.
- The message box's frame now stays inside the chat window when the window is moved, narrowed and widened (the earlier bug is fixed).
- An ordinary player had the expected streams on the main tab; after being made admin, the admin tab offered the Admin stream.
- Screenshots of the composer, the stream drop-up and the player picker were captured.
- The one failure was the probe's own expectation for the stream chip layout, written before that layout moved to the single-line row; the probe is corrected and awaits a re-run.

The screenshots also showed two problems: the picker offered "Server" (server announcements were counted as players; fixed and covered by a unit test), and the recipient box draws its decorative quote marks a few pixels low, so they look like „low quotes„. The quote drawing is a known cosmetic bug, not yet fixed.

Not yet exercised in the game: a whisper between two players (including a name with a space), name completion against a live roster of several players, the recipient chooser, mention marks on real chat lines, the themes after their last changes, and the settings page. The two-player suite (`cargo xtask lab peer`) has not run yet because the shared lab slot was taken by other work.

## Lua, outside the game

- **The game's own interpreter.** `stagehand unit` runs the composer, row, bridge state and relay suites in the installed game's Kahlua. A benchmark harness loads every BetterChat Lua file in that same interpreter and measures frame, keystroke and message costs (see [ui-benchmark.md](ui-benchmark.md)); the relay poll and reader costs are measured the same way (see [bridge-engine.md](bridge-engine.md)).
- **Standard Lua 5.1.** The shared framing fixtures (43 cases), the lifecycle contract (3 cases) and the bridge engine (23 scenarios) run in CI. The Rust companion runs the same framing fixtures with its own expectations.

## The companion

- **Core.** The Rust tests run in CI on Linux, Windows and macOS, with lints denied as errors. They include a real round trip with the mod's bridge Lua, native file-sharing tests for replacing a snapshot the game is reading, the single-instance lock across processes, and the credential store on each system: a disposable Secret Service on Linux, a temporary keychain on macOS and a network logon without credentials on Windows.
- **Window.** On Linux under X11 with no credential store reachable, a scripted run set up a folder, showed every service as "Credential store unavailable", resumed and paused the relay, accepted a masked token and reported that it could not be saved.

Not yet exercised: the window on Windows or macOS, the tray icon, closing the window to exit, real credential-store prompts, and any real Discord, Slack or Telegram account. Relaying from the game is switched off in this build until the game-side checks pass in a real session.
