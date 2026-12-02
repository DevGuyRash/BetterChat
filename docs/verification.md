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
- The one failure was the probe's own expectation for the stream chip layout, written before that layout moved to the single-line row. With the probe corrected, a re-run passed all 23 steps.

The screenshots also showed two problems: the picker offered "Server" (server announcements were counted as players; fixed, covered by a unit test, and gone from the picker in the re-run's screenshot), and the recipient box drew its decorative quote marks a few pixels low, so they looked like „low quotes„ (the game's text box draws its text at the top, not centred; the box is now one line tall and centred, with the quotes on the same line).

The two-player suite (`cargo xtask lab peer`, two ordinary clients on one server) passed all 7 steps: with both players in range, Tab completed a typed prefix of the other player's name from the live roster and quoted it; the other player sent a line containing the receiver's mention word, it was handed to the game, and the line the receiver's vanilla chat showed carried the mention mark.

A further two-player run whispered `Lab [50%] Friend` from the other player through the composition. The server's chat log shows the request arriving with that name intact ("attempt to start whispering with 'Lab [50%] Friend'"), but the server then ignored it because the sender's chat had started under a placeholder account name ("Bob") before the lab fixture set the real one; the game's chat keeps the name it saw at start-up. Real logins set the account first, so this is a limit of the lab, not of the mod, and delivery stays unverified until the lab sets the account before chat starts.

Not yet exercised in the game: a whisper delivered between two players (including a name with a space), completion among several online players, the recipient chooser, the themes after their last changes, and the settings page.

## Chat scroll bar, buttons, keys and history

Written and covered by unit tests in the game's Kahlua (`tests/unit/test_scroll.lua`, `test_history.lua`) and by the history and frame benchmarks in [ui-benchmark.md](ui-benchmark.md). The in-game suite (`cargo xtask lab scroll`) fills a tab past 50 lines, checks the kept count at a larger setting, places the scroll bar and each button placement with a screenshot, and uses real mouse clicks, a real thumb drag and real Page Up, Page Down and Ctrl+Page Up/Down key presses on the lab's private display. It is written but has not run: the shared lab slot was held by other projects for hours. Nothing about the scroll bar's or buttons' look, their mouse handling or the keys reaching the mod has been seen in the game.

## Lua, outside the game

- **The game's own interpreter.** `stagehand unit` runs the composer, row, bridge state and relay suites in the installed game's Kahlua. A benchmark harness loads every BetterChat Lua file in that same interpreter and measures frame, keystroke and message costs (see [ui-benchmark.md](ui-benchmark.md)); the relay poll and reader costs are measured the same way (see [bridge-engine.md](bridge-engine.md)).
- **Standard Lua 5.1.** The shared framing fixtures (43 cases), the lifecycle contract (3 cases) and the bridge engine (23 scenarios) run in CI. The Rust companion runs the same framing fixtures with its own expectations.

## The companion

- **Core.** The Rust tests run in CI on Linux, Windows and macOS, with lints denied as errors. They include a real round trip with the mod's bridge Lua, native file-sharing tests for replacing a snapshot the game is reading, the single-instance lock across processes, and the credential store on each system: a disposable Secret Service on Linux, a temporary keychain on macOS and a network logon without credentials on Windows.
- **Window.** On Linux under X11 with no credential store reachable, a scripted run set up a folder, showed every service as "Credential store unavailable", resumed and paused the relay, accepted a masked token and reported that it could not be saved.

Not yet exercised: the window on Windows or macOS, the tray icon, closing the window to exit, real credential-store prompts, and any real Discord, Slack or Telegram account. Relaying from the game is switched off in this build until the game-side checks pass in a real session.
