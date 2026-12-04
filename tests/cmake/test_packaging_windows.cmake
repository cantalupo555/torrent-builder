# Exercises packaging/windows/package.sh without a Windows host. The script's
# no-build path only needs .exe files plus cygpath, ldd, strip, windeployqt,
# PowerShell and unzip; the stubs below provide the MSYS2 pieces and the test
# proves the produced archive is checked, not just the staging tree.

if(NOT DEFINED TEST_BASH OR NOT DEFINED TEST_WINDOWS_SCRIPT)
    message(FATAL_ERROR "TEST_BASH and TEST_WINDOWS_SCRIPT are required")
endif()

set(windows_test [=[
set -euo pipefail
script="$1"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/tb-win.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT

build="$tmp/build"
mingw="$tmp/mingw"
bin="$tmp/bin"
mkdir -p "$build" "$mingw/bin" "$mingw/share/qt6/plugins/platforms" "$bin"

cat > "$build/torrent_builder.exe" <<'STUB'
#!/bin/sh
printf 'torrent_builder %s\r\n' "${TB_FAKE_CLI_VERSION:-1.0.0}"
STUB
cat > "$build/torrent_builder_gui.exe" <<'STUB'
#!/bin/sh
exit 0
STUB
chmod +x "$build/torrent_builder.exe" "$build/torrent_builder_gui.exe"

# windeployqt receives the staged GUI executable as its last argument.
cat > "$mingw/bin/windeployqt6.exe" <<'STUB'
#!/bin/sh
for last; do :; done
stage="$(dirname "$last")"
mkdir -p "$stage/platforms"
: > "$stage/platforms/qwindows.dll"
: > "$stage/platforms/qoffscreen.dll"
STUB
chmod +x "$mingw/bin/windeployqt6.exe"

cat > "$bin/file" <<'STUB'
#!/bin/sh
fake="${TB_FAKE_ARCH:-amd64}"
if [ "${TB_FAKE_GUI_ONLY:-0}" = 1 ]; then
    case "$*" in
        *torrent_builder_gui.exe*) fake="${TB_FAKE_GUI_ARCH:-arm64}" ;;
        *) fake=amd64 ;;
    esac
fi
if [ "$fake" = "arm64" ]; then
    echo "PE32+ executable (console) Aarch64, for MS Windows"
else
    echo "PE32+ executable (console) x86-64, for MS Windows"
fi
STUB
cat > "$bin/strip" <<'STUB'
#!/bin/sh
exit 0
STUB
cat > "$bin/ldd" <<'STUB'
#!/bin/sh
exit 0
STUB
cat > "$bin/cygpath" <<'STUB'
#!/bin/sh
case "$1" in
    -m|-w) shift; printf '%s\n' "$1" ;;
    *) printf '%s\n' "$1" ;;
esac
STUB
cat > "$bin/powershell.exe" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
cmd=""
while [ $# -gt 0 ]; do
    if [ "$1" = "-Command" ]; then
        cmd="${2:-}"
        shift 2
    else
        shift
    fi
done
stage="$(printf '%s' "$cmd" | sed -n "s/.*-Path '\([^']*\)'.*/\1/p")"
zip="$(printf '%s' "$cmd" | sed -n "s/.*-DestinationPath '\([^']*\)'.*/\1/p")"
stage="${stage%\\*}"
stage="${stage//\\//}"
zip="${zip//\\//}"
if [ "${TB_OMIT_QWINDOWS:-0}" = 1 ]; then
    rm -f "$stage/platforms/qwindows.dll"
fi
if [ "${TB_OMIT_QOFFSCREEN:-0}" = 1 ]; then
    rm -f "$stage/platforms/qoffscreen.dll"
fi
( cd "$stage" && zip -qr "$zip" . )
STUB
chmod +x "$bin/file" "$bin/strip" "$bin/ldd" "$bin/cygpath" "$bin/powershell.exe"

run_packager() {
    local expected="$1" description="$2"
    shift 2
    local msystem="${TB_TEST_MSYSTEM:-UCRT64}"
    local arch="${TB_TEST_ARCH:-amd64}"
    local fake_arch="${TB_TEST_FAKE_ARCH:-amd64}"
    local dist="${TB_TEST_DIST:-$tmp/dist}"
    local out rc
    set +e
    out="$(MSYSTEM="$msystem" MINGW_PREFIX="$mingw" PATH="$bin:$PATH" \
        TB_FAKE_ARCH="$fake_arch" \
        TB_FAKE_CLI_VERSION="${TB_FAKE_CLI_VERSION:-1.0.0}" \
        TB_FAKE_GUI_ONLY="${TB_FAKE_GUI_ONLY:-0}" \
        TB_FAKE_GUI_ARCH="${TB_FAKE_GUI_ARCH:-amd64}" \
        TB_OMIT_QWINDOWS="${TB_OMIT_QWINDOWS:-0}" \
        TB_OMIT_QOFFSCREEN="${TB_OMIT_QOFFSCREEN:-0}" \
        "$script" --version 1.0.0 --arch "$arch" --no-build \
        --build-dir "$build" --dist-dir "$dist" 2>&1)"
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

run_packager 0 "packages a stubbed amd64 tree"
zip="$tmp/dist/torrent_builder_1.0.0_windows_amd64.zip"
exe="$tmp/dist/torrent_builder_1.0.0_windows_amd64.exe"
if [ ! -f "$zip" ] || [ ! -f "$exe" ]; then
    echo "FAIL: expected zip and standalone exe in the dist dir" >&2
    ls -la "$tmp/dist" >&2 || true
    exit 1
fi
for entry in torrent_builder.exe torrent_builder_gui.exe platforms/qwindows.dll platforms/qoffscreen.dll; do
    if ! unzip -l "$zip" "$entry" >/dev/null 2>&1; then
        echo "FAIL: $zip is missing $entry" >&2
        exit 1
    fi
done
echo "PASS: archive contains the executables and both platform plugins"

TB_OMIT_QWINDOWS=1 EXPECT_MSG="missing platforms/qwindows.dll" \
    run_packager 1 "rejects an archive without qwindows.dll"
TB_OMIT_QOFFSCREEN=1 EXPECT_MSG="missing platforms/qoffscreen.dll" \
    run_packager 1 "rejects an archive without qoffscreen.dll"

TB_TEST_MSYSTEM=CLANGARM64 TB_TEST_ARCH=arm64 TB_TEST_FAKE_ARCH=arm64 \
    TB_TEST_DIST="$tmp/dist-arm64" \
    run_packager 0 "packages a stubbed arm64 tree"
if [ ! -f "$tmp/dist-arm64/torrent_builder_1.0.0_windows_arm64.zip" ]; then
    echo "FAIL: expected arm64 zip in the dist dir" >&2
    exit 1
fi
echo "PASS: arm64 assets use the arm64 suffix"

TB_TEST_FAKE_ARCH=arm64 TB_TEST_ARCH=amd64 EXPECT_MSG="is not an amd64 binary" \
    run_packager 1 "rejects an amd64 label for arm64 binaries"
TB_FAKE_GUI_ONLY=1 TB_FAKE_GUI_ARCH=arm64 TB_TEST_ARCH=amd64 \
    EXPECT_MSG="torrent_builder_gui.exe is not an amd64 binary" \
    run_packager 1 "rejects a GUI binary from another architecture"
TB_FAKE_CLI_VERSION=9.9.9 \
    EXPECT_MSG="reports 'torrent_builder 9.9.9', expected version 1.0.0" \
    run_packager 1 "rejects a stale Windows CLI version"

TB_TEST_FAKE_ARCH=arm64 TB_TEST_ARCH=amd64 EXPECT_MSG="is not an amd64 binary" \
    run_packager 1 "rejects an amd64 label for arm64 binaries"
TB_FAKE_GUI_ONLY=1 TB_FAKE_GUI_ARCH=arm64 TB_TEST_ARCH=amd64 \
    EXPECT_MSG="torrent_builder_gui.exe is not an amd64 binary" \
    run_packager 1 "rejects a GUI from another architecture"
TB_FAKE_CLI_VERSION=9.9.9 \
    EXPECT_MSG="reports 'torrent_builder 9.9.9', expected version 1.0.0" \
    run_packager 1 "rejects a stale CLI version"
]=])

execute_process(
    COMMAND "${TEST_BASH}" -c "${windows_test}" _ "${TEST_WINDOWS_SCRIPT}"
    RESULT_VARIABLE windows_rc
    OUTPUT_VARIABLE windows_out
    ERROR_VARIABLE windows_err)
if(NOT windows_rc EQUAL 0)
    message(FATAL_ERROR
        "FAIL: windows packager stub checks failed\n${windows_out}\n${windows_err}")
endif()
message(STATUS "PASS: windows packager validates the produced archive")
