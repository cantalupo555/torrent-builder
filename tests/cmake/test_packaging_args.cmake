# Exercises the argument parsers of the packaging scripts through their public
# entry points. Argument cases exit before building; the render case drives the
# packager with stub strip/nfpm binaries, so the test only needs bash.

if(NOT DEFINED TEST_BASH OR NOT DEFINED TEST_PACKAGING_SCRIPT)
    message(FATAL_ERROR "TEST_BASH and TEST_PACKAGING_SCRIPT are required")
endif()

set(workdir "${CMAKE_CURRENT_LIST_DIR}/../..")

function(expect_exit_for script expected description)
    execute_process(
        COMMAND "${TEST_BASH}" "${script}" ${ARGN}
        WORKING_DIRECTORY "${workdir}"
        RESULT_VARIABLE rc
        OUTPUT_VARIABLE out
        ERROR_VARIABLE err
    )
    if(NOT rc EQUAL expected)
        message(FATAL_ERROR
            "FAIL: ${description}: expected exit ${expected}, got ${rc}\n${out}\n${err}")
    endif()
    message(STATUS "PASS: ${description}")
endfunction()

# Like expect_exit_for, but also pins the failure to a specific message so a
# different error that happens to exit with the same code cannot pass.
function(expect_exit_message script expected pattern description)
    execute_process(
        COMMAND "${TEST_BASH}" "${script}" ${ARGN}
        WORKING_DIRECTORY "${workdir}"
        RESULT_VARIABLE rc
        OUTPUT_VARIABLE out
        ERROR_VARIABLE err
    )
    if(NOT rc EQUAL expected)
        message(FATAL_ERROR
            "FAIL: ${description}: expected exit ${expected}, got ${rc}\n${out}\n${err}")
    endif()
    if(NOT err MATCHES "${pattern}")
        message(FATAL_ERROR
            "FAIL: ${description}: stderr does not match '${pattern}'\n${out}\n${err}")
    endif()
    message(STATUS "PASS: ${description}")
endfunction()

function(expect_exit expected description)
    expect_exit_for("${TEST_PACKAGING_SCRIPT}" ${expected} "${description}" ${ARGN})
endfunction()

# Derive the host architecture the same way packaging/common.sh does, since
# the packagers reject a cross-arch request.
set(host_arch "")
if(DEFINED ENV{MSYSTEM})
    if("$ENV{MSYSTEM}" STREQUAL "CLANGARM64")
        set(host_arch arm64)
    elseif("$ENV{MSYSTEM}" STREQUAL "UCRT64" OR "$ENV{MSYSTEM}" STREQUAL "MINGW64")
        set(host_arch amd64)
    else()
        message(FATAL_ERROR
            "unsupported MSYSTEM for the packaging test: $ENV{MSYSTEM} "
            "(expected UCRT64, MINGW64 or CLANGARM64)")
    endif()
else()
    execute_process(
        COMMAND "${TEST_BASH}" -c "uname -m"
        OUTPUT_VARIABLE host_machine
        OUTPUT_STRIP_TRAILING_WHITESPACE
    )
    string(TOLOWER "${host_machine}" host_machine)
    if(host_machine MATCHES "^(x86_64|amd64)$")
        set(host_arch amd64)
    elseif(host_machine MATCHES "^(aarch64|arm64)$")
        set(host_arch arm64)
    endif()
endif()
if(NOT host_arch)
    message(FATAL_ERROR "unsupported host architecture: ${host_machine}")
endif()
if(host_arch STREQUAL "amd64")
    set(other_arch arm64)
else()
    set(other_arch amd64)
endif()

# Every failure case runs with --no-build and a nonexistent build dir, so a
# parser regression fails the test instead of triggering a full build of the
# developer's build/ tree.
set(SAFE_ARGS --no-build --build-dir /nonexistent-tb-build)

expect_exit(0 "help exits 0" --help)
expect_exit(0 "short help exits 0" -h)
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "are required"
    "missing --arch" ${SAFE_ARGS} --version 1.0.0)
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "are required"
    "missing --version" ${SAFE_ARGS} --arch ${host_arch})
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "requires a value"
    "missing value for --version" ${SAFE_ARGS} --version)
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "requires a value"
    "missing value for --arch" ${SAFE_ARGS} --version 1.0.0 --arch)
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "requires a value"
    "missing value for --dist-dir"
    ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --dist-dir)
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "requires a value"
    "option used as a value for --dist-dir"
    ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --dist-dir --no-build)
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "requires a value"
    "missing value for --build-dir"
    ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --build-dir)
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "requires a value"
    "option used as a value for --build-dir"
    ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --build-dir --no-build)
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "unsupported arch"
    "unsupported arch" ${SAFE_ARGS} --version 1.0.0 --arch x86_64)
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "invalid version"
    "invalid version characters" ${SAFE_ARGS} --version "1.0*x" --arch ${host_arch})
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "invalid version"
    "rejects slash in --version" ${SAFE_ARGS} --version "1.0/x" --arch ${host_arch})
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "invalid version"
    "rejects # in --version" ${SAFE_ARGS} --version "1.0#x" --arch ${host_arch})
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "unknown argument"
    "unknown argument" ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --bogus)
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "does not match the host architecture"
    "rejects a cross-arch package"
    ${SAFE_ARGS} --version 1.0.0 --arch ${other_arch})
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "must not contain glob characters"
    "rejects glob characters in --build-dir"
    ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --build-dir "out[1]")
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "must not contain glob characters"
    "rejects * in --build-dir"
    ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --build-dir "out*1")
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "must not contain glob characters"
    "rejects ? in --build-dir"
    ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --build-dir "out?1")
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "must not contain glob characters"
    "rejects a backslash in --build-dir"
    ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --build-dir "out\\release")
# The "{" case runs through the generated run-brace.sh below: a literal brace
# in an argv element is expanded/stripped by the Windows command-line
# conversion before the script sees it.
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "must not contain glob characters"
    "rejects } in --build-dir"
    ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --build-dir "out}1")
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 1 "expected binary not found"
    "accepts valid options and checks the binaries before nfpm"
    --version 1.0.0 --arch ${host_arch} --no-build --build-dir /nonexistent-tb-build)
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 1 "expected binary not found"
    "accepts a prerelease version"
    --version 2.0.0-rc1 --arch ${host_arch} --no-build --build-dir /nonexistent-tb-build)
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 1 "expected binary not found"
    "accepts build metadata"
    --version 2.0.0+build --arch ${host_arch} --no-build --build-dir /nonexistent-tb-build)

# Build the stub tree through bash so the paths and permissions match what the
# packager sees. A native CMake on Windows would write /tmp/... to the drive
# root instead of the MSYS mount.
set(stub_setup [=[
dir="$(mktemp -d "${TMPDIR:-/tmp}/tb-stub.XXXXXXXX")"
cat > "$dir/torrent_builder" <<'STUB'
#!/bin/sh
printf 'torrent_builder 9.9.9\r\n'
STUB
cat > "$dir/torrent_builder_gui" <<'STUB'
#!/bin/sh
exit 0
STUB
chmod +x "$dir/torrent_builder" "$dir/torrent_builder_gui"
printf '%s\n' "$dir"
]=])
execute_process(
    COMMAND "${TEST_BASH}" -c "${stub_setup}"
    OUTPUT_VARIABLE stub_dir
    OUTPUT_STRIP_TRAILING_WHITESPACE
    RESULT_VARIABLE stub_rc)
if(NOT stub_rc EQUAL 0 OR NOT stub_dir)
    message(FATAL_ERROR "could not create the stub build tree")
endif()
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 1
    "reports 'torrent_builder 9.9.9', expected version 1.0.0"
    "rejects a binary reporting another version"
    --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${stub_dir}")
execute_process(COMMAND "${TEST_BASH}" -c "rm -rf -- '${stub_dir}'")

# Architecture cases: a version-correct build tree whose object files report
# the other architecture, a universal binary, or the other architecture only for
# the GUI. The wrappers put a fake file(1) on PATH so the test works on every
# host and the guards, not the C++ build, decide the result.
set(arch_setup [=[
set -e
script="$1"; host_arch="$2"; other_arch="$3"
dir="$(mktemp -d "${TMPDIR:-/tmp}/tb-arch.XXXXXXXX")"
cat > "$dir/torrent_builder" <<'STUB'
#!/bin/sh
printf 'torrent_builder 1.0.0\n'
STUB
cat > "$dir/torrent_builder_gui" <<'STUB'
#!/bin/sh
printf 'torrent-builder-gui %s\n' "${TB_FAKE_GUI_VERSION:-1.0.0}"
STUB
chmod +x "$dir/torrent_builder" "$dir/torrent_builder_gui"
mkdir -p "$dir/bin"
cat > "$dir/bin/file" <<'STUB'
#!/bin/sh
fake="${TB_FAKE_ARCH:-amd64}"
case "$*" in
    *torrent_builder_gui*) fake="${TB_FAKE_GUI_ARCH:-$fake}" ;;
esac
if [ "$fake" = "universal" ]; then
    echo "Mach-O universal binary with 2 architectures: [x86_64] [arm64]"
elif [ "$fake" = "arm64" ]; then
    echo "ELF 64-bit LSB pie executable, ARM aarch64, version 1 (SYSV)"
else
    echo "ELF 64-bit LSB pie executable, x86-64, version 1 (SYSV)"
fi
STUB
chmod +x "$dir/bin/file"
cat > "$dir/run.sh" <<EOF
#!/bin/sh
PATH="$dir/bin:\$PATH" TB_FAKE_ARCH="$other_arch" TB_FAKE_GUI_ARCH="$host_arch" exec "$script" "\$@"
EOF
cat > "$dir/run-gui.sh" <<EOF
#!/bin/sh
PATH="$dir/bin:\$PATH" TB_FAKE_ARCH="$host_arch" TB_FAKE_GUI_ARCH="$other_arch" exec "$script" "\$@"
EOF
cat > "$dir/run-universal.sh" <<EOF
#!/bin/sh
PATH="$dir/bin:\$PATH" TB_FAKE_ARCH=universal TB_FAKE_GUI_ARCH="$host_arch" exec "$script" "\$@"
EOF
cat > "$dir/run-gui-version.sh" <<EOF
#!/bin/sh
PATH="$dir/bin:\$PATH" TB_FAKE_ARCH="$host_arch" TB_FAKE_GUI_ARCH="$host_arch" TB_FAKE_GUI_VERSION=9.9.9 exec "$script" "\$@"
EOF
cat > "$dir/run-nofile.sh" <<EOF
#!/bin/sh
PATH="$dir/nofilebin" exec "$script" "\$@"
EOF
brace_open="$(printf '\173')"
brace_close="$(printf '\175')"
cat > "$dir/run-brace.sh" <<EOF
#!/bin/sh
exec "$script" --version 1.0.0 --arch "$host_arch" --no-build --build-dir "out${brace_open}1"
EOF
cat > "$dir/run-brace-close.sh" <<EOF
#!/bin/sh
exec "$script" --version 1.0.0 --arch "$host_arch" --no-build --build-dir "out${brace_close}1"
EOF
chmod +x "$dir/run.sh" "$dir/run-gui.sh" "$dir/run-universal.sh" "$dir/run-gui-version.sh" "$dir/run-nofile.sh" "$dir/run-brace.sh" "$dir/run-brace-close.sh"
mkdir -p "$dir/nofilebin"
for tool in bash sh cat chmod cp dirname basename mkdir mktemp rm sed tr grep env ls uname; do
    target="$(type -P "$tool" 2>/dev/null || true)"
    if [ -n "$target" ]; then
        printf '#!/bin/sh\nexec %s "$@"\n' "$(printf '%q' "$target")" > "$dir/nofilebin/$tool"
        chmod +x "$dir/nofilebin/$tool"
    else
        echo "FAIL: no $tool on PATH to build the no-file farm" >&2
        exit 1
    fi
done
printf '%s\n' "$dir"
]=])
execute_process(
    COMMAND "${TEST_BASH}" -c "${arch_setup}" _ "${TEST_PACKAGING_SCRIPT}" "${host_arch}" "${other_arch}"
    OUTPUT_VARIABLE arch_dir
    OUTPUT_STRIP_TRAILING_WHITESPACE
    RESULT_VARIABLE arch_rc)
if(NOT arch_rc EQUAL 0 OR NOT arch_dir)
    message(FATAL_ERROR "could not create the architecture test tree")
endif()
expect_exit_message("${arch_dir}/run.sh" 1
    "torrent_builder is not an ${host_arch} binary"
    "rejects a build tree from another architecture"
    --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-gui.sh" 1
    "torrent_builder_gui is not an ${host_arch} binary"
    "rejects a GUI binary from another architecture"
    --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-universal.sh" 1
    "universal binary"
    "rejects a universal binary"
    --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-gui-version.sh" 1
    "torrent_builder_gui reports 'torrent-builder-gui 9.9.9', expected version 1.0.0"
    "rejects a stale Linux GUI version"
    --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-nofile.sh" 1
    "file is required to validate the architecture"
    "rejects a build tree on a host without file(1)"
    --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-brace.sh" 2 "must not contain glob characters"
    "rejects { in --build-dir")
expect_exit_message("${arch_dir}/run-brace-close.sh" 2 "must not contain glob characters"
    "rejects } in --build-dir")
execute_process(COMMAND "${TEST_BASH}" -c "rm -rf -- '${arch_dir}'")

# Rendering case: a fake nfpm captures the generated config and a fake strip
# records its arguments instead of touching the shell stubs. The assertion
# lives in bash so the paths are the ones the scripts see (native CMake
# resolves /tmp differently on Windows). The build dir mixes #, & and an
# apostrophe so the sed replacement escaping is exercised. The dist dir is a
# nested path that does not exist yet, so the assets prove the packager creates
# it (plain mkdir would fail on the missing parent).
set(render_setup [=[
set -e
script="$1"; arch="$2"; version="${3:-1.0.0}"; cli_version="${4:-$version}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/tb-render.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT
build="$tmp/out #1 & a'b c"
mkdir -p "$build" "$tmp/bin"
cat > "$build/torrent_builder" <<STUB
#!/bin/sh
printf 'torrent_builder ${cli_version}\r\n'
STUB
cat > "$build/torrent_builder_gui" <<STUB
#!/bin/sh
printf 'torrent-builder-gui ${version}\r\n'
STUB
chmod +x "$build/torrent_builder" "$build/torrent_builder_gui"
cat > "$tmp/bin/strip" <<'STUB'
#!/bin/sh
printf '%s\n' "$@" >> "$TB_STRIP_CAPTURE"
STUB
cat > "$tmp/bin/nfpm" <<'STUB'
#!/bin/sh
out=""
pkg=""
while [ $# -gt 0 ]; do
    case "$1" in
        -f) cp "$2" "$TB_CAPTURE"; shift 2 ;;
        -t) out="$2"; shift 2 ;;
        -p) pkg="$2"; shift 2 ;;
        *) shift ;;
    esac
done
if [ -n "$out" ] && [ -n "$pkg" ]; then
    : > "$out/package.${pkg}"
fi
exit 0
STUB
cat > "$tmp/bin/file" <<'STUB'
#!/bin/sh
if [ "${TB_FAKE_ARCH:-amd64}" = "arm64" ]; then
    echo "ELF 64-bit LSB pie executable, ARM aarch64, version 1 (SYSV)"
else
    echo "ELF 64-bit LSB pie executable, x86-64, version 1 (SYSV)"
fi
STUB
chmod +x "$tmp/bin/strip" "$tmp/bin/nfpm" "$tmp/bin/file"
PATH="$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm.yaml" TB_STRIP_CAPTURE="$tmp/strip.args" \
    TB_FAKE_ARCH="$arch" \
    "$script" --version "$version" --arch "$arch" --no-build --build-dir "$build" \
    --dist-dir "$tmp/dist/nested"
for asset in \
    "$tmp/dist/nested/torrent_builder_${version}_linux_${arch}" \
    "$tmp/dist/nested/torrent_builder_${version}_linux_${arch}.deb" \
    "$tmp/dist/nested/torrent_builder_${version}_linux_${arch}.rpm"
do
    if [ ! -f "$asset" ]; then
        echo "missing packaged asset: $asset" >&2
        exit 1
    fi
done
if [ ! -f "$tmp/nfpm.yaml" ]; then
    echo "the fake nfpm did not capture a config" >&2
    exit 1
fi
# Exactly one strip call, with both binaries: a dropped block or a dropped
# argument would ship unstripped packages.
expected_strip="--strip-unneeded
$build/torrent_builder
$build/torrent_builder_gui"
if [ "$(cat "$tmp/strip.args" 2>/dev/null)" != "$expected_strip" ]; then
    echo "strip was not called with exactly:" >&2
    printf '%s\n' "$expected_strip" >&2
    echo "captured arguments:" >&2
    cat "$tmp/strip.args" >&2 || true
    exit 1
fi
yaml_path="$(printf '%s' "$build" | sed "s/'/''/g")"
for binary in torrent_builder torrent_builder_gui; do
    expected="src: '${yaml_path}/${binary}'"
    if ! grep -Fq -- "$expected" "$tmp/nfpm.yaml"; then
        echo "rendered config does not contain: $expected" >&2
        cat "$tmp/nfpm.yaml" >&2
        exit 1
    fi
done
if ! grep -Fq "version: ${version}" "$tmp/nfpm.yaml"; then
    echo "rendered config does not contain the package version" >&2
    cat "$tmp/nfpm.yaml" >&2
    exit 1
fi
if ! grep -Fq "arch: ${arch}" "$tmp/nfpm.yaml"; then
    echo "rendered config does not contain the target architecture" >&2
    cat "$tmp/nfpm.yaml" >&2
    exit 1
fi
sed -n '/^depends:/,/^overrides:/p' "$tmp/nfpm.yaml" > "$tmp/nfpm-deb-depends"
for rendered_dep in 'curl' 'libxcb-cursor0' 'libssl3t64 | libssl3' 'libc6 (>= 2.39)' 'libqt6dbus6t64 | libqt6dbus6'; do
    if ! grep -qxF -- "  - ${rendered_dep}" "$tmp/nfpm-deb-depends"; then
        echo "rendered config does not contain dependency: ${rendered_dep}" >&2
        cat "$tmp/nfpm.yaml" >&2
        exit 1
    fi
done
# The version floors are what make the packages refuse a libtorrent older than
# the build requires; a dropped dependency line only fails at install time.
for dep in \
    '- libtorrent-rasterbar2.0t64 (>= 2.0.10) | libtorrent-rasterbar2.0 (>= 2.0.10)' \
    '- rb_libtorrent >= 2.0.10'
do
    if ! grep -Fq -- "$dep" "$tmp/nfpm.yaml"; then
        echo "rendered config does not contain: $dep" >&2
        cat "$tmp/nfpm.yaml" >&2
        exit 1
    fi
done
]=])
function(run_render_case version)
    execute_process(
        COMMAND "${TEST_BASH}" -c "${render_setup}" _ "${TEST_PACKAGING_SCRIPT}"
            "${host_arch}" "${version}" "${version}"
        WORKING_DIRECTORY "${workdir}"
        RESULT_VARIABLE render_rc
        OUTPUT_VARIABLE render_out
        ERROR_VARIABLE render_err)
    if(NOT render_rc EQUAL 0)
        message(FATAL_ERROR
            "FAIL: render case ${version}: dist dir, strip, version or build dir rendering\n${render_out}\n${render_err}")
    endif()
    message(STATUS "PASS: render case ${version}")
endfunction()

run_render_case(1.0.0)
run_render_case(1.0.0-rc1)
run_render_case(1.0.0+build)

# A prerelease tag must not be accepted against a binary that reports the base
# version: the CLI prints the raw display version, so both sides stay raw.
function(run_render_mismatch version cli_version)
    execute_process(
        COMMAND "${TEST_BASH}" -c "${render_setup}" _ "${TEST_PACKAGING_SCRIPT}"
            "${host_arch}" "${version}" "${cli_version}"
        WORKING_DIRECTORY "${workdir}"
        RESULT_VARIABLE render_rc
        OUTPUT_VARIABLE render_out
        ERROR_VARIABLE render_err)
    if(render_rc EQUAL 0)
        message(FATAL_ERROR "FAIL: render mismatch ${version}/${cli_version} unexpectedly succeeded")
    endif()
    if(NOT render_err MATCHES "reports 'torrent_builder ${cli_version}', expected version ${version}")
        message(FATAL_ERROR
            "FAIL: render mismatch ${version}/${cli_version}: unexpected stderr\n${render_out}\n${render_err}")
    endif()
    message(STATUS "PASS: render mismatch ${version}/${cli_version}")
endfunction()

run_render_mismatch(1.0.0-rc1 1.0.0)
run_render_mismatch(1.0.0 1.0.0-rc1)
run_render_mismatch(1.0.0 11.0.0)
run_render_mismatch(1.0.0 x1.0.0)

if(DEFINED TEST_VERIFY_SCRIPT)
    expect_exit_for("${TEST_VERIFY_SCRIPT}" 0 "verify help exits 0" --help)
    expect_exit_message("${TEST_VERIFY_SCRIPT}" 2 "--deb is required" "verify requires --deb")
    expect_exit_message("${TEST_VERIFY_SCRIPT}" 2 "requires a value"
        "verify rejects --deb without a value" --deb)
    expect_exit_message("${TEST_VERIFY_SCRIPT}" 2 "requires a value"
        "verify rejects --rpm without a value" --deb /tmp/torrent-builder.deb --rpm)
    expect_exit_message("${TEST_VERIFY_SCRIPT}" 2 "requires a value"
        "verify rejects --version without a value" --deb /tmp/torrent-builder.deb --version)
    expect_exit_message("${TEST_VERIFY_SCRIPT}" 2 "requires a value"
        "verify rejects an option as the --deb value" --deb --skip-containers)
    expect_exit_message("${TEST_VERIFY_SCRIPT}" 2 "unknown argument"
        "verify rejects an unknown argument" --bogus)
endif()
