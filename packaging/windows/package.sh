#!/usr/bin/env bash
# Build the CLI and the Qt6 GUI in Release mode and package them as a portable
# Windows .zip (executables + Qt runtime + MinGW runtime + libtorrent/OpenSSL).
#
# Run from an MSYS2 MinGW shell (the release workflow uses UCRT64/CLANGARM64).
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: packaging/windows/package.sh --version <x.y.z> --arch <amd64|arm64>
                                    [--build-dir <dir>] [--dist-dir <dir>] [--no-build]

Writes to the dist dir:
  torrent_builder_<version>_windows_<arch>.exe    raw CLI executable
  torrent_builder_<version>_windows_<arch>.zip    CLI + GUI bundle
EOF
}

VERSION=""
ARCH=""
BUILD_DIR="build"
DIST_DIR="dist"
DO_BUILD=1

# shellcheck source=../common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../common.sh"

if [ -z "${MINGW_PREFIX:-}" ]; then
    case "${MSYSTEM:-}" in
        UCRT64) MINGW_PREFIX=/ucrt64 ;;
        CLANGARM64) MINGW_PREFIX=/clangarm64 ;;
        MINGW64) MINGW_PREFIX=/mingw64 ;;
        *) echo "error: MINGW_PREFIX is not set; run this from an MSYS2 MinGW shell" >&2; exit 1 ;;
    esac
fi

export PATH="$MINGW_PREFIX/bin:$PATH"

if ! command -v unzip >/dev/null 2>&1; then
    echo "error: unzip is required to validate the generated archive" >&2
    exit 1
fi

# collect_runtime_dlls captures ldd|awk output under pipefail: a per-file
# ldd failure must abort packaging instead of silently shipping a plugin
# whose MinGW dependencies were never copied.
if ! command -v ldd >/dev/null 2>&1; then
    echo "error: ldd is required to collect the MinGW runtime DLLs" >&2
    exit 1
fi

if ! command -v awk >/dev/null 2>&1; then
    echo "error: awk is required to collect the MinGW runtime DLLs" >&2
    exit 1
fi

if [ "$DO_BUILD" -eq 1 ]; then
    cmake -S "$ROOT" -B "$BUILD_DIR" \
        -DCMAKE_BUILD_TYPE=Release \
        -G "MSYS Makefiles" \
        -DTORRENT_BUILDER_VERSION="$VERSION" \
        -DTB_ENABLE_GUI=ON \
        -DTB_REQUIRE_GUI=ON \
        -DCMAKE_PREFIX_PATH="$(cygpath -m "$MINGW_PREFIX")"
    cmake --build "$BUILD_DIR" --parallel --target torrent_builder torrent_builder_gui
fi

for exe in "$BUILD_DIR/torrent_builder.exe" "$BUILD_DIR/torrent_builder_gui.exe"; do
    if [ ! -f "$exe" ]; then
        echo "error: expected executable not found: $exe" >&2
        exit 1
    fi
done

assert_reports_version "$BUILD_DIR/torrent_builder.exe"
assert_reports_version "$BUILD_DIR/torrent_builder_gui.exe"
assert_binary_arch "$BUILD_DIR/torrent_builder.exe"
assert_binary_arch "$BUILD_DIR/torrent_builder_gui.exe"

# --no-build reuses whatever tree is there: a Debug tree (or one configured
# with no build type, the CMake default) would be stripped and deployed with
# windeployqt --release as if it were the Release build.
if [ "$DO_BUILD" -eq 0 ]; then
    if ! grep -q '^CMAKE_BUILD_TYPE:[^=]*=Release$' "$BUILD_DIR/CMakeCache.txt" 2>/dev/null; then
        echo "error: --no-build requires a Release build tree ($BUILD_DIR/CMakeCache.txt has no CMAKE_BUILD_TYPE=Release)" >&2
        exit 1
    fi
fi

if command -v strip >/dev/null 2>&1; then
    strip --strip-unneeded "$BUILD_DIR/torrent_builder.exe" "$BUILD_DIR/torrent_builder_gui.exe"
fi

WINDEPLOYQT=""
for candidate in \
    "$MINGW_PREFIX/bin/windeployqt6.exe" \
    "$MINGW_PREFIX/bin/windeployqt.exe"
do
    if [ -x "$candidate" ]; then
        WINDEPLOYQT="$candidate"
        break
    fi
done
if [ -z "$WINDEPLOYQT" ]; then
    echo "error: windeployqt not found under $MINGW_PREFIX/bin" >&2
    exit 1
fi

mkdir -p "$DIST_DIR"
# Stage outside --dist-dir: a user-supplied output path must never lose an
# existing directory, and the staging tree must not be published as an asset.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/torrent-builder-win.XXXXXX")"
ZIP_CHECK=""
ZIP_TMP_DIR=""
PUBLISH_DIR=""
ZIP_PUBLISHED=0
EXE_PUBLISHED=0
cleanup() {
    rm -rf "$STAGE"
    if [ -n "$ZIP_CHECK" ]; then
        rm -rf "$ZIP_CHECK"
    fi
    if [ -n "$ZIP_TMP_DIR" ]; then
        rm -rf "$ZIP_TMP_DIR"
    fi
    if [ "$ZIP_PUBLISHED" -eq 1 ] && [ "$EXE_PUBLISHED" -ne 1 ]; then
        rm -f "$ZIP_FINAL"
    fi
    if [ -n "$PUBLISH_DIR" ]; then
        rm -rf "$PUBLISH_DIR"
    fi
}
trap cleanup EXIT

cp "$BUILD_DIR/torrent_builder.exe" "$BUILD_DIR/torrent_builder_gui.exe" "$STAGE/"
cp README.md LICENSE "$STAGE/"

echo "==> Deploying Qt runtime with $WINDEPLOYQT"
"$WINDEPLOYQT" --release --no-translations --no-opengl-sw --no-system-d3d-compiler \
    "$STAGE/torrent_builder_gui.exe"

# windeployqt only handles Qt. Copy every non-system DLL the loaders report,
# resolving them from the MinGW prefix so system DLLs are never shipped.
echo "==> Copying MinGW/libtorrent/OpenSSL runtime DLLs"
collect_runtime_dlls() {
    local exe="$1" dll base listing
    if ! listing="$(ldd "$exe" | awk '{ for (i = 1; i <= NF; i++) if (tolower($i) ~ /\.dll$/) print $i }')"; then
        echo "error: failed to list runtime dependencies of $exe" >&2
        exit 1
    fi
    while IFS= read -r dll; do
        if [ -z "$dll" ]; then
            continue
        fi
        base="$(basename "$dll")"
        if [ -f "$MINGW_PREFIX/bin/$base" ]; then
            cp -f "$MINGW_PREFIX/bin/$base" "$STAGE/"
        fi
    done <<< "$listing"
}
# The offscreen plugin is what makes --smoke-test usable on a headless runner.
# MSYS2 qt6-base installs plugins under share/qt6/plugins; distro layouts use
# lib/qt6/plugins or bare plugins. windeployqt only deploys qwindows for this
# app, so a missing candidate must fail here instead of aborting in cp.
if [ ! -f "$STAGE/platforms/qoffscreen.dll" ]; then
    mkdir -p "$STAGE/platforms"
    QOFFSCREEN=""
    for candidate in \
        "$MINGW_PREFIX/share/qt6/plugins/platforms/qoffscreen.dll" \
        "$MINGW_PREFIX/lib/qt6/plugins/platforms/qoffscreen.dll" \
        "$MINGW_PREFIX/plugins/platforms/qoffscreen.dll"
    do
        if [ -f "$candidate" ]; then
            QOFFSCREEN="$candidate"
            break
        fi
    done
    if [ -z "$QOFFSCREEN" ]; then
        echo "error: qoffscreen.dll not found under $MINGW_PREFIX/share/qt6/plugins/platforms, $MINGW_PREFIX/lib/qt6/plugins/platforms or $MINGW_PREFIX/plugins/platforms" >&2
        exit 1
    fi
    cp "$QOFFSCREEN" "$STAGE/platforms/"
fi
if [ ! -f "$STAGE/platforms/qwindows.dll" ]; then
    echo "error: platforms/qwindows.dll missing from the bundle" >&2
    exit 1
fi

# Copy runtime DLLs for every staged binary, to a fixpoint: a DLL copied for
# one binary can itself import further MinGW runtime DLLs, and plugins
# windeployqt stages in subdirectories (imageformats, tls, ...) can import
# DLLs that none of the executables or platform plugins import. Collecting
# only from the well-known files would ship those plugins unloadable.
for _dll_pass in 1 2 3 4 5 6 7 8 9 10; do
    _before="$(find "$STAGE" -maxdepth 1 -type f -name '*.dll' | sort)"
    while IFS= read -r _staged_bin; do
        collect_runtime_dlls "$_staged_bin"
    done < <(find "$STAGE" -type f \( -name '*.exe' -o -name '*.dll' \) | sort)
    _after="$(find "$STAGE" -maxdepth 1 -type f -name '*.dll' | sort)"
    if [ "$_before" = "$_after" ]; then
        break
    fi
    if [ "$_dll_pass" -eq 10 ]; then
        echo "error: runtime DLL collection did not converge after 10 passes" >&2
        exit 1
    fi
done

echo "==> Running packaged smoke tests"
# Windows resolves DLLs from PATH after the executable's own directory, so the
# MinGW prefix on PATH would mask a missing runtime DLL. Restrict PATH to the
# system directories to prove the bundle is self-contained.
SMOKE_PATH="/c/Windows/system32:/c/Windows"
( cd "$STAGE" && PATH="$SMOKE_PATH" QT_QPA_PLATFORM=offscreen ./torrent_builder_gui.exe --smoke-test )
( PATH="$SMOKE_PATH"; assert_reports_version "$STAGE/torrent_builder.exe" )

# Build the archive in a temp dir and publish zip + standalone exe into the
# dist dir only after the extracted archive passes its smoke tests below:
# creating at the final path (after deleting any previous good zip) would
# leave a partial or broken final-named asset behind on any failure.
ZIP_NAME="torrent_builder_${VERSION}_windows_${ARCH}.zip"
ZIP_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/torrent-builder-zipout.XXXXXX")"
ZIP="$ZIP_TMP_DIR/$ZIP_NAME"
ZIP_FINAL="$DIST_DIR/$ZIP_NAME"
echo "==> Creating $ZIP_NAME"
STAGE_WIN="$(cygpath -w "$STAGE")"
ZIP_WIN="$(cygpath -w "$ZIP")"
# PowerShell single-quoted strings cannot contain a quote, so a checkout path
# such as C:\Users\O'Brien\... would terminate the command. Double any quote
# before interpolating the paths.
single_quote="'"
PS_STAGE="${STAGE_WIN//$single_quote/$single_quote$single_quote}"
PS_ZIP="${ZIP_WIN//$single_quote/$single_quote$single_quote}"
# Windows PowerShell 5.1's Compress-Archive writes nested entries with
# backslashes, which the POSIX unzip checks below cannot use. Build the archive
# through ZipFile and normalize every entry name to forward slashes; both
# Add-Type loads are required on 5.1.
powershell.exe -NoProfile -NonInteractive -Command \
    "\$ErrorActionPreference = 'Stop'; Add-Type -AssemblyName System.IO.Compression.FileSystem; Add-Type -AssemblyName System.IO.Compression; \$stage = '${PS_STAGE}'; \$zip = '${PS_ZIP}'; if (Test-Path -LiteralPath \$zip) { Remove-Item -LiteralPath \$zip -Force }; \$archive = \$null; try { \$archive = [System.IO.Compression.ZipFile]::Open(\$zip, 'Create'); Get-ChildItem -LiteralPath \$stage -Recurse -File | ForEach-Object { \$relative = \$_.FullName.Substring(\$stage.Length + 1).Replace('\\', '/'); [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(\$archive, \$_.FullName, \$relative, [System.IO.Compression.CompressionLevel]::Optimal) } } finally { if (\$null -ne \$archive) { \$archive.Dispose() } }"

echo "==> Validating $(basename "$ZIP")"
unzip -t "$ZIP" >/dev/null
for entry in \
    torrent_builder.exe \
    torrent_builder_gui.exe \
    platforms/qwindows.dll \
    platforms/qoffscreen.dll
do
    if ! unzip -l "$ZIP" "$entry" >/dev/null 2>&1; then
        echo "error: $ZIP is missing $entry" >&2
        exit 1
    fi
done

# Run the smoke tests from the extracted archive: checking the staging tree is
# not enough, because a zip missing a DLL or the platform plugin would still
# pass unzip -t.
echo "==> Smoke-testing the extracted archive"
ZIP_CHECK="$(mktemp -d "${TMPDIR:-/tmp}/torrent-builder-zip.XXXXXX")"
unzip -q "$ZIP" -d "$ZIP_CHECK"
( cd "$ZIP_CHECK" && PATH="$SMOKE_PATH" QT_QPA_PLATFORM=offscreen ./torrent_builder_gui.exe --smoke-test )
( PATH="$SMOKE_PATH"; assert_reports_version "$ZIP_CHECK/torrent_builder.exe" )

# Publish only now that the extracted archive passed, through a staging dir
# inside the dist dir: both renames then stay on one device (atomic), while
# the copy from the temp dir and the exe copy land in staging where a partial
# file is never mistaken for a release asset. If the exe rename fails after
# the zip rename, cleanup rolls the zip back so the pair is never published
# half-new. torrent_builder update looks for exactly the standalone exe
# asset name.
PUBLISH_DIR="$(mktemp -d "$DIST_DIR/.publish.XXXXXX")"
cp "$BUILD_DIR/torrent_builder.exe" "$PUBLISH_DIR/torrent_builder_${VERSION}_windows_${ARCH}.exe"
mv "$ZIP" "$PUBLISH_DIR/$ZIP_NAME"
mv "$PUBLISH_DIR/$ZIP_NAME" "$ZIP_FINAL"
ZIP_PUBLISHED=1
mv "$PUBLISH_DIR/torrent_builder_${VERSION}_windows_${ARCH}.exe" "$DIST_DIR/torrent_builder_${VERSION}_windows_${ARCH}.exe"
EXE_PUBLISHED=1
rmdir "$PUBLISH_DIR"
PUBLISH_DIR=""

ls -la "$ZIP_FINAL" "$DIST_DIR/torrent_builder_${VERSION}_windows_${ARCH}.exe"
