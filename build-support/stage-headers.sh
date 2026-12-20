#!/bin/sh
# Stage headers as <Name/Header.h>: link every .h from the given directories
# into one include directory, the way a framework's Headers folder works.
set -e
dest="$1"; shift
mkdir -p "$dest"
for dir in "$@"; do
	for h in "$dir"/*.h; do
		[ -e "$h" ] || continue
		target="$(cd "$(dirname "$h")" && pwd)/$(basename "$h")"
		link="$dest/$(basename "$h")"
		[ "$(readlink "$link" 2>/dev/null)" = "$target" ] || ln -sf "$target" "$link"
	done
done
