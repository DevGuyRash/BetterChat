# The BetterChat relay companion

The companion is a small program that runs on your computer beside Project Zomboid. It relays the chat you choose to Discord, Slack or Telegram. When someone whispers you, you can reply from your phone, and your reply goes back to them in game as a whisper.

You only need it for the relay. Every other BetterChat feature works without it.

## Before you start

- **The game gives mods no network access.** That is why the relay is a separate program and not part of the mod.
- **Your tokens never touch the game.** You paste them into the companion, which stores them in your operating system's credential store: Windows Credential Manager, macOS Keychain, or Secret Service on Linux. They are never written to the game's folders, which every installed mod can read.
- **Nothing is relayed until you say so.** The companion starts paused. It asks before relaying anything from each server you join, and every private stream needs its own opt-in.
- **Relaying other players' words is your responsibility.** Whispers, faction, safehouse and admin chat are other people's conversations. Follow your server's rules. Notification-only mode sends "new whisper from X" without the message.

## 1. Get the companion

Download the build for your system from the [releases page](https://github.com/DevGuyRash/BetterChat/releases) and run `betterchat-companion-window`. The window opens on the game's BetterChat folder (`Zomboid/Lua/BetterChat` in your home folder). If you start the game with `-cachedir`, start the companion with that folder's `Lua/BetterChat` as its argument.

Choose **Set up relay for this folder** once. The relay always starts paused.

## 2. Create your bot

Follow your service's own guide; this page doesn't repeat their screenshots. Keep the token page open; you need the token in step 3.

**Close Project Zomboid before you copy a token.** Any mod you have installed can read your clipboard while the game runs, so a token copied then is exposed to all of them. After saving it in step 3, copy some other text so the token is no longer on the clipboard; if you use a clipboard manager, delete the token from its history too.

**Discord**: [Discord's getting-started guide](https://docs.discord.com/developers/quick-start/getting-started). Create an application, add a bot, and copy its token. Then add the bot to a server you are in, so that you can send it a direct message. Direct messages, the default and recommended destination, need no privileged intents.

**Slack**: [Slack's Socket Mode guide](https://docs.slack.dev/apis/events-api/using-socket-mode/). Create an app and turn on Socket Mode. Then:

- Create an **app-level token** with the `connections:write` scope. It starts with `xapp-`.
- Under **OAuth & Permissions**, add the bot scopes `chat:write` and `im:history`, then install the app. Copy the **bot token**, which starts with `xoxb-`.
- Under **Event Subscriptions**, subscribe to the bot event `message.im`.

**Telegram**: [Telegram's bot tutorial](https://core.telegram.org/bots/tutorial). Message @BotFather, send `/newbot` and copy the token it gives you. Use a bot no other program polls. The companion won't replace a webhook another program set.

## 3. Connect and pair

In the companion, choose **Set up** on the service's card:

1. Paste the token (two for Slack) and choose **Save and connect**. The field is masked. Tokens go straight to your credential store, and the field is cleared.
2. Choose **Show my pairing code**, and send that code to your bot from your own account, as a direct message. This proves the account is yours. From then on, the companion only accepts replies from that account, never from anyone else in a shared channel, and never because a name matches.

## 4. Approve a server

Start Project Zomboid and join a server that lists BetterChat. The server appears in the companion as **Waiting for your approval**, and nothing is captured until you approve it.

- **Choose where messages go**: only you (direct messages), or a shared channel others can read. Direct messages are the most reliable, and the only place replies always work. For a shared channel:
  - Put the bot in that channel, and paste the channel's ID into the companion. In Discord, turn on Developer Mode, then right-click the channel and choose **Copy Channel ID**. In Slack, the ID is at the bottom of the channel's details.
  - Replying from inside a shared channel can need permissions the setup above doesn't include: Discord's Message Content intent, or Slack's `channels:history` scope and `message.channels` event. Replies always work from your direct messages with the bot.
- **For each stream, choose what may leave the game**: Off, Notify only or Full text.
- **Reply as me**: tick it for each stream you want to be able to reply to.
- **Whispers**: limited to one exact name unless you choose to allow everyone.
- **Which streams**: whispers, All, Say, Shout and Admin. Faction and safehouse chat aren't offered yet.
- **Approve for this session only**, or **Remember for this server**. A remembered approval is per server and account, so a new server always asks again.

Choose **Resume relay**. **Send test** on an approved route checks that messages arrive.

## Replying from your phone

Reply to a relayed whisper in your app the normal way: a Discord reply, a Slack thread reply or a Telegram reply. The reply goes back to that player as a whisper.

Each reply is sent at most once. If the game or the companion stops while a reply is being sent, the companion tells you **outcome unknown** rather than sending it again later and risking a duplicate or a message on the wrong server. Send it again yourself if you need to.

Replies wait for the server's slow mode. A reply also expires instead of going out late if you leave the server, die or reconnect.

## Pausing, revoking and closing

- **Pause relay** stops new messages at once. A message already on its way cannot be recalled.
- **Revoke** on a route removes it.
- **Closing the window** stops the relay, unless you tick **Keep relaying when the window is closed**. Then it minimises instead, and the tray icon (where your desktop has one) can show, pause or quit it.

## When something is wrong

- **"Already running for this folder"**: a companion window for this folder is already open somewhere. Use that one.
- **"Credential store locked or access denied"**: unlock your keyring or Keychain, then save again.
- **"Disconnected" on a service card**: the reason is shown without the token. Check the token, then choose **Reconnect**.
- **"Relaying from the game switched off"**: some builds keep relaying from the game off until it has been verified in a real game. Setting up services and pairing still work. Approving a route needs the game connected, and a test message needs an approved route, so both wait for relaying to be switched on.

## For developers

The companion's core API, CLI and storage limits are documented in [companion-api.md](companion-api.md); the file protocol is in [protocol.md](protocol.md).
