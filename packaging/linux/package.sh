#!/usr/bin/env bash
# Build the CLI and the Qt6 GUI in Release mode and package them as .deb/.rpm.
#
# Packaging entry point for Linux releases; also runnable locally on
# Debian/Ubuntu hosts with cmake, Qt6 dev packages, nfpm and the usual build
# dependencies.
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: packaging/linux/package.sh --version <x.y.z> --arch <amd64|arm64>
                                  [--build-dir <dir>] [--dist-dir <dir>] [--no-build]

Builds torrent_builder and torrent_builder_gui, then writes to the dist dir:
  torrent_builder_<version>_linux_<arch>        raw CLI binary
  torrent_builder_<version>_linux_<arch>.deb    CLI + GUI package
  torrent_builder_<version>_linux_<arch>.rpm    CLI + GUI package
EOF
}

VERSION=""
ARCH=""
BUILD_DIR="build"
DIST_DIR="dist"
DO_BUILD=1

# shellcheck source=../common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../common.sh"

if [ "$DO_BUILD" -eq 1 ]; then
    cmake -S "$ROOT" -B "$BUILD_DIR" \
        -DCMAKE_BUILD_TYPE=Release \
        -DTORRENT_BUILDER_VERSION="$VERSION" \
        -DTB_ENABLE_GUI=ON \
        -DTB_REQUIRE_GUI=ON \
        -DCMAKE_DISABLE_FIND_PACKAGE_yaml-cpp=ON
    cmake --build "$BUILD_DIR" --parallel --target torrent_builder torrent_builder_gui
fi

for bin in "$BUILD_DIR/torrent_builder" "$BUILD_DIR/torrent_builder_gui"; do
    if [ ! -x "$bin" ]; then
        echo "error: expected binary not found: $bin" >&2
        exit 1
    fi
done

assert_reports_version "$BUILD_DIR/torrent_builder"
assert_binary_arch "$BUILD_DIR/torrent_builder"
assert_binary_arch "$BUILD_DIR/torrent_builder_gui"
assert_reports_version "$BUILD_DIR/torrent_builder_gui"

# The package metadata declares no yaml-cpp dependency (see nfpm.yaml.in),
# which is only true for the static FetchContent build package.sh
# configures above. A --no-build tree configured by plain cmake on a host
# with system libyaml-cpp-dev links libyaml-cpp.so dynamically and would
# fail to start on clean installs, so reject it before publishing.
if ! command -v readelf >/dev/null 2>&1; then
    echo "error: readelf is required to verify the binaries do not link libyaml-cpp dynamically" >&2
    exit 1
fi
for bin in "$BUILD_DIR/torrent_builder" "$BUILD_DIR/torrent_builder_gui"; do
    if ! dyn_out="$(readelf -d "$bin" 2>/dev/null)"; then
        echo "error: failed to inspect $bin with readelf" >&2
        exit 1
    fi
    if printf '%s\n' "$dyn_out" | grep -q 'NEEDED.*libyaml-cpp'; then
        echo "error: $bin links libyaml-cpp dynamically, but the packages declare no yaml-cpp dependency; rebuild without --no-build (the packager forces the static FetchContent yaml-cpp build)" >&2
        exit 1
    fi
done

if ! command -v nfpm >/dev/null 2>&1; then
    echo "error: nfpm not found in PATH" >&2
    exit 1
fi

if command -v strip >/dev/null 2>&1; then
    strip --strip-unneeded "$BUILD_DIR/torrent_builder" "$BUILD_DIR/torrent_builder_gui"
fi

mkdir -p "$DIST_DIR"

# shellcheck disable=SC2016 # '@VERSION@', '@ARCH@' and '@BUILD_DIR@' are literal placeholders.
# Escape the user-supplied build dir for the sed replacement (backslash,
# ampersand and the # delimiter) and for the YAML single-quoted scalar
# (apostrophes are doubled). Using sed keeps the result identical under bash
# 3.2 (macOS /bin/bash) and 5.x, whose ${var//pattern/replacement} handling of
# backslashes differs.
BUILD_DIR_SED="$(printf '%s' "$BUILD_DIR" | sed -e 's/[\\&#]/\\&/g' -e "s/'/''/g")"
sed -e "s#@VERSION@#${VERSION}#g" -e "s#@ARCH@#${ARCH}#g" -e "s#@BUILD_DIR@#${BUILD_DIR_SED}#g" \
    packaging/linux/nfpm.yaml.in > "$BUILD_DIR/nfpm.yaml"

TMP_OUT="$(mktemp -d "$DIST_DIR/.nfpm.XXXXXX")"
trap 'rm -rf "$TMP_OUT"' EXIT

nfpm package -p deb -f "$BUILD_DIR/nfpm.yaml" -t "$TMP_OUT"
nfpm package -p rpm -f "$BUILD_DIR/nfpm.yaml" -t "$TMP_OUT"

DEB_SRC="$(find "$TMP_OUT" -maxdepth 1 -name '*.deb' -print -quit)"
RPM_SRC="$(find "$TMP_OUT" -maxdepth 1 -name '*.rpm' -print -quit)"
if [ -z "$DEB_SRC" ] || [ -z "$RPM_SRC" ]; then
    echo "error: nfpm did not produce both packages" >&2
    ls -la "$TMP_OUT" >&2
    exit 1
fi

DEB="$DIST_DIR/torrent_builder_${VERSION}_linux_${ARCH}.deb"
RPM="$DIST_DIR/torrent_builder_${VERSION}_linux_${ARCH}.rpm"
RAW="$DIST_DIR/torrent_builder_${VERSION}_linux_${ARCH}"

# Stage every asset in TMP_OUT before publishing anything: the raw CLI
# copy is the only step that can fail midway, and it must not leave the
# new packages published next to a stale (or missing) raw binary.
# TMP_OUT lives in DIST_DIR, so the publishing moves are same-filesystem
# renames (an interruption between them can still publish a subset,
# which the versioned file names make visible).
cp "$BUILD_DIR/torrent_builder" "$TMP_OUT/torrent_builder_${VERSION}_linux_${ARCH}"
mv "$DEB_SRC" "$DEB"
mv "$RPM_SRC" "$RPM"

# Keep publishing the standalone CLI binary: torrent_builder update looks for
# exactly this asset name.
mv "$TMP_OUT/torrent_builder_${VERSION}_linux_${ARCH}" "$RAW"

ls -la "$DEB" "$RPM" "$RAW"
