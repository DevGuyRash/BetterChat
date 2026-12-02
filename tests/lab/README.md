# In-game player scenarios

Run these from the BetterChat repository root on Linux with the installed Build 42 game, Stagehand, Mesa software GL, Xvfb and ImageMagick's `import`. Start with the one-client suite. The peer suite uses a fresh server and two clients for real roster discovery and a received line.

```sh
taskset -c 0,1 env CARGO_TARGET_DIR="$PWD/target" cargo xtask lab player
taskset -c 0,1 env CARGO_TARGET_DIR="$PWD/target" cargo xtask lab peer
```

Each command asks Stagehand for its shared lab slot once, uses 1800 MiB server and 2048 MiB client heaps, and prints its fresh evidence path under `.lab/`. Exit 75 means the run was unavailable or stopped. Read Stagehand's reason before retrying. Once a session starts, each named scenario step has its own entry in `report.md` and `report.json`. The command also checks both client console logs for Lua errors. It excludes the installed vanilla map's known missing mannequin-zone properties diagnostic. A green Stagehand step report alone does not cover this final log check.

The lab fixture connects client zero as the ordinary account `Lab [50%] Friend` on the disposable server. The brackets, percent sign and spaces are literal account characters. The player suite applies each layout through the game's ModOptions object, edits and restores a whisper draft, applies and replaces mention words, checks stream permissions, observes the character count and slow-mode countdown during rendering, and measures the row at four window rectangles. The frame check reads the Java text entry's visible nine-grid after the game draws. Failed geometry checks allow the remaining checks and captures to run. The final console command grants admin on this disposable server to check the admin tab in the same client.

Find `composer.png`, `stream-menu.png` and `recipient-picker.png` beside the player report. The fixture holds each state after rendering until the host acknowledges the capture. The host gets the X display from this run's `display0` spawn event. The peer suite teleports the second ordinary player near the named account, completes its quoted username with Tab, and sends a general message containing the receiver's configured mention word. The receiver checks the actual marked vanilla chat line and the matching engine record.

The two TOMLs and `BetterChatLab/` are development fixtures. For the player scenario, use the command above so the screenshot steps have a host to capture and acknowledge them.

## Scroll bar, jump buttons, keys and history

```sh
LAB_WAIT_MAX=28800 taskset -c 0,1 env CARGO_TARGET_DIR="$PWD/target" cargo xtask lab scroll
```

One client, as in the player suite. It delivers messages through the game's `OnAddMessage` event, checks the kept and painted line counts at the default and at 500, measures each placement of the scroll bar and buttons, and uses real mouse clicks, a real thumb drag and real Page Up/Down and Ctrl+Page key presses (the host runs `xdotool` on the client's private display and holds each input across several frames, since the lab draws only a few a second). Screenshots of each placement land beside the report.
