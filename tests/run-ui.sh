#!/bin/sh
# Run Fadim.app with the UI probe and a probe script, in a throwaway home folder.
#
#   tests/run-ui.sh <Fadim.app> <probe.dylib> <script> <out-dir> [timeout-seconds]
#
# CFFIXED_USER_HOME points Fadim's Application Support, caches and logs at
# <out-dir>/home. Preferences stay in the real ~/Library/Preferences under the
# app's bundle identifier, so give this script a copy with its own identifier, as
# tests/integration/run.sh does, to keep a real Fadim's settings out of it. The timeout is
# kept by this shell: SIP strips DYLD_* variables when it execs a system binary
# such as timeout(1) or perl, so the app has to be started from here.
#
# FADIM_TEST_HOME, when set, is used as the home folder instead and kept, so a
# later run can start Fadim on the profile an earlier one left.
set -eu

app=$1
probe=$2
script=$3
out=$4
limit=${5:-60}

case "$out" in
	""|/|"$HOME") echo "refusing to use $out as the output folder" >&2; exit 2 ;;
esac
rm -rf "$out"
mkdir -p "$out/home"
home=${FADIM_TEST_HOME:-$out/home}
mkdir -p "$home"

CFFIXED_USER_HOME="$home" \
FADIM_PROBE_SCRIPT="$script" \
FADIM_PROBE_OUT="$out" \
DYLD_INSERT_LIBRARIES="$probe" \
	"$app/Contents/MacOS/Fadim" >"$out/stdout.log" 2>&1 &
pid=$!

elapsed=0
while kill -0 "$pid" 2>/dev/null; do
	if [ "$elapsed" -ge "$limit" ]; then
		# Where it is stuck, before it is stopped: every thread's stack, for the test output.
		/usr/bin/sample "$pid" 2 -file "$out/hang-sample.txt" >/dev/null 2>&1 || true
		kill "$pid" 2>/dev/null || true
		echo "timeout after ${limit}s" >>"$out/report.txt"
		[ -s "$out/hang-sample.txt" ] && echo "stacks at the timeout: $out/hang-sample.txt" >>"$out/report.txt"
		break
	fi
	sleep 1
	elapsed=$((elapsed + 1))
done

status=0
wait "$pid" || status=$?
cat "$out/report.txt" 2>/dev/null || echo "no report: the probe did not load"
exit "$status"
