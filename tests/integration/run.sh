#!/bin/sh
# Integration tests against local IRC servers; see irc_test.py.
#   tests/integration/run.sh <Fadim.app> <probe.dylib> <out-dir> [scenario ...]
set -eu
exec uv run --quiet "$(dirname "$0")/irc_test.py" "$@"
