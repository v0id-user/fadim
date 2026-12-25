# Tests

Two kinds of test, both run from the repository root.

## Unit tests

```bash
make unit-test
```

81 tests of the code that needs no network and no window. The IRC engine in
`Source/IRC`: message parsing and serialization, IRC formatting codes, `irc://`
links, capability negotiation (with servers that do not know CAP or refuse every
capability), SASL and its failures, STS policies, passwords to services hidden
from what is shown and kept, CTCP privacy and rate limits, refused DCC offers,
batches, history replay and paging, MONITOR, WHO, long and multi-line messages,
keepalives, lines that arrive together handled in one pass, and passwords never
reaching the log. Also the bidirectional text helper, log retention, and the
Adium import (synthetic profiles, never a real one). The harness is
`tests/support/FDTest.{h,m}`; XCTest is not needed, so the Command Line Tools are
enough.

## Integration tests

```bash
make irc-test                 # the debug build
make CONFIG=Release irc-test  # the release build
```

`tests/integration/irc_test.py` builds nothing. It runs the built `Fadim.app` against
IRC servers and bouncers it starts on 127.0.0.1, drives scripted clients on the same
servers, and checks what Fadim shows and sends. Nothing leaves the machine, no public
network or channel is used, and no real account or credential is used: accounts,
passwords and certificates are made up for each run.

Your own Fadim and Adium are never touched:

- Each run gets a throwaway home folder (`CFFIXED_USER_HOME`), so Fadim's support
  folder, logs and caches go there and never into your own profile.
- macOS keeps an app's preferences in your real `~/Library/Preferences` under its
  bundle identifier whatever the home folder is, so the tests run a copy of the
  app named `io.github.v0id-user.fadim.tests`. Its preferences are cleared before
  each fresh launch and removed when the run ends; the settings of a Fadim you use
  are never read or written.
- The probe stops the app before it starts unless it is that copy and has a
  throwaway home folder, so loading it into Fadim some other way fails at once
  and writes nothing.
- Passwords are given to the account in memory only, and the test client
  certificate is loaded into memory by the probe, so nothing is written to your
  Keychain.
- Notifications are recorded by the probe instead of being shown, so a run never
  asks for notification permission.
- The Adium import reads a synthetic Adium profile made inside the throwaway home.

Only one run may use the app at a time: two runs would share the test copy's
preferences.

The test copy's windows show on your screen while it runs, and macOS may bring it
to the front when it opens a window. The probe's `deactivate` puts the test
copy in the background. macOS can refuse to bring it back to the front, so
`simulate-foreground` tells the notification action that the app is active for
the rest of that launch, and keeps the active chat when another app takes the
focus. The probe selects a real tab with `activate` and
the server sends the mentions. This does not test macOS focus changes.

The script needs [uv](https://docs.astral.sh/uv/) (it declares its one Python
dependency inline) and these servers, found on `PATH` or through `FADIM_ERGO`,
`FADIM_SOJU`, `FADIM_SOJUDB` and `FADIM_ZNC`:

- [ergo](https://github.com/ergochat/ergo) 2.19.1, for almost every scenario:
  `git clone --depth 1 --branch v2.19.1 https://github.com/ergochat/ergo && cd ergo && go build -o ~/go/bin/ergo .`
- [soju](https://codeberg.org/emersion/soju) 0.11.1, for `soju`:
  `go install codeberg.org/emersion/soju/cmd/soju@v0.11.1 codeberg.org/emersion/soju/cmd/sojudb@v0.11.1`
- [ZNC](https://znc.in) 1.10.3, for `znc`: `tests/integration/build-znc.sh` builds
  it from its release tarball into `~/.cache/fadim-test-tools` and prints the
  path to pass as `FADIM_ZNC`.
- `openssl`, for `certfp` (macOS has one).

A scenario whose server is missing is reported as SKIP, never as a pass, and the
run still exits 0. CI sets `FADIM_REQUIRE_SERVERS=1`, which turns a SKIP into a
FAIL.

Scenarios (name one or more after the output folder to run only those). Where a
scenario simulates something the system would do, it says so; nothing here puts
the Mac to sleep or changes its network.

| Scenario | What it checks |
| --- | --- |
| `channel` | File > Connect All Accounts, join, topic, a formatted message without its control codes, mention events and notifications in the background and with simulated activation (quiet in the selected chat, a notification from another tab), the unread count on a tab behind another, red after a mention and gone once the tab is read, Arabic text, `/me`, a `%_uptime` script keyword, a private chat, Get Info, joins and quits, Display > Show Join/Leave Messages turned off and on, `+o`, `/topic`, `/nick`, AppleScript `make new contact` told to an account, the menus' names and the Import from Adium item, the General pane and log retention, the Messages pane, a jump back to the mention's mark, that no menu but Services, which macOS fills, shows an item twice or one whose action nothing implements, that Status offers Available, Away and Offline, that the support folder, logs and caches folder are private, and that nothing is written to Adium's caches |
| `tls-trust` | A self-signed certificate stops the connection with an alert; Don't Connect leaves the account offline, Trust and Connect connects, and the trust holds for the next connect |
| `certfp` | SASL EXTERNAL with a client certificate chosen in the account editor; the choice survives a relaunch, and with the certificate gone Fadim says so and does not connect |
| `soju` | soju with two networks and a second client of the same user: read markers both ways, history after a reconnect with no message events or notifications and unread counts only past the read marker, more history than one page, a fetch cut part way through finished after the reconnect, and the other network unaffected |
| `znc` | ZNC with two networks, one by server password and one by SASL: every attach replays the whole buffer, and Fadim shows each line once, in order, at the time it was said, including after the test process changes from UTC to −03:30, with no alert for the replay; a line from another client of the user shows as Fadim's own; a replay cut part way through is completed; the other network keeps its connection |
| `reconnect` | Two networks behind relays that break connections on purpose: a cut, resets for 22 s, refusals for 12 s, then simulated sleep and wake, host unreachable, and network path loss. After each Fadim comes back with the same nick, logged in by SASL, rejoins with topic and members, shows what was said meanwhile once and in order, never holds two connections, and backs off; the other network notices only the sleep |
| `services` | A server that does not know CAP; NickServ's request to identify, a wrong and a right password, a typed `/msg NickServ IDENTIFY`; each password is sent once and appears nowhere Fadim shows or keeps text |
| `features` | Connect commands with `$me`, Tab putting in the one nick that matches, the channel list window and its Join button, typed `/join`, `/part`, `/who` and `/quit`, ChanServ, MONITOR for an added contact through a reconnect, and a bookmark set to join automatically after a relaunch while an open channel stays closed |
| `sts` | IRCv3 STS: from plaintext Fadim moves to TLS on the advertised port, refuses an untrusted certificate with no way to accept it, accepts a pinned one, keeps the policy across a relaunch with no plaintext fallback even while TLS fails, and drops it when the duration is 0 |
| `untrusted` | HTML, scripts and `javascript:` links from other users and in topics show as text; `irc://` links open channels, keyed channels and nicks; the message view loads no file outside Fadim's folders and nothing from a web server; a script in the page cannot set the topic, while a user's double-click, typing and Return can |
| `busy` | Realistic paced traffic: 300 members, ten of them talking at once at 20 lines a second each (1,000 lines in about 5 s); every line must show once, in each sender's order, and a new line does not pull a reader who scrolled up back down; reports memory and CPU before, during and after |
| `stall` | Fadim's main thread stops for 8 s while 3,000 long messages arrive; the server must not drop Fadim for reading slowly, and every message shows afterwards, once and in order |
| `flood` | Controlled high throughput: a minimal server in the test itself, which cannot drop a slow client, writes full-length lines as fast as Fadim takes them. With every message kept, 10,000 lines in one burst must all show, once and in order. With the default scrollback limit of 5,000, 20,000 lines come in four bursts; after each the view holds 5,000 to 5,500 lines, unbroken to the newest. Measures Fadim alone, apart from any server's limits, and reports the message view's memory after each burst |
| `load` | A channel of 3,000 members, 1,000 joins, parts, nick changes and quits at once, and 2,000 messages from 20 members as fast as Fadim takes them, from the test's own server; then single-line latency and scrolling, and on ergo 20 connects and disconnects and three rounds of 30 chat tabs, after which open files and web processes must go back down. The member list and every message are checked; timings, memory and threads are reported |
| `styles` | Each of the seven bundled message styles draws a channel with its header and topic, loads its own stylesheet, fills its tab and shows the newest message; then the window grows, and the tab in front and one that was behind both fill it and show their newest message; then eight channels joined in Renkoo each show their newest message, also when the topic is drawn last. A snapshot of each is saved for review |
| `recovery` | In each of the seven styles, with logging off and the view limited to 300 messages, checks the channel shows its newest line when the reader comes back to it, then ends the message view's WebContent process: with the reader scrolled up, twice in a row while the page is drawn again, in a tab behind another, and while messages stream in. The same text, marks and scroll position must come back, with the topic and the style's own stylesheet; after the kill while messages stream in, every line from the first kept to the last shows once and in order |
| `logs` | Transcript search through the viewer's own search field across two accounts, separate transcripts and search results for two channels on one account, English and Arabic words, a 5,000-message history, a channel transcript opened from the results, a message received with logging off, a transcript removed by the retention setting, words typed a letter at a time (each letter starts a search that ends the one before); then with the index corrupted and with it deleted, the same searches give the same results |
| `icon` | Fadim's icon in Finder, the Dock (offline and online) and the About box, and as the application icon that alerts use; another dock icon changes the Dock and that icon but never the bundle, which still passes a strict signature check; the icon file holds every size |
| `adium-import` | File > Import from Adium… with a synthetic Adium profile: says what it will copy, adds the IRC account disabled and without the password command, copies the transcript so the viewer finds it, leaves Adium's folder unchanged, adds nothing on a second import, and the imported account connects |
| `perf` | Start-up time over six launches, then CPU and memory while idle in a channel for 60 s. Runs only when named; see [docs/performance.md](../docs/performance.md) |
| `endurance` | Idle in two channels for `FADIM_ENDURANCE_MINUTES` (10 by default), then steady traffic for as long, with CPU and memory every minute; every line must show once and in order. Runs only when named |

The timing scenarios report what they measure; drawing measurements (scroll frame
rate, time to the screen) are reported only when the window is visible and not
covered, as they cannot be measured otherwise.

To run scenarios by hand:

```bash
make app build/Debug/tests/FDUIProbe.dylib
tests/integration/run.sh build/Debug/Fadim.app build/Debug/tests/FDUIProbe.dylib /tmp/fadim-irc channel features
```

Each scenario leaves its output in `<out>/<scenario>`: the probe's report, the app's
stdout, snapshots of every window, and the throwaway home with the debug log. A
scenario that runs out of time saves the app's stacks to `hang-sample.txt` before
stopping it.

## The UI probe

`tests/support/FDUIProbe.m` is a small library loaded into the app with
`DYLD_INSERT_LIBRARIES` for these tests only; it is never linked into Fadim. It
reads a script of commands (create an account, connect, type into a chat, wait
for text, check JavaScript in the message view, snapshot a window, and so on) and
writes a report. The commands are listed at the top of the file.
