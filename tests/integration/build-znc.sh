#!/bin/sh
# Build the ZNC the integration tests run, from its release tarball, into a folder of its own.
#
#   tests/integration/build-znc.sh [prefix]
#
# The default prefix is ~/.cache/fadim-test-tools/znc-<version>. Nothing is installed system-wide.
# The build leaves out TLS, ICU, i18n, Argon2, Cyrus, zlib, Perl and Python: the tests talk to ZNC
# over plain TCP on 127.0.0.1 and use none of them. It needs a C++ compiler and cmake, or uv to run
# cmake from PyPI. It prints the path of the znc binary to pass as FADIM_ZNC.
set -eu

version=1.10.3
sha256=68f3f6641b480c041010c5596e1234043e05c9137eda06233845017603095f5b
prefix=${1:-"$HOME/.cache/fadim-test-tools/znc-$version"}

if [ -x "$prefix/bin/znc" ]; then
	echo "$prefix/bin/znc"
	exit 0
fi

if command -v cmake >/dev/null 2>&1; then
	cmake=cmake
elif command -v uvx >/dev/null 2>&1; then
	cmake="uvx --quiet cmake"
else
	echo "build-znc.sh: needs cmake or uv" >&2
	exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/fadim-znc-build.XXXXXX")
trap 'rm -rf "$work"' EXIT
curl -sSfL -o "$work/znc.tar.gz" "https://znc.in/releases/znc-$version.tar.gz"
echo "$sha256  $work/znc.tar.gz" | shasum -a 256 -c - >/dev/null
tar -xzf "$work/znc.tar.gz" -C "$work"

$cmake -S "$work/znc-$version" -B "$work/build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" \
	-DWANT_OPENSSL=NO -DWANT_ICU=NO -DWANT_I18N=NO -DWANT_ARGON=NO -DWANT_CYRUS=NO -DWANT_ZLIB=NO \
	-DWANT_PERL=NO -DWANT_PYTHON=NO -DWANT_SWIG=NO >"$work/configure.log" 2>&1 || { cat "$work/configure.log" >&2; exit 1; }
$cmake --build "$work/build" -j "$(sysctl -n hw.ncpu 2>/dev/null || echo 4)" >"$work/build.log" 2>&1 || { tail -40 "$work/build.log" >&2; exit 1; }
$cmake --install "$work/build" >/dev/null
echo "$prefix/bin/znc"
