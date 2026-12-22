# Performance

Measured on an Apple M4 (10 cores) with macOS 26.3.1, on the release build
(`make release`: universal, `-Os`). Unless a section says otherwise, the numbers
come from one run of the `perf`, `busy`, `flood`, `load` and `endurance`
scenarios on the release build of commit 7e9171a, with the screen on and the
test window visible. Every number comes from a script in this repository; the
commands to repeat them are at the end.

Fadim's own time is kept apart from the servers': every scenario that sends a
burst reports how long the server waited for Fadim to take the lines, and
separately how long Fadim took to put them on screen. The servers run on the
same machine, so they share its cores with Fadim.

## Build and size

| | |
| --- | --- |
| Release build from a clean checkout | 64 s, no errors (`make -j10 release` with no build folder, commit 74a9eae) |
| Compiler warnings | none apart from two `#warning` notes in Adium's sources |
| Architectures | every binary is `x86_64 arm64` (`lipo -archs`) |
| Signature | ad hoc; `codesign --verify --deep --strict` passes |
| Bundle size | 40.8 MB; Adium 1.5.10.4's `Adium.app` on the same machine is 64 MB |
| Where the size is | resources 26.6 MB (message styles 3.0 MB, dock icons 1.5 MB, emoticons 1.0 MB, sounds 0.7 MB, 0.5 to 0.6 MB per translation), frameworks 7.5 MB, executable 6.1 MB |

The x86_64 half was started under Rosetta (`vmmap` reports `X86-64
(translated)`) and stayed up with a throwaway home folder; no test ran on it.

## Start-up

The `perf` scenario launches Fadim six times on one profile and records the
seconds from the kernel starting the process to Fadim's "finished loading"
notification, after which the contact list and menus are ready.

| Launch | 7e9171a | 79de27b, screen locked |
| --- | --- | --- |
| First launch: newly signed copy, empty profile | 1.36 s | 1.28 s |
| Later launches, median (range) | 0.29 s (0.28 to 0.30 s) | 0.27 s (0.27 to 0.28 s) |
| Memory footprint right after launch | 50.3 MB | 46.4 MB |
| CPU used by then | 0.26 s | 0.25 s |

The harness runs a freshly signed copy of the app each time (see
tests/README.md), so the first launch includes whatever macOS does the first time
new code runs.

## Idle

Connected to a local ergo server and sitting in one channel with one other
member, after 10 s to settle, then 60 s with no traffic. The message view draws
in a WebContent process of its own, so its memory is counted apart.

| | Window visible, in front (7e9171a) | Screen locked (79de27b) |
| --- | --- | --- |
| CPU (Fadim) | 0.27% of one core | 0.05% of one core |
| Memory footprint, Fadim | 79.0 MB | 55.9 MB |
| Memory footprint, WebContent | 15.5 MB | 15.5 MB |

With the legacy `WebView`, which drew inside Fadim, two earlier runs gave 64.4
and 65.7 MB in all, and 0.03% and 0.05% of one core.

## Long idle, then steady traffic

The `endurance` scenario, with `FADIM_ENDURANCE_MINUTES=10`: connected to two
channels, idle for 10 minutes, then two members talk, one in each channel, at
four lines a second each for 10 minutes (4,800 lines). CPU and memory are read
at the end of every minute; every line must show once and in order, and did.

| | CPU (Fadim) | Fadim | WebContent | Open files | Threads |
| --- | --- | --- | --- | --- | --- |
| Idle, minutes 1 to 5 | 0.03% to 0.38% of one core | 78.2 down to 67.9 MB | 14.6 to 16.8 MB | 15 | 10 to 17 |
| Idle, minutes 6 to 10 | 0.02% to 0.03% | 68.8 MB | 16.4 to 16.5 MB | 15 | 9 |
| Talking, minutes 1 to 10 | 10.2% to 12.1% | 70.4 to 72.1 MB | 51.5 to 112.7 MB | 15 | 20 |
| At the end | | 71.2 MB | 109.5 MB | 15 | 20 |

Fadim's own footprint stays flat through both halves. WebContent grows with the
2,400 lines each channel holds by the end, below the 5,000-message limit.

Eight lines a second cost about a tenth of a core. A 20-second `sample` of the
talking half of a one-minute run (10.6% of one core) found the main thread busy
for 9% of the time: about 0.5 s on Fadim's handling of the 160 lines (reading,
filters, building the HTML, writing the chat log; about 3 ms a line), and about
1.2 s on WebKit applying the layer updates the web process sends for each drawn
change. `busy` and `flood` cost far less per line because lines that arrive
together are handled and drawn together.

### Transcript timestamps

The logger now reuses Foundation's ISO 8601 formatter and changes its time zone
only when the default zone changes. The old writer set and reset the zone for
every line. Both runs below used the same one-minute `endurance` workload on
Release. All 480 lines appeared once and in order in each run.

| | Before (be3988c) | With the new writer |
| --- | --- | --- |
| Main-thread samples at the logger's timestamp call | 114 of 30,322 | 7 of 31,298 |
| Fadim CPU while talking, one core | 7.52% | 8.40% |

The timestamp call took less of the sampled time. The two runs show no overall
CPU saving. Other work varied, including encoding the log's HTML (52 samples
before and 399 after).

In the separate Release `flood` runs, Fadim used 6.29 s of CPU before and
5.81 s after for 10,000 lines with every message kept. With the default
scrollback limit and 20,000 lines, it used 12.16 s before and 10.82 s after.
These are the `settled` readings for the whole process from one run per build.

To repeat, use the `endurance` command below with `FADIM_ENDURANCE_MINUTES=1`.
When `endurance/app/signal-talk` appears under the output folder, run
`sample <pid> 40 1 -file <output>` on that folder's `Fadim-tests.app` process.
Count the samples at the timestamp call in `AILoggerPlugin`'s
`contentObjectAdded:` block, including time in its callees.

## A busy channel

The `busy` scenario fills a channel with 300 members, then ten of them talk at
once, 20 lines a second each: 1,000 lines over about 5 s, the pace of a very busy
real channel. The test checks that every line shows once, in each sender's order.

| | Fadim, 7e9171a | WebContent, 7e9171a | Fadim, 79de27b, screen locked | WebContent, 79de27b |
| --- | --- | --- | --- | --- |
| 1,000 lines sent | over 5.5 s | | over 5.5 s | |
| Every line on screen | 0.2 s after the last was sent | | 0.2 s after the last | |
| Footprint before joining | 50.4 MB | not started | 47.6 MB | not started |
| With 300 members | 170.6 MB | 6.1 MB (starting) | 124.9 MB | |
| Right after the lines | 87.0 MB | 150.7 MB | 75.2 MB | 67.0 MB |
| Once settled | 82.8 MB | 59.7 MB | 72.7 MB | 45.5 MB |
| CPU used for the whole run | 1.40 s | not measured | 1.59 s | not measured |

The footprint with 300 members was 125 to 130 MB in every earlier run, and
170.6 MB in this one, where the window was in front; the difference was not
looked into. Once settled it was back to 82.8 MB.

## Formatting transcript attributes

On macOS 26.3.1, a system framework added a `stringValue` method to
`NSString` that parsed email addresses. Fadim called it while turning font
names, sizes and XML attributes into text, even when they were already strings.
The CSS and XML writers now pass those strings straight through to formatting
and escaping.

In one Release `endurance` run on be3988c with `FADIM_ENDURANCE_MINUTES=1`,
26 of 30,322 main-thread samples went through that method. With this change
alone, none of 31,894 did. Both runs used `sample <pid> 40 1 -file <output>`
on the harness's `Fadim-tests.app` when `endurance/app/signal-talk` appeared.
The 480 XML message elements matched in each sender's order after removing
timestamps. Total CPU while talking went from 7.52% to 9.35% of one core,
so these runs show no overall speedup.

## A flood of lines

The `flood` scenario measures Fadim's own reading, apart from any server's
limits: a minimal server written into the test, which waits for a slow client
instead of dropping it, writes full-length lines (434 bytes each) to one channel
as fast as Fadim takes them. It runs twice, each time on a fresh profile.

First the view keeps every message: 10,000 lines (4.34 MB) in one burst.

| | 7e9171a | 79de27b, screen locked |
| --- | --- | --- |
| Time the server waited for Fadim to take all lines | 0.01 s | 0.00 s |
| Every line on screen | 9.6 s after the first (1,045 lines a second) | 11.3 s (888 lines a second) |
| Fadim after joining | 135.0 MB | 133.0 MB |
| Fadim with 10,000 lines on screen | 194.7 MB | 208.5 MB |
| WebContent with 10,000 lines on screen | 359.6 MB | 358.8 MB |
| Once settled: Fadim, WebContent | 192.5 MB, 335.5 MB | 210.2 MB, 342.6 MB |
| CPU used for the whole run | 5.75 s | 5.73 s |

Fadim's reader takes the lines as fast as the server writes them; the time goes
into building and drawing the messages. No real server sends one client
anywhere near 1,000 lines a second.

### The scrollback limit

A message view keeps its last 5,000 messages by default, so the WebContent
process stops growing with the conversation. The second run of `flood` sends
20,000 lines in four bursts of 5,000, with the default limit, and reads the
footprints after each. After every burst the view holds the last 5,000 lines.

| Lines received | WebContent, 7e9171a | Fadim, 7e9171a | WebContent, 79de27b | Fadim, 79de27b |
| --- | --- | --- | --- | --- |
| 5,000 | 187.8 MB | 131.7 MB | 181.0 MB | 139.9 MB |
| 10,000 | 239.3 MB | 118.5 MB | 244.4 MB | 122.7 MB |
| 15,000 | 274.0 MB | 232.3 MB | 234.8 MB | 182.0 MB |
| 20,000 | 187.6 MB | 232.4 MB | 417.9 MB | 186.8 MB |
| Settled | 145.3 MB | 232.4 MB | 324.3 MB | 233.9 MB |

All 20,000 lines were on screen 19.6 s after the first (1,021 lines a second).
A scratch run of the same 20,000 lines with every message kept reached 823.9 MB
in WebContent (commit 9dd3318): kept whole, the view grows by about 210 MB for
every 5,000 long lines. Limited, it has stayed between 145 and 418 MB in every
run so far, however many lines came; where in that range depends on when
WebKit's collector last ran. Fadim's own footprint stayed between 118 and 234 MB.

## A large channel

The `load` scenario uses the test's own server for a channel of 3,002 members.

| | |
| --- | --- |
| From Fadim's JOIN to all 3,002 members in the member list | 0.25 s |
| 1,000 joins, parts, nick changes and quits sent at once | member list right (2,802 members) 0.4 s after they were sent |
| The same before commit 8718855, which updates the list once per read | 6.0 to 8.3 s in six local runs; 0.2 to 0.4 s in the three local runs since |
| Scrolling the member list, 2,802 rows | median 0.04 ms a step, p95 0.09 ms, max 1.02 ms |
| 2,000 messages from 20 members, as fast as Fadim takes them | the server waited 0.00 s; all on screen 0.6 s after the first (3,211 lines a second) |
| Footprint: connected, with the members, after the churn, after the messages | 128.4, 153.1, 185.7, 155.5 MB; WebContent 119.2 MB after the messages |

## Time to the screen and scrolling

Measured by `load` in a visible, uncovered window; the probe reports nothing for
these when the window is covered or the screen is off.

| | Release, local (7e9171a) | Debug, CI runner (ce30728) |
| --- | --- | --- |
| One line, socket to page | median 31.7 ms, p95 32.9, max 33.4 | median 39.3 ms |
| One line, socket to the next frame drawn | median 49.3 ms, p95 56.6, max 56.7 | median 62.6 ms, p95 70.1 |
| Scrolling 5,000 lines | 60 frames a second; frame time median 17.0 ms, p95 18.0, max 23.0; no frame over 25 ms | 58 frames a second; median 17.0 ms, one frame over 25 ms |

The page groups lines that arrive together and adds them every 25 ms
(`Template.html`), which is most of the socket-to-page time.

## Repeated connections and tabs

`load` connects to and disconnects from ergo 20 times, then opens and closes 30
chat tabs three times, reading Fadim's footprint, open files and threads.

| | 7e9171a | 79de27b, screen locked |
| --- | --- | --- |
| Connect cycles 1, 10, 20 | 160.0, 155.3, 158.4 MB | 127.8, 120.6, 120.8 MB |
| Open files, threads over the cycles | 14 to 15, 18 to 19 | 13 to 14, 19 to 21 |
| Before the tabs | 90.4 MB | 86.6 MB |
| 30 tabs open, then closed: round 1 | 100.7, 96.5 MB | 80.4, 73.3 MB |
| Round 2 | 105.2, 103.9 MB | 82.8, 82.0 MB |
| Round 3 | 108.2, 106.8 MB | 82.9, 82.1 MB |
| Threads over the rounds | 15 to 24 | 13 to 23 |

Open files and threads go back after each round. Memory after closing the tabs
grew by 10.3 MB over three rounds in the 7e9171a run, and levelled after the
second round in the 79de27b run; whether it keeps growing over more rounds was
not measured.

## Not measured

- Energy use.
- Adium's own start-up and memory: the tests never launch Adium.
- Several networks at once under load; `reconnect`, `znc` and `soju` run two
  networks for correctness only.
- The x86_64 half beyond starting under Rosetta.

## Repeat the measurements

```bash
make clean
make release
make CONFIG=Release build/Release/tests/FDUIProbe.dylib
tests/integration/run.sh build/Release/Fadim.app \
    build/Release/tests/FDUIProbe.dylib build/perf perf busy flood load
FADIM_ENDURANCE_MINUTES=10 tests/integration/run.sh build/Release/Fadim.app \
    build/Release/tests/FDUIProbe.dylib build/endurance endurance
```

The servers are found on `PATH` or through `FADIM_ERGO` and the others
(tests/README.md). `perf` and `endurance` are not part of `make irc-test`; they
run only when named. `perf` takes about a minute and a half, `endurance` twice
`FADIM_ENDURANCE_MINUTES` and a little more. The drawing numbers need the test
window visible and not covered.
