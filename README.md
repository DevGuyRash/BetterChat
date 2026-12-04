# BetterChat

BetterChat makes Project Zomboid Build 42 multiplayer chat easier to use. Name completion works, including names with spaces. You can see and pick where a message goes. A whisper keeps its recipient in a separate box, so clearing your message never clears who it is for. Five themes change how the chat looks. An optional desktop companion can relay chat to Discord, Slack or Telegram and let you reply from your phone.

BetterChat is client-side Lua only. On stock multiplayer clients, the server must list BetterChat for it to load. No BetterChat server scripts, server-side relay or relay credentials are required. Each player chooses for themselves whether to use the optional companion.

## In the game

- **Name completion that works.** Type the start of a name in a whisper and press Tab to take the suggestion; once the name is complete, Tab moves on to the message (type more letters, or use the picker, for another match; the classic single line still cycles through matches with Tab). Matching is literal, so names with `-`, `.`, `[` or `%` work, and so do names with spaces. Names show plainly; BetterChat adds any quotes the server's whisper parser needs when it sends. If nothing starts with what you typed, a name in which it starts a word is suggested instead ("zat" suggests "Luca Zat"); your letters are never replaced until you press Tab or Right to take the suggestion.
- **A stream picker.** The box at the left of the input row shows where your message will go, in that stream's colour. Click it for every stream: Say, Shout, Whisper, Faction, Safehouse, All and Admin. The menu opens upward or downward, wherever there is room. Streams you cannot use right now stay listed, greyed out, with the reason when you hover over them. Tab and Shift+Tab still step through the streams and keep what you typed; on Whisper the name box is a stop of its own (see below).
- **A whisper composer in three boxes.** Stream, recipient and message each have their own box. Click the arrow in the recipient box for a searchable list of players, grouped by how BetterChat knows them: online, nearby, recently seen in chat, recent whisper partners and pinned. Right-click a name to pin it. A name nobody has seen can still be typed by hand.
- **Keyboard, box to box.** Left at the start of a box and Right at its end move to the previous or next box (stream, name, message). Entering the name box from the keyboard selects the name, so typing replaces it (clicking into it places the caret where you click instead); a small x, drawn when the box has a name and the pointer is over it or it has the keyboard, clears it. In the name box, Enter moves on to the message, Tab takes the suggestion and stays; with no suggestion to take, Tab moves on to the message, unless the server's player list (the scoreboard reply from the last 45 seconds) shows the name is not online: then the box is cleared and says "Player offline" in grey for 3 seconds or until you type (with no recent list, a list of only you, which is all a server with DisableScoreboard sends, or a list at the 256 names BetterChat keeps, the name is kept and Tab moves on; someone who joined since the last list, or an admin the server hides from it, can still read as offline until the next one); Shift+Tab goes back to the previous stream with the keyboard in the message; Right at the end takes a suggestion only when it is showing in full (not cut to an ellipsis, and not one that changed since it was drawn), and Escape keeps what is typed and returns to the message without closing the chat. In the stream box, Up and Down move through the streams you can use, a letter picks the next one starting with it (its label or its command word: "y" picks Shout, "s" cycles Say, Shout, Safehouse; streams on another chat tab, such as Admin, are skipped until that tab is open), and Enter or Right moves on. Tab and Shift+Tab cycle streams forward and back, from the message box and the stream box alike. From the message box, Tab onto Whisper puts the keyboard in the name box with the caret at the end, Tab from there goes to the message, and Tab again goes on to the next stream; Shift+Tab in the message box on Whisper goes back to the name box (Shift+Tab from a later stream onto Whisper lands in the message). The Stream tabs layout does the same, the tab being the stream. Ctrl+Left and Ctrl+Right move a word at a time in the message, name and search boxes (never hopping to another box), Ctrl+Backspace and Ctrl+Delete delete a word, and Ctrl+Shift+Left and Ctrl+Shift+Right extend or shrink the selection by words; a word is a run of letters, digits and underscores, so `Lab [50%] Friend` is three words. A held Enter acts once, so it never also sends. Clicking any box of a faded chat opens it with the keyboard in that box, and locking or closing the chat hands the keyboard back to the game.
- **The last whisper partner is filled in** when you switch to Whisper with an empty name, if that player is online (in the nearby list now, or in a scoreboard reply from the last 45 seconds); a name already there is never replaced. Only whispers you sent count: received whispers are not classified yet.
- **After sending.** Options > Mods > BetterChat > "After sending" chooses between closing the chat (the game's behaviour, so a quick message near zombies returns you to the game) and keeping it open for another message; hold Shift while pressing Enter to do the other one. A send that is refused never closes the chat.
- **The right person, every time.** An exact name always wins over a longer one. If a pasted whisper could be for two players ("Bob" or "Bob meet"), BetterChat asks which one instead of guessing.
- **Slash commands and history still work.** Typing `/w`, `/f`, `/all` and the other stream shortcuts moves the message to that stream; other commands go to the game as before. Up and Down recall whole messages, destination included.
- **Drafts that survive.** Closing or locking the chat keeps what you typed, and the game's own message box lets go of the keyboard with it, so Enter cannot send a draft from a chat nobody can see, including while the game is paused for a server save.
- **One send gate.** Every message is checked before it goes out: the server's character limit, slow mode, whether you can use that stream, and whether the name can be whispered. If a check fails, the message is not sent somewhere else instead.
- **Themes.** Vanilla, Midnight, Terminal, Campfire and High contrast. Every theme keeps a dark panel, because message text arrives in the server's colours.
- **Mentions.** Lines that mention you are marked, with an optional pop-up and sound while the chat is faded, and extra words of your own. A **whisper conversations** window lives in the chat's gear menu.

- **Scrolling.** An optional themed scroll bar (drag the thumb or click the track), optional jump-to-oldest and jump-to-newest buttons (at both ends of the scroll bar, bottom, top or beside the tabs), Page Up and Page Down while typing (with Ctrl for the oldest and newest line), and a setting to keep 50, 100, 200 or 500 lines per tab. Two things are choices rather than the game's limits: 500 is the most offered, and the chat holds at most that many messages per tab for a timestamp, tag or font change to redraw. Vanilla holds every message since you joined, so after one of those changes the chat now shows at most the kept lines instead of the whole session, even at the default 50. Exercised in the game by the lab suite (see docs/verification.md).

- **Stream tabs.** An optional fourth layout puts a strip of tabs above the chat text: Everything (every line, as vanilla shows them) and one tab per stream you can use, each showing only that stream's lines. The tab is the stream box: picking a tab sets where you send, and Tab, Shift+Tab and a typed `/command` switch the tab too. Everything keeps the stream chip, so it can still send to any stream, and a setting (on by default) decides whether changing the stream there also moves to that stream's tab. A dot marks a tab with lines you have not seen, `@` one with a mention. The Whisper tab lists the people you have whispered with or who whispered you; picking one sets the recipient. You choose which tabs exist (down to one chat). Vanilla's own chat tabs keep working. Exercised in the game by the lab's tabs suite (see docs/verification.md).

Settings are under **Options > Mods > BetterChat**: theme, input layout (segmented, stream chip only, classic, or stream tabs), pop-ups, sounds and extra mention words.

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
