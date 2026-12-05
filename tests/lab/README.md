# In-game player scenarios

Run these from the BetterChat repository root on Linux with the installed Build 42 game, Stagehand, Mesa software GL, Xvfb and ImageMagick's `import`. Start with the one-client suite. The peer suite uses a fresh server and two clients for real roster discovery and a received line.

```sh
taskset -c 0,1 env CARGO_TARGET_DIR="$PWD/target" cargo xtask lab player
taskset -c 0,1 env CARGO_TARGET_DIR="$PWD/target" cargo xtask lab peer
```

Each command asks Stagehand for its shared lab slot once, uses 1800 MiB server and 2048 MiB client heaps, and prints its fresh evidence path under `.lab/`. Exit 75 means the run was unavailable or stopped. Read Stagehand's reason before retrying. Once a session starts, each named scenario step has its own entry in `report.md` and `report.json`. The command also checks both client console logs for Lua errors. It excludes the installed vanilla map's known missing mannequin-zone properties diagnostic. A green Stagehand step report alone does not cover this final log check.

The lab fixture connects client zero as the ordinary account `Lab [50%] Friend` on the disposable server. The brackets, percent sign and spaces are literal account characters. The player suite applies each layout through the game's ModOptions object, edits and restores a whisper draft, applies and replaces mention words, checks stream permissions, observes the character count and slow-mode countdown during rendering, and measures the row at four window rectangles. The frame check reads the Java text entry's visible nine-grid after the game draws. Failed geometry checks allow the remaining checks and captures to run. The final console command grants admin on this disposable server to check the admin tab in the same client.

Find `composer.png`, `stream-menu.png` and `recipient-picker.png` beside the player report. The fixture holds each state after rendering until the host acknowledges the capture. The host gets the X display from this run's `display0` spawn event. The peer suite teleports the second ordinary player near the named account, completes its quoted username with Tab, and sends a general message containing the receiver's configured mention word. The receiver checks the actual marked vanilla chat line and the matching engine record.

The player suite also drives the composer row with real input. A `bc-keys` or `bc-click` step asks the host (the `xtask` monitor) to press keys or a mouse button on the client's X display with `xdotool`, holding each for about a second with auto-repeat off, because the game reads key and button state once per frame and the lab draws only a few frames a second. `bc-hold` holds a key with auto-repeat on, for the held-Enter steps. `bc-type` types letters the same way and fails unless they arrive in the focused box (appended, or replacing a selection with `replace`) and the player has not moved. Stagehand turns the spaces in a step's words into underscores, so `bc-keys` turns them back before it hands a key list to `xdotool`. The peer suite adds the last-partner pre-fill with a real roster and a real whisper hand-off. `tab-whisper-prefilled.png` comes from the peer suite, the other new screenshots from the player suite.

The shared lab slot is held by other sessions at times. `LAB_WAIT_MAX=<seconds>` makes the run queue for it instead of exiting 75.

The two TOMLs and `BetterChatLab/` are development fixtures. For the player scenario, use the command above so the screenshot steps have a host to capture and acknowledge them.

## Scroll bar, jump buttons, keys and history

```sh
LAB_WAIT_MAX=28800 taskset -c 0,1 env CARGO_TARGET_DIR="$PWD/target" cargo xtask lab scroll
```

One client, as in the player suite. It delivers messages through the game's `OnAddMessage` event, checks the kept and painted line counts at the default and at 500, measures each placement of the scroll bar and buttons, and uses real mouse clicks, a real thumb drag and real Page Up/Down and Ctrl+Page key presses (the host runs `xdotool` on the client's private display and holds each input across several frames, since the lab draws only a few a second). Screenshots of each placement land beside the report.

## Word-wise editing

```sh
LAB_WAIT_MAX=28800 taskset -c 0,1 env CARGO_TARGET_DIR="$PWD/target" cargo xtask lab words
```

One client. `bc-wset` puts text and a caret in the message, name or search box, `bc-wkeys <seconds> <keys>` presses real keys held for that long (slow frames can miss a shorter modifier and key), `bc-wexpect` checks text and caret. Selections are checked by a plain Backspace afterwards.

## Stream tabs

```sh
LAB_WAIT_MAX=28800 taskset -c 0,1 env CARGO_TARGET_DIR="$PWD/target" cargo xtask lab tabs
```

Two ordinary clients, as in the peer suite. It turns the Stream tabs layout on, fires fake lines of several chat types and sends real ones from the second account, clicks tabs and a whisper conversation with real mouse input, types and sends with real keys, checks Tab and Shift+Tab, the follow setting, the tab choices, the history window, leaving the layout, and (after granting admin) the strip above the vanilla tab bar. It also switches the layout through ModOptions and looks at the row in the same call, checks the counts the tabs draw, reorders and hides tabs with a real right-click and a real click on the menu (the host's `rightclick` pointer action), reads them back from the client's own `ModOptions.ini`, and captures the strip in the Vanilla and Campfire themes. Screenshots land beside the report.

## Click away, following new lines

```sh
LAB_WAIT_MAX=28800 taskset -c 0,1 env CARGO_TARGET_DIR="$PWD/target" cargo xtask lab focus
```

One client. Right after joining, before anything else touches the chat, it delivers 40 lines one frame apart and checks the chat followed to the newest line, then again in the Stream tabs layout on the Everything tab. It then types with real keys and clicks open ground, the game's inventory window and its hotbar with the real mouse in every layout, checks every box let go of the keyboard, and holds a movement key to see the game get it and the character walk. It also picks a name from a picker whose rows hang below the chat window with a real click, which must keep the chat.

## Themes, right edge, scroll bar and buttons, slow mode

```sh
LAB_WAIT_MAX=28800 taskset -c 0,1 env CARGO_TARGET_DIR="$PWD/target" cargo xtask lab look
```

One client, as in the player suite. It fills the chat with lab-built lines tagged with the game's own chat colours and captures every theme with the row holding a whisper and the stream drop-up open, the name picker, the gear menu and the stream tabs. It reads where the row, the scroll bar and both jump buttons end against the chat's inner right edge at three sizes and captures each (sample the pictures column by column against the rows the step reports), checks which of the bar and the buttons show for each setting, and checks that a refused Enter shows the slow-mode countdown only at the message box outside the classic layout, and only as the game's title in it. Screenshots land beside the report.
