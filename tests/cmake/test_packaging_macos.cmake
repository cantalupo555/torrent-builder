# Exercises packaging/macos/package.sh without a macOS host. The no-build path
# only needs the stub tools below plus bash, zip, unzip and python3 (the DMG
# attach stub extracts with zipfile, recreating the absolute symlinks macOS unzip refuses); the stubs cover the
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
case "$host_arch" in
    amd64) wrong_arch=arm64 ;;
    *) wrong_arch=amd64 ;;
esac
tmp="$(mktemp -d "${TMPDIR:-/tmp}/tb-macos.XXXXXXXX")"
# Repo root as the packager computes it (common.sh changes directory there);
# a relative TMPDIR staging dir lands under this root, so the leak check
# looks here and the EXIT trap below covers it as well.
packager_root="$(dirname "$(dirname "$(dirname "$script")")")"
trap 'rm -rf "$tmp" "$packager_root/tb-rel-tmp"' EXIT

build="$tmp/build"
dist="$tmp/dist"
qt="$tmp/qt"
bin="$tmp/bin"
app="$build/torrent_builder_gui.app"
mkdir -p "$app/Contents/MacOS" "$bin" "$qt/bin" "$qt/share/qt/plugins/platforms" "$dist"

cat > "$build/torrent_builder" <<'STUB'
#!/bin/sh
# Only --version probes are expected; capture the exact path probed so a
# dropped assert_reports_version call (or a dropped --version in common.sh)
# fails instead of staying green. The reported version is path-aware via the
# mounted/extracted/staged knobs, mirroring TB_MOUNTED_PLIST for the plist.
if [ "${1:-}" != "--version" ]; then
    echo "unexpected CLI arguments: $*" >&2
    exit 1
fi
printf '%s\n' "$0" >> "${TB_CLI_CAPTURE:-/dev/null}"
ver="${TB_FAKE_CLI_VERSION:-1.0.0}"
case "$0" in
    *torrent-builder-mount.*)
        ver="${TB_MOUNTED_CLI_VERSION:-$ver}"
        ;;
    *torrent-builder-zip.*)
        if [ -n "${DYLD_LIBRARY_PATH:-}" ] || [ -n "${DYLD_FALLBACK_LIBRARY_PATH:-}" ] || [ -n "${DYLD_INSERT_LIBRARIES:-}" ]; then
            printf 'torrent_builder 0.0.0\n'
            exit 0
        fi
        ver="${TB_EXTRACTED_CLI_VERSION:-$ver}"
        ;;
    *torrent-builder-dmg.*)
        ver="${TB_STAGED_CLI_VERSION:-$ver}"
        ;;
esac
printf 'torrent_builder %s\n' "$ver"
STUB
cat > "$app/Contents/MacOS/torrent_builder_gui" <<'STUB'
#!/bin/sh
# --version is answered before the DYLD guards: the real GUI resolves it
# before creating the application, and the harness sets DYLD_* on every run.
if [ "${1:-}" = "--version" ]; then
    printf '%s %s\n' "$0" "$*" >> "${TB_GUI_CAPTURE:-/dev/null}"
    printf 'torrent-builder-gui %s\n' "${TB_FAKE_GUI_VERSION:-${TB_FAKE_CLI_VERSION:-1.0.0}}"
    exit 0
fi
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
if [ "${TB_GUI_SMOKE_FAIL:-0}" = 1 ]; then
    echo "gui-smoke-stub-fail" >&2
    exit 1
fi
printf '%s %s %s\n' "$0" "$*" "${QT_QPA_PLATFORM:-}" >> "${TB_GUI_CAPTURE:-/dev/null}"
exit 0
STUB
chmod +x "$build/torrent_builder" "$app/Contents/MacOS/torrent_builder_gui"
printf 'CFBundleShortVersionString=%s\n' "${TB_APP_VERSION:-1.0.0}" > "$app/Contents/Info.plist"
mkdir -p "$qt/plugins/platforms"
printf 'homebrew-layout\n' > "$qt/plugins/platforms/libqoffscreen.dylib"
printf 'sdk-layout\n' > "$qt/share/qt/plugins/platforms/libqoffscreen.dylib"
# A framework symlink tree like the tree macdeployqt deploys: the bundle copies in
# package.sh must preserve the symlinks instead of flattening them (BSD cp -R
# follows symlinks; cp -a keeps them).
mkdir -p "$app/Contents/Frameworks/QtCore.framework/Versions/A/Resources"
printf 'framework-resource\n' > "$app/Contents/Frameworks/QtCore.framework/Versions/A/Resources/resource.txt"
ln -s A "$app/Contents/Frameworks/QtCore.framework/Versions/Current"
ln -s Versions/Current/Resources "$app/Contents/Frameworks/QtCore.framework/Resources"

cat > "$bin/brew" <<'STUB'
#!/bin/sh
case "$1" in
    --prefix)
        # Normalized prefixes (no '..' segments): '$qt/../custom' deps would
        # lexically match both the no-argument `brew --prefix` prefix and the
        # qt prefix, hiding a HOMEBREW_PREFIX=qt mutant; sibling deps match
        # only the no-argument prefix.
        case "${2:-}" in
            qt) printf '%s\n' "$TB_QT_PREFIX" ;;
            openssl@3) printf '%s\n' "$(dirname "$TB_QT_PREFIX")/openssl" ;;
            *) printf '%s\n' "$(dirname "$TB_QT_PREFIX")" ;;
        esac
        ;;
esac
STUB
cat > "$bin/file" <<'STUB'
#!/bin/sh
# Target-aware: TB_FAKE_ARCH applies only to the CLI/GUI selected by
# TB_FAKE_ARCH_TARGET; every other target reports the host architecture, so
# deleting one assert_binary_arch call cannot hide behind the other.
target=""
for last; do :; done
target="${last:-}"
case "$target" in
    *.plist)
        if [ "${TB_FAKE_FILE_NONMACHO:-0}" = 1 ]; then
            echo "XML 1.0 document text"
            exit 0
        fi
        ;;
esac
arch="${TB_HOST_ARCH:-amd64}"
case "$target" in
    *torrent_builder_gui*)
        if [ "${TB_FAKE_ARCH_TARGET:-}" = "gui" ]; then
            arch="${TB_FAKE_ARCH:-$arch}"
        fi
        ;;
    */torrent_builder)
        if [ "${TB_FAKE_ARCH_TARGET:-}" = "cli" ]; then
            arch="${TB_FAKE_ARCH:-$arch}"
        fi
        ;;
esac
case "$arch" in
    arm64) echo "Mach-O 64-bit executable arm64" ;;
    universal) echo "Mach-O universal binary x86_64 arm64" ;;
    *) echo "Mach-O 64-bit executable x86_64" ;;
esac
STUB
cat > "$bin/strip" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_STRIP_CAPTURE:-/dev/null}"
printf 'strip %s\n' "$*" >> "${TB_ORDER_CAPTURE:-/dev/null}"
if [ "${TB_STRIP_FAIL:-0}" = 1 ]; then
    echo "strip-stub-fail" >&2
    exit 1
fi
case "${TB_STRIP_FAIL_STAGE:-}" in
    gui)
        case "$*" in *torrent-builder-app.*/torrent_builder_gui) echo "strip-stub-fail" >&2; exit 1 ;; esac ;;
    dmgcli)
        case "$*" in *torrent-builder-dmg.*/CLI/torrent_builder) echo "strip-stub-fail" >&2; exit 1 ;; esac ;;
    zipcli)
        case "$*" in *torrent-builder-cli.*/torrent_builder) echo "strip-stub-fail" >&2; exit 1 ;; esac ;;
esac
exit 0
STUB
cat > "$bin/otool" <<'STUB'
#!/bin/sh
target=""
mode=""
while [ $# -gt 0 ]; do
    case "$1" in
        -L) mode=L; shift ;;
        -l) mode=l; shift ;;
        *) target="$1"; shift ;;
    esac
done
if [ "$mode" != "L" ] && [ "$mode" != "l" ]; then
    echo "otool-stub: missing -L/-l mode" >&2
    exit 1
fi
if [ "${TB_OTOOL_FAIL:-0}" = 1 ] || { [ -n "${TB_OTOOL_FAIL_MODE:-}" ] && [ "${TB_OTOOL_FAIL_MODE}" = "$mode" ]; }; then
    exit 1
fi
case "$target" in
    *.plist)
        if [ "${TB_FAKE_FILE_NONMACHO:-0}" = 1 ]; then
            echo "otool: not a Mach-O file" >&2
            exit 1
        fi
        ;;
esac
if [ "$mode" = l ]; then
    # Per-target fail knob for the rpath helper: TB_OTOOL_FAIL_MODE=l dies at
    # the first call, so a '|| true' on a later call would stay green.
    case "${TB_OTOOL_FAIL_L_TARGET:-}" in
        plugin) case "$target" in *PlugIns/platforms/libqcocoa.dylib) exit 1 ;; esac ;;
        offscreen) case "$target" in *libqoffscreen.dylib) exit 1 ;; esac ;;
        cli) case "$target" in *"/CLI/torrent_builder") exit 1 ;; esac ;;
        cli-lib) case "$target" in *"/CLI/lib/"*.dylib) exit 1 ;; esac ;;
        zip-cli) case "$target" in *torrent-builder-cli.*"/torrent_builder") exit 1 ;; esac ;;
        zip-lib) case "$target" in *torrent-builder-cli.*"/.torrent_builder/lib/"*.dylib) exit 1 ;; esac ;;
    esac
    printf '  cmd LC_RPATH\n  cmdsize 32\n'
    printf '  path @loader_path/../Frameworks (offset 12)\n'
    if [ "${TB_RPATH_HOMEBREW:-0}" = 1 ]; then
        printf '  cmd LC_RPATH\n  cmdsize 32\n'
        printf '  path %s (offset 12)\n' "${TB_RPATH_VALUE:-/opt/homebrew/lib}"
    fi
    exit 0
fi
# Per-target fail knob for the deps helper: TB_OTOOL_FAIL_MODE=L dies at
# the first call, so a '|| true' on a later check would stay green.
case "${TB_OTOOL_FAIL_U_TARGET:-}" in
    plugin) case "$target" in *PlugIns/platforms/libqcocoa.dylib) exit 1 ;; esac ;;
    offscreen) case "$target" in *libqoffscreen.dylib) exit 1 ;; esac ;;
    cli) case "$target" in *"/CLI/torrent_builder") exit 1 ;; esac ;;
    cli-lib) case "$target" in *"/CLI/lib/"*.dylib) exit 1 ;; esac ;;
    zip-cli) case "$target" in *torrent-builder-cli.*"/torrent_builder") exit 1 ;; esac ;;
    zip-lib) case "$target" in *torrent-builder-cli.*"/.torrent_builder/lib/"*.dylib) exit 1 ;; esac ;;
esac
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
    *PlugIns/platforms/libqcocoa.dylib)
        if [ "${TB_OTOOL_HOMEBREW_TARGET:-}" = "plugin" ]; then
            printf '\t%s\n' "${TB_OTOOL_HOMEBREW_PATH:-/opt/homebrew/lib/libtorrent.dylib} (compatibility version 2.0.0, current version 2.10.0)"
        fi
        ;;
    *"Torrent Builder.app/Contents/Frameworks/QtCore.framework/QtCore")
        if [ "${TB_OTOOL_HOMEBREW_TARGET:-}" = "app" ]; then
            printf '\t%s\n' "${TB_OTOOL_HOMEBREW_PATH:-/opt/homebrew/lib/libtorrent.dylib} (compatibility version 2.0.0, current version 2.10.0)"
        fi
        ;;
    *"/CLI/lib/"*.dylib)
        if [ "${TB_OTOOL_HOMEBREW_TARGET:-}" = "cli-lib" ]; then
            printf '\t%s\n' "${TB_OTOOL_HOMEBREW_PATH:-/opt/homebrew/lib/libtorrent.dylib} (compatibility version 2.0.0, current version 2.10.0)"
        fi
        ;;
    *torrent-builder-cli.*"/.torrent_builder/lib/"*.dylib)
        if [ "${TB_OTOOL_HOMEBREW_TARGET:-}" = "zip-lib" ]; then
            printf '\t%s\n' "${TB_OTOOL_HOMEBREW_PATH:-/opt/homebrew/lib/libtorrent.dylib} (compatibility version 2.0.0, current version 2.10.0)"
        fi
        ;;
    *torrent-builder-cli.*"/torrent_builder")
        if [ "${TB_OTOOL_HOMEBREW_TARGET:-}" = "zip-cli" ]; then
            printf '\t%s\n' "${TB_OTOOL_HOMEBREW_PATH:-/opt/homebrew/lib/libtorrent.dylib} (compatibility version 2.0.0, current version 2.10.0)"
        fi
        ;;
    *"/CLI/torrent_builder")
        if [ "${TB_OTOOL_HOMEBREW_TARGET:-}" = "cli" ]; then
            printf '\t%s\n' "${TB_OTOOL_HOMEBREW_PATH:-/opt/homebrew/lib/libtorrent.dylib} (compatibility version 2.0.0, current version 2.10.0)"
        fi
        ;;
    *torrent_builder_gui)
        if [ "${TB_OTOOL_HOMEBREW_TARGET:-}" = "gui" ]; then
            if [ "${TB_OTOOL_BREW_SECOND:-0}" = 1 ]; then
                printf '\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1356.0.0)\n'
            fi
            printf '\t%s\n' "${TB_OTOOL_HOMEBREW_PATH:-/opt/homebrew/lib/libtorrent.dylib} (compatibility version 2.0.0, current version 2.10.0)"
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
printf 'codesign %s\n' "$*" >> "${TB_ORDER_CAPTURE:-/dev/null}"
fail=0
if [ "${TB_CODESIGN_FAIL:-0}" = 1 ]; then
    fail=1
fi
# Per-stage fail knob: an all-calls failure aborts at the first codesign call, so a
# '|| true' added to a later sign/verify would stay green without this.
case "${TB_CODESIGN_FAIL_STAGE:-}" in
    dmgcli)
        case "$*" in *torrent-builder-dmg.*/CLI/torrent_builder*) fail=1 ;; esac ;;
    mounted)
        case "$*" in *torrent-builder-mount.*"Torrent Builder.app"*) fail=1 ;; esac ;;
    zipverify)
        case "$*" in *"--verify --strict"*torrent-builder-cli.*) fail=1 ;; esac ;;
    dmgapp)
        case "$*" in *"--force --deep --sign -"*torrent-builder-dmg.*"Torrent Builder.app") fail=1 ;; esac ;;
    dmgappverify)
        case "$*" in *"--verify --deep --strict"*torrent-builder-dmg.*"Torrent Builder.app") fail=1 ;; esac ;;
    zipsign)
        case "$*" in *"--force --sign -"*torrent-builder-cli.*) fail=1 ;; esac ;;
esac
if [ "$fail" = 1 ]; then
    echo "codesign-stub-fail" >&2
    exit 1
fi
exit 0
STUB
cat > "$bin/cmake" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_CMAKE_CAPTURE:-/dev/null}"
case "$*" in
    *--build*)
        if [ "${TB_FAKE_CMAKE_FAIL:-}" = "build" ]; then
            echo "cmake-build-stub-fail" >&2
            exit 1
        fi
        ;;
    *)
        if [ "${TB_FAKE_CMAKE_FAIL:-}" = "configure" ]; then
            echo "cmake-configure-stub-fail" >&2
            exit 1
        fi
        ;;
esac
exit 0
STUB
cat > "$bin/xattr" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_XATTR_CAPTURE:-/dev/null}"
printf 'xattr %s\n' "$*" >> "${TB_ORDER_CAPTURE:-/dev/null}"
if [ "${TB_XATTR_FAIL:-0}" = 1 ]; then
    echo "xattr-stub-fail" >&2
    exit 1
fi
exit 0
STUB
cat > "$bin/plutil" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_PLUTIL_CAPTURE:-/dev/null}"
# Exact-args stub: real plutil prints a quoted value (or nothing on stdout)
# for any other shape, so a dropped 'raw' or a changed '-o -' must fail here
# instead of silently printing the version through sed.
if [ "$#" -ne 6 ] || [ "$1" != "-extract" ] || [ "$2" != "CFBundleShortVersionString" ] || [ "$3" != "raw" ] || [ "$4" != "-o" ] || [ "$5" != "-" ]; then
    echo "plutil-stub: unexpected arguments: $*" >&2
    exit 1
fi
key="$2"
file="$6"
sed -n "s/^${key}=//p" "$file"
STUB
cat > "$bin/hdiutil" <<'STUB'
#!/bin/sh
set -e
cmd="$1"; shift
printf '%s %s\n' "$cmd" "$*" >> "${TB_HDIUTIL_CAPTURE:-/dev/null}"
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
        # File-backed like a real DMG: create writes one archive file that
        # attach extracts, so publish renames move files, not directories.
        ( cd "$src" && zip -qry "$dest" . )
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
        if [ "${TB_HDIUTIL_ATTACH_FAIL:-0}" = 1 ]; then
            echo "hdiutil-stub-attach-fail" >&2
            exit 1
        fi
        # Extract with python3 zipfile, not unzip: macOS unzip refuses the
        # absolute Applications symlink in the staged tree ('symlink error:
        # Permission denied', exit 2) and aborts the attach, while the
        # snippet recreates every entry including symlinks (absolute or not).
        python3 -c '
import os, sys, zipfile
src, dest = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(src) as z:
    for info in z.infolist():
        path = os.path.join(dest, info.filename)
        mode = info.external_attr >> 16
        parent = os.path.dirname(path)
        if info.is_dir():
            os.makedirs(path, exist_ok=True)
        elif (mode & 0o170000) == 0o120000:
            if parent:
                os.makedirs(parent, exist_ok=True)
            if os.path.lexists(path):
                os.unlink(path)
            os.symlink(z.read(info.filename).decode(), path)
        else:
            if parent:
                os.makedirs(parent, exist_ok=True)
            with z.open(info) as f, open(path, "wb") as out:
                out.write(f.read())
            os.chmod(path, (mode & 0o777) or 0o644)
    for info in z.infolist():
        if (info.external_attr >> 16 & 0o170000) == 0o120000 and not os.path.islink(os.path.join(dest, info.filename)):
            sys.exit("symlink not recreated: " + info.filename)
' "$dmg" "$mount"
        printf '%s\n' "$mount" >> "${TB_HDIUTIL_STATE:-/dev/null}"
        if [ -n "${TB_MOUNTED_PLIST:-}" ]; then
            printf 'CFBundleShortVersionString=%s\n' "$TB_MOUNTED_PLIST" \
                > "$mount/Torrent Builder.app/Contents/Info.plist"
        fi
        ;;
    detach)
        force=0
        detach_target=""
        for arg in "$@"; do
            case "$arg" in
                -force) force=1 ;;
                -*) ;;
                *) detach_target="$arg" ;;
            esac
        done
        attached=0
        if [ -n "${TB_HDIUTIL_STATE:-}" ] && [ -f "$TB_HDIUTIL_STATE" ] && grep -qxF -- "$detach_target" "$TB_HDIUTIL_STATE"; then
            attached=1
        fi
        if [ "$attached" != 1 ]; then exit 1; fi
        if [ "${TB_HDIUTIL_DETACH_FAIL_FORCE:-0}" = 1 ]; then exit 1; fi
        if [ "$force" != 1 ] && [ "${TB_HDIUTIL_DETACH_FAIL:-0}" = 1 ]; then exit 1; fi
        grep -vxF -- "$detach_target" "$TB_HDIUTIL_STATE" > "$TB_HDIUTIL_STATE.tmp" || true
        cat "$TB_HDIUTIL_STATE.tmp" > "$TB_HDIUTIL_STATE"
        rm -f "$TB_HDIUTIL_STATE.tmp"
        exit 0 ;;
esac
STUB
cat > "$bin/ditto" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_DITTO_CAPTURE:-/dev/null}"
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
if [ "${TB_OMIT_CLI_DYLIB:-0}" = 1 ]; then
    case "$dir" in
        */CLI/lib) exit 0 ;;
    esac
fi
: > "$dir/libtorrent-test.dylib"
STUB
real_mv="$(command -v mv)"
{
    printf '#!/bin/sh\n'
    printf 'printf "%%s\\n" "$*" >> "${TB_MV_CAPTURE:-/dev/null}"\n'
    printf 'for last; do :; done\n'
    printf 'case "${TB_FAKE_MV_MODE:-}" in\n'
    printf '    all) exit 1 ;;\n'
    printf '    final) case "$last" in *"/.publish."*) ;; *) exit 1 ;; esac ;;\n'
    printf '    finalzip) case "$last" in *"/.publish."*) ;; *.zip) exit 1 ;; *) ;; esac ;;\n'
    printf 'esac\n'
    printf 'exec %s "$@"\n' "$real_mv"
} > "$bin/mv"
# Capture wrapper for cp: the bundle copies must keep symlinks (cp -a), which
# BSD cp -R does not; on GNU hosts cp -R also preserves them, so only the
# recorded flags distinguish the two flag forms (`-a` vs `-R`) there.
real_cp="$(command -v cp)"
{
    printf '#!/bin/sh\n'
    printf 'printf "%%s\\n" "$*" >> "${TB_CP_CAPTURE:-/dev/null}"\n'
    printf 'exec %s "$@"\n' "$real_cp"
} > "$bin/cp"
chmod +x "$bin"/* "$qt/bin/macdeployqt"

# Strip-less PATH farm: every stub except strip, plus the host tools the
# packager needs, so `command -v strip` is false for that run only. `cp` is
# deliberately absent from the host list: the capture wrapper stub (which
# execs the real cp by absolute path) must survive into the farm.
mkdir -p "$tmp/nostrip-bin"
for stub_file in "$bin"/*; do
    if [ "$(basename "$stub_file")" != "strip" ]; then
        ln -s "$stub_file" "$tmp/nostrip-bin/"
    fi
done
for host_tool in bash env dirname uname grep sed awk find mktemp rm rmdir mkdir ln cat ls basename zip unzip python3 head cut sort tr wc; do
    host_tool_path="$(command -v "$host_tool" || true)"
    if [ -n "$host_tool_path" ]; then
        ln -sf "$host_tool_path" "$tmp/nostrip-bin/$host_tool"
    fi
done

run_packager() {
    local expected="$1" description="$2"
    shift 2
    local version="${TB_TEST_VERSION:-1.0.0}"
    local dist_dir="${TB_TEST_DIST:-$dist}"
    local out rc
    rm -f "$tmp/install-name.done" "$tmp/hdiutil.attached"
    # --no-build fixture: a Release cache by default (TB_FAKE_BUILD_TYPE with
    # '-' semantics so an explicit empty value stays empty); 'none' removes
    # the cache entirely for the missing-cache case.
    if [ "${TB_FAKE_BUILD_TYPE-Release}" = "none" ]; then
        rm -f "$build/CMakeCache.txt"
    else
        printf 'CMAKE_BUILD_TYPE:STRING=%s\n' "${TB_FAKE_BUILD_TYPE-Release}" > "$build/CMakeCache.txt"
    fi
    local build_flag="--no-build"
    if [ "${TB_TEST_DO_BUILD:-0}" = 1 ]; then
        build_flag=""
    fi
    # Fresh packager TMPDIR per run so leaked staging dirs are attributable.
    # TB_TEST_REL_TMPDIR=1 uses a relative TMPDIR instead (resolved under the
    # repo root, where common.sh changes directory) to pin relative staging.
    local packager_tmpdir="$tmp/packager-tmp"
    local leak_dir="$tmp/packager-tmp"
    if [ "${TB_TEST_REL_TMPDIR:-0}" = 1 ]; then
        packager_tmpdir="tb-rel-tmp"
        leak_dir="$packager_root/tb-rel-tmp"
    fi
    rm -rf "$leak_dir"
    mkdir -p "$leak_dir"
    set +e
    # The DYLD_INSERT_LIBRARIES sentinel below must name an existing,
    # harmless dylib: dyld aborts every child process when the inserted
    # library cannot be loaded.
    local packager_path="$bin:$PATH"
    if [ "${TB_TEST_STRIP_MISSING:-0}" = 1 ]; then
        packager_path="$tmp/nostrip-bin"
    fi
    out="$(PATH="$packager_path" \
        TMPDIR="$packager_tmpdir" \
        TB_QT_PREFIX="$qt" \
        TB_FAKE_ARCH="${TB_FAKE_ARCH:-$host_arch}" \
        TB_FAKE_ARCH_TARGET="${TB_FAKE_ARCH_TARGET:-}" \
        TB_HOST_ARCH="$host_arch" \
        TB_FAKE_CLI_VERSION="${TB_FAKE_CLI_VERSION:-1.0.0}" \
        TB_FAKE_GUI_VERSION="${TB_FAKE_GUI_VERSION:-}" \
        TB_MOUNTED_CLI_VERSION="${TB_MOUNTED_CLI_VERSION:-}" \
        TB_EXTRACTED_CLI_VERSION="${TB_EXTRACTED_CLI_VERSION:-}" \
        TB_STAGED_CLI_VERSION="${TB_STAGED_CLI_VERSION:-}" \
        TB_CLI_CAPTURE="$tmp/cli.args" \
        TB_CMAKE_CAPTURE="$tmp/cmake.args" \
        TB_FAKE_CMAKE_FAIL="${TB_FAKE_CMAKE_FAIL:-}" \
        TB_CODESIGN_FAIL="${TB_CODESIGN_FAIL:-0}" \
        TB_CODESIGN_FAIL_STAGE="${TB_CODESIGN_FAIL_STAGE:-}" \
        TB_XATTR_CAPTURE="$tmp/xattr.args" \
        TB_XATTR_FAIL="${TB_XATTR_FAIL:-0}" \
        TB_PLUTIL_CAPTURE="$tmp/plutil.args" \
        TB_CP_CAPTURE="$tmp/cp.args" \
        TB_HDIUTIL_DETACH_FAIL="${TB_HDIUTIL_DETACH_FAIL:-0}" \
        TB_HDIUTIL_DETACH_FAIL_FORCE="${TB_HDIUTIL_DETACH_FAIL_FORCE:-0}" \
        TB_OMIT_CLI_DYLIB="${TB_OMIT_CLI_DYLIB:-0}" \
        TB_OTOOL_BREW_SECOND="${TB_OTOOL_BREW_SECOND:-0}" \
        TB_MV_CAPTURE="$tmp/mv.args" \
        TB_FAKE_MV_MODE="${TB_FAKE_MV_MODE:-}" \
        TB_OTOOL_HOMEBREW_TARGET="${TB_OTOOL_HOMEBREW_TARGET:-}" \
        TB_OTOOL_HOMEBREW_PATH="${TB_OTOOL_HOMEBREW_PATH:-}" \
        TB_DITTO_OMIT_HIDDEN="${TB_DITTO_OMIT_HIDDEN:-0}" \
        TB_DITTO_LIST_ONLY="${TB_DITTO_LIST_ONLY:-0}" \
        TB_INSTALL_NAME_CAPTURE="$tmp/install-name.args" \
        TB_INSTALL_NAME_DONE="$tmp/install-name.done" \
        TB_GUI_CAPTURE="$tmp/gui.args" \
        TB_OTOOL_FAIL="${TB_OTOOL_FAIL:-0}" \
        TB_OTOOL_FAIL_MODE="${TB_OTOOL_FAIL_MODE:-}" \
        TB_FAKE_FILE_NONMACHO="${TB_FAKE_FILE_NONMACHO:-0}" \
        TB_STRIP_CAPTURE="$tmp/strip.args" \
        TB_STRIP_FAIL="${TB_STRIP_FAIL:-0}" \
        TB_STRIP_FAIL_STAGE="${TB_STRIP_FAIL_STAGE:-}" \
        TB_OTOOL_FAIL_L_TARGET="${TB_OTOOL_FAIL_L_TARGET:-}" \
        TB_OTOOL_FAIL_U_TARGET="${TB_OTOOL_FAIL_U_TARGET:-}" \
        TB_GUI_SMOKE_FAIL="${TB_GUI_SMOKE_FAIL:-0}" \
        TB_HDIUTIL_ATTACH_FAIL="${TB_HDIUTIL_ATTACH_FAIL:-0}" \
        TB_HDIUTIL_STATE="$tmp/hdiutil.attached" \
        TB_ORDER_CAPTURE="$tmp/order.args" \
        TB_DITTO_CAPTURE="$tmp/ditto.args" \
        TB_RPATH_HOMEBREW="${TB_RPATH_HOMEBREW:-0}" \
        TB_RPATH_VALUE="${TB_RPATH_VALUE:-}" \
        TB_OFFSCREEN_DEP="${TB_OFFSCREEN_DEP:-}" \
        TB_OFFSCREEN_DEP2="${TB_OFFSCREEN_DEP2:-}" \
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
        "$script" --version "$version" --arch "$host_arch" $build_flag \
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
    local pub_leaked=""
    if [ -d "$dist_dir" ]; then
        pub_leaked="$(find "$dist_dir" -maxdepth 1 -type d -name '.publish.*' | head -1)"
    fi
    if [ -n "$pub_leaked" ]; then
        echo "FAIL: $description: publish staging leaked: $pub_leaked" >&2
        exit 1
    fi
    local tmp_leaked=""
    if [ "${TB_EXPECT_MOUNT_LEAK:-0}" = 1 ]; then
        tmp_leaked="$(find "$leak_dir" -maxdepth 1 -type d -name 'torrent-builder-*' ! -name 'torrent-builder-mount.*' | head -1)"
    else
        tmp_leaked="$(find "$leak_dir" -maxdepth 1 -type d -name 'torrent-builder-*' | head -1)"
    fi
    if [ -n "$tmp_leaked" ]; then
        echo "FAIL: $description: temp staging leaked: $tmp_leaked" >&2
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
if grep -E -- '-change ' "$tmp/install-name.args" | grep -vqE -- 'PlugIns/platforms/libqoffscreen\.dylib$'; then
    echo "FAIL: an install_name_tool -change did not target the offscreen plugin" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '^-change @rpath/libQt6Core\.framework/Versions/A/Qt6Core @executable_path/\.\./Frameworks/libQt6Core\.framework/Versions/A/Qt6Core .*/PlugIns/platforms/libqoffscreen\.dylib$' "$tmp/install-name.args"; then
    echo "FAIL: the offscreen -change did not carry the exact old/new/target triple" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '^-cr .*/torrent-builder-dmg\.[^ ]*/Torrent Builder\.app$' "$tmp/xattr.args"; then
    echo "FAIL: xattr -cr did not target the staged app before signing" >&2
    cat "$tmp/xattr.args" >&2 || true
    exit 1
fi
if grep -qF -- "-cr $app" "$tmp/xattr.args"; then
    echo "FAIL: xattr targeted the build-tree app instead of the staged copy" >&2
    cat "$tmp/xattr.args" >&2 || true
    exit 1
fi
plutil_calls="$(wc -l < "$tmp/plutil.args" | tr -d ' ')"
if [ "$plutil_calls" -ne 2 ]; then
    echo "FAIL: expected exactly two plutil probes (build app + mounted app), saw $plutil_calls" >&2
    cat "$tmp/plutil.args" >&2 || true
    exit 1
fi
for plutil_expected in \
    '^-extract CFBundleShortVersionString raw -o - .*/build/torrent_builder_gui\.app/Contents/Info\.plist$' \
    '^-extract CFBundleShortVersionString raw -o - .*/torrent-builder-mount\.[^ ]*/Torrent Builder\.app/Contents/Info\.plist$'
do
    if ! grep -qE -- "$plutil_expected" "$tmp/plutil.args"; then
        echo "FAIL: plutil was not invoked with the exact extract args: $plutil_expected" >&2
        cat "$tmp/plutil.args" >&2 || true
        exit 1
    fi
done
if ! grep -qE -- "^-a $build/torrent_builder_gui\\.app .*/torrent-builder-app\\.[^ ]*/Torrent Builder\\.app\$" "$tmp/cp.args"; then
    echo "FAIL: the app staging copy did not preserve symlinks (cp -a)" >&2
    cat "$tmp/cp.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '^-a .*/torrent-builder-app\.[^ ]*/Torrent Builder\.app .*/torrent-builder-dmg\.[^ ]*/Torrent Builder\.app$' "$tmp/cp.args"; then
    echo "FAIL: the DMG staging copy did not preserve symlinks (cp -a)" >&2
    cat "$tmp/cp.args" >&2 || true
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
# Per-target invocation assertions: flag substrings alone stay green when a
# single codesign/macdeployqt/dylibbundler call is deleted or retargeted, so
# each stage is pinned by its exact path (temp prefixes distinguish the
# staged-app/staged/mounted/zip copies of the same binary).
if ! grep -qE -- '--force --deep --sign - .*/torrent-builder-dmg\.[^ ]*/Torrent Builder\.app$' "$tmp/codesign.args"; then
    echo "FAIL: staged app deep codesign sign missing" >&2
    cat "$tmp/codesign.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '--force --sign - .*/torrent-builder-dmg\.[^ ]*/CLI/torrent_builder .*/torrent-builder-dmg\.[^ ]*/CLI/lib/libtorrent-test\.dylib$' "$tmp/codesign.args"; then
    echo "FAIL: staged CLI codesign sign missing" >&2
    cat "$tmp/codesign.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '--verify --deep --strict .*/torrent-builder-dmg\.[^ ]*/Torrent Builder\.app$' "$tmp/codesign.args"; then
    echo "FAIL: staged app codesign verify missing" >&2
    cat "$tmp/codesign.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '--verify --deep --strict .*/torrent-builder-mount\.[^ ]*/Torrent Builder\.app$' "$tmp/codesign.args"; then
    echo "FAIL: mounted app codesign verify missing" >&2
    cat "$tmp/codesign.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '--force --sign - .*/torrent-builder-cli\.[^ ]*/torrent_builder .*/torrent-builder-cli\.[^ ]*/\.torrent_builder/lib/libtorrent-test\.dylib$' "$tmp/codesign.args"; then
    echo "FAIL: zip-stage CLI codesign sign missing" >&2
    cat "$tmp/codesign.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '--verify --strict .*/torrent-builder-cli\.[^ ]*/torrent_builder$' "$tmp/codesign.args"; then
    echo "FAIL: zip-stage CLI codesign verify missing" >&2
    cat "$tmp/codesign.args" >&2 || true
    exit 1
fi
for strip_expected in \
    '/torrent-builder-app\.[^ ]*/Torrent Builder\.app/Contents/MacOS/torrent_builder_gui$' \
    '/torrent-builder-dmg\.[^ ]*/CLI/torrent_builder$' \
    '/torrent-builder-cli\.[^ ]*/torrent_builder$'
do
    if ! grep -qE -- "^-x .*${strip_expected}" "$tmp/strip.args"; then
        echo "FAIL: strip -x did not target: $strip_expected" >&2
        cat "$tmp/strip.args" >&2 || true
        exit 1
    fi
done
strip_first="$(grep -n '^strip ' "$tmp/order.args" | head -1 | cut -d: -f1)"
codesign_first="$(grep -n '^codesign ' "$tmp/order.args" | head -1 | cut -d: -f1)"
if [ -z "$strip_first" ] || [ -z "$codesign_first" ] || [ "$strip_first" -ge "$codesign_first" ]; then
    echo "FAIL: strip must run before the first codesign (invalidated signatures are re-signed)" >&2
    cat "$tmp/order.args" >&2 || true
    exit 1
fi
for order_stage in dmg cli; do
    if [ "$order_stage" = dmg ]; then
        stage_strip_re='^strip -x .*/torrent-builder-dmg\.[^ ]*/CLI/torrent_builder$'
        stage_sign_re='^codesign --force --sign - .*/torrent-builder-dmg\.[^ ]*/CLI/torrent_builder '
    else
        stage_strip_re='^strip -x .*/torrent-builder-cli\.[^ ]*/torrent_builder$'
        stage_sign_re='^codesign --force --sign - .*/torrent-builder-cli\.[^ ]*/torrent_builder '
    fi
    stage_strip_ln="$(grep -nE -- "$stage_strip_re" "$tmp/order.args" | head -1 | cut -d: -f1)"
    stage_sign_ln="$(grep -nE -- "$stage_sign_re" "$tmp/order.args" | head -1 | cut -d: -f1)"
    if [ -z "$stage_strip_ln" ] || [ -z "$stage_sign_ln" ] || [ "$stage_strip_ln" -ge "$stage_sign_ln" ]; then
        echo "FAIL: the $order_stage-stage CLI strip must run before its own codesign sign" >&2
        cat "$tmp/order.args" >&2 || true
        exit 1
    fi
done
xattr_ln="$(grep -n '^xattr -cr ' "$tmp/order.args" | head -1 | cut -d: -f1)"
if [ -z "$xattr_ln" ] || [ -z "$codesign_first" ] || [ "$xattr_ln" -ge "$codesign_first" ]; then
    echo "FAIL: xattr -cr must run before the first codesign (clear ids before signing)" >&2
    cat "$tmp/order.args" >&2 || true
    exit 1
fi
for sign_verify_stage in dmgapp zipcli; do
    if [ "$sign_verify_stage" = dmgapp ]; then
        sign_re='^codesign --force --deep --sign - .*/torrent-builder-dmg\.[^ ]*/Torrent Builder\.app$'
        verify_re='^codesign --verify --deep --strict .*/torrent-builder-dmg\.[^ ]*/Torrent Builder\.app$'
    else
        sign_re='^codesign --force --sign - .*/torrent-builder-cli\.[^ ]*/torrent_builder '
        verify_re='^codesign --verify --strict .*/torrent-builder-cli\.[^ ]*/torrent_builder$'
    fi
    sign_ln="$(grep -nE -- "$sign_re" "$tmp/order.args" | head -1 | cut -d: -f1)"
    verify_ln="$(grep -nE -- "$verify_re" "$tmp/order.args" | head -1 | cut -d: -f1)"
    if [ -z "$sign_ln" ] || [ -z "$verify_ln" ] || [ "$sign_ln" -ge "$verify_ln" ]; then
        echo "FAIL: the $sign_verify_stage-stage codesign sign must run before its verify" >&2
        cat "$tmp/order.args" >&2 || true
        exit 1
    fi
done
if grep -qF -- "$build/torrent_builder" "$tmp/strip.args" || grep -qF -- "-x $app/" "$tmp/strip.args"; then
    echo "FAIL: strip targeted a build-tree binary (build tree must stay pristine)" >&2
    cat "$tmp/strip.args" >&2 || true
    exit 1
fi
if grep -qF -- "--force --sign - $build/" "$tmp/codesign.args" || grep -qF -- "--verify --strict $build/" "$tmp/codesign.args"; then
    echo "FAIL: codesign targeted a build-tree binary (build tree must stay pristine)" >&2
    cat "$tmp/codesign.args" >&2 || true
    exit 1
fi
if grep -qF -- "$app -" "$tmp/macdeployqt.args" || grep -qF -- "-x $app/" "$tmp/dylibbundler.args"; then
    echo "FAIL: deploy targeted the build-tree app instead of the staged copy" >&2
    exit 1
fi
if ! grep -qE -- '-c -k \. .*/torrent-builder-zipout\.[^ ]*/torrent_builder_[^ ]*\.zip$' "$tmp/ditto.args"; then
    echo "FAIL: ditto create was not invoked as -c -k into the temp zip" >&2
    cat "$tmp/ditto.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '-x -k .*/torrent-builder-zipout\.[^ ]*/torrent_builder_[^ ]*\.zip .*/torrent-builder-zip\.[^ ]*$' "$tmp/ditto.args"; then
    echo "FAIL: ditto extract was not invoked as -x -k from the temp zip" >&2
    cat "$tmp/ditto.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '/torrent-builder-app\.[^ ]*/Torrent Builder\.app -always-overwrite -no-translations$' "$tmp/macdeployqt.args"; then
    echo "FAIL: macdeployqt was not invoked with the exact app path and flags" >&2
    cat "$tmp/macdeployqt.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '-of -cd -b -x .*/torrent-builder-app\.[^ ]*/Torrent Builder\.app/Contents/MacOS/torrent_builder_gui -d .*/torrent-builder-app\.[^ ]*/Torrent Builder\.app/Contents/Frameworks -p @executable_path/\.\./Frameworks/$' "$tmp/dylibbundler.args"; then
    echo "FAIL: app dylibbundler did not target the GUI with the bundle prefix" >&2
    cat "$tmp/dylibbundler.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '-of -cd -b -x .*/torrent-builder-dmg\.[^ ]*/CLI/torrent_builder -d .*/torrent-builder-dmg\.[^ ]*/CLI/lib -p @executable_path/lib/$' "$tmp/dylibbundler.args"; then
    echo "FAIL: staged CLI dylibbundler invocation missing" >&2
    cat "$tmp/dylibbundler.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '-of -cd -b -x .*/torrent-builder-cli\.[^ ]*/torrent_builder -d .*/torrent-builder-cli\.[^ ]*/\.torrent_builder/lib -p @executable_path/\.torrent_builder/lib/$' "$tmp/dylibbundler.args"; then
    echo "FAIL: zip-stage dylibbundler invocation missing" >&2
    cat "$tmp/dylibbundler.args" >&2 || true
    exit 1
fi
for cli_probe in \
    '/build/torrent_builder$' \
    '/torrent-builder-dmg\.[^/]*/CLI/torrent_builder$' \
    '/torrent-builder-mount\.[^/]*/CLI/torrent_builder$' \
    '/torrent-builder-zip\.[^/]*/torrent_builder$'
do
    if ! grep -qE -- "$cli_probe" "$tmp/cli.args"; then
        echo "FAIL: CLI --version was not probed at: $cli_probe" >&2
        cat "$tmp/cli.args" >&2 || true
        exit 1
    fi
done
if ! grep -qE -- '/torrent-builder-mount\.[^/]*/Torrent Builder\.app/Contents/MacOS/torrent_builder_gui --smoke-test offscreen' "$tmp/gui.args"; then
    echo "FAIL: the mounted DMG GUI was not smoke-tested" >&2
    cat "$tmp/gui.args" >&2 || true
    exit 1
fi
if [ -s "$tmp/hdiutil.attached" ]; then
    echo "FAIL: the hdiutil stub attachment state was not emptied by the detach" >&2
    cat "$tmp/hdiutil.attached" >&2 || true
    exit 1
fi
if "$bin/otool" "$build/torrent_builder" >/dev/null 2>&1; then
    echo "FAIL: the otool stub accepted a call without -L/-l mode" >&2
    exit 1
fi
if TB_HDIUTIL_STATE="$tmp/hdiutil.attached" "$bin/hdiutil" detach "$tmp/never-attached" >/dev/null 2>&1; then
    echo "FAIL: the hdiutil stub detach succeeded for a never-attached mountpoint" >&2
    exit 1
fi
if ! grep -qE -- 'detach .*/torrent-builder-mount\.[^ ]*$' "$tmp/hdiutil.args"; then
    echo "FAIL: the DMG mount was not detached by its mount path" >&2
    cat "$tmp/hdiutil.args" >&2 || true
    exit 1
fi
if ! grep -qE -- 'verify .*/torrent-builder-dmgout\.[^ ]*/torrent_builder_[^ ]*\.dmg$' "$tmp/hdiutil.args"; then
    echo "FAIL: hdiutil verify was not run on the temp DMG" >&2
    cat "$tmp/hdiutil.args" >&2 || true
    exit 1
fi
if ! grep -qF -- '--smoke-test offscreen' "$tmp/gui.args"; then
    echo "FAIL: the packaged GUI was not smoke-tested with the offscreen platform" >&2
    cat "$tmp/gui.args" >&2 || true
    exit 1
fi
if ! unzip -l "$dmg" "Torrent Builder.app/Contents/Frameworks/libtorrent-test.dylib" >/dev/null 2>&1; then
    echo "FAIL: the DMG app does not carry its bundled dylibs" >&2
    unzip -l "$dmg" >&2 || true
    exit 1
fi
if ! unzip -l "$dmg" "CLI/lib/libtorrent-test.dylib" >/dev/null 2>&1; then
    echo "FAIL: the DMG CLI does not carry its bundled dylibs under CLI/lib" >&2
    unzip -l "$dmg" >&2 || true
    exit 1
fi
if ! python3 -c '
import sys, zipfile
mode = zipfile.ZipFile(sys.argv[1]).getinfo(sys.argv[2]).external_attr >> 16
sys.exit(0 if (mode & 0o170000) == 0o120000 else 1)
' "$dmg" "Torrent Builder.app/Contents/Frameworks/QtCore.framework/Resources"; then
    echo "FAIL: the DMG framework Resources symlink was flattened into a regular file" >&2
    exit 1
fi
if ! python3 -c '
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
info = z.getinfo(sys.argv[2])
mode = info.external_attr >> 16
ok = (mode & 0o170000) == 0o120000 and z.read(sys.argv[2]).decode() == "/Applications"
sys.exit(0 if ok else 1)
' "$dmg" "Applications"; then
    echo "FAIL: the DMG Applications entry is not a symlink to /Applications" >&2
    exit 1
fi
if ! unzip -l "$dmg" "Torrent Builder.app/Contents/PlugIns/platforms/libqoffscreen.dylib" >/dev/null 2>&1; then
    echo "FAIL: the DMG app does not carry the offscreen platform plugin" >&2
    unzip -l "$dmg" >&2 || true
    exit 1
fi
if [ "$(unzip -p "$dmg" "Torrent Builder.app/Contents/PlugIns/platforms/libqoffscreen.dylib" 2>/dev/null)" != "sdk-layout" ]; then
    echo "FAIL: the DMG offscreen plugin did not come from the share/qt layout" >&2
    exit 1
fi
for dmg_entry in README.md LICENSE Applications; do
    if ! unzip -l "$dmg" "$dmg_entry" >/dev/null 2>&1; then
        echo "FAIL: the DMG is missing $dmg_entry" >&2
        unzip -l "$dmg" >&2 || true
        exit 1
    fi
done
if [ -s "$tmp/cmake.args" ]; then
    echo "FAIL: a --no-build run must not invoke cmake" >&2
    cat "$tmp/cmake.args" >&2 || true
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

TB_TEST_VERSION=1.0.0-rc1+build TB_FAKE_CLI_VERSION=1.0.0-rc1+build \
    run_packager 0 "packages a prerelease+build version"
for asset in \
    "$dist/torrent_builder_1.0.0-rc1+build_macos_${host_arch}.dmg" \
    "$dist/torrent_builder_1.0.0-rc1+build_macos_${host_arch}.zip"
do
    if [ ! -e "$asset" ]; then
        echo "FAIL: missing prerelease+build asset: $asset" >&2
        exit 1
    fi
done
echo "PASS: prerelease+build assets keep the raw tag version and the plist matches the base version"

mkdir -p "$tmp/dist-hidden"
printf 'sentinel-dmg' > "$tmp/dist-hidden/torrent_builder_1.0.0_macos_${host_arch}.dmg"
printf 'sentinel-zip' > "$tmp/dist-hidden/torrent_builder_1.0.0_macos_${host_arch}.zip"
TB_DITTO_OMIT_HIDDEN=1 TB_TEST_DIST="$tmp/dist-hidden" EXPECT_MSG="does not contain the .torrent_builder/lib dylibs" \
    run_packager 1 "rejects an archive without the bundled dylibs"
if [ "$(cat "$tmp/dist-hidden/torrent_builder_1.0.0_macos_${host_arch}.dmg")" != sentinel-dmg ] || [ "$(cat "$tmp/dist-hidden/torrent_builder_1.0.0_macos_${host_arch}.zip")" != sentinel-zip ]; then
    echo "FAIL: a failed archive check must not publish or replace the final assets" >&2
    ls -la "$tmp/dist-hidden" >&2 || true
    exit 1
fi

TB_OTOOL_FAIL=1 EXPECT_MSG="otool failed to inspect" TB_TEST_DIST="$tmp/dist-otool" \
    run_packager 1 "rejects an otool failure"

TB_OTOOL_FAIL_MODE=l EXPECT_MSG="otool failed to inspect" TB_TEST_DIST="$tmp/dist-otool-l" \
    run_packager 1 "rejects an otool -l failure in the rpath helper"

for otool_l_target in plugin offscreen cli cli-lib zip-cli zip-lib; do
    TB_OTOOL_FAIL_L_TARGET="$otool_l_target" EXPECT_MSG="otool failed to inspect" TB_TEST_DIST="$tmp/dist-otool-l-$otool_l_target" \
        run_packager 1 "rejects an otool -l failure on the $otool_l_target target"
done

for otool_u_target in plugin offscreen cli cli-lib zip-cli zip-lib; do
    TB_OTOOL_FAIL_U_TARGET="$otool_u_target" EXPECT_MSG="otool failed to inspect" TB_TEST_DIST="$tmp/dist-otool-U-$otool_u_target" \
        run_packager 1 "rejects an otool -L failure on the $otool_u_target target"
done

TB_OTOOL_FAIL_MODE=L EXPECT_MSG="otool failed to inspect" TB_TEST_DIST="$tmp/dist-otool-L" \
    run_packager 1 "rejects an otool -L failure in the deps helper"

printf 'CFBundleShortVersionString=9.9.9\n' > "$app/Contents/Info.plist"
TB_MOUNTED_PLIST=1.0.0 EXPECT_MSG="reports version '9.9.9'" TB_TEST_DIST="$tmp/dist-stale-app" \
    run_packager 1 "rejects a stale app bundle version"
if [ -e "$tmp/dist-stale-app/torrent_builder_1.0.0_macos_${host_arch}.dmg" ]; then
    echo "FAIL: a stale app version still produced a DMG" >&2
    exit 1
fi
printf 'CFBundleShortVersionString=1.0.0\n' > "$app/Contents/Info.plist"

rm -f "$app/Contents/Info.plist"
TB_MOUNTED_PLIST=1.0.0 EXPECT_MSG="could not read CFBundleShortVersionString" TB_TEST_DIST="$tmp/dist-no-plist" \
    run_packager 1 "rejects an app bundle without a readable Info.plist"
if [ -e "$tmp/dist-no-plist/torrent_builder_1.0.0_macos_${host_arch}.dmg" ]; then
    echo "FAIL: a missing Info.plist still produced a DMG" >&2
    exit 1
fi
printf 'CFBundleShortVersionString=1.0.0\n' > "$app/Contents/Info.plist"

TB_FAKE_CLI_VERSION=9.9.9 EXPECT_MSG="reports 'torrent_builder 9.9.9'" \
    run_packager 1 "rejects a stale CLI version"

TB_FAKE_CLI_VERSION=11.0.0 EXPECT_MSG="reports 'torrent_builder 11.0.0'" \
    run_packager 1 "rejects a CLI version that merely ends with the expected version"

TB_FAKE_GUI_VERSION=9.9.9 EXPECT_MSG="reports 'torrent-builder-gui 9.9.9'" \
    run_packager 1 "rejects a stale GUI version"

TB_FAKE_ARCH="$wrong_arch" TB_FAKE_ARCH_TARGET=cli EXPECT_MSG="is not an ${host_arch} binary" \
    TB_TEST_DIST="$tmp/dist-arch-cli" run_packager 1 "rejects a CLI with the wrong architecture"

TB_FAKE_ARCH="$wrong_arch" TB_FAKE_ARCH_TARGET=gui EXPECT_MSG="is not an ${host_arch} binary" \
    TB_TEST_DIST="$tmp/dist-arch-gui" run_packager 1 "rejects a GUI with the wrong architecture"

TB_FAKE_ARCH=universal TB_FAKE_ARCH_TARGET=cli EXPECT_MSG="is a universal binary" \
    TB_TEST_DIST="$tmp/dist-arch-universal" run_packager 1 "rejects a universal CLI binary"

TB_FAKE_BUILD_TYPE=Debug EXPECT_MSG="--no-build requires a Release build tree" \
    TB_TEST_DIST="$tmp/dist-debug" run_packager 1 "rejects a Debug build tree with --no-build"
if [ -e "$tmp/dist-debug/torrent_builder_1.0.0_macos_${host_arch}.dmg" ] || [ -e "$tmp/dist-debug/torrent_builder_1.0.0_macos_${host_arch}.zip" ]; then
    echo "FAIL: a Debug --no-build tree still published assets" >&2
    exit 1
fi

TB_FAKE_BUILD_TYPE=none EXPECT_MSG="--no-build requires a Release build tree" \
    TB_TEST_DIST="$tmp/dist-nocache" run_packager 1 "rejects a missing CMakeCache with --no-build"

TB_FAKE_BUILD_TYPE= EXPECT_MSG="--no-build requires a Release build tree" \
    TB_TEST_DIST="$tmp/dist-emptytype" run_packager 1 "rejects a build tree with no build type under --no-build"

TB_FAKE_BUILD_TYPE=ReleaseCandidate EXPECT_MSG="--no-build requires a Release build tree" \
    TB_TEST_DIST="$tmp/dist-rc" run_packager 1 "rejects a ReleaseCandidate build tree under --no-build"

TB_FAKE_BUILD_TYPE=release EXPECT_MSG="--no-build requires a Release build tree" \
    TB_TEST_DIST="$tmp/dist-lower" run_packager 1 "rejects a lowercase release build tree under --no-build"

TB_OMIT_COCOA=1 EXPECT_MSG="did not deploy the cocoa platform plugin" \
    TB_TEST_DIST="$tmp/dist-cocoa" run_packager 1 "rejects a bundle without the cocoa plugin"

TB_OMIT_QT_FRAMEWORKS=1 EXPECT_MSG="no Qt frameworks found in the app bundle" \
    TB_TEST_DIST="$tmp/dist-noqt" run_packager 1 "rejects a bundle without Qt frameworks"

TB_OMIT_CLI_DYLIB=1 EXPECT_MSG="no dylibs bundled for the CLI" \
    TB_TEST_DIST="$tmp/dist-no-cli-dylibs" run_packager 1 "rejects a staged CLI without bundled dylibs"

TB_OTOOL_HOMEBREW_TARGET=gui EXPECT_MSG="still references Homebrew paths" \
    TB_TEST_DIST="$tmp/dist-brew" run_packager 1 "rejects a bundle with Homebrew references"

TB_OTOOL_HOMEBREW_TARGET=gui TB_OTOOL_BREW_SECOND=1 EXPECT_MSG="still references Homebrew paths" \
    TB_TEST_DIST="$tmp/dist-brew-second" run_packager 1 "rejects a GUI whose second dependency is a Homebrew path"

TB_OTOOL_HOMEBREW_TARGET=app EXPECT_MSG="still references Homebrew" \
    TB_TEST_DIST="$tmp/dist-brew-app" run_packager 1 "rejects an app-bundle binary with Homebrew references"

TB_OTOOL_HOMEBREW_TARGET=plugin EXPECT_MSG="still references Homebrew" \
    TB_TEST_DIST="$tmp/dist-brew-plugin" run_packager 1 "rejects a PlugIns binary with Homebrew references"

TB_FAKE_FILE_NONMACHO=1 TB_TEST_DIST="$tmp/dist-nonmacho" \
    run_packager 0 "skips non-Mach-O files in the app bundle"

TB_OTOOL_HOMEBREW_TARGET=gui TB_OTOOL_HOMEBREW_PATH=/usr/local/lib/libtorrent.dylib EXPECT_MSG="still references Homebrew" \
    TB_TEST_DIST="$tmp/dist-brew-usr" run_packager 1 "rejects a GUI with /usr/local Homebrew references"

TB_OTOOL_HOMEBREW_TARGET=cli EXPECT_MSG="still references Homebrew" TB_TEST_DIST="$tmp/dist-brew-cli" run_packager 1 "rejects a staged CLI with Homebrew references"

TB_OTOOL_HOMEBREW_TARGET=cli TB_OTOOL_HOMEBREW_PATH="$(dirname "$qt")/custom/lib/libtorrent.dylib" EXPECT_MSG="still references Homebrew" \
    TB_TEST_DIST="$tmp/dist-brew-cli-custom" run_packager 1 "rejects a staged CLI with custom-prefix Homebrew references"

TB_OTOOL_HOMEBREW_TARGET=cli-lib TB_OTOOL_HOMEBREW_PATH=/usr/local/lib/libtorrent.dylib EXPECT_MSG="still references Homebrew" \
    TB_TEST_DIST="$tmp/dist-brew-cli-lib" run_packager 1 "rejects a staged CLI dylib with Homebrew references"

TB_OTOOL_HOMEBREW_TARGET=zip-cli EXPECT_MSG="still references Homebrew" \
    TB_TEST_DIST="$tmp/dist-brew-zip-cli" run_packager 1 "rejects a zip-stage CLI with Homebrew references"

TB_OTOOL_HOMEBREW_TARGET=zip-lib TB_OTOOL_HOMEBREW_PATH=/usr/local/lib/libtorrent.dylib EXPECT_MSG="still references Homebrew" \
    TB_TEST_DIST="$tmp/dist-brew-zip-lib" run_packager 1 "rejects a zip-stage dylib with Homebrew references"

: > "$tmp/install-name.args"
TB_OFFSCREEN_DEP='@rpath/libQt6Widgets.framework/Versions/A/Qt6Widgets' TB_OFFSCREEN_DEP2='@rpath/libQt6Core.framework/Versions/A/Qt6Core' TB_TEST_DIST="$tmp/dist-two-deps" run_packager 0 "rewrites every offscreen dependency"
if ! grep -qF -- '@executable_path/../Frameworks/libQt6Widgets.framework/Versions/A/Qt6Widgets' "$tmp/install-name.args" || ! grep -qF -- '@executable_path/../Frameworks/libQt6Core.framework/Versions/A/Qt6Core' "$tmp/install-name.args"; then
    echo "FAIL: not every offscreen dependency was mapped to the bundle Frameworks" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi

: > "$tmp/install-name.args"
TB_OFFSCREEN_DEP='@rpath/libqoffscreen.dylib' TB_OFFSCREEN_DEP2='@rpath/libQt6Core.framework/Versions/A/Qt6Core' TB_TEST_DIST="$tmp/dist-own-id" run_packager 0 "never rewrites the offscreen plugin install id"
if grep -qF -- '-change @rpath/libqoffscreen.dylib' "$tmp/install-name.args"; then
    echo "FAIL: the offscreen plugin own install id was rewritten" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi
if ! grep -qF -- '@executable_path/../Frameworks/libQt6Core.framework/Versions/A/Qt6Core' "$tmp/install-name.args"; then
    echo "FAIL: a real offscreen dependency was not rewritten alongside the install id" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi

: > "$tmp/install-name.args"
TB_OFFSCREEN_DEP="$(dirname "$qt")/lib/QtCore.framework/Versions/A/QtCore" \
    TB_TEST_DIST="$tmp/dist-framework" run_packager 0 "maps a Homebrew framework dependency"
if ! grep -qE -- "^-change $(dirname "$qt")/lib/QtCore\\.framework/Versions/A/QtCore @executable_path/\\.\\./Frameworks/QtCore\\.framework/Versions/A/QtCore .*/PlugIns/platforms/libqoffscreen\\.dylib\$" "$tmp/install-name.args"; then
    echo "FAIL: the Homebrew framework dependency was not mapped to the bundle plugin with the exact -change triple" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi

: > "$tmp/install-name.args"
TB_OFFSCREEN_DEP="$(dirname "$qt")/lib/homebrew/opt/qt/lib/QtCore.framework/Versions/A/QtCore" \
    TB_TEST_DIST="$tmp/dist-framework-libprefix" run_packager 0 "maps a framework dependency under a lib-prefixed custom prefix"
if ! grep -qE -- "^-change $(dirname "$qt")/lib/homebrew/opt/qt/lib/QtCore\\.framework/Versions/A/QtCore @executable_path/\\.\\./Frameworks/QtCore\\.framework/Versions/A/QtCore .*/PlugIns/platforms/libqoffscreen\\.dylib\$" "$tmp/install-name.args"; then
    echo "FAIL: a framework dependency under a lib-prefixed prefix was not mapped from the last /lib/ segment" >&2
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
if ! grep -qE -- '-delete_rpath /opt/homebrew/lib .*/torrent-builder-cli\.[^ ]*/torrent_builder$' "$tmp/install-name.args"; then
    echo "FAIL: Homebrew LC_RPATH was not deleted from the zip-stage CLI specifically" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi

TB_RPATH_HOMEBREW=1 TB_RPATH_VALUE=/usr/local/lib TB_TEST_DIST="$tmp/dist-rpath-usr" run_packager 0 "deletes a /usr/local Homebrew LC_RPATH"
if ! grep -qF -- '-delete_rpath /usr/local/lib' "$tmp/install-name.args"; then
    echo "FAIL: the /usr/local Homebrew LC_RPATH was not deleted" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi

: > "$tmp/install-name.args"
TB_OFFSCREEN_DEP='/usr/local/lib/QtCore.framework/Versions/A/QtCore' \
    TB_TEST_DIST="$tmp/dist-framework-usr" run_packager 0 "maps a /usr/local framework dependency"
if ! grep -qE -- '^-change /usr/local/lib/QtCore\.framework/Versions/A/QtCore @executable_path/\.\./Frameworks/QtCore\.framework/Versions/A/QtCore .*/PlugIns/platforms/libqoffscreen\.dylib$' "$tmp/install-name.args"; then
    echo "FAIL: the /usr/local framework dependency was not mapped to the bundle plugin with the exact -change triple" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi

: > "$tmp/install-name.args"
TB_OFFSCREEN_DEP='/opt/homebrew/lib/QtCore.framework/Versions/A/QtCore' \
    TB_TEST_DIST="$tmp/dist-framework-opt" run_packager 0 "maps an /opt/homebrew framework dependency"
if ! grep -qE -- '^-change /opt/homebrew/lib/QtCore\.framework/Versions/A/QtCore @executable_path/\.\./Frameworks/QtCore\.framework/Versions/A/QtCore .*/PlugIns/platforms/libqoffscreen\.dylib$' "$tmp/install-name.args"; then
    echo "FAIL: the /opt/homebrew framework dependency was not mapped to the bundle plugin with the exact -change triple" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi

: > "$tmp/install-name.args"
TB_OFFSCREEN_DEP='/usr/lib/libQtCore.framework/Versions/A/QtCore' \
    TB_TEST_DIST="$tmp/dist-benign-usr" run_packager 0 "leaves a benign /usr/lib dependency untouched"
if grep -qE -- '^-change /usr/lib/' "$tmp/install-name.args"; then
    echo "FAIL: a benign /usr/lib dependency was rewritten as if it were Homebrew" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi

TB_RPATH_HOMEBREW=1 TB_RPATH_VALUE="$(dirname "$qt")/customlib" TB_TEST_DIST="$tmp/dist-rpath-custom" run_packager 0 "deletes a custom-prefix Homebrew LC_RPATH"
if ! grep -qF -- "-delete_rpath $(dirname "$qt")/customlib" "$tmp/install-name.args"; then
    echo "FAIL: the custom-prefix Homebrew LC_RPATH was not deleted" >&2
    cat "$tmp/install-name.args" >&2 || true
    exit 1
fi
if grep -qF -- '-delete_rpath @loader_path' "$tmp/install-name.args"; then
    echo "FAIL: a non-Homebrew LC_RPATH entry was deleted alongside the Homebrew one" >&2
    grep -F -- '-delete_rpath @loader_path' "$tmp/install-name.args" >&2 || true
    exit 1
fi

TB_OFFSCREEN_DEP="$(dirname "$qt")/lib/libssl.3.dylib" EXPECT_MSG="cannot map Homebrew dependency" \
    TB_TEST_DIST="$tmp/dist-unmappable" run_packager 1 "rejects an unmappable Homebrew dependency"

TB_OFFSCREEN_DEP='/opt/homebrew/lib/libqoffscreen.dylib' EXPECT_MSG="still references Homebrew paths" \
    TB_TEST_DIST="$tmp/dist-offscreen-brew" run_packager 1 "rejects an offscreen plugin still referencing Homebrew"

TB_DITTO_LIST_ONLY=1 EXPECT_MSG="the extracted self-update zip is missing .torrent_builder/lib dylibs" \
    TB_TEST_DIST="$tmp/dist-list-only" run_packager 1 "rejects an extraction without the bundled dylibs"

mv "$qt/share/qt/plugins/platforms/libqoffscreen.dylib" "$tmp/offscreen.bak"
mv "$qt/plugins/platforms/libqoffscreen.dylib" "$tmp/offscreen-plugins.bak"
EXPECT_MSG="offscreen platform plugin not found" TB_TEST_DIST="$tmp/dist-no-offscreen" \
    run_packager 1 "rejects a missing offscreen plugin"
mv "$tmp/offscreen.bak" "$qt/share/qt/plugins/platforms/libqoffscreen.dylib"
mv "$tmp/offscreen-plugins.bak" "$qt/plugins/platforms/libqoffscreen.dylib"

mkdir -p "$tmp/dist-mounted"
printf 'sentinel-dmg' > "$tmp/dist-mounted/torrent_builder_1.0.0_macos_${host_arch}.dmg"
printf 'sentinel-zip' > "$tmp/dist-mounted/torrent_builder_1.0.0_macos_${host_arch}.zip"
TB_MOUNTED_PLIST=9.9.9 EXPECT_MSG="reports version '9.9.9'" \
    TB_TEST_DIST="$tmp/dist-mounted" run_packager 1 "rejects a mounted app with a stale version"
if [ "$(cat "$tmp/dist-mounted/torrent_builder_1.0.0_macos_${host_arch}.dmg")" != sentinel-dmg ] || [ "$(cat "$tmp/dist-mounted/torrent_builder_1.0.0_macos_${host_arch}.zip")" != sentinel-zip ]; then
    echo "FAIL: a failed mounted smoke test must not publish or replace the final assets" >&2
    ls -la "$tmp/dist-mounted" >&2 || true
    exit 1
fi

TB_STAGED_CLI_VERSION=9.9.9 EXPECT_MSG="reports 'torrent_builder 9.9.9'" \
    TB_TEST_DIST="$tmp/dist-staged-cli" run_packager 1 "rejects a staged CLI with a stale version"
if [ -e "$tmp/dist-staged-cli/torrent_builder_1.0.0_macos_${host_arch}.dmg" ] || [ -e "$tmp/dist-staged-cli/torrent_builder_1.0.0_macos_${host_arch}.zip" ]; then
    echo "FAIL: a stale staged CLI still published assets" >&2
    exit 1
fi

TB_MOUNTED_CLI_VERSION=9.9.9 EXPECT_MSG="reports 'torrent_builder 9.9.9'" \
    TB_TEST_DIST="$tmp/dist-mounted-cli" run_packager 1 "rejects a mounted CLI with a stale version"
if [ -e "$tmp/dist-mounted-cli/torrent_builder_1.0.0_macos_${host_arch}.dmg" ] || [ -e "$tmp/dist-mounted-cli/torrent_builder_1.0.0_macos_${host_arch}.zip" ]; then
    echo "FAIL: a stale mounted CLI still published assets" >&2
    exit 1
fi

TB_EXTRACTED_CLI_VERSION=9.9.9 EXPECT_MSG="reports 'torrent_builder 9.9.9'" \
    TB_TEST_DIST="$tmp/dist-extracted-cli" run_packager 1 "rejects an extracted CLI with a stale version"
if [ -e "$tmp/dist-extracted-cli/torrent_builder_1.0.0_macos_${host_arch}.dmg" ] || [ -e "$tmp/dist-extracted-cli/torrent_builder_1.0.0_macos_${host_arch}.zip" ]; then
    echo "FAIL: a stale extracted CLI still published assets" >&2
    exit 1
fi

: > "$tmp/cmake.args"
TB_TEST_DO_BUILD=1 run_packager 0 "configures and builds through the cmake stub"
repo_root="$(dirname "$(dirname "$(dirname "$script")")")"
for cmake_flag in '-DCMAKE_BUILD_TYPE=Release' '-DTB_ENABLE_GUI=ON' '-DTB_REQUIRE_GUI=ON' '-DTORRENT_BUILDER_VERSION=1.0.0' '--parallel' '--target torrent_builder torrent_builder_gui'; do
    if ! grep -qF -- "$cmake_flag" "$tmp/cmake.args"; then
        echo "FAIL: the cmake stub did not record: $cmake_flag" >&2
        cat "$tmp/cmake.args" >&2
        exit 1
    fi
done
for cmake_exact in "-S $repo_root " "-B $build" "--build $build" "-DCMAKE_PREFIX_PATH=$qt" "-DOPENSSL_ROOT_DIR=$(dirname "$qt")/openssl"; do
    if ! grep -qF -- "$cmake_exact" "$tmp/cmake.args"; then
        echo "FAIL: the cmake stub did not record the exact invocation: $cmake_exact" >&2
        cat "$tmp/cmake.args" >&2
        exit 1
    fi
done
cmake_calls="$(wc -l < "$tmp/cmake.args" | tr -d ' ')"
if [ "$cmake_calls" -ne 2 ]; then
    echo "FAIL: expected exactly one configure and one build cmake invocation, saw $cmake_calls" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
fi
cmake_configure_ln="$(grep -n -- '-S ' "$tmp/cmake.args" | head -1 | cut -d: -f1)"
cmake_build_ln="$(grep -n -- '--build ' "$tmp/cmake.args" | head -1 | cut -d: -f1)"
if [ -z "$cmake_configure_ln" ] || [ -z "$cmake_build_ln" ] || [ "$cmake_configure_ln" -ge "$cmake_build_ln" ]; then
    echo "FAIL: the cmake configure invocation must precede the --build invocation" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
fi
TB_TEST_DO_BUILD=1 TB_FAKE_CMAKE_FAIL=configure \
    run_packager 1 "fails when cmake configure fails"
TB_TEST_DO_BUILD=1 TB_FAKE_CMAKE_FAIL=build \
    run_packager 1 "fails when cmake build fails"

TB_CODESIGN_FAIL=1 EXPECT_MSG="codesign-stub-fail" \
    TB_TEST_DIST="$tmp/dist-codesign-fail" run_packager 1 "fails when codesign fails"

TB_CODESIGN_FAIL_STAGE=dmgcli EXPECT_MSG="codesign-stub-fail" \
    TB_TEST_DIST="$tmp/dist-codesign-dmgcli" run_packager 1 "fails when the staged CLI codesign sign fails"

TB_CODESIGN_FAIL_STAGE=mounted EXPECT_MSG="codesign-stub-fail" \
    TB_TEST_DIST="$tmp/dist-codesign-mounted" run_packager 1 "fails when the mounted app codesign verify fails"

TB_CODESIGN_FAIL_STAGE=zipverify EXPECT_MSG="codesign-stub-fail" \
    TB_TEST_DIST="$tmp/dist-codesign-zipverify" run_packager 1 "fails when the zip CLI codesign verify fails"

TB_CODESIGN_FAIL_STAGE=dmgapp EXPECT_MSG="codesign-stub-fail" \
    TB_TEST_DIST="$tmp/dist-codesign-dmgapp" run_packager 1 "fails when the staged app codesign sign fails"

TB_CODESIGN_FAIL_STAGE=dmgappverify EXPECT_MSG="codesign-stub-fail" \
    TB_TEST_DIST="$tmp/dist-codesign-dmgappverify" run_packager 1 "fails when the staged app codesign verify fails"

TB_CODESIGN_FAIL_STAGE=zipsign EXPECT_MSG="codesign-stub-fail" \
    TB_TEST_DIST="$tmp/dist-codesign-zipsign" run_packager 1 "fails when the zip CLI codesign sign fails"

TB_XATTR_FAIL=1 TB_TEST_DIST="$tmp/dist-xattr-fail" \
    run_packager 0 "tolerates an xattr failure before signing"

: > "$tmp/hdiutil.args"
TB_HDIUTIL_DETACH_FAIL=1 TB_TEST_DIST="$tmp/dist-detach-force" \
    run_packager 0 "retries a busy detach with -force"
if ! grep -qE -- '^detach /' "$tmp/hdiutil.args"; then
    echo "FAIL: the plain detach was not attempted before the -force retry" >&2
    cat "$tmp/hdiutil.args" >&2 || true
    exit 1
fi
if ! grep -qE -- '^detach -force .*/torrent-builder-mount\.' "$tmp/hdiutil.args"; then
    echo "FAIL: a busy detach was not retried with -force" >&2
    cat "$tmp/hdiutil.args" >&2 || true
    exit 1
fi
detach_plain_ln="$(grep -nE -- '^detach /' "$tmp/hdiutil.args" | head -1 | cut -d: -f1)"
detach_force_ln="$(grep -nE -- '^detach -force ' "$tmp/hdiutil.args" | head -1 | cut -d: -f1)"
if [ -z "$detach_plain_ln" ] || [ -z "$detach_force_ln" ] || [ "$detach_plain_ln" -ge "$detach_force_ln" ]; then
    echo "FAIL: the plain detach must be attempted before the -force retry" >&2
    cat "$tmp/hdiutil.args" >&2 || true
    exit 1
fi

: > "$tmp/hdiutil.args"
TB_HDIUTIL_DETACH_FAIL=1 TB_HDIUTIL_DETACH_FAIL_FORCE=1 TB_EXPECT_MOUNT_LEAK=1 EXPECT_MSG="could not detach" TB_TEST_DIST="$tmp/dist-detach-fail" \
    run_packager 0 "leaves the mountpoint in place when detach keeps failing"
if ! grep -qE -- '^detach -force .*/torrent-builder-mount\.' "$tmp/hdiutil.args"; then
    echo "FAIL: the force detach retry was not attempted when detach keeps failing" >&2
    cat "$tmp/hdiutil.args" >&2 || true
    exit 1
fi
if ! find "$tmp/packager-tmp" -maxdepth 1 -type d -name 'torrent-builder-mount.*' | grep -q .; then
    echo "FAIL: the mountpoint was removed even though detach failed" >&2
    exit 1
fi

TB_HDIUTIL_ATTACH_FAIL=1 EXPECT_MSG="hdiutil-stub-attach-fail" TB_TEST_DIST="$tmp/dist-attach-fail" \
    run_packager 1 "cleans the mountpoint when hdiutil attach fails"

TB_GUI_SMOKE_FAIL=1 EXPECT_MSG="gui-smoke-stub-fail" TB_TEST_DIST="$tmp/dist-smoke-fail" \
    run_packager 1 "fails when the mounted GUI smoke test fails"

: > "$tmp/strip.args"
cp_before="$(wc -l < "$tmp/cp.args" | tr -d ' ')"
TB_TEST_STRIP_MISSING=1 TB_TEST_DIST="$tmp/dist-nostrip" run_packager 0 "packages without strip in PATH"
cp_after="$(wc -l < "$tmp/cp.args" | tr -d ' ')"
if [ "$cp_after" -le "$cp_before" ]; then
    echo "FAIL: the cp capture wrapper did not survive into the strip-less farm" >&2
    exit 1
fi
if [ -s "$tmp/strip.args" ]; then
    echo "FAIL: strip ran in the strip-less farm run" >&2
    cat "$tmp/strip.args" >&2 || true
    exit 1
fi
if [ ! -f "$tmp/dist-nostrip/torrent_builder_1.0.0_macos_${host_arch}.zip" ]; then
    echo "FAIL: the strip-less run did not publish its assets" >&2
    exit 1
fi

TB_STRIP_FAIL=1 TB_TEST_DIST="$tmp/dist-strip-fail" run_packager 1 "fails when strip fails"

for strip_stage in gui dmgcli zipcli; do
    TB_STRIP_FAIL_STAGE="$strip_stage" EXPECT_MSG="strip-stub-fail" TB_TEST_DIST="$tmp/dist-strip-fail-$strip_stage" \
        run_packager 1 "fails when the $strip_stage strip fails"
done

TB_TEST_REL_TMPDIR=1 TB_TEST_DIST="$tmp/dist-rel-tmp" run_packager 0 "packages with a relative TMPDIR"
if [ ! -f "$tmp/dist-rel-tmp/torrent_builder_1.0.0_macos_${host_arch}.zip" ] || [ ! -e "$tmp/dist-rel-tmp/torrent_builder_1.0.0_macos_${host_arch}.dmg" ]; then
    echo "FAIL: the relative-TMPDIR run did not publish its assets" >&2
    ls -la "$tmp/dist-rel-tmp" >&2 || true
    exit 1
fi
rm -rf "$packager_root/tb-rel-tmp"

TB_FAKE_MV_MODE=all TB_TEST_DIST="$tmp/dist-publish-fail" \
    run_packager 1 "fails when publishing fails"
if [ -e "$tmp/dist-publish-fail/torrent_builder_1.0.0_macos_${host_arch}.dmg" ] || [ -e "$tmp/dist-publish-fail/torrent_builder_1.0.0_macos_${host_arch}.zip" ]; then
    echo "FAIL: a failed publish must not leave final assets" >&2
    ls -la "$tmp/dist-publish-fail" >&2 || true
    exit 1
fi

mkdir -p "$tmp/dist-publish-final"
printf 'sentinel-dmg' > "$tmp/dist-publish-final/torrent_builder_1.0.0_macos_${host_arch}.dmg"
printf 'sentinel-zip' > "$tmp/dist-publish-final/torrent_builder_1.0.0_macos_${host_arch}.zip"
: > "$tmp/mv.args"
TB_FAKE_MV_MODE=final TB_TEST_DIST="$tmp/dist-publish-final" \
    run_packager 1 "fails when the final publish rename fails"
if [ "$(cat "$tmp/dist-publish-final/torrent_builder_1.0.0_macos_${host_arch}.dmg")" != sentinel-dmg ] || [ "$(cat "$tmp/dist-publish-final/torrent_builder_1.0.0_macos_${host_arch}.zip")" != sentinel-zip ]; then
    echo "FAIL: a failed final rename must preserve the previous final assets" >&2
    ls -la "$tmp/dist-publish-final" >&2 || true
    exit 1
fi
publish_mv_calls="$(grep -cF -- '/.publish.' "$tmp/mv.args" || true)"
if [ "$publish_mv_calls" -lt 2 ]; then
    echo "FAIL: expected the assets staged through .publish before the final rename, saw $publish_mv_calls" >&2
    cat "$tmp/mv.args" >&2
    exit 1
fi
if ! grep -qF -- "$tmp/dist-publish-final/.publish." "$tmp/mv.args"; then
    echo "FAIL: publish staging was not inside the dist dir (same-filesystem renames)" >&2
    cat "$tmp/mv.args" >&2 || true
    exit 1
fi
if ! grep -qE -- 'torrent-builder-dmgout\.[^ ]*/torrent_builder_[^ ]*\.dmg .*/\.publish\.[^ /]+/torrent_builder_' "$tmp/mv.args"; then
    echo "FAIL: the DMG was not staged through .publish by destination" >&2
    cat "$tmp/mv.args" >&2 || true
    exit 1
fi
if ! grep -qE -- 'torrent-builder-zipout\.[^ ]*/torrent_builder_[^ ]*\.zip .*/\.publish\.[^ /]+/torrent_builder_' "$tmp/mv.args"; then
    echo "FAIL: the zip was not staged through .publish by destination" >&2
    cat "$tmp/mv.args" >&2 || true
    exit 1
fi

mkdir -p "$tmp/dist-publish-zip"
printf 'sentinel-dmg' > "$tmp/dist-publish-zip/torrent_builder_1.0.0_macos_${host_arch}.dmg"
printf 'sentinel-zip' > "$tmp/dist-publish-zip/torrent_builder_1.0.0_macos_${host_arch}.zip"
TB_FAKE_MV_MODE=finalzip TB_TEST_DIST="$tmp/dist-publish-zip" \
    run_packager 1 "fails when the final zip rename fails"
if [ -e "$tmp/dist-publish-zip/torrent_builder_1.0.0_macos_${host_arch}.dmg" ]; then
    echo "FAIL: the published DMG must be rolled back when the zip rename fails" >&2
    ls -la "$tmp/dist-publish-zip" >&2 || true
    exit 1
fi
if [ "$(cat "$tmp/dist-publish-zip/torrent_builder_1.0.0_macos_${host_arch}.zip")" != sentinel-zip ]; then
    echo "FAIL: the previous zip must be preserved when its rename fails" >&2
    exit 1
fi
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
