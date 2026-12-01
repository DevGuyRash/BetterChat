# BetterChat

BetterChat improves Project Zomboid Build 42 multiplayer chat. The mod is client-side Lua under `Contents/mods/BetterChat/`, because the game runs only Lua for mods. Everything outside the game (the optional relay companion, build, packaging and tests) is Rust. [docs/architecture.md](docs/architecture.md) is the agreed design; the owner's own words outrank it.

## Keep the design

- Every in-game feature works from a plain Steam Workshop subscription, with no server Lua, no external program and no other mod. Never depend on or mention a third-party mod loader.
- Pure Lua modules (composition, completion, quoting, roster ordering, serialization, protocol state, send policy) take plain tables and never call the game. Small effect adapters are the only code that touches the game. Keep new logic on the pure side whenever it can be expressed over plain data.
- One composition model (stream, recipient, message); every input layout is a view over it. Usernames are kept exact; quoting is display and wire encoding only.
- Every chat send, local or remote, goes through the one send gate. Never fall back silently from an unavailable stream or recipient to another one.
- Verify every Java method or global called from Lua against the installed build (`javap` on `projectzomboid.jar`; Lua-visible global names come from `@LuaMethod` annotations, not Java method names). A missing method only fails at runtime in game.
- Every frame belongs to the game: per-frame and per-poll work is bounded, throttled and allocation-light. Everything that grows with play has a cap.
- Unknown is a state, not a default: an unclassified message is not exported, an unconfirmed roster name is not shown as online, an unverified stream stays disabled.
- The player's intent is never silently changed: a draft, a recipient or a destination that can no longer be honoured is kept and flagged.

## Keep it secure

- The shared `~/Zomboid/Lua/BetterChat/` directory is an untrusted transport. Credentials never enter Lua or any file under it. Destinations, permissions and controller identities live only in companion-private state; tokens only in the OS credential store.
- The protocol carries typed chat operations only. No generic request, file, command, path or provider operation ever crosses it, and remote input never reaches vanilla `onCommandEntered`.
- Relay is off by default; private streams need their own opt-in; grants are per (server, account). Nothing is captured while export is off.
- Logs and status files carry ids, decisions, error categories and outcomes; never tokens, and not message bodies by default. Redact transport errors.
- Remote sends are at most once and never retried after an ambiguous interruption. Claim only what happened: queued, rejected, expired, handed to the game, outcome unknown.

## Verify

Build the whole change first, then test from the outside in: the behaviour as players use it (stagehand game sessions with several headless clients, ordinary non-admin roles), then integration, then units. Take every expected result from the request, the game's code, a measurement or a hand calculation, never from the code under test. Shared protocol fixtures are run by both the Lua and Rust sides with independently written expectations.

Keep to two CPU cores and one JVM or game session at a time (`taskset -c 0,1`); the machine is its user's. Lab sessions use disposable directories under `.lab/` and never touch the user's running game, saves or `~/Zomboid` beyond reading the recorded terms acceptance.

Report exactly what was exercised and name what was not. A kahlua-rs run is not the game's interpreter, and a Linux game session says nothing about the companion on Windows or macOS.

Frontend code (every in-game UI element, theme and style, and the companion's window) is written by a Claude model and reviewed by a Claude model, with a GPT model's review run in parallel as a supplement.

## Commit

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org/): `type(scope): summary` in the imperative, at most 100 characters. Types: `feat`, `fix`, `perf`, `refactor`, `test`, `docs`, `style`, `build`, `ci`, `chore`, `revert`. Scopes name the area: `composer`, `completion`, `roster`, `send`, `history`, `themes`, `ui`, `settings`, `bridge`, `protocol`, `companion`, `discord`, `slack`, `telegram`, `xtask`, `lab`, `workshop`, `docs`. Commit small and often.

Write Markdown prose as one logical line per paragraph.
