# Tests

Two kinds of test, both run from the repository root.

## Unit tests

```bash
make unit-test
```

The IRC engine in `Source/IRC` and the bidirectional text helper, tested without a
network or a window: message parsing and serialization, IRC formatting codes,
`irc://` links, capability negotiation, SASL and its failures, CTCP privacy and
rate limits, refused DCC offers, batches, history replay, long and multi-line
messages, and passwords never reaching the log. The harness is `tests/support/FDTest.{h,m}`; XCTest is
not needed, so the Command Line Tools are enough.

## Integration tests

```bash
make irc-test
```

`tests/integration/irc_test.py` builds nothing. It runs the built `Fadim.app` against
IRC servers it starts on 127.0.0.1, drives a scripted second client on the same
server, and checks what Fadim shows and sends. Nothing leaves the machine and no real
account or credential is used.

Each run gets a throwaway home folder (`CFFIXED_USER_HOME`), so Fadim's support
folder, logs and caches go there and never into your own profile. macOS keeps an
app's preferences in your real `~/Library/Preferences` under its bundle identifier
whatever the home folder is, so the tests run a copy of the app named
`io.github.v0id-user.fadim.tests`. Its preferences are cleared before each fresh
launch and removed when the run ends; the settings of a Fadim you use are never
read or written. Passwords are given to
the account in memory only, so nothing is written to your Keychain. Notifications
are recorded by the probe instead of being shown, so a run never asks for
notification permission.

The script needs [uv](https://docs.astral.sh/uv/) (it declares its one Python
dependency inline) and these servers, found on `PATH` or through `FADIM_ERGO`,
`FADIM_SOJU` and `FADIM_SOJUDB`:

- [ergo](https://github.com/ergochat/ergo) 2.19.1, for every scenario:
  `git clone --depth 1 --branch v2.19.1 https://github.com/ergochat/ergo && cd ergo && go build -o ~/go/bin/ergo .`
- [soju](https://codeberg.org/emersion/soju) 0.11.1, for the bouncer scenario:
  `go install codeberg.org/emersion/soju/cmd/soju@v0.11.1 codeberg.org/emersion/soju/cmd/sojudb@v0.11.1`

A scenario whose server is missing is reported as SKIP, never as a pass. ZNC is not
tested: its playback module is implemented but has no automated test.

Scenarios (name one or more after the output folder to run only those):

| Scenario | What it checks |
| --- | --- |
| `channel` | Join, topic, colors, a mention and its notification, Arabic text, `/me`, a `%_uptime` script keyword, a private chat, Get Info, joins and quits, `+o`, `/topic`, `/nick`, the menus' names, the About box, the General pane and log retention, the Messages pane and its style preview, a jump back to the mention's mark, that no menu shows an item twice or one whose action nothing implements and that Status offers no Invisible, that the support folder, logs and caches folder are private, and that nothing is written to Adium's caches |
| `tls-trust` | A self-signed certificate stops the connection with an alert; Don't Connect leaves the account offline, Trust and Connect connects |
| `sasl` | SASL PLAIN login to a registered account, confirmed by the server's WHOIS reply |
| `bouncer` | soju history replay: each message once, in order, with no events or notifications; a live mention after replay notifies |
| `untrusted` | HTML, scripts and `javascript:` links from other users and in topics show as text; `irc://` links open channels, keyed channels and nicks; a link carrying CR LF is refused; the message view loads no file outside Fadim's folders and nothing from a web server; a script in the page cannot set the topic, while a user's double-click, typing and Return can |
| `busy` | 300 members, ten of them talking at once at 20 lines a second each (1,000 lines in about 5 s); every line must show once, in each sender's order, and the view stays where the reader scrolled; reports memory and CPU before, during and after |
| `stall` | Fadim's main thread stops for 8 s while 3,000 long messages arrive; the server must not drop Fadim for reading slowly, and every message shows afterwards, once and in order |
| `flood` | A minimal server in the test itself, which cannot drop a slow client, writes full-length lines as fast as Fadim takes them. With every message kept, 10,000 lines in one burst must all show, once and in order. With the default scrollback limit of 5,000, 20,000 lines come in four bursts; after each the view holds 5,000 to 5,500 lines, unbroken to the newest. Measures Fadim alone, apart from any server's limits, and reports the message view's memory after each burst |
| `styles` | Each of the seven bundled message styles draws a channel with its header and topic, loads its own stylesheet, and shows the newest message; a snapshot of each is saved for review |
| `recovery` | In each of the seven styles, with logging off and the view limited to 300 messages, ends the message view's WebContent process: with the reader scrolled up, twice in a row while the page is drawn again, in a tab behind another, and while messages stream in. Each time the same text, marks, scroll position, topic and stylesheet must come back, and every line from the first kept to the last shows once and in order |
| `perf` | start-up time over six launches, then CPU and memory while idle in a channel for 60 s. Runs only when named; see [docs/performance.md](../docs/performance.md) |

To run one scenario by hand:

```bash
make app build/Debug/tests/FDUIProbe.dylib
tests/integration/run.sh build/Debug/Fadim.app build/Debug/tests/FDUIProbe.dylib /tmp/fadim-irc channel
```

Each scenario leaves its output in `<out>/<scenario>`: the probe's report, the app's
stdout, snapshots of every window, and the throwaway home with the debug log.

## The UI probe

`tests/support/FDUIProbe.m` is a small library loaded into the app with
`DYLD_INSERT_LIBRARIES` for these tests only; it is never linked into Fadim. It
reads a script of commands (create an account, connect, type into a chat, wait
for text, check JavaScript in the message view, snapshot a window, and so on) and
writes a report. The commands are listed at the top of the file.
