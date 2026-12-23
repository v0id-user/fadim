# Progress

Where Fadim stands against its goals, with the evidence for each. Read this first
when picking the work up again. Work happens on the `fadim/modernize` branch.

Status words:
- **Done**: implemented, and an automated test or a recorded check shows it working.
- **Done, untested**: implemented, but no automated test covers it.
- **Partial**: some of it works; the rest is listed.
- **Not done**: not implemented.
- **Left out**: not offered, on purpose; docs/decisions.md says why.

Scenario names refer to `tests/integration/irc_test.py` (described in
tests/README.md); unit test names to `tests/unit/`.

## Resume here

```bash
make                       # build/Debug/Fadim.app
make unit-test             # 81 tests
make irc-test              # 19 scenarios; needs ergo, soju and ZNC (tests/README.md)
make release               # build/Release/Fadim.app, universal
make CONFIG=Release irc-test
```

Open work:

1. Sleep, wake and network changes are simulated in tests (`reconnect`); a real
   sleep, Wi-Fi or VPN change has not been tested.
2. Steady traffic costs about a tenth of a core at eight lines a second, mostly
   WebKit applying each drawn update; see docs/performance.md.
3. Chats you are not looking at do not show that they hold messages you have not
   seen. Seen on build 142: with ChanServ's tab in front, the ##chat tab behind it
   gave no sign of new messages. The tab has the right count (`objectCount`), but
   MMTabBarView draws it only when `showObjectCount` is on, and nothing turns it
   on; with it on, the count shows. From reading the code only: a mention would not
   turn the count red, as `AIMessageTabViewItem` calls the color `countColor` and
   MMTabBarView reads `objectCountColor`. Adium's tab code has both gaps. No test
   covers either.

## Requirements

### Build and platform

| Requirement | Status | Evidence |
| --- | --- | --- |
| One build command from a clean checkout | Done | `make`; no Xcode needed (`build-support/`) |
| Native arm64 | Done | `make` builds the native architecture; `lipo -archs` on the debug app shows `arm64` |
| Universal release build | Done | `make release`; `lipo -archs` shows `x86_64 arm64`; every scenario passes on it |
| No compiler warnings of Fadim's making | Done | a clean build prints only the two `#warning` notes left in Adium's sources (commits deedc62, 79de27b) |
| No Electron, no web runtime | Done | AppKit and the system WebKit only |
| No private API where public API does the job | Done | AppleScript `make` uses `objectSpecifierWithDescriptor:` (commit d66748d), checked by `channel` |
| CI | Done | `.github/workflows/ci.yml` builds the Debug app and the universal Release app, and runs the unit tests and every scenario on each, with every server required (`FADIM_REQUIRE_SERVERS=1`), on a macOS Intel runner for each push |
| Dependency provenance | Done | docs/dependencies.md |

### Scope: IRC only

| Requirement | Status | Evidence |
| --- | --- | --- |
| Every non-IRC service removed with its code, UI and resources | Done | commit 3856de7 deleted 795,494 lines, libpurple and GLib included |
| libpurple evaluated | Done | replaced by a native engine; docs/decisions.md |
| DCC, file transfers, OTR | Left out | DCC offers are reported and ignored (`dccOffersAreRefused`); file transfers removed in commit 7ab9f41; reasons in docs/decisions.md |
| Plugin loader, Xtras downloader, updater, help book removed | Done | commits db927e7, 3d2a412 |

### Look and feel

| Requirement | Status | Evidence |
| --- | --- | --- |
| Adium's windows, toolbar, tabs, member list, styles, sounds, emoticons kept | Done | the snapshots each integration run saves (`<out>/<scenario>/*.png`) |
| No flattening or monochrome redesign in dark mode | Done | `NSRequiresAquaSystemAppearance`; snapshots taken in dark mode show the light Aqua windows |
| Fadim's name in menus and the About box | Done | `channel` checks the menus; `icon` opens the About box and saves a snapshot |
| No menu item shown twice, none that can never work | Done | `channel` runs `check-menus` once connected: no menu shows two items that look and act the same, and every item but a heading has an action that is implemented. The Edit menu's apparent extra Start Dictation and Emoji & Symbols were AppKit's hidden shortcut items; `save-menus` marks them (commit 3ae3e26). Status no longer offers Invisible (commit f9f45f6) |
| Fadim's name in every window and translation | Done | commit 772b257 renamed it in all nibs and strings files; `plutil -lint` passes on all 120 strings files |
| Get Info window | Done | `channel` opens it and checks it shows the contact's fields |
| AppleScript | Done | `channel`: `%_uptime` is replaced in a sent message, and `make new contact` told to an account makes the contact |
| All bundled message styles draw as designed | Done | `styles`: all seven load their own stylesheet, show their header and topic, fill their tab and keep the newest message in view, also after the window is resized (empty space above a chat opened behind another fixed in commit d7e6b7b) |
| Application icon | Done | Fadim's own glossy icon, drawn in code at every size (`build-support/fadim-icon.m`); `icon` checks Finder, the Dock offline and online, alerts, the About box, every size in the icon file, and that another dock icon leaves the bundle and its signature alone. From macOS 26 Finder puts it on a grey plate; docs/decisions.md says why that stays |

### IRC

| Requirement | Status | Evidence |
| --- | --- | --- |
| Several networks at once, failing independently | Done | `reconnect`, `znc` and `soju` run two networks; one is broken on purpose and the other must keep its connection |
| Channels and private messages | Done | `channel` |
| Topics | Done | `channel` (`/topic`), `untrusted` (markup in topics) |
| Modes and ops | Done | `channel` (`+o`); unit `tracksMembersModesNicksAndQuits` |
| Nick changes and collisions | Done | `channel` (`/nick`); unit `nickCollisionDuringRegistrationTriesAnotherNick` |
| Nick completion | Done | `features`: Tab after "compl" puts in "completeme: " at once; the completion list opens only when several nicks match (commit 1f0d5dc) |
| Highlights | Done | `channel` checks that mentions notify in the background and ordinary messages stay quiet. With app activation simulated, a mention in the active chat stays quiet and one in another tab notifies. Real macOS activation is untested. |
| Away | Done, untested | AWAY sent once on connect (commit 9a4436a); `away-notify` requested |
| WHOIS | Done | unit `whoisRepliesAreCollected` |
| WHO | Done | `features` types `/who` and the reply shows; unit `whoRepliesReachTheUserAndUpdateMembers` |
| CTCP with privacy controls | Done | unit `ctcpRepliesFollowPrivacySettings`, `ctcpRepliesAreRateLimited`; VERSION and TIME off by default |
| Channel list | Done | `features`: `/list` opens the window, a channel is found and its Join button joins it |
| Autojoin | Done | `features`: a bookmark set to join automatically joins its channel after a relaunch; a channel that was only open stays closed |
| JOIN, PART, QUIT | Done | `features` types `/join`, `/part` and `/quit`, and the server sees each |
| Join, part and quit visibility | Done | `channel`: with Display > Show Join/Leave Messages off a join only changes the member list; on again, the next quit shows |
| NickServ and ChanServ | Done | `services`: NickServ's request, wrong and right passwords, a typed IDENTIFY; `features`: ChanServ registers the channel |
| Passwords to services kept out of view | Done | `services`; unit `passwordsToNickServAreHidden` |
| Custom commands on connect | Done | `features`: commands typed into the account editor, with `$me`, run after connecting |
| Formatting and colors | Done | unit `FDIRCFormattingTests`; `channel` shows a bold and colored message without its control codes |
| Reconnection | Done | `reconnect`: a cut, resets, refusals, then simulated sleep and wake, host unreachability and path loss; Fadim comes back logged in by SASL, rejoins with topic and members, shows what it missed once and in order, never holds two connections, and backs off |
| Flood protection | Done | unit `queuedLinesAreSentBeforeQuit`; 5 lines, then one each 0.5 s |
| DCC | Left out | see Scope |

### IRCv3

Requested capabilities are listed in `Source/IRC/FDIRCSession.m`.

| Capability | Status | Evidence |
| --- | --- | --- |
| CAP negotiation, cap-notify, fallback | Done | unit `registersWithCapabilitiesAndEndsNegotiation`, `serverThatRejectsCAPIsRegisteredWithoutWaiting`, `refusedCapabilitiesEndNegotiation`; `services` runs against a server without CAP |
| SASL PLAIN | Done | `reconnect` confirms the login with WHOIS on the first connect and after every reconnect; `features`, `znc`, `soju`; unit tests for failure and no fallback |
| SASL EXTERNAL | Done | `certfp`: certificate chosen in the account editor, kept across a relaunch, no connection without it |
| STS | Done | `sts`; unit `FDIRCSTSTests` |
| message-tags, server-time, batch, msgid | Done | `soju`, `znc`; unit `historyBatchIsMarkedAndDeduplicated` |
| account-tag, account-notify, extended-join, away-notify, chghost, setname | Done | requested and parsed; unit `tracksMembersModesNicksAndQuits` covers joins and quits |
| multi-prefix, userhost-in-names | Done | requested; `channel` checks the op flag after `+o` |
| echo-message | Done | unit `echoOfOwnMessageIsDroppedButOtherClientsShow` |
| MONITOR | Done | `features`: a contact added as Add Contact does is watched, and still after a reconnect; unit `savedContactsAreWatchedOnceTheServerSaysItHasMonitor` |
| chathistory | Done | `soju` (several pages, an interrupted fetch); unit `missedHistoryIsFetchedPageByPageUntilAPageComesBackShort` |
| read markers | Done | `soju`: both ways with another client; unit `readMarkerAndTypingEvents` |
| replies, typing | Done | client tags; unit `readMarkerAndTypingEvents` covers typing |
| multiline | Done | unit `multilineBatchBecomesOneMessage`, `sendingMultipleLinesUsesBatchWithMultiline` |

### Bouncers

| Requirement | Status | Evidence |
| --- | --- | --- |
| soju playback in order, with no duplicates | Done | `soju` |
| ZNC playback | Done | `znc`: real ZNC 1.10.3, two networks, every attach replays the buffer; each line once, in order, at its time |
| No notifications during playback; live mentions still notify | Done | `soju`, `znc` |
| Several clients of one user | Done | `soju` (read markers), `znc` (another client's line shows as Fadim's own) |
| Interrupted playback | Done | `soju` and `znc` cut the connection part way through and check the rest arrives once |

### Message view

| Requirement | Status | Evidence |
| --- | --- | --- |
| Follows new messages at the bottom; never scrolls while you read | Done | commit d8d7f51; `busy`; `recovery` checks a channel that got lines in the background shows the newest when the reader comes back, in every style (Renkoo fixed in commit 7e9171a) |
| Bursts, ordering, grouping | Done | `busy` (paced: ten senders at 20 lines a second), `flood` (as fast as Fadim reads: 10,000 and 20,000 lines from a server that cannot drop it), `load` (2,000 lines from 20 senders), `stall` (3,000 lines while the main thread stops for 8 s). Each checks every line shows once, in each sender's order, not only the last |
| A slow screen never gets Fadim dropped | Done | `stall`; the reader runs off the main thread (commit ad6eac8) |
| Dedupe | Done | `soju`, `znc`; unit `replayedMessagesWithTheSameTimeAllShow`, `replayKeepsMessagesThatShareTheLastSeenMillisecond` |
| Unicode, Arabic and bidirectional text | Done | `channel` sends Arabic; unit `FDBidiTests`; a snapshot shows it right-aligned |
| WKWebView | Done | commit c86aa4e; docs/decisions.md |
| The message view loads nothing from the network or outside Fadim's folders | Done | `untrusted` |
| Recovery after the WebContent process ends | Done | `recovery`, in all seven styles, in the cases listed in tests/README.md |
| The view's memory is bounded | Done | the default scrollback limit keeps the last 5,000 messages; `flood` (docs/performance.md) |
| Topic edits only from the user | Done | `untrusted` |

### History

| Requirement | Status | Evidence |
| --- | --- | --- |
| Local logging, and none when it is off | Done | `channel` checks that logs are written and private. `logs` reads them back and checks that two channels on one account have separate transcripts and search results, and that a message received with logging off is in no transcript. |
| Log search | Done | `logs`: through the viewer's search field, two accounts, English and Arabic, 5,000 messages, words typed a letter at a time, each match listed once (overlapping searches fixed in commits e7161d7 and 4b5983f) |
| Index recovery | Done | `logs`: with the index corrupted, and with it deleted, the same searches give the same results |
| Retention preference | Done | unit `FDLogRetentionTests`; `channel` and `logs` check an expired transcript goes and is not found |
| No secrets in logs, debug log, notifications, index or history | Done | `services` checks every place Fadim shows or keeps text; unit `passwordsNeverReachTheLog`, `protocolLinesHidePasswordsForTheDebugLog` |
| Long URLs | Done, untested | AutoHyperlinks |

### Security

| Requirement | Status | Evidence |
| --- | --- | --- |
| TLS with validation, nothing accepted silently | Done | `tls-trust`, `sts` |
| Keychain, apart from Adium's | Done | protocol code `FdIM` (commit ab6c306) |
| Untrusted HTML and JavaScript shown as text | Done | `untrusted` |
| Safe link handling | Done | `FDIRCLinkTests`, `untrusted` |
| CTCP privacy | Done | see IRC |
| Private log and settings permissions | Done | `channel` checks 0700 and 0600 |
| No update endpoints, analytics or signing identities | Done | Sparkle and feeds removed; ad hoc signing; docs/security.md |
| Tests never touch the user's own Fadim, Adium, Keychain or a public network | Done | a test copy with its own bundle identifier and home folder; credentials and certificates in memory; servers on 127.0.0.1 only (tests/README.md) |
| Risks documented | Done | docs/security.md |

### Identity and migration

| Requirement | Status | Evidence |
| --- | --- | --- |
| Own name, bundle identifier and support folder | Done | `io.github.v0id-user.fadim`, `~/Library/Application Support/Fadim` |
| Never writes Adium's data | Done | separate folder, caches, preferences, Keychain code and debug logs; `channel` checks the caches folder; `adium-import` checks Adium's folder is unchanged |
| Import from Adium | Done | File > Import from Adium…, only when chosen: IRC accounts (disabled, no passwords, no password-sending connect commands) and IRC transcripts; `adium-import` and unit `FDAdiumImportTests` on synthetic profiles |
| Attribution, licenses, no implied affiliation | Done | README, About box, Credits.rtf, License.txt |

### Performance

Measured on the release build; method and details in docs/performance.md.

| Measure | Status | Result |
| --- | --- | --- |
| Clean release build | Done | 64 s; 40.8 MB universal bundle, ad hoc signed |
| Cold and warm launch | Done | `perf`: first launch of a newly signed copy 1.36 s; later launches median 0.29 s |
| Idle CPU and memory | Done | `perf`: 60 s in a channel, 0.27% of one core, Fadim 79.0 MB, WebContent 15.5 MB with the window in front; 0.05% and 55.9 MB with the screen locked |
| Long idle and sustained activity | Done | `endurance`, 10 minutes each: idle 0.02% to 0.38% of one core, Fadim 68.8 to 78.2 MB; two channels at four lines a second each, 10.2% to 12.1% of one core, Fadim 70.4 to 72.1 MB, every line once and in order |
| A busy channel | Done | `busy`: 1,000 lines from ten senders over 5.5 s, all on screen 0.2 s after the last |
| Throughput and the view's memory | Done | `flood`: 1,045 lines a second with every message kept; with the default limit, WebContent between 145 and 418 MB however many lines come |
| Thousands of members | Done | `load`: 3,002 members listed 0.25 s after the JOIN; 1,000 joins, parts and quits reflected 0.4 s after they were sent |
| Time to the screen | Done | `load`: socket to page median 31.7 ms, to the next frame drawn 49.3 ms (lines are grouped every 25 ms) |
| Scrolling | Done | `load`: 5,000 lines at 60 frames a second, no frame over 25 ms; the member list scrolls in 0.04 ms a step |
| Repeated connections, windows and tabs | Done | `load`: 20 connects; three rounds of 30 tabs; open files and web processes go back, memory and thread figures in docs/performance.md |
| A stalled main thread | Done | `stall`: the main thread stops for 8 s while 3,000 long lines arrive; the server does not drop Fadim, and every line shows afterwards, once and in order |
| Energy use | Not done | not measured |

## Things to know

- `make` does not delete files from the bundle that were removed from the
  repository. `make clean` before measuring or packaging.
- `make` decides by file times with one-second precision. A file restored within
  the same second as its object file is not rebuilt; touch it.
- The compiled nibs cannot be rebuilt without Xcode. Change them in code where
  possible; docs/dependencies.md lists them.
- Integration runs share the test copy's preferences: run one at a time.
- `ChangeLogs/` is Adium's and is not built or used.
