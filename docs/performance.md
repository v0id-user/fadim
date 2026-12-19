# Performance

Measured on an Apple M4 (10 cores) with macOS 26.3.1, on the release build of
the commit that added this file (`make release`: universal, `-Os`). Every number
comes from a script in this repository; the commands to repeat them are at the
end.

## Build and size

| | |
| --- | --- |
| Release build from a clean checkout | 63 s, no errors (`make clean && make -j10 release`) |
| Architectures | every binary is `x86_64 arm64` (`lipo -archs`) |
| Signature | ad hoc; `codesign --verify --deep --strict` passes |
| Bundle size | 40 MB; Adium 1.5.10.4's `Adium.app` on the same machine is 64 MB |
| Where the size is | resources 25 MB (message styles 3.0 MB, dock icons 1.1 MB, emoticons 1.0 MB, sounds 0.7 MB, about 0.5 MB per translation), frameworks 8.0 MB, executable 6.0 MB |

The x86_64 half was started under Rosetta (`vmmap` reports `X86-64
(translated)`) and stayed up with a throwaway home folder; no test ran on it.

## Start-up

The `perf` scenario launches Fadim six times on one profile and records the
seconds from the kernel starting the process to Fadim's "finished loading"
notification, after which the contact list and menus are ready.

| Launch | Time |
| --- | --- |
| First launch: newly signed copy, empty profile | 0.97 s and 1.80 s in two runs |
| First launch: a copy that had run before, empty profile | 0.42 s, in one run |
| Later launches | median 0.30 to 0.31 s (0.28 to 0.34 s) over three runs |

The harness runs a freshly signed copy of the app each time (see
tests/README.md), so its first launch includes whatever macOS does the first time
new code runs. The 0.42 s launch is from a run on a copy that had already run;
the gap fits first-run checks, but that was not confirmed.
Right after launch Fadim's memory footprint is 47 MB and it has used 0.25 s of
CPU.

## Idle

Connected to a local ergo server and sitting in one channel with one other
member, after 10 s to settle, then 60 s with no traffic. The message view draws
in a WebContent process of its own, so its memory is counted apart. Measured on
the release build of commit 242663b:

| | Run 1 | Run 2 |
| --- | --- | --- |
| CPU (Fadim) | 0.15% of one core | 0.05% of one core |
| Memory footprint, Fadim | 67.6 MB | 61.3 MB |
| Memory footprint, WebContent | 16.3 MB | 15.4 MB |

With the legacy `WebView`, which drew inside Fadim, the same measurement gave
64.4 and 65.7 MB in all, and 0.03% and 0.05% of one core.

## A busy channel

The `busy` scenario fills a channel with 300 members, then ten of them talk at
once, 20 lines a second each: 1,000 lines over about 5 s, the pace of a very busy
real channel. The test checks that every line shows once, in each sender's order.
Ranges over three runs on the release build of commit b26f5a0:

| | Fadim | WebContent |
| --- | --- | --- |
| 1,000 lines sent | over 5.3 s | |
| Every line on screen | 0.2 s after the last was sent | |
| Footprint before joining | 49.7 to 50.0 MB | not started |
| With 300 members | 125.8 to 130.2 MB | 0 to 4.9 MB (starting) |
| Right after the lines | 75.8 to 75.9 MB | 80.0 to 82.5 MB |
| Once settled | 72.1 to 73.5 MB | 53.7 to 57.5 MB |
| CPU used for the whole run | 1.66 to 1.76 s | not measured |

Once settled, Fadim and its WebContent process use 126.0 to 129.6 MB together.

Before commit b26f5a0 the scenario sent one sender's 1,000 lines as fast as the
server took them. In that workload, over four runs of commit 7569228, the last
line was on screen 0.2 to 0.5 s after it was sent and the two processes settled
at 114.5 to 131.8 MB together; the legacy `WebView`, which drew inside Fadim,
settled at 115.0 MB.

## A flood of lines

The `flood` scenario measures Fadim's own reading, apart from any server's
limits: a minimal server written into the test, which waits for a slow client
instead of dropping it, writes full-length lines (434 bytes each) to one channel
as fast as Fadim takes them. It runs twice, each time on a fresh profile.

First the view keeps every message: 10,000 lines (4.34 MB) in one burst. Three
runs on the release build of commit b26f5a0, before the scrollback limit:

| | Fadim | WebContent |
| --- | --- | --- |
| Time the server waited for Fadim to take all lines | under 0.01 s | |
| Every line on screen | 12.5 to 12.9 s after the first (777 to 801 lines a second) | |
| Footprint after joining | 124.8 to 124.9 MB | not started |
| With 10,000 lines on screen | 175.5 to 188.2 MB | 314.3 to 329.4 MB |
| Once settled | 179.0 to 191.6 MB | 314.7 to 334.9 MB |
| CPU used for the whole run | 6.03 to 6.21 s | not measured |

Fadim's reader takes the lines as fast as the server writes them; the time goes
into building and drawing the messages. No real server sends one client
anywhere near 800 lines a second.

### The scrollback limit

A message view keeps its last 5,000 messages by default, so the WebContent
process stops growing with the conversation. The second run of `flood` sends
20,000 lines in four bursts of 5,000, with the default limit, and reads the
WebContent footprint after each. A scratch run of the same 20,000 lines with
every message kept is beside it. Release build, commit 9dd3318:

| Lines received | WebContent, every message kept | WebContent, last 5,000 kept |
| --- | --- | --- |
| 5,000 | 186.6 MB | 183.8 MB |
| 10,000 | 391.2 MB | 259.3 MB |
| 15,000 | 612.1 MB | 217.9 MB |
| 20,000 | 823.9 MB | 233.0 MB |
| 5 s later | 759.8 MB | 173.5 MB |

Kept whole, the view grows by about 210 MB for every 5,000 long lines. Limited,
it has stayed between 170 and 330 MB in every run so far, however many lines
came; where in that range depends on when WebKit's collector last ran. After each burst the view holds 5,000 to
5,500 lines, ending at the newest; Fadim's own footprint stays between 117 and
161 MB.

## Not measured

- Scrolling smoothness (frame rate). The `busy` scenario only checks that the
  view stays where the reader scrolled.
- Channels larger than 300 members, and several networks at once.
- Adium's own start-up and memory: the tests never launch Adium.
- Energy use.

## Repeat the measurements

```bash
make clean
make release
make CONFIG=Release build/Release/tests/FDUIProbe.dylib
FADIM_ERGO=/path/to/ergo tests/integration/run.sh build/Release/Fadim.app \
    build/Release/tests/FDUIProbe.dylib build/perf perf busy flood
```

`perf` is not part of `make irc-test`; it runs only when named, and takes about
a minute and a half.
