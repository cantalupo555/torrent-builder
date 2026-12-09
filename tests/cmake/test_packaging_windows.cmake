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
printf 'lib' > "$mingw/lib/qt6/plugins/platforms/qoffscreen.dll"
: > "$mingw/bin/libtorrent-raster.dll"
: > "$mingw/bin/libtorrent-cli.dll"
: > "$mingw/bin/libpng16.dll"
: > "$mingw/bin/libwebp.dll"
: > "$mingw/bin/libjpeg62.dll"
: > "$mingw/bin/libturbojpeg.dll"
: > "$mingw/bin/libturbojpeg2.dll"
for _deep in 01 02 03 04 05 06 07 08 09 10 11; do
    : > "$mingw/bin/libdeep${_deep}.dll"
done

cat > "$build/torrent_builder.exe" <<'STUB'
#!/bin/sh
printf '%s|%s|%s|%s\n' "$0" "$*" "${PATH:-}" "${QT_QPA_PLATFORM:-}" >> "${TB_CLI_CAPTURE:-/dev/null}"
printf 'torrent_builder %s\r\n' "${TB_FAKE_CLI_VERSION:-1.0.0}"
STUB
cat > "$build/torrent_builder_gui.exe" <<'STUB'
#!/bin/sh
printf '%s|%s|%s|%s|%s\n' "$0" "$(pwd)" "$*" "${PATH:-}" "${QT_QPA_PLATFORM:-}" >> "${TB_GUI_CAPTURE:-/dev/null}"
case "$*" in
    *--smoke-test*)
        if [ "${TB_GUI_SMOKE_FAIL:-0}" = 1 ]; then
            exit 1
        fi
        if [ "${TB_GUI_SMOKE_FAIL:-0}" = extracted ]; then
            case "$(pwd)" in
                *torrent-builder-zip*) exit 1 ;;
            esac
        fi
        ;;
    --version*) printf 'torrent-builder-gui %s\r\n' "${TB_FAKE_GUI_VERSION:-${TB_FAKE_CLI_VERSION:-1.0.0}}" ;;
esac
exit 0
STUB
chmod +x "$build/torrent_builder.exe" "$build/torrent_builder_gui.exe"

# windeployqt receives the staged GUI executable as its last argument and only
# deploys qwindows; package.sh must copy qoffscreen from the MinGW prefix.
cat > "$mingw/bin/windeployqt6.exe" <<'STUB'
#!/bin/sh
printf '%s|%s\n' "$0" "$*" >> "${TB_WINDEPLOY_CAPTURE:-/dev/null}"
for last; do :; done
stage="$(dirname "$last")"
mkdir -p "$stage/platforms" "$stage/imageformats"
if [ "${TB_OMIT_QWINDOWS_DEPLOY:-0}" != 1 ]; then
    : > "$stage/platforms/qwindows.dll"
fi
: > "$stage/imageformats/qjpeg.dll"
STUB
chmod +x "$mingw/bin/windeployqt6.exe"
cp "$mingw/bin/windeployqt6.exe" "$mingw/bin/windeployqt.exe"
chmod +x "$mingw/bin/windeployqt.exe"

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
printf '%s\n' "$*" >> "${TB_STRIP_CAPTURE:-/dev/null}"
exit 0
STUB
cat > "$bin/ldd" <<'STUB'
#!/bin/sh
emit() { printf '\t%s => %s/%s (0x00007ff6)\n' "$1" "${MINGW_PREFIX:-/nonexistent}" "$1"; }
if [ "${TB_FAKE_UNKNOWN_DLL:-0}" = 1 ]; then
    printf '\tlibunknown-xyz.dll => /nonexistent/libunknown-xyz.dll (0x00007ff6)\n'
    exit 0
fi
if [ "${TB_FAKE_LDD_FAIL:-0}" = 1 ]; then
    case "$*" in
        *qjpeg.dll*) exit 1 ;;
    esac
fi
case "$*" in
    *torrent_builder.exe*) emit libtorrent-cli.dll ;;
    *libdeep10.dll*) emit libdeep11.dll ;;
    *libdeep09.dll*) emit libdeep10.dll ;;
    *libdeep08.dll*) emit libdeep09.dll ;;
    *libdeep07.dll*) emit libdeep08.dll ;;
    *libdeep06.dll*) emit libdeep07.dll ;;
    *libdeep05.dll*) emit libdeep06.dll ;;
    *libdeep04.dll*) emit libdeep05.dll ;;
    *libdeep03.dll*) emit libdeep04.dll ;;
    *libdeep02.dll*) emit libdeep03.dll ;;
    *libdeep01.dll*) emit libdeep02.dll ;;
    *libturbojpeg.dll*) emit libturbojpeg2.dll ;;
    *libjpeg62.dll*) emit libturbojpeg.dll ;;
    *qjpeg.dll*)
        if [ "${TB_FAKE_DEEP_CHAIN:-0}" = 1 ]; then
            emit libdeep01.dll
        else
            emit libjpeg62.dll
        fi
        ;;
    *qwindows.dll*) emit libpng16.dll ;;
    *qoffscreen.dll*) emit libwebp.dll ;;
    *) emit libtorrent-raster.dll ;;
esac
STUB
cat > "$bin/cygpath" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_CYGPATH_CAPTURE:-/dev/null}"
case "$1" in
    -m|-w) shift; printf '%s\n' "$1" ;;
    *) printf '%s\n' "$1" ;;
esac
STUB
cat > "$bin/powershell.exe" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf 'ARGV:%s\n' "$*" >> "${TB_PS_CAPTURE:-/dev/null}"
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
if [ "${TB_OMIT_CLI:-0}" = 1 ]; then
    rm -f "$stage/torrent_builder.exe"
fi
if [ "${TB_OMIT_GUI:-0}" = 1 ]; then
    rm -f "$stage/torrent_builder_gui.exe"
fi
( cd "$stage" && zip -qr "$zip" . )
STUB
cat > "$bin/cmake" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_CMAKE_CAPTURE:-/dev/null}"
case "$*" in
    *--build*)
        if [ "${TB_FAKE_CMAKE_FAIL:-}" = build ]; then
            exit 1
        fi
        ;;
    *)
        if [ "${TB_FAKE_CMAKE_FAIL:-}" = configure ]; then
            exit 1
        fi
        ;;
esac
exit 0
STUB
chmod +x "$bin/file" "$bin/strip" "$bin/ldd" "$bin/cygpath" "$bin/powershell.exe" "$bin/cmake"

# Minimal PATH farms for the early-guard cases: symlinks to just the host
# tools the packager and stubs need, minus the one tool under test, so a
# missing ldd/awk/unzip/strip cannot be masked by the host PATH that
# run_packager normally inherits.
make_farm() {
    local farm="$tmp/farm-$1" omit="$2" tool tool_path stub
    mkdir -p "$farm/bin"
    for tool in bash env sed grep basename dirname sort find mktemp cp mv rm rmdir mkdir ls cat zip awk ldd unzip; do
        if [ "$tool" != "$omit" ]; then
            tool_path="$(command -v "$tool" || true)"
            if [ -n "$tool_path" ]; then
                ln -s "$tool_path" "$farm/bin/$tool"
            fi
        fi
    done
    for stub in file strip cygpath powershell.exe cmake; do
        if [ "$stub" != "$omit" ]; then
            ln -s "$bin/$stub" "$farm/bin/$stub"
        fi
    done
    if [ "$omit" != ldd ]; then
        ln -sf "$bin/ldd" "$farm/bin/ldd"
    fi
    if [ "$omit" = mv ]; then
        real_mv="$(command -v mv)"
        {
            printf '#!/bin/sh\n'
            printf 'printf "%%s\\n" "$*" >> "${TB_MV_CAPTURE:-/dev/null}"\n'
            printf 'for last; do :; done\n'
            printf 'case "${TB_FAKE_MV_MODE:-all}" in\n'
            printf '    all) exit 1 ;;\n'
            printf '    final) case "$last" in *"/.publish."*) ;; *) exit 1 ;; esac ;;\n'
            printf '    finalexe) case "$last" in *"/.publish."*) ;; *.exe) exit 1 ;; *) ;; esac ;;\n'
            printf 'esac\n'
            printf 'exec %s "$@"\n' "$real_mv"
        } > "$farm/bin/mv"
        chmod +x "$farm/bin/mv"
    fi
}
make_farm noldd ldd
make_farm noawk awk
make_farm nounzip unzip
make_farm nostrip strip
make_farm failmv mv

onlyprefix="$tmp/onlyprefix"
mkdir -p "$onlyprefix/bin" "$onlyprefix/lib/qt6/plugins/platforms"
ln -s "$mingw/bin/windeployqt6.exe" "$onlyprefix/bin/windeployqt6.exe"
ln -s "$mingw/bin/windeployqt.exe" "$onlyprefix/bin/windeployqt.exe"
for _dll in "$mingw"/bin/*.dll; do
    ln -s "$_dll" "$onlyprefix/bin/"
done
: > "$onlyprefix/lib/qt6/plugins/platforms/qoffscreen.dll"
cat > "$onlyprefix/bin/strip" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_STRIP_CAPTURE:-/dev/null}.prefix"
exit 0
STUB
chmod +x "$onlyprefix/bin/strip"

run_packager() {
    local expected="$1" description="$2"
    shift 2
    local msystem="${TB_TEST_MSYSTEM-UCRT64}"
    local arch="${TB_TEST_ARCH:-amd64}"
    local fake_arch="${TB_TEST_FAKE_ARCH:-amd64}"
    local dist="${TB_TEST_DIST:-$tmp/dist}"
    printf 'CMAKE_BUILD_TYPE:STRING=%s\n' "${TB_FAKE_BUILD_TYPE-Release}" > "$build/CMakeCache.txt"
    local build_flag="--no-build"
    if [ "${TB_TEST_DO_BUILD:-0}" = 1 ]; then
        build_flag=""
    fi
    local prefix_cmd=(env "MINGW_PREFIX=$mingw")
    if [ -n "${TB_TEST_PREFIX:-}" ]; then
        prefix_cmd=(env "MINGW_PREFIX=$TB_TEST_PREFIX")
    fi
    if [ "${TB_TEST_UNSET_MINGW_PREFIX:-0}" = 1 ]; then
        prefix_cmd=(env -u MINGW_PREFIX)
    fi
    local out rc
    local packager_path="$bin:$PATH"
    if [ -n "${TB_TEST_PATH_MODE:-}" ]; then
        packager_path="$tmp/farm-${TB_TEST_PATH_MODE}/bin"
    fi
    set +e
    out="$("${prefix_cmd[@]}" MSYSTEM="$msystem" PATH="$packager_path" \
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
        TB_STRIP_CAPTURE="$tmp/strip.args" \
        TB_WINDEPLOY_CAPTURE="$tmp/windeploy.args" \
        TB_CYGPATH_CAPTURE="$tmp/cygpath.args" \
        TB_CMAKE_CAPTURE="$tmp/cmake.args" \
        TB_MV_CAPTURE="$tmp/mv.args" \
        TB_FAKE_MV_MODE="${TB_FAKE_MV_MODE:-all}" \
        TB_FAKE_LDD_FAIL="${TB_FAKE_LDD_FAIL:-0}" \
        TB_FAKE_DEEP_CHAIN="${TB_FAKE_DEEP_CHAIN:-0}" \
        TB_FAKE_CMAKE_FAIL="${TB_FAKE_CMAKE_FAIL:-0}" \
        TB_GUI_SMOKE_FAIL="${TB_GUI_SMOKE_FAIL:-0}" \
        TB_OMIT_CLI="${TB_OMIT_CLI:-0}" \
        TB_OMIT_GUI="${TB_OMIT_GUI:-0}" \
        "$script" --version 1.0.0 --arch "$arch" $build_flag \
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
    leaked="$(find "${TB_TEST_TMPDIR:-$tmp}" -maxdepth 1 -type d \( -name 'torrent-builder-win.*' -o -name 'torrent-builder-zip*' \) | head -1)"
    pub_leaked=""
    if [ -d "$dist" ]; then
        pub_leaked="$(find "$dist" -maxdepth 1 -type d -name '.publish.*' | head -1)"
    fi
    if [ -n "$leaked" ] || [ -n "$pub_leaked" ]; then
        echo "FAIL: $description: packager leaked temp dir(s): $leaked $pub_leaked" >&2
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
for entry in torrent_builder.exe torrent_builder_gui.exe platforms/qwindows.dll platforms/qoffscreen.dll libtorrent-raster.dll libtorrent-cli.dll libpng16.dll libwebp.dll imageformats/qjpeg.dll libjpeg62.dll libturbojpeg.dll libturbojpeg2.dll README.md LICENSE; do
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
    'Substring($stage.Length + 1)' \
    'ZipFileExtensions' \
    '$archive.Dispose()' \
    'Get-ChildItem -LiteralPath $stage -Recurse -File' \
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
if ! grep -qF -- '[System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $_.FullName, $relative,' "$tmp/ps.args"; then
    echo "FAIL: the PowerShell archive command does not call CreateEntryFromFile with the staged source and relative entry name" >&2
    cat "$tmp/ps.args" >&2
    exit 1
fi
for guard_marker in '$archive = $null' 'if ($null -ne $archive)'; do
    if ! grep -qF -- "$guard_marker" "$tmp/ps.args"; then
        echo "FAIL: the PowerShell archive command is missing the archive null guard: $guard_marker" >&2
        cat "$tmp/ps.args" >&2
        exit 1
    fi
done
if ! grep -qF -- '--release --no-translations --no-opengl-sw --no-system-d3d-compiler' "$tmp/windeploy.args"; then
    echo "FAIL: windeployqt was not invoked with the expected release flags" >&2
    cat "$tmp/windeploy.args" >&2
    exit 1
fi
if ! grep -qF -- '-NoProfile -NonInteractive -Command' "$tmp/ps.args"; then
    echo "FAIL: the PowerShell invocation is missing -NoProfile -NonInteractive -Command" >&2
    cat "$tmp/ps.args" >&2
    exit 1
fi
if ! grep -qF -- "ZipFile]::Open(\$zip, 'Create')" "$tmp/ps.args"; then
    echo "FAIL: the PowerShell archive command does not open the zip path for Create" >&2
    cat "$tmp/ps.args" >&2
    exit 1
fi
if ! grep -qF -- '$relative = $_.FullName.Substring($stage.Length + 1).Replace(' "$tmp/ps.args"; then
    echo "FAIL: the PowerShell entry name is not derived from the Substring result" >&2
    cat "$tmp/ps.args" >&2
    exit 1
fi
if ! grep -qF -- 'torrent_builder_gui.exe' "$tmp/windeploy.args"; then
    echo "FAIL: windeployqt was not invoked on the staged GUI executable" >&2
    cat "$tmp/windeploy.args" >&2
    exit 1
fi
if ! head -1 "$tmp/windeploy.args" | grep -qF -- "$mingw/bin/windeployqt6.exe|"; then
    echo "FAIL: windeployqt6.exe did not win when both candidates exist" >&2
    cat "$tmp/windeploy.args" >&2
    exit 1
fi
strip_calls="$(grep -cF -- '--strip-unneeded' "$tmp/strip.args" || true)"
strip_calls="${strip_calls:-0}"
if [ "$strip_calls" -ne 1 ]; then
    echo "FAIL: expected exactly one strip call with --strip-unneeded, saw $strip_calls" >&2
    cat "$tmp/strip.args" >&2
    exit 1
fi
for stripped_exe in torrent_builder.exe torrent_builder_gui.exe; do
    if ! grep -qF -- "$build/$stripped_exe" "$tmp/strip.args"; then
        echo "FAIL: strip was not invoked on $stripped_exe" >&2
        cat "$tmp/strip.args" >&2
        exit 1
    fi
done
cyg_w="$(grep -c '^-w ' "$tmp/cygpath.args" || true)"
cyg_w="${cyg_w:-0}"
if [ "$cyg_w" -lt 2 ]; then
    echo "FAIL: expected cygpath -w for both the staged tree and the zip path, saw $cyg_w" >&2
    cat "$tmp/cygpath.args" >&2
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
smoke_pwds="$(grep -- '--smoke-test' "$tmp/gui.args" | cut -d'|' -f2 | sort -u)"
smoke_pwd_count="$(printf '%s\n' "$smoke_pwds" | grep -c . || true)"
if [ "$smoke_pwd_count" -ne 2 ]; then
    echo "FAIL: expected staged and extracted GUI smoke runs from distinct directories, saw: $smoke_pwds" >&2
    cat "$tmp/gui.args" >&2
    exit 1
fi
case "$smoke_pwds" in
    *torrent-builder-win*zip*|*torrent-builder-zip*win*)
        ;;
    *)
        echo "FAIL: GUI smoke runs did not come from the staged and extracted trees: $smoke_pwds" >&2
        cat "$tmp/gui.args" >&2
        exit 1
        ;;
esac
echo "PASS: archive contains the executables and both platform plugins"

TB_OMIT_QWINDOWS=1 EXPECT_MSG="missing platforms/qwindows.dll" \
    run_packager 1 "rejects an archive without qwindows.dll"
TB_OMIT_QOFFSCREEN=1 EXPECT_MSG="missing platforms/qoffscreen.dll" \
    run_packager 1 "rejects an archive without qoffscreen.dll"
TB_OMIT_CLI=1 EXPECT_MSG="missing torrent_builder.exe" \
    run_packager 1 "rejects an archive without torrent_builder.exe"
TB_OMIT_GUI=1 EXPECT_MSG="missing torrent_builder_gui.exe" \
    run_packager 1 "rejects an archive without torrent_builder_gui.exe"

TB_GUI_SMOKE_FAIL=1 \
    run_packager 1 "fails when the staged GUI smoke test fails"
TB_GUI_SMOKE_FAIL=extracted TB_TEST_DIST="$tmp/dist-atomic-fail" \
    run_packager 1 "fails when the extracted GUI smoke test fails"
if [ -e "$tmp/dist-atomic-fail/torrent_builder_1.0.0_windows_amd64.zip" ] || [ -e "$tmp/dist-atomic-fail/torrent_builder_1.0.0_windows_amd64.exe" ]; then
    echo "FAIL: a failed extracted smoke test must not publish the zip or the standalone exe" >&2
    ls -la "$tmp/dist-atomic-fail" >&2 || true
    exit 1
fi
echo "PASS: nothing is published when the extracted archive fails its smoke test"

TB_OMIT_QWINDOWS_DEPLOY=1 EXPECT_MSG="platforms/qwindows.dll missing from the bundle" \
    run_packager 1 "rejects a bundle without deployed qwindows"

mv "$mingw/lib/qt6/plugins/platforms/qoffscreen.dll" "$tmp/qoffscreen-lib.dll"
EXPECT_MSG="qoffscreen.dll not found" \
    run_packager 1 "rejects when qoffscreen.dll is absent from every plugin layout"
mkdir -p "$mingw/share/qt6/plugins/platforms"
printf 'share' > "$mingw/share/qt6/plugins/platforms/qoffscreen.dll"
run_packager 0 "falls back to the share/qt6 layout for qoffscreen.dll"
rm -f "$mingw/share/qt6/plugins/platforms/qoffscreen.dll"
mkdir -p "$mingw/plugins/platforms"
printf 'bare' > "$mingw/plugins/platforms/qoffscreen.dll"
run_packager 0 "falls back to the bare plugins layout for qoffscreen.dll"
rm -rf "$mingw/plugins"
mv "$tmp/qoffscreen-lib.dll" "$mingw/lib/qt6/plugins/platforms/qoffscreen.dll"

printf 'share' > "$mingw/share/qt6/plugins/platforms/qoffscreen.dll"
mkdir -p "$mingw/plugins/platforms"
printf 'bare' > "$mingw/plugins/platforms/qoffscreen.dll"
run_packager 0 "prefers the share layout when every qoffscreen layout exists"
offscreen_content="$(unzip -p "$tmp/dist/torrent_builder_1.0.0_windows_amd64.zip" platforms/qoffscreen.dll)"
if [ "$offscreen_content" != share ]; then
    echo "FAIL: expected the share-layout qoffscreen.dll to win, got: $offscreen_content" >&2
    exit 1
fi
rm -f "$mingw/share/qt6/plugins/platforms/qoffscreen.dll"
rm -rf "$mingw/plugins"

mv "$mingw/bin/windeployqt6.exe" "$tmp/windeployqt6.exe"
run_packager 0 "falls back to windeployqt.exe when windeployqt6.exe is absent"
mv "$tmp/windeployqt6.exe" "$mingw/bin/windeployqt6.exe"

mv "$mingw/bin/windeployqt.exe" "$tmp/windeployqt.exe"
run_packager 0 "windeployqt6.exe candidate runs when windeployqt.exe is absent"
mv "$tmp/windeployqt.exe" "$mingw/bin/windeployqt.exe"

TB_TEST_DO_BUILD=1 run_packager 0 "configures and builds through the cmake stub"
for cmake_flag in '-DCMAKE_BUILD_TYPE=Release' '-DTB_ENABLE_GUI=ON' '-DTB_REQUIRE_GUI=ON' '-DTORRENT_BUILDER_VERSION=1.0.0' 'MSYS Makefiles' '--target torrent_builder torrent_builder_gui'; do
    if ! grep -qF -- "$cmake_flag" "$tmp/cmake.args"; then
        echo "FAIL: the cmake stub did not record: $cmake_flag" >&2
        cat "$tmp/cmake.args" >&2
        exit 1
    fi
done
if ! grep -qE -- "-DCMAKE_PREFIX_PATH=$mingw( |$)" "$tmp/cmake.args"; then
    echo "FAIL: the cmake stub did not record the exact -DCMAKE_PREFIX_PATH value" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
fi
for cmake_path_flag in "-B $build" "--build $build"; do
    if ! grep -qF -- "$cmake_path_flag" "$tmp/cmake.args"; then
        echo "FAIL: the cmake stub did not record: $cmake_path_flag" >&2
        cat "$tmp/cmake.args" >&2
        exit 1
    fi
done
repo_root="$(dirname "$(dirname "$(dirname "$script")")")"
if ! grep -qF -- "-S $repo_root " "$tmp/cmake.args"; then
    echo "FAIL: cmake configure did not record the exact source dir" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
fi
cmake_calls="$(wc -l < "$tmp/cmake.args" | tr -d ' ')"
if [ "$cmake_calls" -ne 2 ]; then
    echo "FAIL: expected exactly one configure and one build cmake invocation, saw $cmake_calls" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
fi
TB_TEST_DO_BUILD=1 TB_FAKE_CMAKE_FAIL=configure \
    run_packager 1 "fails when cmake configure fails"
TB_TEST_DO_BUILD=1 TB_FAKE_CMAKE_FAIL=build \
    run_packager 1 "fails when cmake build fails"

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
for entry in torrent_builder.exe torrent_builder_gui.exe platforms/qwindows.dll platforms/qoffscreen.dll libtorrent-raster.dll libtorrent-cli.dll libpng16.dll libwebp.dll imageformats/qjpeg.dll libjpeg62.dll libturbojpeg.dll libturbojpeg2.dll README.md LICENSE; do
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
TB_FAKE_BUILD_TYPE=Debug EXPECT_MSG="--no-build requires a Release build tree" \
    run_packager 1 "rejects a Debug build tree under --no-build"
TB_FAKE_BUILD_TYPE= EXPECT_MSG="--no-build requires a Release build tree" \
    run_packager 1 "rejects a build tree with no build type under --no-build"
TB_FAKE_BUILD_TYPE=ReleaseCandidate EXPECT_MSG="--no-build requires a Release build tree" \
    run_packager 1 "rejects a ReleaseCandidate build tree under --no-build"
TB_FAKE_BUILD_TYPE=release EXPECT_MSG="--no-build requires a Release build tree" \
    run_packager 1 "rejects a lowercase release build tree under --no-build"

case "$(uname -m)" in
    aarch64|arm64) tb_host_arch=arm64 ;;
    *) tb_host_arch=amd64 ;;
esac
TB_TEST_UNSET_MINGW_PREFIX=1 TB_TEST_MSYSTEM= TB_TEST_ARCH="$tb_host_arch" EXPECT_MSG="MINGW_PREFIX is not set" \
    run_packager 1 "rejects an unset MSYSTEM without MINGW_PREFIX"
TB_TEST_PATH_MODE=noldd EXPECT_MSG="ldd is required" \
    run_packager 1 "rejects a PATH without ldd"
TB_TEST_PATH_MODE=noawk EXPECT_MSG="awk is required" \
    run_packager 1 "rejects a PATH without awk"
TB_TEST_PATH_MODE=nounzip EXPECT_MSG="unzip is required" \
    run_packager 1 "rejects a PATH without unzip"
TB_TEST_PATH_MODE=nostrip \
    run_packager 0 "packages without strip when strip is absent"

TB_FAKE_LDD_FAIL=1 EXPECT_MSG="failed to list runtime dependencies" \
    run_packager 1 "aborts when ldd fails for a staged plugin"
TB_FAKE_DEEP_CHAIN=1 EXPECT_MSG="runtime DLL collection did not converge after 10 passes" \
    run_packager 1 "rejects a DLL chain deeper than the collection passes"

: >> "$tmp/strip.args.prefix"
strip_prefix_before="$(wc -l < "$tmp/strip.args.prefix" | tr -d ' ')"
TB_TEST_PREFIX="$onlyprefix" \
    run_packager 0 "finds strip through the MINGW_PREFIX PATH export"
strip_prefix_after="$(wc -l < "$tmp/strip.args.prefix" | tr -d ' ')"
if [ "$strip_prefix_after" -le "$strip_prefix_before" ]; then
    echo "FAIL: strip was not invoked from the custom MINGW_PREFIX/bin" >&2
    exit 1
fi

TB_TEST_PATH_MODE=failmv TB_TEST_DIST="$tmp/dist-publish-fail" \
    run_packager 1 "fails when publishing the zip fails"
if [ -e "$tmp/dist-publish-fail/torrent_builder_1.0.0_windows_amd64.zip" ] || [ -e "$tmp/dist-publish-fail/torrent_builder_1.0.0_windows_amd64.exe" ]; then
    echo "FAIL: a failed publish must not leave partial final assets" >&2
    ls -la "$tmp/dist-publish-fail" >&2 || true
    exit 1
fi
echo "PASS: a failed publish leaves no partial final assets"

mkdir -p "$tmp/dist-publish-fail-final"
printf 'sentinel-zip' > "$tmp/dist-publish-fail-final/torrent_builder_1.0.0_windows_amd64.zip"
printf 'sentinel-exe' > "$tmp/dist-publish-fail-final/torrent_builder_1.0.0_windows_amd64.exe"
: > "$tmp/mv.args"
TB_FAKE_MV_MODE=final TB_TEST_PATH_MODE=failmv TB_TEST_DIST="$tmp/dist-publish-fail-final" \
    run_packager 1 "fails when the final publish rename fails"
if [ "$(cat "$tmp/dist-publish-fail-final/torrent_builder_1.0.0_windows_amd64.zip")" != sentinel-zip ] || [ "$(cat "$tmp/dist-publish-fail-final/torrent_builder_1.0.0_windows_amd64.exe")" != sentinel-exe ]; then
    echo "FAIL: a failed final rename must preserve the previous final assets" >&2
    ls -la "$tmp/dist-publish-fail-final" >&2 || true
    exit 1
fi
publish_mv_calls="$(grep -cF -- '/.publish.' "$tmp/mv.args" || true)"
if [ "$publish_mv_calls" -lt 2 ]; then
    echo "FAIL: expected the zip staged through .publish and the final rename sourced from .publish, saw $publish_mv_calls" >&2
    cat "$tmp/mv.args" >&2
    exit 1
fi
echo "PASS: a failed final rename leaves no final assets and staging came first"

mkdir -p "$tmp/dist-publish-fail-exe"
printf 'sentinel-zip' > "$tmp/dist-publish-fail-exe/torrent_builder_1.0.0_windows_amd64.zip"
printf 'sentinel-exe' > "$tmp/dist-publish-fail-exe/torrent_builder_1.0.0_windows_amd64.exe"
TB_FAKE_MV_MODE=finalexe TB_TEST_PATH_MODE=failmv TB_TEST_DIST="$tmp/dist-publish-fail-exe" \
    run_packager 1 "fails when the final exe rename fails"
if [ -e "$tmp/dist-publish-fail-exe/torrent_builder_1.0.0_windows_amd64.zip" ]; then
    echo "FAIL: the published zip must be rolled back when the exe rename fails" >&2
    ls -la "$tmp/dist-publish-fail-exe" >&2 || true
    exit 1
fi
if [ "$(cat "$tmp/dist-publish-fail-exe/torrent_builder_1.0.0_windows_amd64.exe")" != sentinel-exe ]; then
    echo "FAIL: the previous standalone exe must be preserved" >&2
    exit 1
fi
echo "PASS: a failed exe rename rolls back the zip and preserves the previous exe"

TB_TEST_DIST="$tmp/nested/deep/dist" \
    run_packager 0 "creates a nested dist dir with missing parents"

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

mkdir -p "$tmp/o'brien's dir"
: > "$tmp/ps.args"
TB_TEST_TMPDIR="$tmp/o'brien's dir" TB_TEST_DIST="$tmp/dist'o's dir" \
    run_packager 0 "packages from a path with two apostrophes"
if [ ! -f "$tmp/dist'o's dir/torrent_builder_1.0.0_windows_amd64.zip" ]; then
    echo "FAIL: expected the apostrophe path package in the dist dir" >&2
    exit 1
fi
doubled_count="$(grep -oF -- "o''brien''s dir" "$tmp/ps.args" | wc -l | tr -d ' ' || true)"
if [ "$doubled_count" -lt 2 ]; then
    echo "FAIL: expected both apostrophes doubled in both the staged and zip PowerShell paths, saw $doubled_count" >&2
    cat "$tmp/ps.args" >&2
    exit 1
fi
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
