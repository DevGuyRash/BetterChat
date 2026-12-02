# BetterChat file protocol

This document specifies version 1 of the optional bridge's file protocol. It is the reference for the independently implemented Rust companion and pure Lua protocol modules. A framing-valid record is not authorised merely because it appears in the shared directory: every installed mod can write there. The companion's private grants and routes remain authoritative. The bridge starts disabled, and an unsupported version disables the bridge without changing in-game chat.

## Files and ownership

The exchange directory is `<LuaCacheDir>/BetterChat/`, normally `~/Zomboid/Lua/BetterChat/`. The mod never opens a path supplied by a record. There is one game producer per exchange directory. Companions sharing a private data root lock the state for the canonical exchange path. Use a single canonical path for each physical exchange directory.

| File | Writer | Publication and reuse |
| --- | --- | --- |
| `outbox-0.log`, `outbox-1.log` | Lua | A complete framed data batch stays byte-for-byte unchanged until an acknowledgement names that attachment, generation and exact sequence range. Only Lua truncates or reuses its slots. |
| `control-0.log`, `control-1.log` | Lua | Independent alternating framed control generations continue advancing when the data slots are full. A reader chooses a complete current generation, never a partially overwritten file. |
| `inbound.log` | Companion | A complete framed snapshot is written to a companion-owned temporary file, flushed and replaced. Every still-pending command remains in replacement snapshots until its terminal acknowledgement or cancellation. Lua only reads the snapshot. |

Lua cannot delete, rename or list files. An incomplete slot is unavailable; it is never treated as a shorter complete batch. The companion never truncates a Lua-owned file. A successful parse says that bytes form a complete frame; it does not establish freshness, liveness, ownership, identity or delivery.

## Framing

A file contains exactly one frame, encoded as ASCII without a byte-order mark. ASCII is unchanged when the game reads or writes the file as UTF-8. All structural separators and numbers are ASCII. `TAB` means byte `09`; `LF` means byte `0a`. Every line, including the completion line, ends with `LF`. No bytes may follow the completion line.

```text
BCP<TAB>1<TAB>attachment<TAB>generation<TAB>first<TAB>last<TAB>count<TAB>bytes<TAB>checksum<LF>
payload
END<TAB>1<TAB>attachment<TAB>generation<TAB>first<TAB>last<TAB>count<TAB>bytes<TAB>checksum<LF>
```

The payload is exactly `bytes` bytes, consisting of `count` record lines. Each record is one or more string fields separated by `TAB`, followed by `LF`. Fields are positional. An empty field is represented by zero bytes between separators; trailing empty fields are preserved. A record with one empty field is an empty line. Whether such a record is a recognised operation is decided by the typed record schema below.

The completion line repeats every header field after `BCP` exactly, changing only `BCP` to `END`. The byte count determines its boundary; a line returned by `BufferedReader.readLine()` does not establish completion. A missing final newline, partial field, shortened payload, mismatching completion line, extra newline or trailing garbage rejects the whole frame. No prefix of a rejected frame is applied.

`attachment` is 1–64 ASCII letters, digits, underscores or hyphens. Generation is an integer from 1 through 2147483647. Nonempty frames have `first` from 1 through 2147483647 and `last = first + count - 1`, without exceeding 2147483647. Empty frames have `count = 0`, `bytes = 0`, `first = 0` and `last = 0`. All decimal numbers are canonical: digits only, with no leading zero except the value `0`. The header's version is exactly `1`; another version is incompatible and is never interpreted as version 1. On generation or sequence exhaustion the producer invalidates its attachment rather than wrapping a counter.

`checksum` is Adler-32 over the exact encoded payload bytes, including all field separators and record-ending newlines. Start `a = 1`, `b = 0`; for each byte `x`, set `a = (a + x) mod 65521`, then `b = (b + a) mod 65521`. The checksum is `b * 65536 + a`, written as exactly eight lowercase hexadecimal digits, including leading zeroes. An empty payload has checksum `00000001`. This detects accidental corruption and torn writes; it provides no authentication against a co-installed mod.

For an independently worked framing example, the payload `id<TAB>9007199254740993<LF>` has 20 bytes. Summing its bytes plus the initial 1 gives `a = 1071`; summing its successive `a` values gives `b = 12198`. Its checksum is therefore `2fa6042f`. It decodes to the two exact strings `id` and `9007199254740993`; it is not a typed chat operation.

## String encoding

Decoded fields are flat UTF-8 strings, never JSON values, nested records or Lua source. The bytes for percent (`25`), ASCII controls (`00` through `1f`) and every byte from `7f` through `ff` must be escaped as `%HH` with two uppercase hexadecimal digits. All other bytes are written unchanged. A literal percent is `%25`, a tab is `%09`, a newline is `%0A`, a carriage return is `%0D` and a zero byte is `%00`. The UTF-8 bytes for `é` are written `%C3%A9`. Escaping a byte that does not require escaping is invalid, as are lowercase escape digits, incomplete escapes and unescaped non-ASCII or control bytes inside a field. Decoded UTF-8 must be well formed, with no overlong sequence, surrogate code point or code point above U+10FFFF.

The pure Lua protocol modules operate on UTF-8 byte strings. Project Zomboid's Kahlua strings use Java UTF-16 code units instead of native Lua byte semantics; the game boundary adapter explicitly translates game text to and from those internal byte strings, including surrogate pairs. Because every wire byte is ASCII, the game's UTF-8 file reader and writer cannot reinterpret a payload byte, byte length or checksum. Native Lua tests prove the pure byte-string codec; the translation and installed game's interpreter require separate verification before enabling game capabilities.

There is no trimming, case folding, Unicode normalisation, numeric conversion or quote removal. Usernames and opaque service identifiers remain exact strings; for example, `9007199254740993` remains sixteen ASCII bytes and is never converted into a Lua number. A decoded string may contain a control byte at the framing layer, but the typed chat schema rejects values that its destination cannot represent.

## Bounds

| Quantity | Version 1 limit |
| --- | ---: |
| Complete file bytes | 69632 |
| Encoded payload bytes | 65536 |
| Records in one frame | 64 |
| Fields in one record | 24 |
| Decoded UTF-8 bytes in one field | 8192 |
| Attachment bytes | 64 |
| Generation or sequence counter | 2147483647 |

Limits are checked before an untrusted length is used to reserve memory or select work. A record whose decoded field exceeds its limit is rejected. Escaping may make a permitted decoded field too large for the payload limit; the whole frame is then rejected. A full outgoing queue drops newly observed exports and advances a visible drop count. A full incoming queue rejects a new remote command rather than displacing an accepted one. Control publication remains independent of full data slots.

The game retains at most 128 queued observations and publishes at most eight per batch, with at most 2048 body bytes total per batch. Additional observations keep their order and original capture time. The companion admits at most eight pending remote commands; the Lua receiver tolerates up to 32 pending commands in a snapshot, leaving room for a compatible producer without weakening its absolute bound. Polling targets once a second. A companion heartbeat that has not advanced for four seconds makes the attachment unavailable; an old complete frame cannot keep it live. The pure engine requires an advancing caller-supplied clock and retires an attachment when clock validity cannot be maintained.

BetterChat's own files and work per poll are bounded by these limits. If the installed game's only readable API is unbounded `BufferedReader.readLine()`, a hostile writer can still cause allocation before Lua can check a line's size. The bridge must keep that limitation visible until a real-game bounded-read probe establishes another API. A Rust bounded read does not establish a bound for the game's API.

## Parser outcomes

Both framing implementations expose the same non-content error categories: `frame_too_large`, `invalid_utf8`, `unsupported_version`, `invalid_framing`, `invalid_counter`, `invalid_attachment`, `invalid_record`, `invalid_escape` and `checksum_mismatch`. Error values never include field contents. Rejection leaves the prior accepted protocol state unchanged. Unknown record kinds, missing fields and extra fields are rejected by the typed schema, including when framing is valid; no policy defaults are inferred from omitted values.

The shared corpus is stored under `protocol/fixtures/`. Fixture bytes and expected results are specified independently of both implementations. Both sides must accept the same valid cases, recover the same exact strings and reject the same malformed cases. A checksum-consistent frame can still be stale, duplicate, revoked or semantically invalid; state-level fixtures cover those decisions separately from framing.

## Attachment and delivery rules

An attachment binds one running game connection and local-player incarnation to one companion process incarnation. Reconnecting, changing server or account, restarting either side, or losing a proven identity invalidates old game-send authority. A remembered private grant may be reused only for the same established `(server, account)` pair; old commands and reply mappings never migrate into the new attachment. A recent timestamp or a fixed-looking file is not liveness: a heartbeat counter must advance.

Batch ingestion acknowledges the exact attachment, generation, first sequence and last sequence. The acknowledgement means ingested by the companion; it never means posted to an external provider. A duplicate unchanged batch can be acknowledged again but is not applied again. A changed batch under the same publication identity is rejected. Old attachments and regressing generations do not advance the current state.

A remote action has one stable command identity, durably bound to at most one attachment before publication. The companion retains it in snapshots until a terminal result, cancellation or invalidation. Lua validates the attachment, current permission, destination, expiry and send gate immediately before dispatch, then marks the attempt consumed immediately before invoking the game function. A failure after invocation begins has outcome unknown. Neither a snapshot replacement nor a restart authorises automatic retry. Provider redelivery consults the durable action ledger; an edit is not a new send. A lost or corrupt ledger disables remote sending.

Acknowledgements describe only `queued`, `rejected`, `expired`, `handed_to_game` or `outcome_unknown` as appropriate. `handed_to_game` reports one invocation attempt, not delivery to a player. Pause and revocation stop scheduling immediately, cancel work that no longer fits permission and await game-side acknowledgement; already-read commands and in-flight provider requests cannot be recalled. Resume never resurrects cancelled work.

## Typed records

The first field is the exact lowercase kind shown below. Each row lists all fields in order, including the kind; its arity is exact. Unknown kinds, missing fields and extra fields reject the frame. Every field remains a string until a rule explicitly parses a canonical decimal. A frame's sequence range orders its records; records do not contain a second sequence field.

| Direction and file | Kind and positional fields | Meaning |
| --- | --- | --- |
| Lua control | `hello, server, account, challengeEcho, attachmentEcho, revisionEcho` | First record of every control frame. Names the established connection/account and echoes the companion policy being acknowledged. |
| Lua control | `select, stream, target, mode, speak` | The player's current in-game selection; never authority to exceed a companion-private grant. |
| Lua control | `drops, decimalCount` | Count of newly observed exports dropped because bounded capacity was unavailable. |
| Lua control | `result, commandId, status` | Honest current or terminal result for one stable command identity. |
| Companion snapshot | `policy, gameIncarnation, attachment, revision` | First record of every inbound snapshot. Binds the current game incarnation to the companion attachment and policy revision. |
| Companion snapshot | `select, stream, target, mode, speak` | Effective permission bounded by the private grant and the game selection. |
| Companion snapshot | `ack, slot, attachment, generation, first, last` | Releases one exact slot for reuse after the companion finishes its ingestion decision. This includes a stale or expired batch that the companion discards. Provider posting has its own outcome. |
| Companion snapshot | `send, commandId, stream, target, body, expiresUnixSeconds` | One pending typed game-chat operation; never a slash command, provider operation or file operation. |
| Lua outbox | `chat, stream, target, author, body, mode, observedAtUnixSeconds` | One observation already permitted for capture and export, with its original capture time. |

The tables use commas for readability; the actual wire separator is `TAB`. There are at most 16 selection records, 32 pending commands and eight observations in a data batch. The permitted streams are exactly `general`, `whisper`, `say`, `shout`, `faction`, `safehouse`, `radio`, `admin` and `server`. A `send` cannot use `radio` or `server`. No unknown stream falls back to another stream.

The control frame's attachment is always the game incarnation. The inbound frame's attachment is the companion challenge, echoed by `hello.challengeEcho`. After an effective policy is accepted, `hello.attachmentEcho` and `hello.revisionEcho` identify that policy. Every effective policy change uses a new attachment and revision `1`. A challenge-only or revocation policy has an empty attachment and revision `0`; before the first policy arrives, all hello echoes may be empty. The policy's `gameIncarnation` must match the running producer. A challenge alone grants no capture or send permission. Companion-private destinations, provider credentials, controller identities and routing maps never cross these files.

`whisper`, `faction` and `safehouse` require a nonempty exact `target`; every other stream requires an empty target. A whisper selection alone may use an empty target to explicitly include all counterparts. An exact selection, including an explicit denial, overrides the wildcard in that selection table. Each chat observation, mapping and send still names one exact counterpart. A private target identifies the original destination and cannot silently change when membership or availability changes. Names and semantic identifiers are at most 128 UTF-8 bytes; a chat body is at most 2048 UTF-8 bytes, in addition to any lower verified game limit enforced by the send gate. Text fields used by chat must reject ASCII controls, including escaped controls. `mode` is exactly `off`, `notice` or `body`; a `notice` chat observation has an empty body. `speak` is exactly `0` or `1`. Result status is exactly `queued`, `rejected`, `expired`, `handed_to_game` or `outcome_unknown`.

`expiresUnixSeconds` and `observedAtUnixSeconds` are canonical decimal integers from 0 through 2147483647. A command at or before the current time is expired; a command more than 120 seconds in the future is rejected. Observations aged 120 seconds or more are dropped before publication and are rejected by companion ingestion if they age in a fixed slot. Capture time is never replaced with publication or ingestion time. A snapshot repeats at most one command per exact command identity and at most one selection per exact `(stream, target)` pair. Duplicate command identities or selections reject the snapshot. At most 256 consumed command identities are retained in one attachment; reaching that bound retires the attachment rather than evicting identities and admitting a retry.

A policy that removes a selection revokes that selection; its previous value is never retained as an implicit default. An unavailable, unverified or unresolved connection, stream or target remains disabled. The game adapter must provide proven connection/account identity and classification evidence before the pure protocol engine may export content or dispatch a remote send. The protocol implementation alone cannot establish those game capabilities.


The current companion publishes at most one pending game command per snapshot, oldest first, with a 16 KiB encoded snapshot limit. The durable queue holds the other commands until their turn or expiry. Game results apply only to the command in the last successfully published snapshot for the attachment. A transient snapshot write or replacement failure gets another attempt on the next poll. Three consecutive failures request a pause. The game rechecks the inbound bytes at dispatch and can reuse validation for identical bytes.

Current challenges consist of a 32-digit hexadecimal process nonce, a hyphen and a positive decimal epoch. Each cut advances the epoch. Lua checks it against the high-water mark for that companion process and rejects a retired process. The bounded history holds up to 256 distinct companion processes or legacy opaque challenges per game incarnation. Changing settings repeatedly in one current companion process uses one history entry. For an occupied outbox slot, Lua checks the stored bytes every four seconds and rewrites its original publication if they differ. Only its exact acknowledgement releases the slot.
