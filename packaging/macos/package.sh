#!/usr/bin/env bash
# Build the CLI and the Qt6 GUI in Release mode and package them for macOS:
# a .dmg with the .app bundle (Qt deployed) plus the CLI, and the standalone CLI
# .zip kept for the self-update.
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: packaging/macos/package.sh --version <x.y.z> --arch <amd64|arm64>
                                  [--build-dir <dir>] [--dist-dir <dir>] [--no-build]

Writes to the dist dir:
  torrent_builder_<version>_macos_<arch>.zip    CLI only (self-update asset)
  torrent_builder_<version>_macos_<arch>.dmg    GUI .app plus CLI
EOF
}

VERSION=""
ARCH=""
BUILD_DIR="build"
DIST_DIR="dist"
DO_BUILD=1

# Staging/cleanup state, initialized up front so the EXIT trap installed
# before the app staging below can reference every variable safely.
APP_STAGE=""
STAGE=""
MOUNT=""
MOUNT_ATTACHED=0
ZIP_STAGE=""
ZIP_CHECK=""
DMG_TMP_DIR=""
ZIP_TMP_DIR=""
PUBLISH_DIR=""
DMG_FINAL=""
DMG_PUBLISHED=0
ZIP_PUBLISHED=0

# shellcheck source=../common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../common.sh"

# A relative TMPDIR would make every TMPDIR-based mktemp staging path below
# relative, and the relative CLI_ZIP destination would re-resolve inside the
# ditto cd subshell (into ZIP_STAGE), misplacing the zip. Absolutize TMPDIR
# against ROOT (common.sh changes directory there and sets it) before the
# first mktemp.
case "${TMPDIR:-}" in
    ''|/*) ;;
    *) TMPDIR="$ROOT/$TMPDIR" ;;
esac

QT_PREFIX="$(brew --prefix qt)"
OPENSSL_PREFIX="$(brew --prefix openssl@3)"
HOMEBREW_PREFIX="$(brew --prefix)"
MACDEPLOYQT="$QT_PREFIX/bin/macdeployqt"
if [ ! -x "$MACDEPLOYQT" ]; then
    echo "error: macdeployqt not found at $MACDEPLOYQT" >&2
    exit 1
fi
DYLIBBUNDLER="$(command -v dylibbundler || true)"
if [ -z "$DYLIBBUNDLER" ]; then
    echo "error: dylibbundler not found in PATH (brew install dylibbundler)" >&2
    exit 1
fi

if [ "$DO_BUILD" -eq 1 ]; then
    cmake -S "$ROOT" -B "$BUILD_DIR" \
        -DCMAKE_BUILD_TYPE=Release \
        -DTORRENT_BUILDER_VERSION="$VERSION" \
        -DTB_ENABLE_GUI=ON \
        -DTB_REQUIRE_GUI=ON \
        -DCMAKE_PREFIX_PATH="$QT_PREFIX" \
        -DOPENSSL_ROOT_DIR="$OPENSSL_PREFIX"
    cmake --build "$BUILD_DIR" --parallel --target torrent_builder torrent_builder_gui
fi

APP="$BUILD_DIR/torrent_builder_gui.app"
if [ ! -d "$APP" ]; then
    echo "error: expected app bundle not found: $APP" >&2
    exit 1
fi
if [ ! -x "$BUILD_DIR/torrent_builder" ]; then
    echo "error: expected CLI binary not found: $BUILD_DIR/torrent_builder" >&2
    exit 1
fi

assert_reports_version "$BUILD_DIR/torrent_builder"
assert_reports_version "$APP/Contents/MacOS/torrent_builder_gui"
assert_binary_arch "$BUILD_DIR/torrent_builder"
assert_binary_arch "$APP/Contents/MacOS/torrent_builder_gui"

# --no-build reuses whatever tree is there: a Debug tree (or one configured
# with no build type, the CMake default) would be stripped and shipped as
# the Release DMG/ZIP.
if [ "$DO_BUILD" -eq 0 ]; then
    if ! grep -q '^CMAKE_BUILD_TYPE:[^=]*=Release$' "$BUILD_DIR/CMakeCache.txt" 2>/dev/null; then
        echo "error: --no-build requires a Release build tree ($BUILD_DIR/CMakeCache.txt has no CMAKE_BUILD_TYPE=Release)" >&2
        exit 1
    fi
fi

# The CLI and GUI print the raw tag (TORRENT_BUILDER_DISPLAY_VERSION), but
# the app bundle version comes from CMake's PROJECT_VERSION, already
# sanitized by cmake/version.cmake, so the plist comparison below matches
# only the sanitized form. A --no-build tree can pair a fresh CLI with a
# stale GUI (rc1 under an rc2 DMG name) — the GUI probe above catches the
# raw mismatch; this plist check catches a stale bundle. Fail before
# packaging.
APP_VERSION="${VERSION%%[-+]*}"
assert_app_reports_version() {
    local app="$1" reported
    if ! reported="$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")"; then
        echo "error: could not read CFBundleShortVersionString from $app" >&2
        exit 1
    fi
    if [ "$reported" != "$APP_VERSION" ]; then
        echo "error: $app reports version '$reported', expected $APP_VERSION" >&2
        exit 1
    fi
}
assert_app_reports_version "$APP"

# Install the cleanup trap before any staging exists so failure paths in
# the deploy steps below cannot leak staged copies. The DMG/ZIP staging
# variables are assigned further down; the rollback clause only reads
# DMG_FINAL once DMG_PUBLISHED is set, after its assignment.
cleanup() {
    if [ -n "$MOUNT" ]; then
        if [ "$MOUNT_ATTACHED" -eq 1 ]; then
            # Remove the mountpoint only after a successful detach:
            # removing a still-attached mount leaks the DMG attachment and
            # fails on the read-only mount. Retry with -force for a busy
            # volume, and leave the mountpoint in place (with a warning)
            # if detach keeps failing.
            if hdiutil detach "$MOUNT" >/dev/null 2>&1 || hdiutil detach -force "$MOUNT" >/dev/null 2>&1; then
                rm -rf "$MOUNT"
            else
                echo "warning: could not detach $MOUNT; leaving the mountpoint in place" >&2
            fi
        else
            # Attach never succeeded, so nothing is mounted: the empty
            # mountpoint dir is cleaned up like the other staging dirs.
            rm -rf "$MOUNT"
        fi
    fi
    if [ -n "$ZIP_STAGE" ]; then
        rm -rf "$ZIP_STAGE"
    fi
    if [ -n "$ZIP_CHECK" ]; then
        rm -rf "$ZIP_CHECK"
    fi
    if [ -n "$DMG_TMP_DIR" ]; then
        rm -rf "$DMG_TMP_DIR"
    fi
    if [ -n "$ZIP_TMP_DIR" ]; then
        rm -rf "$ZIP_TMP_DIR"
    fi
    if [ "$DMG_PUBLISHED" -eq 1 ] && [ "$ZIP_PUBLISHED" -ne 1 ]; then
        rm -f "$DMG_FINAL"
    fi
    if [ -n "$PUBLISH_DIR" ]; then
        rm -rf "$PUBLISH_DIR"
    fi
    if [ -n "$STAGE" ]; then
        rm -rf "$STAGE"
    fi
    if [ -n "$APP_STAGE" ]; then
        rm -rf "$APP_STAGE"
    fi
}
trap cleanup EXIT

# Deploy on a staged copy of the app instead of mutating $APP in the build
# tree: macdeployqt, dylibbundler and the rpath edits below rewrite the
# bundle binaries, and strip invalidates the linker signature. Rewriting
# the build-tree bundle would leave its GUI unsigned after a completed
# run, and the next run's --version probe above would die on Apple
# Silicon (CMake will not relink the stripped binary, whose timestamp is newer than its sources). The build tree stays
# pristine and rerunnable; only copies are mutated and re-signed; the copies that ship are the ones re-signed.
APP_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/torrent-builder-app.XXXXXX")"
# cp -a (not BSD cp -R, which follows symlinks) keeps the bundle symlinks
# that the build produced (Versions/Current, framework roots); the same
# rationale covers the DMG staging copy below, after macdeployqt has run.
cp -a "$APP" "$APP_STAGE/Torrent Builder.app"
APP="$APP_STAGE/Torrent Builder.app"
if command -v strip >/dev/null 2>&1; then
    strip -x "$APP/Contents/MacOS/torrent_builder_gui"
fi

echo "==> Deploying Qt frameworks with $MACDEPLOYQT"
"$MACDEPLOYQT" "$APP" -always-overwrite -no-translations

# The shipped app runs on the cocoa platform plugin; the offscreen copy below
# exists only for the headless smoke test. Fail if macdeployqt stops deploying
# cocoa, since the offscreen run would not notice.
COCOA_PLUGIN="$APP/Contents/PlugIns/platforms/libqcocoa.dylib"
if [ ! -f "$COCOA_PLUGIN" ]; then
    echo "error: macdeployqt did not deploy the cocoa platform plugin: $COCOA_PLUGIN" >&2
    exit 1
fi

echo "==> Bundling Homebrew dylibs (libtorrent, OpenSSL)"
"$DYLIBBUNDLER" -of -cd -b \
    -x "$APP/Contents/MacOS/torrent_builder_gui" \
    -d "$APP/Contents/Frameworks" \
    -p "@executable_path/../Frameworks/"

# Any dependency still pointing at a Homebrew prefix means the bundle will not
# start on a machine without Homebrew installed. Include the prefix reported by
# brew itself so custom installations are caught as well as the two defaults.
homebrew_refs() {
    local target="$1" dep listing
    if ! listing="$(otool -L "$target")"; then
        echo "error: otool failed to inspect $target" >&2
        return 1
    fi
    while IFS= read -r dep; do
        case "$dep" in
            "$HOMEBREW_PREFIX"/*|/opt/homebrew/*|/usr/local/*) printf '%s\n' "$dep" ;;
        esac
    done < <(printf '%s\n' "$listing" | awk 'NR > 1 { print $1 }')
}

# LC_RPATH entries are not shown by otool -L, and a Homebrew build rpath is
# searched before the bundle rpath macdeployqt adds, so delete Homebrew
# rpaths outright instead of only rejecting Homebrew dependency names.
delete_homebrew_rpaths() {
    local target="$1" listing rpath
    if ! listing="$(otool -l "$target")"; then
        echo "error: otool failed to inspect $target" >&2
        return 1
    fi
    while IFS= read -r rpath; do
        case "$rpath" in
            "$HOMEBREW_PREFIX"/*|/opt/homebrew/*|/usr/local/*)
                install_name_tool -delete_rpath "$rpath" "$target" ;;
        esac
    done < <(printf '%s\n' "$listing" | awk '/LC_RPATH/{f=1; next} f && $1 == "path" {print $2; f=0}')
}

check_no_homebrew_refs() {
    local target="$1" refs
    refs="$(homebrew_refs "$target")"
    if [ -n "$refs" ]; then
        echo "error: $target still references Homebrew paths:" >&2
        printf '%s\n' "$refs" >&2
        exit 1
    fi
}

delete_homebrew_rpaths "$APP/Contents/MacOS/torrent_builder_gui"
check_no_homebrew_refs "$APP/Contents/MacOS/torrent_builder_gui"
# qt.conf makes the bundle the only plugin source, so every Mach-O inside the
# .app (Qt frameworks, plugins, extra dylibs) must be free of Homebrew paths.
while IFS= read -r binary; do
    if file -b "$binary" | grep -q "Mach-O"; then
        delete_homebrew_rpaths "$binary"
        check_no_homebrew_refs "$binary"
    fi
done < <(find "$APP" -type f)

# The packaged smoke test runs with QT_QPA_PLATFORM=offscreen, but macdeployqt
# intentionally deploys only the cocoa platform plugin. Copy the offscreen
# plugin and repoint its Qt references at the frameworks already in the bundle,
# so the test does not depend on the build machine's Homebrew install.
OFFSCREEN_PLUGIN="$APP/Contents/PlugIns/platforms/libqoffscreen.dylib"
OFFSCREEN_SOURCE=""
for candidate in \
    "$QT_PREFIX/share/qt/plugins/platforms/libqoffscreen.dylib" \
    "$QT_PREFIX/plugins/platforms/libqoffscreen.dylib"; do
    if [ -f "$candidate" ]; then
        OFFSCREEN_SOURCE="$candidate"
        break
    fi
done
if [ -z "$OFFSCREEN_SOURCE" ]; then
    echo "error: offscreen platform plugin not found under $QT_PREFIX (share/qt/plugins/platforms or plugins/platforms)" >&2
    exit 1
fi
mkdir -p "$(dirname "$OFFSCREEN_PLUGIN")"
cp "$OFFSCREEN_SOURCE" "$OFFSCREEN_PLUGIN"
while IFS= read -r dep; do
    # The first entry may be the plugin's own install id, depending on whether
    # it was linked as a bundle; never rewrite it.
    if [ "$(basename "$dep")" = "libqoffscreen.dylib" ]; then
        continue
    fi
    case "$dep" in
        @rpath/*)
            install_name_tool -change "$dep" \
                "@executable_path/../Frameworks/${dep#@rpath/}" "$OFFSCREEN_PLUGIN"
            ;;
        "$HOMEBREW_PREFIX"/*|/opt/homebrew/*|/usr/local/*)
            case "$dep" in
                */lib/*.framework/*)
                    install_name_tool -change "$dep" \
                        "@executable_path/../Frameworks/${dep##*/lib/}" "$OFFSCREEN_PLUGIN"
                    ;;
                *)
                    echo "error: cannot map Homebrew dependency '$dep' in $OFFSCREEN_PLUGIN" >&2
                    exit 1
                    ;;
            esac
            ;;
    esac
done < <(otool -L "$OFFSCREEN_PLUGIN" | awk 'NR > 1 { print $1 }')
delete_homebrew_rpaths "$OFFSCREEN_PLUGIN"
check_no_homebrew_refs "$OFFSCREEN_PLUGIN"

if ! find "$APP/Contents/Frameworks" -maxdepth 1 -name 'Qt*.framework' -print -quit | grep -q .; then
    echo "error: no Qt frameworks found in the app bundle" >&2
    exit 1
fi

mkdir -p "$DIST_DIR"
# Stage outside --dist-dir: a user-supplied output path must never lose an
# existing dmg/ directory.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/torrent-builder-dmg.XXXXXX")"
cp -a "$APP" "$STAGE/Torrent Builder.app"
cp README.md LICENSE "$STAGE/"
ln -s /Applications "$STAGE/Applications"

mkdir -p "$STAGE/CLI/lib"
cp "$BUILD_DIR/torrent_builder" "$STAGE/CLI/torrent_builder"
"$DYLIBBUNDLER" -of -cd -b \
    -x "$STAGE/CLI/torrent_builder" \
    -d "$STAGE/CLI/lib" \
    -p "@executable_path/lib/"
delete_homebrew_rpaths "$STAGE/CLI/torrent_builder"
check_no_homebrew_refs "$STAGE/CLI/torrent_builder"
while IFS= read -r dylib; do
    delete_homebrew_rpaths "$dylib"
    check_no_homebrew_refs "$dylib"
done < <(find "$STAGE/CLI/lib" -type f -name '*.dylib')

if ! find "$STAGE/CLI/lib" -maxdepth 1 -name '*.dylib' -print -quit | grep -q .; then
    echo "error: no dylibs bundled for the CLI" >&2
    exit 1
fi

# Sign after every modification: Apple Silicon refuses to run unsigned or
# invalidly signed code, and macdeployqt/dylibbundler rewrite binaries.
echo "==> Signing (ad-hoc)"
xattr -cr "$STAGE/Torrent Builder.app" || true
codesign --force --deep --sign - "$STAGE/Torrent Builder.app"
if command -v strip >/dev/null 2>&1; then
    strip -x "$STAGE/CLI/torrent_builder"
fi
codesign --force --sign - "$STAGE/CLI/torrent_builder" "$STAGE"/CLI/lib/*.dylib
codesign --verify --deep --strict "$STAGE/Torrent Builder.app"

# Check the CLI before writing the DMG: a --no-build tree from another version
# must not leave a mislabeled disk image in the output directory.
assert_reports_version "$STAGE/CLI/torrent_builder"

# Build and validate both assets in temp staging and publish them into the
# dist dir only after every smoke test below passes: creating at the final
# path (after deleting any previous good asset) would leave a broken or
# half-published pair behind on any later failure.
DMG_NAME="torrent_builder_${VERSION}_macos_${ARCH}.dmg"
DMG_FINAL="$DIST_DIR/$DMG_NAME"
DMG_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/torrent-builder-dmgout.XXXXXX")"
DMG_TMP="$DMG_TMP_DIR/$DMG_NAME"
echo "==> Creating $DMG_NAME"
hdiutil create -volname "Torrent Builder ${VERSION}" -srcfolder "$STAGE" -ov -format UDZO "$DMG_TMP"
hdiutil verify "$DMG_TMP"

echo "==> Running packaged smoke tests"
MOUNT="$(mktemp -d "${TMPDIR:-/tmp}/torrent-builder-mount.XXXXXX")"
hdiutil attach -nobrowse -readonly -mountpoint "$MOUNT" "$DMG_TMP" >/dev/null
MOUNT_ATTACHED=1
(
    # Homebrew's DYLD paths could mask a missing bundled dylib; the shipped
    # binary must resolve everything through the bundle itself.
    unset DYLD_LIBRARY_PATH DYLD_FALLBACK_LIBRARY_PATH DYLD_INSERT_LIBRARIES
    QT_QPA_PLATFORM=offscreen "$MOUNT/Torrent Builder.app/Contents/MacOS/torrent_builder_gui" --smoke-test
    codesign --verify --deep --strict "$MOUNT/Torrent Builder.app"
    assert_reports_version "$MOUNT/CLI/torrent_builder"
)
assert_app_reports_version "$MOUNT/Torrent Builder.app"

# Keep publishing the standalone CLI zip: torrent_builder update looks for
# exactly this asset name on macOS. Bundle its dylibs under .torrent_builder/lib
# (the updater installs that folder next to the binary) so a machine without
# Homebrew can run the updated CLI.
ZIP_NAME="torrent_builder_${VERSION}_macos_${ARCH}.zip"
ZIP_FINAL="$DIST_DIR/$ZIP_NAME"
ZIP_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/torrent-builder-zipout.XXXXXX")"
CLI_ZIP="$ZIP_TMP_DIR/$ZIP_NAME"
ZIP_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/torrent-builder-cli.XXXXXX")"
mkdir -p "$ZIP_STAGE/.torrent_builder/lib"
cp "$BUILD_DIR/torrent_builder" "$ZIP_STAGE/torrent_builder"
"$DYLIBBUNDLER" -of -cd -b \
    -x "$ZIP_STAGE/torrent_builder" \
    -d "$ZIP_STAGE/.torrent_builder/lib" \
    -p "@executable_path/.torrent_builder/lib/"
delete_homebrew_rpaths "$ZIP_STAGE/torrent_builder"
check_no_homebrew_refs "$ZIP_STAGE/torrent_builder"
while IFS= read -r dylib; do
    delete_homebrew_rpaths "$dylib"
    check_no_homebrew_refs "$dylib"
done < <(find "$ZIP_STAGE/.torrent_builder/lib" -type f -name '*.dylib')
if ! find "$ZIP_STAGE/.torrent_builder/lib" -maxdepth 1 -name '*.dylib' -print -quit | grep -q .; then
    echo "error: no dylibs bundled for the self-update CLI" >&2
    exit 1
fi
if command -v strip >/dev/null 2>&1; then
    strip -x "$ZIP_STAGE/torrent_builder"
fi
codesign --force --sign - "$ZIP_STAGE/torrent_builder" "$ZIP_STAGE"/.torrent_builder/lib/*.dylib
codesign --verify --strict "$ZIP_STAGE/torrent_builder"
( cd "$ZIP_STAGE" && ditto -c -k . "$CLI_ZIP" )
rm -rf "$ZIP_STAGE"
ZIP_STAGE=""

# The archive must carry the hidden lib directory: a zip that drops it can
# still start on the build host through Homebrew and fail on a clean machine.
if ! ZIP_LISTING="$(unzip -l "$CLI_ZIP")"; then
    echo "error: unzip failed to list $(basename "$CLI_ZIP")" >&2
    exit 1
fi
if ! printf '%s\n' "$ZIP_LISTING" | grep -qE '\.torrent_builder/lib/[^/]+\.dylib'; then
    echo "error: $(basename "$CLI_ZIP") does not contain the .torrent_builder/lib dylibs" >&2
    exit 1
fi

# Run the smoke test from the finished archive, not from the staging copy: a
# malformed zip, a missing root torrent_builder entry or a dropped hidden lib
# directory must fail here instead of during the updater's extraction.
echo "==> Smoke-testing the archived CLI"
ZIP_CHECK="$(mktemp -d "${TMPDIR:-/tmp}/torrent-builder-zip.XXXXXX")"
ditto -x -k "$CLI_ZIP" "$ZIP_CHECK"
if ! find "$ZIP_CHECK/.torrent_builder/lib" -maxdepth 1 -name '*.dylib' -print -quit | grep -q .; then
    echo "error: the extracted self-update zip is missing .torrent_builder/lib dylibs" >&2
    exit 1
fi
(
    unset DYLD_LIBRARY_PATH DYLD_FALLBACK_LIBRARY_PATH DYLD_INSERT_LIBRARIES
    assert_reports_version "$ZIP_CHECK/torrent_builder"
)
rm -rf "$ZIP_CHECK"
ZIP_CHECK=""

# Publish only now that every smoke test passed, through a staging dir
# inside the dist dir: the copy from the temp dirs lands in staging (never
# mistaken for a release asset) and each rename into the final name is
# atomic on one filesystem. If the zip rename fails after the DMG rename,
# cleanup rolls the DMG back so the pair is never published half-new.
echo "==> Publishing $DMG_NAME and $ZIP_NAME"
PUBLISH_DIR="$(mktemp -d "$DIST_DIR/.publish.XXXXXX")"
mv "$DMG_TMP" "$PUBLISH_DIR/$DMG_NAME"
mv "$ZIP_TMP_DIR/$ZIP_NAME" "$PUBLISH_DIR/$ZIP_NAME"
mv "$PUBLISH_DIR/$DMG_NAME" "$DMG_FINAL"
DMG_PUBLISHED=1
mv "$PUBLISH_DIR/$ZIP_NAME" "$ZIP_FINAL"
ZIP_PUBLISHED=1
rmdir "$PUBLISH_DIR"
PUBLISH_DIR=""

ls -la "$DMG_FINAL" "$ZIP_FINAL"
