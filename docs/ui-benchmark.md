# BetterChat frame, typing and incoming-message costs

On the installed Build 42.22.2 Kahlua, entering or deleting one character in a broad recipient prefix cost **79.86 ms of main-thread CPU** on a large roster supplied in name order. Changing the engine's roster sort brought that to **1.87 ms**. With the same names supplied in permuted order the medians were **6.94 and 5.65 ms**, with overlapping ranges. Ordinary message typing took about **16 µs**. The expensive path was rebuilding the recipient preview, which ranks every matching name before displaying the first one.

## What a frame or input event costs

Each number is the median of five JVMs' batch means after the roster change. Times are microseconds of benchmark-thread CPU per operation. Frame rows include the chat prerender and render wrappers plus the visible BetterChat children. The rightmost column measures bytes allocated on the same thread per operation in the large fixture.

| Operation | Typical µs | Large µs | Large bytes |
|---|---:|---:|---:|
| Say frame | 117 | 112 | 442 |
| Whisper frame with recipient and character count | 66 | 191 | 746 |
| Same whisper frame with three visible, three-line toasts | 102 | 193 | 962 |
| Type or delete a letter in the message body | 16 | 16 | 1,784 |
| Recipient edit, broad prefix, names supplied in order | 781 | 1,871 | 327,832 |
| Recipient edit, broad prefix, permuted input | 288 | 5,649 | 351,928 |
| Recipient edit, narrow prefix or exact name | 69 | 377 | 63,352 |
| Recipient edit, no matches | 49 | 389 | 72,800 |
| Rank the whole roster by recency | 127 | 2,946 | 398,001 |
| Match mention terms only, no hit | 38 | 172 | 112 |
| Match mention terms only, hit on final term | 9 | 36 | 256 |
| Deliver a message, no mention | 77 | 146 | 2,256 |
| Deliver a message and highlight its mention | 212 | 532 | 583,696 |

The small frame differences are within run-to-run variation. For example, the large whisper frame ranged from 95 to 545 µs and the same frame with three toasts ranged from 103 to 636 µs. The empty Lua callback loop had a median of 1.3 µs per iteration. All figures include loop and instrumentation overhead. The individual batch sizes, CPU and elapsed times, and allocations for all 280 measurements are in the [raw results](../tests/ui-bench/build-42.22.2.tsv).

## Composer row keyboard and focus work

A paired run of main (before the keyboard, focus and name-box work, but with the scroll widgets) against this branch, five repetitions per size on a busy machine, medians of the batch means (CPU µs per operation, the range is the minimum to the maximum of the five):

| Operation | Typical before | Typical after | Large before | Large after |
|---|---:|---:|---:|---:|
| Say frame | 49 (48–68) | 64 (61–125) | 48 (47–78) | 91 (62–399) |
| Whisper frame, measured again after the first | not measured | 85 (77–96) | not measured | 83 (71–94) |
| Whisper frame, name box focused (new) | not measured | 93 (91–122) | not measured | 97 (89–98) |
| Whisper frame, 50-letter name cut with an ellipsis (new) | not measured | 94 (89–127) | not measured | 91 (81–97) |
| Whisper frame with the scroll widgets | 127 (103–135) | 124 (106–128) | 98 (97–135) | 107 (94–110) |
| Whisper frame with three toasts | 133 (123–148) | 145 (118–161) | 132 (106–140) | 118 (103–141) |
| Type a letter in the message body | 13 | 13 | 14 | 13 |
| Recipient edit, narrow prefix | 57 | 61 | 374 | 404 |
| Recipient edit, no matches (now also tries word-start names) | 41 | 47 | 368 | 378 |
| Rank the whole roster by recency | 136 | 133 | 2,135 | 2,390 |

The first whisper frame measured in a JVM is slow after the change (median 248 µs typical and 300 large, against 78 and 70 before; its minimum is 80), but the identical frame measured again straight after is 85 and 83, about 10 to 15 µs above before; the first measurement is the JVM still compiling the interpreter for the new paths, which the 150 ms warm-up does not always cover. The per-frame work grew by about 20 to 40 bytes and a few dozen Lua calls (the single-caret check, the arrow-key edge check, the Enter release check, the chat text and click-catcher placement). The name box focused, which adds the arrow-key edge check and the once-a-second roster follow, costs about the same as an unfocused whisper frame. A clipped name costs the same as an unclipped one because the fitted text is cached per name, width and font; the stream box's width is compared label by label without building a string. A frame costs well under 1 % of a 16.7 ms budget either way.

## Roster ranking

The installed game's `stdlib.lua` implements comparator-based `table.sort` in Lua with the left element as the pivot. A separate untimed run counted calls inside the actual ranking comparator. For the ordered large fixture it made 73,536 comparisons for 384 matching player names, exactly 384 × 383 / 2. Ranking all 512 distinct players and authors took 110,591 comparisons. The replacement merge sort checks whether adjacent sorted halves are already in order and reuses one scratch table per search. It took 383 and 639 comparisons respectively. The ranking rules for partner history, recency, folded names and exact names are shared across both measurements.

| Large fixture | Original CPU ms, median (range) | Changed CPU ms, median (range) | Original → changed median wall ms |
|---|---:|---:|---:|
| Broad recipient edit, ordered names | 79.86 (54.19–83.58) | 1.87 (1.68–2.91) | 105.54 → 2.23 |
| Entire roster, ordered names | 88.24 (61.15–93.27) | 2.95 (2.14–3.39) | 99.38 → 4.08 |
| Broad recipient edit, permuted names | 6.94 (5.12–7.77) | 5.65 (3.95–6.05) | 8.82 → 7.05 |

The ordered large edit originally consumed several 16.67 ms frame budgets in Lua alone. Its elapsed time in the game depends on the rest of the frame. The typical broad edit had overlapping CPU ranges, 0.34–0.95 ms originally and 0.16–1.12 ms after. The improvement is specific to the costly ordered case. Materializing candidate rows still allocates about 320 KiB per large ordered edit. The scratch table increased allocations for a full large roster from 385,737 to 398,001 bytes.

## UI finding for the renderer owner

On an incoming mention with 51 long rendered lines, the event callbacks allocated **583,696 bytes**, versus **2,256** for a miss with the same history. Median CPU was 532 versus 146 µs. The matching helper alone allocated 256 bytes on the final-term hit. After vanilla adds the line, the decorator prefixes the last line and repeatedly concatenates the growing tab text, then requests another pagination. The harness includes the string work and stubs the paginator, so it cannot price that second layout pass. Use a single `table.concat` over the lines, trim exactly one trailing vanilla separator from the assembled text, and preserve the existing bottom-scroll behavior. The allocation difference belongs to the entire event and provides a baseline for testing that change. [Mention decorator](../Contents/mods/BetterChat/42/media/lua/client/BetterChat/UI/Mentions.lua)

## Workload and runtime evidence

- Both fixtures retain 200 engine observations. The typical fixture has 16 nearby players, 16 scoreboard names and 8 distinct authors. The large fixture has 256, 256 and 128 respectively. Half of the two player lists overlap, producing 32 or 512 distinct names including authors. The broad prefix matches 24 or 384. No whisper partners are pre-seeded. The permuted case re-inserts both player lists in a fixed stride of 13 and refreshes them at the same timestamp. In the ordered case, the nearby snapshot is newer. Both fixtures produce the same player ranking. After timing, the harness checks every completion candidate, every roster position and both player-source memberships.
- The focused 480-pixel chat uses the default theme and segmented layout. Each frame advances the fixture clock by 16 ms so the real stream cache expires periodically. The whisper body is 165 characters against a limit of 200. Toast creation and wrapping take place before the timed frame loop. The visible cards stay at a fixed age during measurement.
- Message-body and recipient edits alternate insertion and backspace through the installed text-change handlers. Recipient edits reset completion, preview the ghost and commit the typed recipient. The live roster refresh is throttled and already warm for these edits. The incoming-message tests deliver a message from another player through the installed event callbacks with the chat focused. The two fixtures use 4 or 32 extra mention words, 100- or 400-character base bodies, and 20 or 51 displayed lines respectively. A hit appends the last word. The standalone matcher and full event are independently warmed and timed.
- The runner discovers every Lua file under the mod, compiles it with the installed jar's `LuaCompiler` and executes it with its `KahluaThread`. All **26 files** completed top-level execution in every measured JVM. It prints the VM class's code source and full module inventory. The workload also asserts the game's UTF-16 string behavior, the exact RGB format string, completion results, mention flags and decorated text. This exercises patterns and formatters reached by the workload. Unopened menus, inactive relay operations and other uncalled function bodies have load coverage only.
- The stand-ins implement the game objects reached by these callbacks, including text-entry state, fixed-width font metrics and a minimal vanilla message insertion. BetterChat's composer, widget drawing logic, bindings, roster, message history, mention matching and event handlers are the shipped Lua. Native font measurement, GPU drawing, Java widget calls, vanilla chat rendering, pagination, networking and the rest of the game are outside the timings. A live multiplayer session would be needed to measure player-visible frame times.
- Linux, Ryzen 9 3900X, CPUs 0 and 1, installed Java 25.0.5, Serial GC, 128–512 MiB heap. Five repetitions per size and version used 20 fresh, sequential JVMs, alternating the original and changed mod for each size. Every path warmed for at least one batch and 150 ms of main-thread CPU. The host was busy. Wall time includes scheduling delays and JVM pauses, and the values are batch means, so they do not estimate individual-event tail latency.

## Reproduce

From the repository root, run `tests/ui-bench/run.sh`. It uses the installed game jar, its bundled JVM and its own `stdlib.lua` in an isolated temporary directory, then removes the directory. Set `PZ_GAME_DIR` to the absolute installation directory if needed. The run used jar SHA-256 `3c4a7c5f149d784758c6fb5f8fa85f3a21d572e38bc081400e89035f8120d287` and stdlib SHA-256 `583c294996ae65310fb1191b9a70584b59c163a0f2d257af53f06728ba3931eb`.

For the paired comparison against the original engine, use the same harness for both versions.

```sh
(
    set -eu
    reference=$(mktemp -d)
    trap 'rm -rf "$reference"' EXIT
    git archive 4141983 Contents/mods/BetterChat > "$reference/mod.tar"
    tar -xf "$reference/mod.tar" -C "$reference"
    BASELINE_MOD="$reference/Contents/mods/BetterChat" tests/ui-bench/run.sh
)
```

Each `RESULT` row gives the fixture, operation, number of operations, CPU µs/op, wall µs/op and allocated bytes/op. Use `REPEATS=1` for a smoke run.

## Chat history size

On the same installed Kahlua, `tests/ui-bench/history-workload.lua` runs the game's own `ISChat.addLineInChat` and `ISRichTextPanel:paginate`, read from the installed game's Lua at run time, with a fixed 7 px per character standing in for native text measuring. Messages are 20 to 140 characters in a 480 px chat. Vanilla lays out every kept line again for each message, and that work grows faster than the line count. One run (`REPEATS=1`; the typical and large fixtures do not change this workload and agreed within noise), CPU ms per message:

| Lines kept (vanilla, all painted) | ms per message |
|---:|---:|
| 50 | 5.8 |
| 100 | 12.5 |
| 200 | 29 |
| 500 | 99 to 110 |

BetterChat keeps each tab's lines at vanilla's 51 and holds the older messages aside (`UI/History.lua`); a tab paints more only while its reader scrolls up. Measured with the mod's code on the same vanilla functions (two runs, one per fixture):

| Case | CPU | Allocated |
|---|---|---|
| A message at the newest line, kept 50, 100, 200 or 500 | 5.7 to 6.0 ms (vanilla's own cost at 51 lines) | 5.1 MB |
| The once-a-frame check | 3.0 us | 24 bytes |
| A message in a second tab while the first is read back through 500 lines | 5.7 to 5.8 ms (vanilla's cost at 51 lines) | 5.2 MB |
| A message while one tab is read back through 100, 200 or 500 lines | 0.2 to 0.3, 0.5 and 2.5 to 3.0 ms; layout waits | 0.7, 2.6 and 16 MB |
| Getting back to the newest line from a 100, 200 or 500 line window | 6 to 9 ms, one layout of 51 lines (two runs had a 15 to 34 ms outlier at 200 lines on a busy host) | 5.3 to 5.5 MB |
| Painting the whole window once (a jump to the oldest line, or the thumb dragged to the top) | 19 to 20 ms at 100, 43 to 52 ms at 200, 94 to 121 ms at 500 | 18, 66 and 392 MB |

What is left of the cost while reading back is vanilla's own join of the kept lines in `addLineInChat`, which runs before the mod can act; the mod no longer joins the text per message (it is joined when the tab is laid out). The jump's cost and allocation are the game's layout call over the whole window; when nothing expired or was cut it is laid out once (keeping the reader's place by a second layout of the added rows doubled the allocation to about 710 MB before that was avoided). The cap is 500, the chat text panel's own display limit (a Lua field the game sets; a choice, not an engine limit). Native text measuring and a real frame are not priced; a game session would be needed for that.

Run it with `WORKLOAD=history-workload.lua tests/ui-bench/run.sh`.

## A filtered stream tab

The stream-tabs layout shows a stream tab through a filtered view (`UI/View.lua`) over the vanilla panel, which keeps its layout waiting while covered. Half the lines are Say, the Say tab is on show, same harness and vanilla functions as above (two runs, `REPEATS=1`, kept 50, 200 and 500 lines; CPU per operation, ranges across the two runs and the three sizes):

| Case | CPU | Allocated |
|---|---|---|
| A Say line while the Say tab shows (vanilla appends and holds, the view appends and lays out its 51 rows) | 6.1 to 6.7 ms, vanilla's own cost at 51 lines | 5.5 MB |
| A Shout line while the Say tab shows (vanilla appends and holds, the view is untouched) | 0.10 to 0.17 ms | 0.18 MB |
| The once-a-frame history check on the view | 3 to 5 us | 24 bytes |
| Picking the tab the first time (the view is built from the held messages and laid out once) | 6.4 to 6.8 ms at 200 and 500 (3.1 ms at 50, whose 26 Say lines make a shorter view) | 1.8 to 5.5 MB |
| Back to Everything (the vanilla panel lays out what it held, once) | 5.4 to 8.4 ms | 4.9 to 5.1 MB |

| A Say line for a Say view painted whole (500 rows) and put aside | 0.33 ms (4.3 ms before its text was joined only when laid out) | 0.18 MB |
| A frame with the strip on Everything, against the same whisper frame (`whisper-frame-stream-tabs`, one noisy run on a busy host) | 163 to 194 us against 96 to 131 us, about 35 to 65 us more | 1,668 against 1,363 bytes |

So a stream tab costs what a vanilla tab costs for the lines it shows, and a line it does not show costs a table insert and a join, less than vanilla's layout of the same line. As elsewhere, native text measuring and a real frame are not priced.

## Scroll bar and buttons, per frame

The frame workload times a whisper frame with the scroll bar and both jump buttons shown (the chat's once-a-frame history check, key polling and the three widgets drawn) against the same frame without them: 105 us against 68 us in the typical fixture and 194 us against 124 us in the large one, about 37 to 70 us more.
