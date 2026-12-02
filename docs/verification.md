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

A two-player run whose lab clients are named accounts from the start (stagehand's per-client roster: `Lab [50%] Friend` and `labplayer1`, both ordinary users) whispered `Lab [50%] Friend` from the other player through the composition. It was handed to the game, and the named account's client recorded it as a whisper from `labplayer1`: a whisper delivered between two players to a name with spaces, brackets and a percent sign. (An earlier run, before the lab named its accounts, had the server refuse the whisper because the sender's chat started under a placeholder name.)

The composer row's keyboard, focus and layout work was exercised in the game on a later run of both suites (Build 42.22.2, Linux, stagehand):

- The single-player suite (`cargo xtask lab player`, 200 steps) passed. The scenario drives the game with real key presses and mouse clicks on the client's own X display (xdotool, each key and button held for a second with auto-repeat off, because the game reads input once per frame and the lab draws a few frames a second). Letters typed into the message, name and picker search boxes did not arrive from xdotool in this lab, so those steps type through the focused box's own change handler and say so in the report; letters typed into the stream box did arrive by real key presses.
- Row geometry: the chat text panel ended two pixels inside the row in the vanilla layout (the panel is sized from the title bar but placed `inset` lower). It now ends two pixels above it. The stream box kept one width and the name box one width (a share of the row, 134 px in a 500 px chat, 87 px at 360) while Tab cycled Say, Shout, Whisper, All and back, and with a 50-letter name (shown cut with an ellipsis); the row stayed inside the chat window at 500 and 360 px.
- Keyboard: Tab and Shift+Tab cycled streams forward and back in the segmented and classic layouts; Left at the start of the message and of the name moved to the previous box; Right at the end of the name took the suggestion and then moved on; Tab accepted a word-start suggestion and then moved on once the complete name was the only match; Enter in the name and stream boxes moved on without sending; Escape in the name box restored the previous name and in the stream box returned to the message with the chat still open; in the stream box, Up, Down and the letters y, a and f chose Shout, All and nothing (Faction is unavailable) as designed. One box held the keyboard at a time after each of these (a single focused text entry).
- Clicks: with the chat faded, real clicks on the message box, name box and stream box opened the chat with the keyboard in the clicked box; with the chat open, real clicks reached the picker button and the clear button. Picking a name from the picker by keyboard and by mouse put it in and moved the keyboard to the message.
- Names followed players joining and leaving in the suggestion and in the open picker (the roster was set by the lab, so this exercises the widgets' reaction, not the game's roster polling).
- The boxes followed the chat box's opacity setting and font live; a layout change mid-draft handed the keyboard from the name box to the message; unfocusing the chat released every box.
- After sending: with the default setting Enter sent and closed the chat, Shift+Enter sent and kept it open; with "keep open" the roles swapped; a send to an unavailable stream was refused and left the chat open with the draft. Shift was read with `Keyboard.isKeyDown`; the global `isKeyDown` reads false while a text box has focus.
- The two-player suite passed its row steps with a real roster: the name box suggested and completed the other player's name; a whisper was handed to the game; switching Say then Whisper filled the last partner's name; the name stayed when Tab cycled on and back; after the partner was kicked from the server, switching to Whisper left the name empty.

Not covered by those runs: that a typed letter replaces a selected name by real keystrokes (the game's `putCharacter` replaces a selection, read from the jar's bytecode, but no real characters reached that box in this lab); the Left and Right arrows are read as key states once per frame, so a tap shorter than one frame can be missed on a slow machine; whisper delivery from the lab account (the lab's chat starts under a placeholder account name, as above), and received-whisper partners (an incoming whisper is not yet classified, so only the whispers you sent count for the pre-fill).

Not yet exercised in the game: completion among several online players, the recipient chooser (its keyboard path has a scenario, `tests/lab/recipient.toml`, which needs three clients and has not been run), the themes after their last changes, and the settings page beyond the one option above.

## Chat scroll bar, buttons, keys and history

Covered by unit tests in the game's Kahlua (`tests/unit/test_scroll.lua`, `test_history.lua`), by the history and frame benchmarks in [ui-benchmark.md](ui-benchmark.md), and by an in-game suite, `cargo xtask lab scroll`, which passed on Build 42.22.2 (its report lists 78 passed: the session, the scenario and its 76 steps; `.lab/scroll-1796230796821-3802300`) with one ordinary client and an empty client Lua log check (a second tab came from granting the disposable account admin). In the game:

- Messages went through the game's `OnAddMessage` event (the lab builds the message objects in Lua; the real `ChatMessage` class and the server path were not used). With the default 50 the chat kept the game's 51 lines; with 500 kept it held 120 messages and painted 51, painted older lines when scrolled to the top of what was painted with the view staying on the same text, kept lines that arrived while reading back, cut back to 51 on return to the newest line, and followed lowering and raising the setting live.
- The scroll bar, "At both ends", "Bottom only", "Top only", "Beside the tabs" (with one tab: at the top of the text, no bar; with two tabs: both buttons in the tab bar, clear of the tabs) and everything off were each measured: widgets inside the chat, clear of the message box, of each other and of the text (which wrapped short of them), and hidden with the vanilla text margin when off. A screenshot of each is in `.lab/scroll-1796230796821-3802300/` (`scroll-bar.png`, `scroll-ends.png`, `scroll-bottom.png`, `scroll-top.png`, `scroll-tabs-single.png`, `scroll-tabs.png`).
- Real mouse input on the lab's private display: a click on each button jumped to the oldest and newest line in every placement, the thumb was dragged, and the track was clicked. Real key presses: Page Up, Page Down and Ctrl+Page Up/Down scrolled, left the draft's text and caret alone and kept the message box focused.

Found by that suite and fixed: the widgets sat under the chat's text panel in single-tab layouts (the panel took the mouse), and overlapped the message box by 2 px.

Clear (through ISChat:onContextClear, which the game never calls; the lab uses it to empty each tab before every scenario, so it ran in the game) and its effects on a held tab, and a prefix toggle while reading back, are checked by unit tests only.

Not exercised: the lab renders a few frames a second in software, so it says nothing about frame cost or about key repeat at 60 fps (a unit test covers the repeat arithmetic at 16 ms and 500 ms frames); the Windows and macOS builds; other mods that wrap `addLineInChat`; the Ctrl+Page jumps acting once per press (unit-tested, not counted in the game); a thumb drag past the top of the painted lines (growth while dragging is paced, unit-tested); and prefix (timestamp, tag, font) toggles on a grown tab, which only unit tests cover.

## Lua, outside the game

- **The game's own interpreter.** `stagehand unit` runs the composer, row, bridge state and relay suites in the installed game's Kahlua. A benchmark harness loads every BetterChat Lua file in that same interpreter and measures frame, keystroke and message costs (see [ui-benchmark.md](ui-benchmark.md)); the relay poll and reader costs are measured the same way (see [bridge-engine.md](bridge-engine.md)).
- **Standard Lua 5.1.** The shared framing fixtures (43 cases), the lifecycle contract (3 cases) and the bridge engine (23 scenarios) run in CI. The Rust companion runs the same framing fixtures with its own expectations.

## The companion

- **Core.** The Rust tests run in CI on Linux, Windows and macOS, with lints denied as errors. They include a real round trip with the mod's bridge Lua, native file-sharing tests for replacing a snapshot the game is reading, the single-instance lock across processes, and the credential store on each system: a disposable Secret Service on Linux, a temporary keychain on macOS and a network logon without credentials on Windows.
- **Window.** On Linux under X11 with no credential store reachable, a scripted run set up a folder, showed every service as "Credential store unavailable", resumed and paused the relay, accepted a masked token and reported that it could not be saved.

Not yet exercised: the window on Windows or macOS, the tray icon, closing the window to exit, real credential-store prompts, and any real Discord, Slack or Telegram account. Relaying from the game is switched off in this build until the game-side checks pass in a real session.
