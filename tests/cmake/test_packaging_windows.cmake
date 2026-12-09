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
mkdir -p "$build" "$mingw/bin" "$mingw/lib/qt6/plugins/platforms" "$bin"
: > "$mingw/lib/qt6/plugins/platforms/qoffscreen.dll"
: > "$mingw/bin/libtorrent-raster.dll"
: > "$mingw/bin/libtorrent-cli.dll"
: > "$mingw/bin/libpng16.dll"
: > "$mingw/bin/libwebp.dll"

cat > "$build/torrent_builder.exe" <<'STUB'
#!/bin/sh
printf '%s|%s|%s|%s\n' "$0" "$*" "${PATH:-}" "${QT_QPA_PLATFORM:-}" >> "${TB_CLI_CAPTURE:-/dev/null}"
printf 'torrent_builder %s\r\n' "${TB_FAKE_CLI_VERSION:-1.0.0}"
STUB
cat > "$build/torrent_builder_gui.exe" <<'STUB'
#!/bin/sh
printf '%s|%s|%s\n' "$*" "${PATH:-}" "${QT_QPA_PLATFORM:-}" >> "${TB_GUI_CAPTURE:-/dev/null}"
case "$*" in
    --version*) printf 'torrent-builder-gui %s\r\n' "${TB_FAKE_GUI_VERSION:-${TB_FAKE_CLI_VERSION:-1.0.0}}" ;;
esac
exit 0
STUB
chmod +x "$build/torrent_builder.exe" "$build/torrent_builder_gui.exe"

# windeployqt receives the staged GUI executable as its last argument and only
# deploys qwindows; package.sh must copy qoffscreen from the MinGW prefix.
cat > "$mingw/bin/windeployqt6.exe" <<'STUB'
#!/bin/sh
for last; do :; done
stage="$(dirname "$last")"
mkdir -p "$stage/platforms"
if [ "${TB_OMIT_QWINDOWS_DEPLOY:-0}" != 1 ]; then
    : > "$stage/platforms/qwindows.dll"
fi
STUB
chmod +x "$mingw/bin/windeployqt6.exe"

cat > "$bin/file" <<'STUB'
#!/bin/sh
fake="${TB_FAKE_ARCH:-amd64}"
if [ "${TB_FAKE_CLI_ONLY:-0}" = 1 ]; then
    case "$*" in
        *torrent_builder_gui.exe*) fake=amd64 ;;
        *) fake="${TB_FAKE_CLI_ARCH:-arm64}" ;;
    esac
elif [ "${TB_FAKE_GUI_ONLY:-0}" = 1 ]; then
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
if [ "${TB_FAKE_UNKNOWN_DLL:-0}" = 1 ]; then
    printf '\tlibunknown-xyz.dll (0x00007ff6)\n'
    exit 0
fi
case "$*" in
    *torrent_builder.exe*) printf '\tlibtorrent-cli.dll (0x00007ff6)\n' ;;
    *qwindows.dll*) printf '\tlibpng16.dll (0x00007ff6)\n' ;;
    *qoffscreen.dll*) printf '\tlibwebp.dll (0x00007ff6)\n' ;;
    *) printf '\tlibtorrent-raster.dll (0x00007ff6)\n' ;;
esac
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
printf '%s\n' "$cmd" >> "${TB_PS_CAPTURE:-/dev/null}"
single_quote="'"
stage_marker="\$stage = $single_quote"
zip_marker="\$zip = $single_quote"
rest="${cmd#*$stage_marker}"
stage="${rest%%$single_quote; $zip_marker*}"
rest="${cmd#*$zip_marker}"
zip="${rest%%$single_quote; if *}"
stage="$(printf '%s' "$stage" | sed "s/''/'/g")"
zip="$(printf '%s' "$zip" | sed "s/''/'/g")"
stage="$(printf '%s' "$stage" | sed 's|\\|/|g')"
zip="$(printf '%s' "$zip" | sed 's|\\|/|g')"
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
    local prefix_cmd=(env "MINGW_PREFIX=$mingw")
    if [ "${TB_TEST_UNSET_MINGW_PREFIX:-0}" = 1 ]; then
        prefix_cmd=(env -u MINGW_PREFIX)
    fi
    local out rc
    set +e
    out="$("${prefix_cmd[@]}" MSYSTEM="$msystem" PATH="$bin:$PATH" \
        TMPDIR="${TB_TEST_TMPDIR:-$tmp}" \
        TB_GUI_CAPTURE="$tmp/gui.args" \
        TB_CLI_CAPTURE="$tmp/cli.args" \
        TB_FAKE_ARCH="$fake_arch" \
        TB_FAKE_CLI_VERSION="${TB_FAKE_CLI_VERSION:-1.0.0}" \
        TB_FAKE_GUI_VERSION="${TB_FAKE_GUI_VERSION:-}" \
        TB_FAKE_GUI_ONLY="${TB_FAKE_GUI_ONLY:-0}" \
        TB_FAKE_GUI_ARCH="${TB_FAKE_GUI_ARCH:-amd64}" \
        TB_FAKE_CLI_ONLY="${TB_FAKE_CLI_ONLY:-0}" \
        TB_FAKE_CLI_ARCH="${TB_FAKE_CLI_ARCH:-arm64}" \
        TB_OMIT_QWINDOWS="${TB_OMIT_QWINDOWS:-0}" \
        TB_OMIT_QOFFSCREEN="${TB_OMIT_QOFFSCREEN:-0}" \
        TB_FAKE_UNKNOWN_DLL="${TB_FAKE_UNKNOWN_DLL:-0}" \
        TB_OMIT_QWINDOWS_DEPLOY="${TB_OMIT_QWINDOWS_DEPLOY:-0}" \
        TB_PS_CAPTURE="$tmp/ps.args" \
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
if ! cmp -s "$exe" "$build/torrent_builder.exe"; then
    echo "FAIL: the standalone exe does not match the built CLI binary" >&2
    exit 1
fi
for entry in torrent_builder.exe torrent_builder_gui.exe platforms/qwindows.dll platforms/qoffscreen.dll libtorrent-raster.dll libtorrent-cli.dll libpng16.dll libwebp.dll README.md LICENSE; do
    if ! unzip -l "$zip" "$entry" >/dev/null 2>&1; then
        echo "FAIL: $zip is missing $entry" >&2
        exit 1
    fi
done
for marker in \
    'Add-Type -AssemblyName System.IO.Compression.FileSystem;' \
    'Add-Type -AssemblyName System.IO.Compression;' \
    'System.IO.Compression.ZipFile' \
    'CreateEntryFromFile' \
    '.Replace('
do
    if ! grep -qF -- "$marker" "$tmp/ps.args"; then
        echo "FAIL: the PowerShell archive command is missing: $marker" >&2
        cat "$tmp/ps.args" >&2
        exit 1
    fi
done
if grep -qF -- 'Compress-Archive' "$tmp/ps.args"; then
    echo "FAIL: the PowerShell archive command still uses Compress-Archive" >&2
    cat "$tmp/ps.args" >&2
    exit 1
fi
if ! grep -qF -- ".Replace('\\', '/')" "$tmp/ps.args"; then
    echo "FAIL: the PowerShell archive command does not normalize entry names with .Replace('\\', '/')" >&2
    cat "$tmp/ps.args" >&2
    exit 1
fi
smoke_runs="$(grep -cF -- '--smoke-test' "$tmp/gui.args" || true)"
smoke_runs="${smoke_runs:-0}"
if [ "$smoke_runs" -ne 2 ]; then
    echo "FAIL: expected two GUI smoke-test runs, saw $smoke_runs" >&2
    cat "$tmp/gui.args" >&2
    exit 1
fi
restricted_runs="$(grep -cF -- '|/c/Windows/system32:/c/Windows|offscreen' "$tmp/gui.args" || true)"
restricted_runs="${restricted_runs:-0}"
if [ "$restricted_runs" -ne "$smoke_runs" ]; then
    echo "FAIL: expected every GUI smoke-test run to use the restricted PATH and offscreen platform, saw $restricted_runs of $smoke_runs" >&2
    cat "$tmp/gui.args" >&2
    exit 1
fi
cli_runs="$(grep -cF -- '--version' "$tmp/cli.args" || true)"
cli_runs="${cli_runs:-0}"
if [ "$cli_runs" -lt 2 ]; then
    echo "FAIL: expected at least two CLI --version runs (build, staged, and extracted), saw $cli_runs" >&2
    cat "$tmp/cli.args" >&2 || true
    exit 1
fi
cli_restricted="$(grep -cF -- '|/c/Windows/system32:/c/Windows|' "$tmp/cli.args" || true)"
cli_restricted="${cli_restricted:-0}"
if [ "$cli_restricted" -lt 2 ]; then
    echo "FAIL: expected at least two CLI --version runs with the restricted PATH (staged and extracted), saw $cli_restricted" >&2
    cat "$tmp/cli.args" >&2 || true
    exit 1
fi
distinct_cli="$(cut -d'|' -f1 "$tmp/cli.args" | sort -u | wc -l | tr -d ' ')"
if [ "$distinct_cli" -lt 3 ]; then
    echo "FAIL: expected CLI --version runs from build, staged and extracted copies, saw $distinct_cli distinct executables" >&2
    cat "$tmp/cli.args" >&2 || true
    exit 1
fi
echo "PASS: archive contains the executables and both platform plugins"

TB_OMIT_QWINDOWS=1 EXPECT_MSG="missing platforms/qwindows.dll" \
    run_packager 1 "rejects an archive without qwindows.dll"
TB_OMIT_QOFFSCREEN=1 EXPECT_MSG="missing platforms/qoffscreen.dll" \
    run_packager 1 "rejects an archive without qoffscreen.dll"

TB_OMIT_QWINDOWS_DEPLOY=1 EXPECT_MSG="platforms/qwindows.dll missing from the bundle" \
    run_packager 1 "rejects a bundle without deployed qwindows"

mv "$mingw/lib/qt6/plugins/platforms/qoffscreen.dll" "$tmp/qoffscreen-lib.dll"
EXPECT_MSG="qoffscreen.dll not found" \
    run_packager 1 "rejects when qoffscreen.dll is absent from every plugin layout"
mkdir -p "$mingw/share/qt6/plugins/platforms"
: > "$mingw/share/qt6/plugins/platforms/qoffscreen.dll"
run_packager 0 "falls back to the share/qt6 layout for qoffscreen.dll"
rm -f "$mingw/share/qt6/plugins/platforms/qoffscreen.dll"
mkdir -p "$mingw/plugins/platforms"
: > "$mingw/plugins/platforms/qoffscreen.dll"
run_packager 0 "falls back to the bare plugins layout for qoffscreen.dll"
rm -rf "$mingw/plugins"
mv "$tmp/qoffscreen-lib.dll" "$mingw/lib/qt6/plugins/platforms/qoffscreen.dll"

TB_TEST_MSYSTEM=CLANGARM64 TB_TEST_ARCH=arm64 TB_TEST_FAKE_ARCH=arm64 \
    TB_TEST_DIST="$tmp/dist-arm64" \
    run_packager 0 "packages a stubbed arm64 tree"
arm64_zip="$tmp/dist-arm64/torrent_builder_1.0.0_windows_arm64.zip"
arm64_exe="$tmp/dist-arm64/torrent_builder_1.0.0_windows_arm64.exe"
if [ ! -f "$arm64_zip" ] || [ ! -f "$arm64_exe" ]; then
    echo "FAIL: expected arm64 zip and standalone exe in the dist dir" >&2
    exit 1
fi
if ! cmp -s "$arm64_exe" "$build/torrent_builder.exe"; then
    echo "FAIL: the arm64 standalone exe does not match the built CLI binary" >&2
    exit 1
fi
for entry in torrent_builder.exe torrent_builder_gui.exe platforms/qwindows.dll platforms/qoffscreen.dll libtorrent-raster.dll libtorrent-cli.dll libpng16.dll libwebp.dll README.md LICENSE; do
    if ! unzip -l "$arm64_zip" "$entry" >/dev/null 2>&1; then
        echo "FAIL: $arm64_zip is missing $entry" >&2
        exit 1
    fi
done
echo "PASS: arm64 assets use the arm64 suffix"

TB_TEST_FAKE_ARCH=arm64 TB_TEST_ARCH=amd64 EXPECT_MSG="is not an amd64 binary" \
    run_packager 1 "rejects an amd64 label for arm64 binaries"
TB_FAKE_GUI_ONLY=1 TB_FAKE_GUI_ARCH=arm64 TB_TEST_ARCH=amd64 \
    EXPECT_MSG="torrent_builder_gui.exe is not an amd64 binary" \
    run_packager 1 "rejects a GUI binary from another architecture"
TB_FAKE_CLI_ONLY=1 TB_FAKE_CLI_ARCH=arm64 TB_TEST_ARCH=amd64 \
    EXPECT_MSG="torrent_builder.exe is not an amd64 binary" \
    run_packager 1 "rejects a CLI binary from another architecture"
TB_FAKE_CLI_VERSION=9.9.9 \
    EXPECT_MSG="reports 'torrent_builder 9.9.9', expected version 1.0.0" \
    run_packager 1 "rejects a stale Windows CLI version"
TB_FAKE_GUI_VERSION=9.9.9 \
    EXPECT_MSG="torrent_builder_gui.exe reports 'torrent-builder-gui 9.9.9'" \
    run_packager 1 "rejects a stale Windows GUI version"

TB_FAKE_UNKNOWN_DLL=1 run_packager 0 "ignores runtime DLLs missing from the MinGW prefix"
if unzip -l "$zip" | grep -qF -- 'libunknown-xyz.dll'; then
    echo "FAIL: a runtime DLL missing from the MinGW prefix was copied into the archive" >&2
    exit 1
fi

TB_TEST_MSYSTEM=CLANGARM64 TB_TEST_ARCH=arm64 TB_TEST_FAKE_ARCH=amd64 \
    EXPECT_MSG="is not an arm64 binary" \
    run_packager 1 "rejects an arm64 label for amd64 binaries"

TB_TEST_UNSET_MINGW_PREFIX=1 TB_TEST_MSYSTEM=UCRT64 \
    EXPECT_MSG="windeployqt not found under /ucrt64/bin" \
    run_packager 1 "derives the UCRT64 prefix from MSYSTEM"
TB_TEST_UNSET_MINGW_PREFIX=1 TB_TEST_MSYSTEM=MINGW64 \
    EXPECT_MSG="windeployqt not found under /mingw64/bin" \
    run_packager 1 "derives the MINGW64 prefix from MSYSTEM"
TB_TEST_UNSET_MINGW_PREFIX=1 TB_TEST_MSYSTEM=CLANGARM64 TB_TEST_ARCH=arm64 TB_TEST_FAKE_ARCH=arm64 \
    EXPECT_MSG="windeployqt not found under /clangarm64/bin" \
    run_packager 1 "derives the CLANGARM64 prefix from MSYSTEM"

mkdir -p "$tmp/dir with ' quote"
TB_TEST_TMPDIR="$tmp/dir with ' quote" TB_TEST_DIST="$tmp/dist with ' quote" \
    run_packager 0 "packages from a path with an apostrophe"
if [ ! -f "$tmp/dist with ' quote/torrent_builder_1.0.0_windows_amd64.zip" ]; then
    echo "FAIL: expected the apostrophe path package in the dist dir" >&2
    exit 1
fi
for doubled in "dir with '' quote" "dist with '' quote"; do
    if ! grep -qF -- "$doubled" "$tmp/ps.args"; then
        echo "FAIL: the PowerShell archive command does not double the quote in: $doubled" >&2
        cat "$tmp/ps.args" >&2
        exit 1
    fi
done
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
