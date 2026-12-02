# BetterChat

BetterChat makes Project Zomboid Build 42 multiplayer chat easier to use. Name completion works, including names with spaces. You can see and pick where a message goes. A whisper keeps its recipient in a separate box, so clearing your message never clears who it is for. Five themes change how the chat looks. An optional desktop companion can relay chat to Discord, Slack or Telegram and let you reply from your phone.

BetterChat is client-side Lua only. On stock multiplayer clients, the server must list BetterChat for it to load. No BetterChat server scripts, server-side relay or relay credentials are required. Each player chooses for themselves whether to use the optional companion.

## In the game

- **Name completion that works.** Type the start of a name in a whisper and press Tab; press Tab again to cycle through the matches. Matching is literal, so names with `-`, `.`, `[` or `%` work, and so do names with spaces. Names always appear in quotes. BetterChat sends them in the form the server's whisper parser accepts.
- **A stream picker.** The box at the left of the input row shows where your message will go, in that stream's colour. Click it for every stream: Say, Shout, Whisper, Faction, Safehouse, All and Admin. The menu opens upward or downward, wherever there is room. Streams you cannot use right now stay listed, greyed out, with the reason when you hover over them. Tab still cycles streams when there is no name to complete, and keeps what you typed.
- **A whisper composer in three boxes.** Stream, recipient and message each have their own box. Click the arrow in the recipient box for a searchable list of players, grouped by how BetterChat knows them: online, nearby, recently seen in chat, recent whisper partners and pinned. Right-click a name to pin it. A name nobody has seen can still be typed by hand.
- **The right person, every time.** An exact name always wins over a longer one. If a pasted whisper could be for two players ("Bob" or "Bob meet"), BetterChat asks which one instead of guessing.
- **Slash commands and history still work.** Typing `/w`, `/f`, `/all` and the other stream shortcuts moves the message to that stream; other commands go to the game as before. Up and Down recall whole messages, destination included.
- **Drafts that survive.** Closing the chat keeps what you typed.
- **One send gate.** Every message is checked before it goes out: the server's character limit, slow mode, whether you can use that stream, and whether the name can be whispered. If a check fails, the message is not sent somewhere else instead.
- **Themes.** Vanilla, Midnight, Terminal, Campfire and High contrast. Every theme keeps a dark panel, because message text arrives in the server's colours.
- **Mentions.** Lines that mention you are marked, with an optional pop-up and sound while the chat is faded, and extra words of your own. A **whisper conversations** window lives in the chat's gear menu.

- **Scrolling.** An optional themed scroll bar (drag the thumb or click the track), optional jump-to-oldest and jump-to-newest buttons (at both ends of the scroll bar, bottom, top or beside the tabs), Page Up and Page Down while typing (with Ctrl for the oldest and newest line), and a setting to keep 50, 100, 200 or 500 lines per tab. Two things are choices rather than the game's limits: 500 is the most offered, and the chat holds at most that many messages per tab for a timestamp, tag or font change to redraw. Vanilla holds every message since you joined, so after one of those changes the chat now shows at most the kept lines instead of the whole session, even at the default 50. Exercised in the game by the lab suite (see docs/verification.md).

Settings are under **Options > Mods > BetterChat**: theme, input layout (segmented, stream chip only, or classic), pop-ups, sounds and extra mention words.

## The relay companion (optional)

The game gives mods no network access, so a mod alone cannot reach Discord, Slack or Telegram. The BetterChat companion is a small separate program you run on the same computer. It relays the chat you choose and sends your replies back as whispers.

- **Off by default.** Nothing leaves the game until you turn the relay on in the companion. The companion asks again for each server and account.
- **Opt-in per stream.** Whispers, All, Say, Shout and Admin can each be allowed on their own; faction and safehouse chat are not offered yet. Relaying other players' words is your responsibility; follow your server's rules. A notification-only mode sends "new whisper from X" without the message.
- **Tokens stay in the companion.** Your bot tokens are kept in your operating system's credential store, never in the game or its files.
- **Replies are sent at most once.** If the game or the companion stops while a reply is being sent, BetterChat does not retry it. It tells you the outcome is unknown instead of risking a duplicate.

In this version, relaying from the game stays switched off until it has been verified in a real game. Setting up services and pairing your account already work; approving a route needs a game connection, and a test message needs an approved route, so both wait for that too. See the [companion guide](docs/companion.md) for setup. It links to Discord's, Slack's and Telegram's own instructions for creating a bot.

## Status

What has been exercised and what has not is recorded in [docs/verification.md](docs/verification.md). The design is in [docs/architecture.md](docs/architecture.md), and the game facts it relies on are in [docs/game-facts.md](docs/game-facts.md).

## Building from source

The mod is Lua; everything around it is Rust. You need Rust, `unzip` and the [stagehand](https://github.com/DevGuyRash/stagehand) lab on your PATH, plus a local install of the game for lint and unit runs.

```sh
cargo xtask lint      # selene against the game's own API, StyLua
cargo xtask test      # Lua unit tests in kahlua-rs
cargo xtask package   # dist/Workshop/BetterChat, ready for the Workshop uploader
```

## License

[MIT](LICENSE).
