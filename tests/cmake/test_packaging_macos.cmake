# Exercises packaging/macos/package.sh without a macOS host. The no-build path
# only needs the stub tools below plus bash, zip and unzip; the stubs cover the
# Homebrew lookup, macdeployqt, dylibbundler, the offscreen plugin rewrite,
# codesign, hdiutil, ditto and plutil.

if(NOT DEFINED TEST_BASH OR NOT DEFINED TEST_MACOS_SCRIPT)
    message(FATAL_ERROR "TEST_BASH and TEST_MACOS_SCRIPT are required")
endif()

set(macos_test [=[
set -euo pipefail
script="$1"
case "$(uname -m)" in
    x86_64|amd64) host_arch=amd64 ;;
    arm64|aarch64) host_arch=arm64 ;;
    *) echo "unsupported host architecture: $(uname -m)" >&2; exit 1 ;;
esac
tmp="$(mktemp -d "${TMPDIR:-/tmp}/tb-macos.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT

build="$tmp/build"
dist="$tmp/dist"
qt="$tmp/qt"
bin="$tmp/bin"
app="$build/Torrent Builder.app"
mkdir -p "$app/Contents/MacOS" "$bin" "$qt/bin" "$qt/share/qt/plugins/platforms" "$dist"

cat > "$build/torrent_builder" <<'STUB'
#!/bin/sh
case "$0" in
    *torrent-builder-zip.*)
        if [ -n "${DYLD_LIBRARY_PATH:-}" ] || [ -n "${DYLD_FALLBACK_LIBRARY_PATH:-}" ] || [ -n "${DYLD_INSERT_LIBRARIES:-}" ]; then
            printf 'torrent_builder 0.0.0\n'
            exit 0
        fi
        ;;
esac
printf 'torrent_builder %s\n' "${TB_FAKE_CLI_VERSION:-1.0.0}"
STUB
cat > "$app/Contents/MacOS/torrent_builder_gui" <<'STUB'
#!/bin/sh
if [ -n "${DYLD_LIBRARY_PATH:-}" ]; then
    echo "GUI smoke test saw DYLD_LIBRARY_PATH" >&2
    exit 1
fi
if [ -n "${DYLD_FALLBACK_LIBRARY_PATH:-}" ]; then
    echo "GUI smoke test saw DYLD_FALLBACK_LIBRARY_PATH" >&2
    exit 1
fi
if [ -n "${DYLD_INSERT_LIBRARIES:-}" ]; then
    echo "GUI smoke test saw DYLD_INSERT_LIBRARIES" >&2
    exit 1
fi
printf '%s %s\n' "$*" "${QT_QPA_PLATFORM:-}" >> "${TB_GUI_CAPTURE:-/dev/null}"
exit 0
STUB
chmod +x "$build/torrent_builder" "$app/Contents/MacOS/torrent_builder_gui"
printf 'CFBundleShortVersionString=%s\n' "${TB_APP_VERSION:-1.0.0}" > "$app/Contents/Info.plist"
mkdir -p "$qt/plugins/platforms"
printf 'homebrew-layout\n' > "$qt/plugins/platforms/libqoffscreen.dylib"
printf 'sdk-layout\n' > "$qt/share/qt/plugins/platforms/libqoffscreen.dylib"

cat > "$bin/brew" <<'STUB'
#!/bin/sh
case "$1" in
    --prefix)
        case "${2:-}" in
            qt) printf '%s\n' "$TB_QT_PREFIX" ;;
            openssl@3) printf '%s\n' "$TB_QT_PREFIX/../openssl" ;;
            *) printf '%s\n' "$TB_QT_PREFIX/.." ;;
        esac
        ;;
esac
STUB
cat > "$bin/file" <<'STUB'
#!/bin/sh
if [ "${TB_FAKE_ARCH:-amd64}" = "arm64" ]; then
    echo "Mach-O 64-bit executable arm64"
else
    echo "Mach-O 64-bit executable x86_64"
fi
STUB
cat > "$bin/strip" <<'STUB'
#!/bin/sh
exit 0
STUB
cat > "$bin/otool" <<'STUB'
#!/bin/sh
if [ "${TB_OTOOL_FAIL:-0}" = 1 ]; then
    exit 1
fi
target=""
mode=""
while [ $# -gt 0 ]; do
    case "$1" in
        -L) mode=L; shift ;;
        -l) mode=l; shift ;;
        *) target="$1"; shift ;;
    esac
done
if [ "$mode" = l ]; then
    printf '  cmd LC_RPATH\n  cmdsize 32\n'
    printf '  path @loader_path/../Frameworks (offset 12)\n'
    if [ "${TB_RPATH_HOMEBREW:-0}" = 1 ]; then
        printf '  cmd LC_RPATH\n  cmdsize 32\n'
        printf '  path %s (offset 12)\n' "${TB_RPATH_VALUE:-/opt/homebrew/lib}"
    fi
    exit 0
fi
printf '%s:\n' "$target"
case "$target" in
    *libqoffscreen.dylib)
        if [ -n "${TB_OFFSCREEN_DEP:-}" ]; then
            if [ ! -f "${TB_INSTALL_NAME_DONE:-/nonexistent}" ]; then
                printf '\t%s\n' "$TB_OFFSCREEN_DEP"
                if [ -n "${TB_OFFSCREEN_DEP2:-}" ]; then
                    printf '\t%s\n' "$TB_OFFSCREEN_DEP2"
                fi
            fi
        else
            echo "	@rpath/libQt6Core.framework/Versions/A/Qt6Core (compatibility version 6.0.0, current version 6.4.2)"
        fi
        ;;
    *"/CLI/torrent_builder")
        if [ "${TB_OTOOL_HOMEBREW_CLI:-0}" = 1 ]; then
            printf '\t%s\n' '/opt/homebrew/lib/libtorrent.dylib (compatibility version 2.0.0, current version 2.10.0)'
        fi
        ;;
    *torrent_builder_gui)
        if [ "${TB_OTOOL_HOMEBREW:-0}" = 1 ]; then
            echo "	/opt/homebrew/lib/libtorrent.dylib (compatibility version 2.0.0, current version 2.0.10)"
        fi
        ;;
esac
STUB
cat > "$bin/install_name_tool" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_INSTALL_NAME_CAPTURE:-/dev/null}"
: > "${TB_INSTALL_NAME_DONE:-/dev/null}"
exit 0
STUB
cat > "$bin/codesign" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_CODESIGN_CAPTURE:-/dev/null}"
exit 0
STUB
cat > "$bin/xattr" <<'STUB'
#!/bin/sh
exit 0
STUB
cat > "$bin/plutil" <<'STUB'
#!/bin/sh
key=""
file=""
while [ $# -gt 0 ]; do
    case "$1" in
        -extract) key="$2"; shift 2 ;;
        -o) shift 2 ;;
        *) file="$1"; shift ;;
    esac
done
sed -n "s/^${key}=//p" "$file"
STUB
cat > "$bin/hdiutil" <<'STUB'
#!/bin/sh
set -e
cmd="$1"; shift
case "$cmd" in
    create)
        src=""
        dest=""
        while [ $# -gt 0 ]; do
            case "$1" in
                -srcfolder) src="$2"; shift 2 ;;
                -volname|-format) shift 2 ;;
                -ov) shift ;;
                *) dest="$1"; shift ;;
            esac
        done
        rm -rf "$dest"
        mkdir -p "$dest"
        cp -R "$src"/. "$dest"/
        ;;
    verify) exit 0 ;;
    attach)
        mount=""
        dmg=""
        while [ $# -gt 0 ]; do
            case "$1" in
                -mountpoint) mount="$2"; shift 2 ;;
                -nobrowse|-readonly) shift ;;
                *) dmg="$1"; shift ;;
            esac
        done
        cp -R "$dmg"/. "$mount"/
        if [ -n "${TB_MOUNTED_PLIST:-}" ]; then
            printf 'CFBundleShortVersionString=%s\n' "$TB_MOUNTED_PLIST" \
                > "$mount/Torrent Builder.app/Contents/Info.plist"
        fi
        ;;
    detach) printf '%s %s\n' "$cmd" "$*" >> "${TB_HDIUTIL_CAPTURE:-/dev/null}"; exit 0 ;;
esac
STUB
cat > "$bin/ditto" <<'STUB'
#!/bin/sh
set -e
mode=""
while [ $# -gt 0 ]; do
    case "$1" in
        -c) mode=create; shift ;;
        -x) mode=extract; shift ;;
        -k) shift ;;
        -*) shift ;;
        *) break ;;
    esac
done
src="$1"
dest="$2"
if [ "$mode" = "create" ]; then
    if [ "${TB_DITTO_OMIT_HIDDEN:-0}" = 1 ]; then
        ( cd "$src" && zip -qr "$dest" * )
    else
        ( cd "$src" && zip -qr "$dest" . )
    fi
else
    mkdir -p "$dest"
    unzip -q "$src" -d "$dest"
    if [ "${TB_DITTO_LIST_ONLY:-0}" = 1 ]; then
        rm -rf "$dest/.torrent_builder"
    fi
fi
STUB
cat > "$qt/bin/macdeployqt" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_MACDEPLOYQT_CAPTURE:-/dev/null}"
app="$1"
mkdir -p "$app/Contents/PlugIns/platforms"
rm -f "$app/Contents/PlugIns/platforms/libqoffscreen.dylib"
if [ "${TB_OMIT_COCOA:-0}" = 1 ]; then
    rm -f "$app/Contents/PlugIns/platforms/libqcocoa.dylib"
else
    : > "$app/Contents/PlugIns/platforms/libqcocoa.dylib"
fi
if [ "${TB_OMIT_QT_FRAMEWORKS:-0}" = 1 ]; then
    rm -rf "$app/Contents/Frameworks"
else
    mkdir -p "$app/Contents/Frameworks/QtCore.framework"
    : > "$app/Contents/Frameworks/QtCore.framework/QtCore"
fi
STUB
cat > "$bin/dylibbundler" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_DYLIBBUNDLER_CAPTURE:-/dev/null}"
dir=""
while [ $# -gt 0 ]; do
    case "$1" in
        -d) dir="$2"; shift 2 ;;
        *) shift ;;
    esac
done
mkdir -p "$dir"
: > "$dir/libtorrent-test.dylib"
STUB
chmod +x "$bin"/* "$qt/bin/macdeployqt"

run_packager() {
    local expected="$1" description="$2"
    shift 2
    local version="${TB_TEST_VERSION:-1.0.0}"
    local dist_dir="${TB_TEST_DIST:-$dist}"
    local out rc
    rm -f "$tmp/install-name.done"
    set +e
    # The DYLD_INSERT_LIBRARIES sentinel below must name an existing,
    # harmless dylib: dyld aborts every child process when the inserted
    # library cannot be loaded.
    out="$(PATH="$bin:$PATH" \
        TB_QT_PREFIX="$qt" \
        TB_FAKE_ARCH="$host_arch" \
        TB_FAKE_CLI_VERSION="${TB_FAKE_CLI_VERSION:-1.0.0}" \
        TB_DITTO_OMIT_HIDDEN="${TB_DITTO_OMIT_HIDDEN:-0}" \
        TB_DITTO_LIST_ONLY="${TB_DITTO_LIST_ONLY:-0}" \
        TB_INSTALL_NAME_CAPTURE="$tmp/install-name.args" \
        TB_INSTALL_NAME_DONE="$tmp/install-name.done" \
        TB_GUI_CAPTURE="$tmp/gui.args" \
        TB_OTOOL_HOMEBREW="${TB_OTOOL_HOMEBREW:-0}" \
        TB_OTOOL_FAIL="${TB_OTOOL_FAIL:-0}" \
        TB_RPATH_HOMEBREW="${TB_RPATH_HOMEBREW:-0}" \
        TB_RPATH_VALUE="${TB_RPATH_VALUE:-}" \
        TB_OFFSCREEN_DEP="${TB_OFFSCREEN_DEP:-}" \
        TB_OFFSCREEN_DEP2="${TB_OFFSCREEN_DEP2:-}" \
        TB_OTOOL_HOMEBREW_CLI="${TB_OTOOL_HOMEBREW_CLI:-0}" \
        TB_CODESIGN_CAPTURE="$tmp/codesign.args" \
        TB_DYLIBBUNDLER_CAPTURE="$tmp/dylibbundler.args" \
        TB_HDIUTIL_CAPTURE="$tmp/hdiutil.args" \
        TB_MACDEPLOYQT_CAPTURE="$tmp/macdeployqt.args" \
        TB_OMIT_COCOA="${TB_OMIT_COCOA:-0}" \
        TB_OMIT_QT_FRAMEWORKS="${TB_OMIT_QT_FRAMEWORKS:-0}" \
        TB_MOUNTED_PLIST="${TB_MOUNTED_PLIST:-}" \
        DYLD_LIBRARY_PATH="${DYLD_LIBRARY_PATH:-/nonexistent-dyld}" \
        DYLD_FALLBACK_LIBRARY_PATH="${DYLD_FALLBACK_LIBRARY_PATH:-/nonexistent-fallback}" \
        DYLD_INSERT_LIBRARIES="${DYLD_INSERT_LIBRARIES:-/usr/lib/system/libdyld.dylib}" \
        "$script" --version "$version" --arch "$host_arch" --no-build \
        --build-dir "$build" --dist-dir "$dist_dir" 2>&1)"
    rc=$?
    set -e
    if [ "$rc" -ne "$expected" ]; then
        echo "FAIL: $description: expected exit $expected, got $rc" >&2
        printf '%s\n' "$out" >&2
        exit 1
    fi
    if [ -n "${EXPECT_MSG:-}" ] && ! printf '%s\n' "$out" | grep -qF -- "$EXPECT_MSG"; then
        echo "FAIL: $description: output does not contain '$EXPECT_MSG'" >&2
        printf '%s\n' "$out" >&2
        exit 1
    fi
    echo "PASS: $description"
}

run_packager 0 "packages a stubbed macOS tree"
dmg="$dist/torrent_builder_1.0.0_macos_${host_arch}.dmg"
zip="$dist/torrent_builder_1.0.0_macos_${host_arch}.zip"
if [ ! -e "$dmg" ] || [ ! -f "$zip" ]; then
    echo "FAIL: expected dmg and zip in the dist dir" >&2
    ls -la "$dist" >&2 || true
    exit 1
fi
for entry in torrent_builder .torrent_builder/lib/libtorrent-test.dylib; do
    if ! unzip -l "$zip" "$entry" >/dev/null 2>&1; then
        echo "FAIL: $zip is missing $entry" >&2
        exit 1
    fi
done
if [ ! -s "$tmp/install-name.args" ] || ! grep -qF -- '@rpath/libQt6Core' "$tmp/install-name.args"; then
    echo "FAIL: the offscreen plugin @rpath dependency was not rewritten" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi
if ! grep -qF -- '@executable_path/../Frameworks/libQt6Core.framework/Versions/A/Qt6Core' "$tmp/install-name.args"; then
    echo "FAIL: the offscreen plugin @rpath dependency was not mapped to the bundle Frameworks" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi
if ! grep -qF -- '--verify' "$tmp/codesign.args" || ! grep -qF -- '--force' "$tmp/codesign.args"; then
    echo "FAIL: codesign sign/verify steps were not invoked" >&2
    cat "$tmp/codesign.args" >&2 || true
    exit 1
fi
for codesign_expected in '--verify --deep --strict' '--verify --strict' '--force --deep --sign'; do
    if ! grep -qF -- "$codesign_expected" "$tmp/codesign.args"; then
        echo "FAIL: codesign invocation missing: $codesign_expected" >&2
        cat "$tmp/codesign.args" >&2 || true
        exit 1
    fi
done
if ! grep -qF -- '-always-overwrite' "$tmp/macdeployqt.args"; then
    echo "FAIL: macdeployqt was not invoked with -always-overwrite" >&2
    cat "$tmp/macdeployqt.args" >&2 || true
    exit 1
fi
if ! grep -qF -- '-p @executable_path/.torrent_builder/lib/' "$tmp/dylibbundler.args" || ! grep -qF -- '-p @executable_path/lib/' "$tmp/dylibbundler.args"; then
    echo "FAIL: dylibbundler did not use the expected @executable_path prefixes" >&2
    cat "$tmp/dylibbundler.args" >&2 || true
    exit 1
fi
if ! grep -qF -- 'detach ' "$tmp/hdiutil.args"; then
    echo "FAIL: the DMG mount was not detached" >&2
    cat "$tmp/hdiutil.args" >&2 || true
    exit 1
fi
if ! grep -qF -- '--smoke-test offscreen' "$tmp/gui.args"; then
    echo "FAIL: the packaged GUI was not smoke-tested with the offscreen platform" >&2
    cat "$tmp/gui.args" >&2 || true
    exit 1
fi
if [ ! -f "$dmg/Torrent Builder.app/Contents/Frameworks/libtorrent-test.dylib" ]; then
    echo "FAIL: the DMG app does not carry its bundled dylibs" >&2
    find "$dmg" -maxdepth 4 -type f >&2 || true
    exit 1
fi
if [ ! -f "$dmg/Torrent Builder.app/Contents/PlugIns/platforms/libqoffscreen.dylib" ]; then
    echo "FAIL: the DMG app does not carry the offscreen platform plugin" >&2
    find "$dmg" -maxdepth 5 -type f >&2 || true
    exit 1
fi
if ! grep -qF -- 'sdk-layout' "$dmg/Torrent Builder.app/Contents/PlugIns/platforms/libqoffscreen.dylib"; then
    echo "FAIL: the DMG offscreen plugin did not come from the share/qt layout" >&2
    exit 1
fi
echo "PASS: archive contains the CLI and the bundled dylibs, GUI smoke-tested, offscreen plugin rewritten"

mv "$qt/share/qt/plugins/platforms/libqoffscreen.dylib" "$qt/share/qt/plugins/platforms/libqoffscreen.dylib.bak"
TB_TEST_DIST="$tmp/dist-offscreen-alt" run_packager 0 "finds the offscreen plugin at the Homebrew plugins path"
mv "$qt/share/qt/plugins/platforms/libqoffscreen.dylib.bak" "$qt/share/qt/plugins/platforms/libqoffscreen.dylib"

TB_TEST_VERSION=1.0.0-rc1 TB_FAKE_CLI_VERSION=1.0.0-rc1 \
    run_packager 0 "packages a prerelease version"
for asset in \
    "$dist/torrent_builder_1.0.0-rc1_macos_${host_arch}.dmg" \
    "$dist/torrent_builder_1.0.0-rc1_macos_${host_arch}.zip"
do
    if [ ! -e "$asset" ]; then
        echo "FAIL: missing prerelease asset: $asset" >&2
        exit 1
    fi
done
echo "PASS: prerelease assets keep the raw tag version"

TB_TEST_VERSION=1.0.0+build TB_FAKE_CLI_VERSION=1.0.0+build \
    run_packager 0 "packages a build-metadata version"
for asset in \
    "$dist/torrent_builder_1.0.0+build_macos_${host_arch}.dmg" \
    "$dist/torrent_builder_1.0.0+build_macos_${host_arch}.zip"
do
    if [ ! -e "$asset" ]; then
        echo "FAIL: missing build-metadata asset: $asset" >&2
        exit 1
    fi
done
echo "PASS: build-metadata assets keep the raw tag version"

TB_DITTO_OMIT_HIDDEN=1 TB_TEST_DIST="$tmp/dist-hidden" EXPECT_MSG="does not contain the .torrent_builder/lib dylibs" \
    run_packager 1 "rejects an archive without the bundled dylibs"

TB_OTOOL_FAIL=1 EXPECT_MSG="otool failed to inspect" TB_TEST_DIST="$tmp/dist-otool" \
    run_packager 1 "rejects an otool failure"

printf 'CFBundleShortVersionString=9.9.9\n' > "$app/Contents/Info.plist"
EXPECT_MSG="reports version '9.9.9'" TB_TEST_DIST="$tmp/dist-stale-app" \
    run_packager 1 "rejects a stale app bundle version"
if [ -e "$tmp/dist-stale-app/torrent_builder_1.0.0_macos_${host_arch}.dmg" ]; then
    echo "FAIL: a stale app version still produced a DMG" >&2
    exit 1
fi
printf 'CFBundleShortVersionString=1.0.0\n' > "$app/Contents/Info.plist"

rm -f "$app/Contents/Info.plist"
EXPECT_MSG="could not read CFBundleShortVersionString" TB_TEST_DIST="$tmp/dist-no-plist" \
    run_packager 1 "rejects an app bundle without a readable Info.plist"
if [ -e "$tmp/dist-no-plist/torrent_builder_1.0.0_macos_${host_arch}.dmg" ]; then
    echo "FAIL: a missing Info.plist still produced a DMG" >&2
    exit 1
fi
printf 'CFBundleShortVersionString=1.0.0\n' > "$app/Contents/Info.plist"

TB_FAKE_CLI_VERSION=9.9.9 EXPECT_MSG="reports 'torrent_builder 9.9.9'" \
    run_packager 1 "rejects a stale CLI version"

TB_OMIT_COCOA=1 EXPECT_MSG="did not deploy the cocoa platform plugin" \
    TB_TEST_DIST="$tmp/dist-cocoa" run_packager 1 "rejects a bundle without the cocoa plugin"

TB_OMIT_QT_FRAMEWORKS=1 EXPECT_MSG="no Qt frameworks found in the app bundle" \
    TB_TEST_DIST="$tmp/dist-noqt" run_packager 1 "rejects a bundle without Qt frameworks"

TB_OTOOL_HOMEBREW=1 EXPECT_MSG="still references Homebrew paths" \
    TB_TEST_DIST="$tmp/dist-brew" run_packager 1 "rejects a bundle with Homebrew references"

TB_OTOOL_HOMEBREW_CLI=1 EXPECT_MSG="still references Homebrew" TB_TEST_DIST="$tmp/dist-brew-cli" run_packager 1 "rejects a staged CLI with Homebrew references"

: > "$tmp/install-name.args"
TB_OFFSCREEN_DEP='@rpath/libQt6Widgets.framework/Versions/A/Qt6Widgets' TB_OFFSCREEN_DEP2='@rpath/libQt6Core.framework/Versions/A/Qt6Core' TB_TEST_DIST="$tmp/dist-two-deps" run_packager 0 "rewrites every offscreen dependency"
if ! grep -qF -- '@executable_path/../Frameworks/libQt6Widgets.framework/Versions/A/Qt6Widgets' "$tmp/install-name.args" || ! grep -qF -- '@executable_path/../Frameworks/libQt6Core.framework/Versions/A/Qt6Core' "$tmp/install-name.args"; then
    echo "FAIL: not every offscreen dependency was mapped to the bundle Frameworks" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi

TB_OFFSCREEN_DEP="$qt/../lib/QtCore.framework/Versions/A/QtCore" \
    TB_TEST_DIST="$tmp/dist-framework" run_packager 0 "maps a Homebrew framework dependency"
if ! grep -qF -- '@executable_path/../Frameworks/QtCore.framework/Versions/A/QtCore' "$tmp/install-name.args"; then
    echo "FAIL: the Homebrew framework dependency was not mapped to the bundle" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi

TB_RPATH_HOMEBREW=1 TB_TEST_DIST="$tmp/dist-rpath" run_packager 0 "deletes Homebrew LC_RPATH entries"
for rpath_target in 'Contents/MacOS/torrent_builder_gui' 'QtCore.framework' 'libqoffscreen.dylib' 'CLI/torrent_builder' 'CLI/lib/libtorrent-test.dylib' 'torrent-builder-cli.' '.torrent_builder/lib/libtorrent-test.dylib'; do
    if ! grep -F -- '-delete_rpath /opt/homebrew/lib' "$tmp/install-name.args" | grep -qF -- "$rpath_target"; then
        echo "FAIL: Homebrew LC_RPATH was not deleted from: $rpath_target" >&2
        cat "$tmp/install-name.args" >&2 || true
        exit 1
    fi
done

TB_RPATH_HOMEBREW=1 TB_RPATH_VALUE="$qt/../customlib" TB_TEST_DIST="$tmp/dist-rpath-custom" run_packager 0 "deletes a custom-prefix Homebrew LC_RPATH"
if ! grep -qF -- "-delete_rpath $qt/../customlib" "$tmp/install-name.args"; then
    echo "FAIL: the custom-prefix Homebrew LC_RPATH was not deleted" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi
if grep -qF -- '-delete_rpath @loader_path' "$tmp/install-name.args"; then
    echo "FAIL: a non-Homebrew LC_RPATH entry was deleted alongside the Homebrew one" >&2
    grep -F -- '-delete_rpath @loader_path' "$tmp/install-name.args" >&2 || true
    exit 1
fi

TB_OFFSCREEN_DEP="$qt/../lib/libssl.3.dylib" EXPECT_MSG="cannot map Homebrew dependency" \
    TB_TEST_DIST="$tmp/dist-unmappable" run_packager 1 "rejects an unmappable Homebrew dependency"

TB_DITTO_LIST_ONLY=1 EXPECT_MSG="the extracted self-update zip is missing .torrent_builder/lib dylibs" \
    TB_TEST_DIST="$tmp/dist-list-only" run_packager 1 "rejects an extraction without the bundled dylibs"

mv "$qt/share/qt/plugins/platforms/libqoffscreen.dylib" "$tmp/offscreen.bak"
mv "$qt/plugins/platforms/libqoffscreen.dylib" "$tmp/offscreen-plugins.bak"
EXPECT_MSG="offscreen platform plugin not found" TB_TEST_DIST="$tmp/dist-no-offscreen" \
    run_packager 1 "rejects a missing offscreen plugin"
mv "$tmp/offscreen.bak" "$qt/share/qt/plugins/platforms/libqoffscreen.dylib"
mv "$tmp/offscreen-plugins.bak" "$qt/plugins/platforms/libqoffscreen.dylib"

TB_MOUNTED_PLIST=9.9.9 EXPECT_MSG="reports version '9.9.9'" \
    TB_TEST_DIST="$tmp/dist-mounted" run_packager 1 "rejects a mounted app with a stale version"
]=])

execute_process(
    COMMAND "${TEST_BASH}" -c "${macos_test}" _ "${TEST_MACOS_SCRIPT}"
    RESULT_VARIABLE macos_rc
    OUTPUT_VARIABLE macos_out
    ERROR_VARIABLE macos_err)
if(NOT macos_rc EQUAL 0)
    message(FATAL_ERROR
        "FAIL: macOS packager stub checks failed\n${macos_out}\n${macos_err}")
endif()
message(STATUS "PASS: macOS packager builds the dmg/zip and validates the app and archive")
