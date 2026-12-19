# Progress

Where Fadim stands against its goals, with the evidence for each. Read this first
when picking the work up again. Work happens on the `fadim/modernize` branch.

Status words:
- **Done**: implemented, and an automated test or a recorded check shows it working.
- **Done, untested**: implemented, but no automated test covers it.
- **Partial**: some of it works; the rest is listed.
- **Not done**: not implemented.

## Resume here

```bash
make                 # build/Debug/Fadim.app
make unit-test       # 60 tests
make irc-test        # needs ergo and soju; see tests/README.md
```

Open work, in the order it is being done. Each item is closed only with evidence
in the tables below.

1. Reconnection: server disconnects, temporary failures, backoff, rejoin, SASL after
   reconnect, no duplicate connections or messages, several networks at once with
   independent failures, simulated sleep/wake and network path changes.
2. IRC features through the app: nick completion, channel list, autojoin, connect
   commands, join/part/quit visibility, MONITOR, WHO, NickServ and ChanServ,
   SASL EXTERNAL with a client certificate chosen in the account settings, STS.
3. Bouncers with real servers: soju and ZNC (buffer playback, `znc.in/playback`,
   reconnects, several clients and networks).
4. Log search through the app: indexing, results, Arabic, several accounts,
   retention, a missing or corrupt index, no secrets in logs or the index.
5. A Fadim application icon in the classic Mac OS X style.
6. An explicit, non-destructive import from an Adium profile.
7. Measurements: scrolling frame rate, rendering latency, long runs, thousands of
   members, repeated connections and windows.
8. Quality pass (dead code, warnings, leaks) and documentation; the final CI run.

## Requirements

### Build and platform

| Requirement | Status | Evidence |
| --- | --- | --- |
| One build command from a clean checkout | Done | `make`; no Xcode needed (`build-support/`) |
| Native arm64 | Done | `make` builds the native architecture; `lipo -archs` on the debug app shows `arm64` |
| Universal release build | Done | `make release` from clean in 63 s; `lipo -archs` shows `x86_64 arm64`; all scenarios pass on it; the x86_64 half starts under Rosetta (docs/performance.md) |
| No Electron, no web runtime | Done | AppKit and the system WebKit only |
| CI | Done | `.github/workflows/ci.yml` builds, runs the unit tests and every integration scenario on a macOS arm64 runner for each push; run 50425772276 (commit f92581e) passed the 60 unit tests and all seven scenarios |
| Dependency provenance | Done | docs/dependencies.md |

### Scope: IRC only

| Requirement | Status | Evidence |
| --- | --- | --- |
| Every non-IRC service removed with its code, UI and resources | Done | commit 3856de7 deleted 795,494 lines, libpurple and GLib included |
| libpurple evaluated | Done | replaced by a native engine; docs/decisions.md |
| File transfers removed | Done | commit 7ab9f41; `channel` saves the menus and none offers to send a file |
| Plugin loader, Xtras downloader, updater, help book removed | Done | commits db927e7, 3d2a412 |

### Look and feel

| Requirement | Status | Evidence |
| --- | --- | --- |
| Adium's windows, toolbar, tabs, member list, styles, sounds, emoticons kept | Done | the snapshots each integration run saves (`<out>/<scenario>/*.png`) |
| No flattening or monochrome redesign in dark mode | Done | `NSRequiresAquaSystemAppearance`; snapshots taken in dark mode show the light Aqua windows |
| Fadim's name in menus and the About box | Done | `channel` scenario checks the menus; About box snapshot |
| No menu item shown twice, none that can never work | Done | `channel` runs `check-menus` once connected: no menu shows two items that look and act the same, and every item's action is implemented. The Edit menu's apparent extra Start Dictation and Emoji & Symbols were AppKit's hidden shortcut items, which a minimal Cocoa app gets too; `save-menus` now marks them (commit 3ae3e26). Status no longer offers Invisible, which IRC cannot honor (commit f9f45f6) |
| Fadim's name in every window and translation | Done | commit 772b257 renamed it in all nibs and strings files; `plutil -lint` passes on all 120 strings files |
| Get Info window | Done | `channel` opens it and checks it shows the contact's fields (commit d1fba34) |
| AppleScript `%_` keywords | Done | `channel` sends `%_uptime` and the peer receives the uptime (commit 5cf6cce) |
| Application icon | Not done | still Adium's duck |

### IRC

| Requirement | Status | Evidence |
| --- | --- | --- |
| Several networks at once | Done, untested | each account has its own session; no test runs two at once |
| Channels and private messages | Done | `channel` |
| Topics | Done | `channel` (`/topic`), `untrusted` (markup in topics) |
| Modes and ops | Done | `channel` (`+o`); unit `tracksMembersModesNicksAndQuits` |
| Nick changes and collisions | Done | `channel` (`/nick`); unit `nickCollisionDuringRegistrationTriesAnotherNick` |
| Nick completion | Done, untested | Adium's Tab completion in `AIMessageViewController` |
| Highlights | Done | `channel`: a message with your nick raises a notification, one without does not |
| Away | Done | AWAY sent once on connect (commit 9a4436a); `away-notify` requested |
| WHOIS | Done | unit `whoisRepliesAreCollected` |
| WHO | Partial | `/who` goes to the server and replies show as info lines; no dedicated view |
| CTCP with privacy controls | Done | unit `ctcpRepliesFollowPrivacySettings`, `ctcpRepliesAreRateLimited`; VERSION and TIME off by default |
| Channel list | Done, untested | `/list` and the channel list window (`FDIRCChannelListWindowController`) |
| Autojoin | Done, untested | bookmarked channels join on connect (Adium bookmarks) |
| NickServ and ChanServ | Partial | NickServ password kept in the Keychain and sent when asked (`AIIRCServicesPasswordPlugin`); SASL preferred; `/ns`, `/cs` pass to the server; no test |
| Custom commands on connect | Done, untested | account option, run by `ESIRCAccount` after registration |
| Formatting and colors | Done | unit `FDIRCFormattingTests`; `channel` shows a bold and colored message without its control codes |
| Auto-reconnect | Done, untested | Adium reconnects after errors; network path changes close and reconnect (`FDIRCConnection`); sleep and wake (`ESAccountNetworkConnectivityPlugin`) |
| Join, part and quit visibility | Done, untested | per-chat toggle stored as `HideJoinLeave-<chat>` |
| Flood protection | Done | unit `queuedLinesAreSentBeforeQuit`; 5 lines, then one each 0.5 s |
| DCC | Not done | offers are refused (`dccOffersAreRefused`) |

### IRCv3

Requested capabilities are listed in `Source/IRC/FDIRCSession.m`.

| Capability | Status | Evidence |
| --- | --- | --- |
| CAP negotiation, cap-notify | Done | unit `registersWithCapabilitiesAndEndsNegotiation` |
| SASL PLAIN | Done | `sasl`; unit tests for failure and no fallback |
| SASL EXTERNAL | Partial | engine supports it; no setting to choose a client certificate |
| message-tags, server-time, batch, msgid | Done | `bouncer`; unit `historyBatchIsMarkedAndDeduplicated` |
| account-tag, account-notify, extended-join, away-notify, chghost, setname | Done | requested and parsed; unit `tracksMembersModesNicksAndQuits` covers joins and quits |
| multi-prefix, userhost-in-names | Done | requested; `channel` checks the op flag after `+o` |
| echo-message | Done | unit `echoOfOwnMessageIsDroppedButOtherClientsShow` |
| MONITOR | Done, untested | `/monitor`; contact online state |
| chathistory | Done | `bouncer` (soju); unit `requestsHistoryAfterJoining` |
| read markers | Done | unit `readMarkerAndTypingEvents` |
| replies, typing | Done | client tags; unit `readMarkerAndTypingEvents` covers typing |
| multiline | Done | unit `multilineBatchBecomesOneMessage`, `sendingMultipleLinesUsesBatchWithMultiline` |
| STS | Not done | |

### Bouncers

| Requirement | Status | Evidence |
| --- | --- | --- |
| soju playback with timestamps and no duplicates | Done | `bouncer` |
| No notifications during playback | Done | `bouncer`: a replayed mention does not notify, a live one does |
| ZNC playback | Done, untested | unit `zncPlaybackIsUsedOnlyWithoutChathistory`; ZNC itself not tested |

### Message view

| Requirement | Status | Evidence |
| --- | --- | --- |
| Follows new messages at the bottom; never scrolls while you read | Done | commit d8d7f51; `busy` |
| Bursts, ordering, grouping | Done | `busy`: ten senders at 20 lines a second each; all 1,000 lines show once, in each sender's order, 0.2 s after the last was sent (release, three runs). `flood`: 10,000 lines from a server that cannot drop Fadim all show, once and in order, at 777 to 801 lines a second. `stall` checks all 3,000 of its lines. Commits a6adbce, b26f5a0 |
| A slow screen never gets Fadim dropped | Done | `stall`: the main thread stops for 8 s during 1.2 MB of messages at about 8 MB/s; 15 of 15 runs pass. With the reader on the main thread (before ad6eac8) the server drops Fadim ("SendQ exceeded") every time, as it once did on CI. One later CI run of `busy` (242663b) lost the end of its burst to "SendQ exceeded" too, but there the test was at fault: it sent 1,000 lines without a break, and with ergo on one CPU a client that only reads is dropped the same way (6 of 10 trials). `busy` now waits for a PONG every 100 lines and passes 10 of 10 runs with ergo on one CPU (commit 86fd8c3) |
| Dedupe | Done | `bouncer`; unit `replayedMessagesWithTheSameTimeAllShow`, and `replayKeepsMessagesThatShareTheLastSeenMillisecond` for messages sharing the last-seen millisecond across a reconnect |
| Unicode, Arabic and bidirectional text | Done | `channel` sends Arabic; unit `FDBidiTests`; a snapshot shows it right-aligned |
| WKWebView | Done | commit c86aa4e; every integration scenario passes on the debug and release builds; docs/decisions.md |
| Bundled message styles draw as designed | Done | `styles`: all seven load their own stylesheet, show their header and topic, and keep the newest message in view; a snapshot of each. Five of them drew without their stylesheets in the legacy view |
| The message view loads nothing from the network or outside Fadim's folders | Done | `untrusted`: a local web server sees no connection; a stylesheet outside the allowed folders is refused |
| Recovery after the WebContent process ends | Done | `recovery`: in each of the seven styles, with logging off and a 300-message limit, 367 lines from two senders with a mention and a focus mark fill the view; the process is then ended with the reader scrolled up, twice in a row while the page is drawn again, in a tab behind another, and while 40 more lines stream in; the same text, marks, scroll position (within 2 points), topic and stylesheet come back, and every line from the first kept to the last shows once and in order. Passes on the debug and release builds (commits aa5e3b4, 9dd3318) |
| The view's memory is bounded | Done | the default scrollback limit keeps the last 5,000 messages. `flood`: 20,000 lines in four bursts; after each the view holds 5,000 to 5,500 lines ending at the newest, and WebContent stays between 170 and 330 MB, where every message kept grows to 824 MB (docs/performance.md) |
| Topic edits only from the user | Done | `untrusted`: a page script's edit sends nothing; a real double-click, typing and Return sends TOPIC |

### History

| Requirement | Status | Evidence |
| --- | --- | --- |
| Local logging | Done | `channel` reads the log files |
| Log search | Done, untested | Adium's log viewer with SearchKit |
| Retention preference | Done | General preferences, "Keep logs:"; unit `FDLogRetentionTests`; `channel` sets 30 days and checks an old log goes and a recent one stays |
| Long URLs | Done, untested | AutoHyperlinks |

### Security

| Requirement | Status | Evidence |
| --- | --- | --- |
| TLS with validation, nothing accepted silently | Done | `tls-trust` |
| Keychain, apart from Adium's | Done | protocol code `FdIM` (commit ab6c306) |
| Untrusted HTML and JavaScript shown as text | Done | `untrusted` |
| Safe link handling | Done | `FDIRCLinkTests`, `untrusted` |
| CTCP privacy | Done | see IRC |
| Private log and settings permissions | Done | `channel` checks 0700 and 0600 |
| No update endpoints, analytics or signing identities | Done | Sparkle and feeds removed; ad hoc signing; docs/security.md |
| Risks documented | Done | docs/security.md |

### Identity

| Requirement | Status | Evidence |
| --- | --- | --- |
| Own name, bundle identifier and support folder | Done | `io.github.v0id-user.fadim`, `~/Library/Application Support/Fadim` |
| Never touches Adium's data | Done | separate folder, caches, preferences, Keychain code and debug logs; `channel` checks the caches folder. Earlier builds shared Adium's caches folder and script helper; see docs/security.md |
| Migration from Adium | Not done | Fadim imports nothing; Adium's data stays as it is |
| Attribution, licenses, no implied affiliation | Done | README, About box, Credits.rtf, License.txt |

### Performance

Measured on the release build; method and details in docs/performance.md.

| Measure | Result |
| --- | --- |
| Start-up, later launches | median 0.31 s |
| Start-up, empty profile | 0.42 s; 0.97 to 1.80 s when the binary has never run |
| Idle in a channel | 0.05 to 0.15% of one core; Fadim 61 to 68 MB, plus 15 to 16 MB for the message view's WebContent process |
| A view with 20,000 long lines | WebContent 170 to 330 MB with the default limit of 5,000 messages; 824 MB with every message kept |
| 1,000-message burst in a 300-member channel | the last message on screen 0.2 to 0.5 s after it was sent |
| Bundle | 40 MB universal (Adium.app: 64 MB) |
| Scrolling frame rate | not measured |

## Things to know

- `make` does not delete files from the bundle that were removed from the
  repository. `make clean` before measuring or packaging.
- `make` decides by file times with one-second precision. A file restored within
  the same second as its object file is not rebuilt; touch it.
- The compiled nibs cannot be rebuilt without Xcode. Change them in code where
  possible; docs/dependencies.md lists them.
- `UnitTests/` and `ChangeLogs/` are Adium's and are not built or used.
