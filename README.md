Fadim
=====

Fadim is an IRC client for macOS built from [Adium](https://github.com/adium/adium).
It keeps Adium's look and feel (colorful toolbar, tabbed chat windows, member lists,
message styles, Xtras, sounds and emoticons) and replaces everything underneath with
a small native IRC engine. It speaks IRC only.

Fadim is not affiliated with or endorsed by the Adium project. It is free software
under the GNU GPL version 2 or later, like Adium; see [License.txt](License.txt) and
[Copyright.txt](Copyright.txt).

## What it does

- Several IRC networks at once, each with channels and private messages
- Topics, modes, op/halfop/voice, kicks and bans from the member list or commands
- Nick changes, nick completion, highlighting of your nick, away status
- `/whois`, `/msg`, `/query`, `/join`, `/part`, `/topic`, `/mode`, `/list`, `/names`,
  `/monitor`, `/quote`; any other command goes to the server as typed, so
  `/who`, `/ns` and `/cs` aliases work where the server has them
- Commands to run after connecting (for example `/msg NickServ IDENTIFY …`), and
  SASL PLAIN login, or SASL EXTERNAL with a client certificate chosen from the
  Keychain in the account settings
- Passwords sent to NickServ, ChanServ and the like are hidden in the chat, the
  logs and the search index
- CTCP replies, with VERSION and TIME answers turned off or on per account
- IRC colors and formatting, shown and sent
- TLS with full certificate validation. A certificate the system does not trust
  is refused, never accepted silently. You can trust one certificate by its
  fingerprint, after seeing it.
- Passwords in the macOS Keychain
- IRCv3: `sts`, `cap-notify`, `sasl`, `message-tags`, `server-time`, `batch`, `account-tag`,
  `account-notify`, `extended-join`, `away-notify`, `multi-prefix`, `echo-message`,
  `userhost-in-names`, `chghost`, `invite-notify`, `setname`, `MONITOR`,
  `chathistory`, `draft/read-marker`, `draft/multiline`, typing and reply tags
- Bouncers: soju (chathistory) and ZNC (`znc.in/playback`, `znc.in/server-time-iso`).
  Replayed history is shown once, in order, with its original time, and raises
  no notifications or sounds.
- Reconnects after a network change, sleep or a dropped connection, with growing
  delays, and logs in, rejoins and fetches missed history again
- Notifications in Notification Center for private messages and mentions you
  have not seen
- Local chat logs with search, in a folder only you can read, kept forever or for
  as long as you choose in General preferences
- `irc://` and `ircs://` links open the channel or chat. Fadim becomes the
  default IRC app only if you ask it to in Preferences.
- File > Import from Adium… copies your IRC accounts (not their passwords) and IRC
  transcripts from Adium, when you choose it. Adium's files are left as they are.

Things Adium had that Fadim does not: every other service (AIM, XMPP, and the
rest), file transfer and DCC, OTR, the updater, and the help book.
[CHANGES.md](CHANGES.md) lists the differences, and
[docs/decisions.md](docs/decisions.md) says why each was left out.

## Build

You need macOS 14 or later and Apple's Command Line Tools (`xcode-select --install`).
A full Xcode also works but is not needed.

```bash
make
```

That builds `build/Debug/Fadim.app` for your Mac's architecture. Run it with:

```bash
open build/Debug/Fadim.app
```

`make release` builds an optimized universal (arm64 and x86_64) app in
`build/Release/Fadim.app`. The app is signed ad hoc, so macOS asks before it
first opens a copy downloaded from elsewhere.

Fadim keeps its settings and logs in `~/Library/Application Support/Fadim`, its
log search index in `~/Library/Caches/Fadim` and its preferences under
`io.github.v0id-user.fadim`. It never writes Adium's data, and reads it only
when you choose File > Import from Adium…, so the two apps can be installed side
by side.

## Test

```bash
make unit-test
make irc-test
```

`make unit-test` runs the IRC engine's tests (parsing, formatting, sessions,
services, STS, bidirectional text), the log retention tests and the Adium import
tests. `make irc-test` starts a test copy of the built app against IRC servers
and bouncers running on 127.0.0.1 and checks what it shows; it never uses your
own Fadim settings, Keychain or a public network. It needs `ergo`, `soju` and
`sojudb`, and ZNC on `PATH`, and [uv](https://docs.astral.sh/uv/).
`make CONFIG=Release irc-test` runs the same tests on the release build; CI runs
both builds on every push. See [tests/README.md](tests/README.md).

## Documents

- [PROGRESS.md](PROGRESS.md): where the work stands, requirement by requirement
- [CONTRIBUTING.md](CONTRIBUTING.md): how the code is laid out and how to change it
- [docs/decisions.md](docs/decisions.md): why the engine, build and UI are the way they are
- [docs/security.md](docs/security.md): what Fadim protects against, and what it does not
- [docs/dependencies.md](docs/dependencies.md): where every bundled piece comes from
- [docs/performance.md](docs/performance.md): startup, memory, CPU and size, as measured
