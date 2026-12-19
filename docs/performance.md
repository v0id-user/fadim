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
| First run of a freshly built binary | 1.80 s |
| First launch on an empty profile | 0.42 s |
| Later launches | median 0.31 s (0.30 to 0.32 s) |

The first run of a new binary was measured once. The extra 1.4 s is consistent
with macOS checking new code on its first run, but that was not confirmed.
Right after launch Fadim's memory footprint is 47 MB and it has used 0.25 s of
CPU.

## Idle

Connected to a local ergo server and sitting in one channel with one other
member, after 10 s to settle, then 60 s with no traffic:

| | Run 1 | Run 2 |
| --- | --- | --- |
| CPU | 0.03% of one core | 0.05% of one core |
| Memory footprint | 64.4 MB | 65.7 MB |

## A busy channel

The `busy` scenario fills a channel with 300 members and then sends a burst of
1,000 messages.

| | |
| --- | --- |
| 1,000 messages on screen | 1.1 to 1.2 s after the first was sent |
| Footprint before joining | 47.6 MB |
| With 300 members | 140.5 MB |
| Right after the burst | 184.1 MB |
| Once settled | 115.0 MB |
| CPU used for the whole run | 0.98 s |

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
    build/Release/tests/FDUIProbe.dylib build/perf perf busy
```

`perf` is not part of `make irc-test`; it runs only when named, and takes about
a minute and a half.
