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

# Parser errors print the usage text to stderr; pin both the message and
# the usage block so dropping a usage call in a branch cannot pass on the
# exit code and first line alone.
function(expect_parser_error script expected pattern description)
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
    if(NOT err MATCHES "Usage:")
        message(FATAL_ERROR
            "FAIL: ${description}: stderr does not contain Usage text\n${out}\n${err}")
    endif()
    message(STATUS "PASS: ${description}")
endfunction()

# Like expect_usage, but also pins a required substring of the usage text
# (an option line), so reducing usage() to a bare header cannot pass.
function(expect_usage_contains script description substring)
    execute_process(
        COMMAND "${TEST_BASH}" "${script}" --help
        WORKING_DIRECTORY "${workdir}"
        RESULT_VARIABLE rc
        OUTPUT_VARIABLE out
        ERROR_VARIABLE err
    )
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR
            "FAIL: ${description}: expected exit 0, got ${rc}\n${out}\n${err}")
    endif()
    if(NOT out MATCHES "Usage:")
        message(FATAL_ERROR
            "FAIL: ${description}: stdout does not contain Usage text\n${out}\n${err}")
    endif()
    string(FIND "${out}" "${substring}" match_pos)
    if(match_pos EQUAL -1)
        message(FATAL_ERROR
            "FAIL: ${description}: stdout does not contain '${substring}'\n${out}\n${err}")
    endif()
    message(STATUS "PASS: ${description}")
endfunction()

# Like expect_exit_for, but also pins the usage text on stdout so dropping the
# usage call (or the -h alternative) cannot pass on exit code alone.
function(expect_usage script description)
    execute_process(
        COMMAND "${TEST_BASH}" "${script}" ${ARGN}
        WORKING_DIRECTORY "${workdir}"
        RESULT_VARIABLE rc
        OUTPUT_VARIABLE out
        ERROR_VARIABLE err
    )
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR
            "FAIL: ${description}: expected exit 0, got ${rc}\n${out}\n${err}")
    endif()
    if(NOT out MATCHES "Usage:")
        message(FATAL_ERROR
            "FAIL: ${description}: stdout does not contain Usage text\n${out}\n${err}")
    endif()
    message(STATUS "PASS: ${description}")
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
expect_usage("${TEST_PACKAGING_SCRIPT}" "package --help prints usage" --help)
expect_usage("${TEST_PACKAGING_SCRIPT}" "package -h prints usage" -h)
expect_usage_contains("${TEST_PACKAGING_SCRIPT}" "package usage documents --version" "--version <x.y.z>")
expect_usage_contains("${TEST_PACKAGING_SCRIPT}" "package usage documents --arch" "--arch <amd64|arm64>")
expect_usage_contains("${TEST_PACKAGING_SCRIPT}" "package usage documents --build-dir" "--build-dir <dir>")
expect_usage_contains("${TEST_PACKAGING_SCRIPT}" "package usage documents --dist-dir" "--dist-dir <dir>")
expect_usage_contains("${TEST_PACKAGING_SCRIPT}" "package usage documents --no-build" "--no-build")
expect_parser_error("${TEST_PACKAGING_SCRIPT}" 2 "are required"
    "missing --arch" ${SAFE_ARGS} --version 1.0.0)
expect_parser_error("${TEST_PACKAGING_SCRIPT}" 2 "are required"
    "missing --version" ${SAFE_ARGS} --arch ${host_arch})
expect_parser_error("${TEST_PACKAGING_SCRIPT}" 2 "requires a value"
    "missing value for --version" ${SAFE_ARGS} --version)
expect_parser_error("${TEST_PACKAGING_SCRIPT}" 2 "requires a value"
    "missing value for --arch" ${SAFE_ARGS} --version 1.0.0 --arch)
expect_parser_error("${TEST_PACKAGING_SCRIPT}" 2 "requires a value"
    "missing value for --dist-dir"
    ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --dist-dir)
expect_parser_error("${TEST_PACKAGING_SCRIPT}" 2 "requires a value"
    "option used as a value for --dist-dir"
    ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --dist-dir --no-build)
expect_parser_error("${TEST_PACKAGING_SCRIPT}" 2 "requires a value"
    "missing value for --build-dir"
    ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --build-dir)
expect_parser_error("${TEST_PACKAGING_SCRIPT}" 2 "requires a value"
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
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "invalid version"
    "rejects & in --version" ${SAFE_ARGS} --version "1.0&x" --arch ${host_arch})
expect_exit_message("${TEST_PACKAGING_SCRIPT}" 2 "invalid version"
    "rejects backslash in --version" ${SAFE_ARGS} --version "1.0\\x" --arch ${host_arch})
expect_parser_error("${TEST_PACKAGING_SCRIPT}" 2 "unknown argument"
    "unknown argument" ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} --bogus)
expect_parser_error("${TEST_PACKAGING_SCRIPT}" 2 "unknown argument"
    "rejects a positional argument" ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} extra)
expect_parser_error("${TEST_PACKAGING_SCRIPT}" 2 "unknown argument"
    "rejects a single-dash argument" ${SAFE_ARGS} --version 1.0.0 --arch ${host_arch} -x)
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
    "accepts an uppercase prerelease version"
    --version 2.0.0-RC1 --arch ${host_arch} --no-build --build-dir /nonexistent-tb-build)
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
case "${1:-}" in
    --version) printf 'torrent_builder 9.9.9\r\n' ;;
    *) exit 1 ;;
esac
STUB
cat > "$dir/torrent_builder_gui" <<'STUB'
#!/bin/sh
case "${1:-}" in
    --version) printf 'torrent-builder-gui 1.0.0\r\n' ;;
    *) exit 1 ;;
esac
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
execute_process(COMMAND "${TEST_BASH}" -c 'rm -rf -- "$1"' _ "${stub_dir}")

# A binary printing the correct version but exiting nonzero must fail the
# packager (set -e on the command substitution) instead of publishing:
# the error output stays empty, unlike the arch and nfpm rejections.
set(verfail_setup [=[
dir="$(mktemp -d "${TMPDIR:-/tmp}/tb-verfail.XXXXXXXX")"
cat > "$dir/torrent_builder" <<'STUB'
#!/bin/sh
printf 'torrent_builder 1.0.0\n'
exit "${TB_VERFAIL_CLI_EXIT:-1}"
STUB
cat > "$dir/torrent_builder_gui" <<'STUB'
#!/bin/sh
printf 'torrent-builder-gui 1.0.0\n'
exit "${TB_VERFAIL_GUI_EXIT:-0}"
STUB
chmod +x "$dir/torrent_builder" "$dir/torrent_builder_gui"
printf '%s\n' "$dir"
]=])
set(verfail_setup_file "${CMAKE_CURRENT_BINARY_DIR}/tb-verfail-setup.sh")
file(WRITE "${verfail_setup_file}" "${verfail_setup}")
execute_process(
    COMMAND "${TEST_BASH}" "${verfail_setup_file}"
    OUTPUT_VARIABLE verfail_dir
    OUTPUT_STRIP_TRAILING_WHITESPACE
    RESULT_VARIABLE verfail_rc)
if(NOT verfail_rc EQUAL 0 OR NOT verfail_dir)
    message(FATAL_ERROR "could not create the version-exit stub tree")
endif()
execute_process(
    COMMAND "${TEST_BASH}" "${TEST_PACKAGING_SCRIPT}"
        --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${verfail_dir}"
    WORKING_DIRECTORY "${workdir}"
    RESULT_VARIABLE verfail_out_rc
    OUTPUT_VARIABLE verfail_out
    ERROR_VARIABLE verfail_err)
string(STRIP "${verfail_err}" verfail_err_stripped)
if(NOT verfail_out_rc EQUAL 1 OR NOT verfail_err_stripped STREQUAL "")
    message(FATAL_ERROR
        "FAIL: rejects a binary exiting nonzero after printing the correct version: expected exit 1 with empty stderr, got ${verfail_out_rc}\n${verfail_out}\n${verfail_err}")
endif()
message(STATUS "PASS: rejects a binary exiting nonzero after printing the correct version")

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
case "${1:-}" in
    --version) printf 'torrent_builder 1.0.0\n' ;;
    *) exit 1 ;;
esac
STUB
cat > "$dir/torrent_builder_gui" <<'STUB'
#!/bin/sh
case "${1:-}" in
    --version) printf 'torrent-builder-gui %s\n' "${TB_FAKE_GUI_VERSION:-1.0.0}" ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$dir/torrent_builder" "$dir/torrent_builder_gui"
mkdir -p "$dir/bin"
cat > "$dir/bin/file" <<'STUB'
#!/bin/sh
brief=0
for a in "$@"; do
    if [ "$a" = "-b" ]; then brief=1; fi
    last="$a"
done
fake="${TB_FAKE_ARCH:-amd64}"
case "$last" in
    *torrent_builder_gui*) fake="${TB_FAKE_GUI_ARCH:-$fake}" ;;
esac
if [ "$fake" = "universal" ]; then
    desc="Mach-O universal binary with 2 architectures: [x86_64] [arm64]"
elif [ "$fake" = "macho-amd64" ]; then
    desc="Mach-O 64-bit executable x86_64"
elif [ "$fake" = "macho-arm64" ]; then
    desc="Mach-O 64-bit executable arm64"
elif [ "$fake" = "pe-arm64" ]; then
    desc="PE32+ executable for MS Windows 6.00 (console), ARM64, 7 sections"
elif [ "$fake" = "arm64" ]; then
    desc="ELF 64-bit LSB pie executable, ARM aarch64, version 1 (SYSV)"
elif [ "$fake" = "unknown" ]; then
    desc="ELF 64-bit LSB pie executable, RISC-V RVC, version 1 (SYSV)"
else
    desc="ELF 64-bit LSB pie executable, x86-64, version 1 (SYSV)"
fi
if [ "$brief" = "1" ]; then
    printf '%s\n' "$desc"
else
    printf '%s: %s\n' "$last" "$desc"
fi
STUB
chmod +x "$dir/bin/file"
cat > "$dir/bin/readelf" <<'STUB'
#!/bin/sh
dyn=0
for a in "$@"; do
    if [ "$a" = "-d" ]; then dyn=1; fi
done
if [ "$dyn" != 1 ]; then
    echo "stub readelf: expected -d" >&2
    exit 1
fi
exit 0
STUB
chmod +x "$dir/bin/readelf"
mkdir -p "$dir/pebin"
cat > "$dir/pebin/uname" <<'STUB'
#!/bin/sh
echo aarch64
STUB
chmod +x "$dir/pebin/uname"
mkdir -p "$dir/badbin"
cat > "$dir/badbin/uname" <<'STUB'
#!/bin/sh
echo sparc64
STUB
chmod +x "$dir/badbin/uname"
mkdir -p "$dir/amd64bin"
cat > "$dir/amd64bin/uname" <<'STUB'
#!/bin/sh
echo amd64
STUB
chmod +x "$dir/amd64bin/uname"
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
cat > "$dir/run-pe-arm.sh" <<EOF
#!/bin/sh
MSYSTEM=CLANGARM64 PATH="$dir/pebin:$dir/bin:$dir/nofilebin" TB_FAKE_ARCH=pe-arm64 TB_FAKE_GUI_ARCH=pe-arm64 exec "$script" "\$@"
EOF
cat > "$dir/run-macho-amd64.sh" <<EOF
#!/bin/sh
MSYSTEM=MINGW64 PATH="$dir/bin:$dir/nofilebin" TB_FAKE_ARCH=macho-amd64 TB_FAKE_GUI_ARCH=macho-amd64 exec "$script" "\$@"
EOF
cat > "$dir/run-macho-arm64.sh" <<EOF
#!/bin/sh
MSYSTEM=CLANGARM64 PATH="$dir/bin:$dir/nofilebin" TB_FAKE_ARCH=macho-arm64 TB_FAKE_GUI_ARCH=macho-arm64 exec "$script" "\$@"
EOF
cat > "$dir/run-mingw64.sh" <<EOF
#!/bin/sh
MSYSTEM=MINGW64 PATH="$dir/bin:$dir/nofilebin" TB_FAKE_ARCH=amd64 TB_FAKE_GUI_ARCH=amd64 exec "$script" "\$@"
EOF
cat > "$dir/run-unknown-msystem.sh" <<EOF
#!/bin/sh
MSYSTEM=CLANG64 PATH="$dir/bin:$dir/nofilebin" exec "$script" "\$@"
EOF
cat > "$dir/run-unknown-uname.sh" <<EOF
#!/bin/sh
unset MSYSTEM BASH_ENV ENV
export PATH="$dir/badbin:$dir/bin:$dir/nofilebin"
. "$script" "\$@"
EOF
cat > "$dir/run-amd64-uname.sh" <<EOF
#!/bin/sh
unset MSYSTEM BASH_ENV ENV
export PATH="$dir/amd64bin:$dir/bin:$dir/nofilebin"
. "$script" "\$@"
EOF
mkdir -p "$dir/cli-only"
cp "$dir/torrent_builder" "$dir/cli-only/torrent_builder"
cat > "$dir/run-cli-only.sh" <<EOF
#!/bin/sh
PATH="$dir/bin:$dir/nofilebin" TB_FAKE_ARCH="$host_arch" TB_FAKE_GUI_ARCH="$host_arch" exec "$script" "\$@"
EOF
cat > "$dir/run-unknown-arch.sh" <<EOF
#!/bin/sh
PATH="$dir/bin:$dir/nofilebin" TB_FAKE_ARCH=unknown TB_FAKE_GUI_ARCH="$host_arch" exec "$script" "\$@"
EOF
cat > "$dir/run-unknown-gui-arch.sh" <<EOF
#!/bin/sh
PATH="$dir/bin:$dir/nofilebin" TB_FAKE_ARCH="$host_arch" TB_FAKE_GUI_ARCH=unknown exec "$script" "\$@"
EOF
mkdir -p "$dir/gui-only"
cp "$dir/torrent_builder_gui" "$dir/gui-only/torrent_builder_gui"
cat > "$dir/run-gui-only.sh" <<EOF
#!/bin/sh
PATH="$dir/bin:$dir/nofilebin" TB_FAKE_ARCH="$host_arch" TB_FAKE_GUI_ARCH="$host_arch" exec "$script" "\$@"
EOF
mkdir -p "$dir/nonexec"
cp "$dir/torrent_builder" "$dir/torrent_builder_gui" "$dir/nonexec/"
chmod 0644 "$dir/nonexec/torrent_builder"
mkdir -p "$dir/${other_arch}path"
cp "$dir/torrent_builder" "$dir/torrent_builder_gui" "$dir/${other_arch}path/"
cat > "$dir/run-armpath.sh" <<EOF
#!/bin/sh
PATH="$dir/bin:$dir/nofilebin" TB_FAKE_ARCH="$host_arch" TB_FAKE_GUI_ARCH="$host_arch" exec "$script" "\$@"
EOF
cat > "$dir/run-verfail-gui.sh" <<EOF
#!/bin/sh
PATH="$dir/bin:\$PATH" TB_FAKE_ARCH="$host_arch" TB_FAKE_GUI_ARCH="$host_arch" TB_VERFAIL_CLI_EXIT=0 TB_VERFAIL_GUI_EXIT=1 exec "$script" "\$@"
EOF
cat > "$dir/run-nonexec.sh" <<EOF
#!/bin/sh
PATH="$dir/bin:$dir/nofilebin" TB_FAKE_ARCH="$host_arch" TB_FAKE_GUI_ARCH="$host_arch" exec "$script" "\$@"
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
cat > "$dir/run-newline.sh" <<EOF
#!/bin/sh
exec "$script" --version 1.0.0 --arch "$host_arch" --no-build --build-dir "\$(printf 'out\\0121')"
EOF
cat > "$dir/run-cr.sh" <<EOF
#!/bin/sh
exec "$script" --version 1.0.0 --arch "$host_arch" --no-build --build-dir "\$(printf 'out\\0151')"
EOF
chmod +x "$dir/run.sh" "$dir/run-gui.sh" "$dir/run-universal.sh" "$dir/run-gui-version.sh" "$dir/run-nofile.sh" "$dir/run-pe-arm.sh" "$dir/run-brace.sh" "$dir/run-brace-close.sh" "$dir/run-macho-amd64.sh" "$dir/run-macho-arm64.sh" "$dir/run-mingw64.sh" "$dir/run-unknown-msystem.sh" "$dir/run-unknown-uname.sh" "$dir/run-cli-only.sh" "$dir/run-newline.sh" "$dir/run-cr.sh" "$dir/run-unknown-arch.sh" "$dir/run-unknown-gui-arch.sh" "$dir/run-gui-only.sh" "$dir/run-nonexec.sh" "$dir/run-amd64-uname.sh" "$dir/run-armpath.sh" "$dir/run-verfail-gui.sh"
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
expect_exit_message("${arch_dir}/run-pe-arm.sh" 1
    "nfpm not found in PATH"
    "accepts a PE ARM64 binary as arm64"
    --version 1.0.0 --arch arm64 --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-macho-amd64.sh" 1
    "nfpm not found in PATH"
    "accepts a Mach-O x86_64 binary as amd64"
    --version 1.0.0 --arch amd64 --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-macho-arm64.sh" 1
    "nfpm not found in PATH"
    "accepts a Mach-O arm64 binary as arm64"
    --version 1.0.0 --arch arm64 --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-mingw64.sh" 1
    "nfpm not found in PATH"
    "accepts MINGW64 as an amd64 host"
    --version 1.0.0 --arch amd64 --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-unknown-msystem.sh" 2
    "cannot determine the host architecture"
    "rejects an unsupported MSYSTEM host"
    --version 1.0.0 --arch amd64 --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-unknown-uname.sh" 2
    "cannot determine the host architecture"
    "rejects an unknown uname host"
    --version 1.0.0 --arch amd64 --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-amd64-uname.sh" 1
    "nfpm not found in PATH"
    "accepts an amd64 uname host"
    --version 1.0.0 --arch amd64 --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-armpath.sh" 1
    "nfpm not found in PATH"
    "accepts a host-arch binary under an opposite-arch build path"
    --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${arch_dir}/${other_arch}path")
execute_process(
    COMMAND "${TEST_BASH}" "${arch_dir}/run-verfail-gui.sh"
        --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${verfail_dir}"
    WORKING_DIRECTORY "${workdir}"
    RESULT_VARIABLE verfail_gui_rc
    OUTPUT_VARIABLE verfail_gui_out
    ERROR_VARIABLE verfail_gui_err)
string(STRIP "${verfail_gui_err}" verfail_gui_err_stripped)
if(NOT verfail_gui_rc EQUAL 1 OR NOT verfail_gui_err_stripped STREQUAL "")
    message(FATAL_ERROR
        "FAIL: rejects the GUI exiting nonzero after printing the correct version: expected exit 1 with empty stderr, got ${verfail_gui_rc}\n${verfail_gui_out}\n${verfail_gui_err}")
endif()
message(STATUS "PASS: rejects the GUI exiting nonzero after printing the correct version")
execute_process(COMMAND "${TEST_BASH}" -c 'rm -rf -- "$1"' _ "${verfail_dir}")
expect_exit_message("${arch_dir}/run-cli-only.sh" 1
    "expected binary not found: ${arch_dir}/cli-only/torrent_builder_gui"
    "rejects a build tree without the GUI binary"
    --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${arch_dir}/cli-only")
expect_exit_message("${arch_dir}/run-unknown-arch.sh" 1
    "torrent_builder is not an ${host_arch} binary"
    "rejects a build tree whose file description names no known architecture"
    --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-unknown-gui-arch.sh" 1
    "torrent_builder_gui is not an ${host_arch} binary"
    "rejects a GUI binary whose file description names no known architecture"
    --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${arch_dir}")
expect_exit_message("${arch_dir}/run-gui-only.sh" 1
    "expected binary not found: ${arch_dir}/gui-only/torrent_builder"
    "rejects a build tree without the CLI binary"
    --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${arch_dir}/gui-only")
# Under MSYS2 the executable bit is synthesized for scripts, so a
# chmod 0644 stub still passes [ -x ] and this fixture cannot trip the
# packager loop there (Windows CI run 49047736534); the POSIX legs pin it.
if(DEFINED ENV{MSYSTEM})
    message(STATUS
        "SKIP: non-executable CLI fixture under MSYSTEM (mode bits synthesized for scripts; pinned on POSIX legs)")
else()
    expect_exit_message("${arch_dir}/run-nonexec.sh" 1
        "expected binary not found: ${arch_dir}/nonexec/torrent_builder"
        "rejects a build tree whose CLI binary is not executable"
        --version 1.0.0 --arch ${host_arch} --no-build --build-dir "${arch_dir}/nonexec")
endif()
expect_exit_message("${arch_dir}/run-brace.sh" 2 "must not contain glob characters"
    "rejects { in --build-dir")
expect_exit_message("${arch_dir}/run-brace-close.sh" 2 "must not contain glob characters"
    "rejects } in --build-dir")
expect_exit_message("${arch_dir}/run-newline.sh" 2 "must not contain glob characters"
    "rejects a newline in --build-dir")
expect_exit_message("${arch_dir}/run-cr.sh" 2 "must not contain glob characters"
    "rejects a carriage return in --build-dir")
execute_process(COMMAND "${TEST_BASH}" -c 'rm -rf -- "$1"' _ "${arch_dir}")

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
mkdir -p "$tmp/packager-tmp"
export TMPDIR="$tmp/packager-tmp"
export TB_NFPM_CAPTURE="$tmp/nfpm.args"
build="$tmp/out #1 & a'b c"
dist="$tmp/dist #&'nested/deeper"
mkdir -p "$build" "$tmp/bin"
cat > "$build/torrent_builder" <<STUB
#!/bin/sh
case "\${1:-}" in
    --version) printf 'torrent_builder ${cli_version}\r\n' ;;
    *) exit 1 ;;
esac
STUB
cat > "$build/torrent_builder_gui" <<STUB
#!/bin/sh
case "\${1:-}" in
    --version) printf 'torrent-builder-gui ${version}\r\n' ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$build/torrent_builder" "$build/torrent_builder_gui"
cat > "$tmp/bin/strip" <<'STUB'
#!/bin/sh
printf '%s\n' "$@" >> "$TB_STRIP_CAPTURE"
for arg in "$@"; do
    case "$arg" in
        -*) ;;
        *) printf '# stripped\n' >> "$arg" ;;
    esac
done
STUB
cat > "$tmp/bin/nfpm" <<'STUB'
#!/bin/sh
if [ "${1:-}" != "package" ]; then
    echo "stub nfpm: expected package subcommand, got: $*" >&2
    exit 1
fi
printf '%s\n' "$@" >> "${TB_NFPM_CAPTURE:-/dev/null}"
out=""
pkg=""
while [ $# -gt 0 ]; do
    case "$1" in
        -f) cfg="$2"; cp "$2" "$TB_CAPTURE"; shift 2 ;;
        -t) out="$2"; shift 2 ;;
        -p) pkg="$2"; shift 2 ;;
        *) shift ;;
    esac
done
if [ -n "$out" ] && [ -n "$pkg" ]; then
    if { [ "${TB_NFPM_SINGLE:-0}" = 1 ] && [ "$pkg" = rpm ]; } || \
       { [ "${TB_NFPM_SINGLE:-0}" = 2 ] && [ "$pkg" = deb ]; }; then
        :
    else
        printf '%s\n' "$pkg" > "$out/package.${pkg}"
    fi
fi
if [ "${TB_NFPM_DELETE_BUILD:-0}" = 1 ] && [ "$pkg" = rpm ]; then
    rm -f "$(dirname "$cfg")/torrent_builder"
fi
if [ "${TB_NFPM_FAIL:-0}" = 1 ] && { [ -z "${TB_NFPM_FAIL_FMT:-}" ] || [ "${TB_NFPM_FAIL_FMT}" = "$pkg" ]; }; then
    echo "stub nfpm: failing after writing package" >&2
    exit 1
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
cat > "$tmp/bin/readelf" <<'STUB'
#!/bin/sh
dyn=0
last=""
for a in "$@"; do
    case "$a" in
        -d) dyn=1 ;;
        *) last="$a" ;;
    esac
done
if [ "$dyn" != 1 ]; then
    echo "stub readelf: expected -d" >&2
    exit 1
fi
mode="${TB_FAKE_READELF_LIBYAML:-0}"
if [ "$mode" = fail ]; then
    echo "stub readelf: failing inspection" >&2
    exit 1
fi
hit=0
case "$last" in
    *torrent_builder_gui) case "$mode" in gui|both|1) hit=1 ;; esac ;;
    *torrent_builder) case "$mode" in cli|both|1) hit=1 ;; esac ;;
esac
if [ "$hit" = 1 ]; then
    printf ' 0x0000000000000001 (NEEDED)             Shared library: [libyaml-cpp.so.0.8]\n'
fi
exit 0
STUB
chmod +x "$tmp/bin/strip" "$tmp/bin/nfpm" "$tmp/bin/file" "$tmp/bin/readelf"
# Run the packager by absolute path from outside the repo: it must resolve
# its template and tree through $ROOT (common.sh cd), not the caller's cwd.
cd "$tmp"
PATH="$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm.yaml" TB_STRIP_CAPTURE="$tmp/strip.args" \
    TB_FAKE_ARCH="$arch" \
    "$script" --version "$version" --arch "$arch" --no-build --build-dir "$build" \
    --dist-dir "$dist"
for asset in \
    "$dist/torrent_builder_${version}_linux_${arch}" \
    "$dist/torrent_builder_${version}_linux_${arch}.deb" \
    "$dist/torrent_builder_${version}_linux_${arch}.rpm"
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
for fmt in deb rpm; do
    if ! grep -Fxq "$fmt" "$dist/torrent_builder_${version}_linux_${arch}.${fmt}"; then
        echo "FAIL: published ${fmt} package does not contain its own marker" >&2
        exit 1
    fi
done
if ls "$dist"/.nfpm.* >/dev/null 2>&1; then
    echo "FAIL: packager left a .nfpm.* staging dir behind in the dist dir" >&2
    ls -la "$dist" >&2
    exit 1
fi
for rendered_dep in \
  '  - libc6 (>= 2.39)' \
  '  - libstdc++6 (>= 13)' \
  '  - libqt6widgets6t64 | libqt6widgets6' \
  '  - libqt6gui6t64 | libqt6gui6' \
  '  - libqt6core6t64 | libqt6core6' \
  '  - libqt6dbus6t64 | libqt6dbus6' \
  '  - libtorrent-rasterbar2.0t64 (>= 2.0.10) | libtorrent-rasterbar2.0 (>= 2.0.10)' \
  '  - libssl3t64 | libssl3' \
  '  - libxcb-cursor0t64 | libxcb-cursor0' \
  '  - curl' \
  '      - glibc >= 2.39' \
  '      - libstdc++ >= 13' \
  '      - libQt6Widgets.so.6()(64bit)' \
  '      - libQt6Gui.so.6()(64bit)' \
  '      - libQt6Core.so.6()(64bit)' \
  '      - libQt6DBus.so.6()(64bit)' \
  '      - libtorrent-rasterbar.so.2.0()(64bit)' \
  '      - rb_libtorrent >= 2.0.10' \
  '      - libssl.so.3()(64bit)' \
  '      - libcrypto.so.3()(64bit)' \
  '      - libxcb-cursor.so.0()(64bit)' \
  '      - curl' \
; do
    if ! grep -Fxq -- "$rendered_dep" "$tmp/nfpm.yaml"; then
        echo "FAIL: rendered config does not contain dependency line: $rendered_dep" >&2
        cat "$tmp/nfpm.yaml" >&2
        exit 1
    fi
done
for rendered_dst in \
  '    dst: /usr/bin/torrent_builder' \
  '    dst: /usr/bin/torrent_builder_gui' \
  '    dst: /usr/share/applications/torrent-builder.desktop' \
  '    dst: /usr/share/icons/hicolor/scalable/apps/torrent-builder.svg' \
  '    dst: /usr/share/icons/hicolor/256x256/apps/torrent-builder.png' \
  '    dst: /usr/share/doc/torrent-builder/README.md' \
  '    dst: /usr/share/doc/torrent-builder/copyright' \
; do
    if ! grep -Fxq -- "$rendered_dst" "$tmp/nfpm.yaml"; then
        echo "FAIL: rendered config does not contain contents line: $rendered_dst" >&2
        cat "$tmp/nfpm.yaml" >&2
        exit 1
    fi
done
for rendered_line in \
  'name: torrent-builder' \
  'contents:' \
  'overrides:' \
  '  rpm:' \
  'platform: linux' \
; do
    if ! grep -Fxq -- "$rendered_line" "$tmp/nfpm.yaml"; then
        echo "FAIL: rendered config does not contain line: $rendered_line" >&2
        cat "$tmp/nfpm.yaml" >&2
        exit 1
    fi
done
binary_mode_count="$(grep -c '^      mode: 0755$' "$tmp/nfpm.yaml" || true)"
data_mode_count="$(grep -c '^      mode: 0644$' "$tmp/nfpm.yaml" || true)"
mode_count="$(grep -c '^      mode: ' "$tmp/nfpm.yaml" || true)"
if [ "$binary_mode_count" != "2" ] || [ "$data_mode_count" != "5" ] || [ "$mode_count" != "7" ]; then
    echo "FAIL: rendered config mode lines binary0755=$binary_mode_count data0644=$data_mode_count total=$mode_count (expected 2/5/7)" >&2
    cat "$tmp/nfpm.yaml" >&2
    exit 1
fi
deb_dep_count="$(sed -n '/^depends:/,/^overrides:/p' "$tmp/nfpm.yaml" | grep -c '^  - ' || true)"
rpm_dep_count="$(sed -n '/^overrides:/,/^contents:/p' "$tmp/nfpm.yaml" | grep -c '^      - ' || true)"
dst_count="$(grep -c '^    dst: ' "$tmp/nfpm.yaml" || true)"
if [ "$deb_dep_count" != "10" ] || [ "$rpm_dep_count" != "12" ] || [ "$dst_count" != "7" ]; then
    echo "FAIL: rendered config section counts deb=$deb_dep_count rpm=$rpm_dep_count dst=$dst_count (expected 10/12/7)" >&2
    cat "$tmp/nfpm.yaml" >&2
    exit 1
fi
# The dep/mode leaf counts above stay green with orphaned lines: pin the
# parent keys so deleting `depends:` under overrides.rpm or a `file_info:`
# block cannot silently fall back to the other format's deps (rpm) or ship
# default modes (contents).
if ! sed -n '/^overrides:/,/^contents:/p' "$tmp/nfpm.yaml" | grep -Fxq -- '    depends:'; then
    echo "FAIL: rendered config does not carry the overrides.depends parent key" >&2
    cat "$tmp/nfpm.yaml" >&2
    exit 1
fi
file_info_count="$(grep -cFx -- '    file_info:' "$tmp/nfpm.yaml" || true)"
if [ "$file_info_count" != "7" ]; then
    echo "FAIL: rendered config file_info parent keys=$file_info_count (expected 7)" >&2
    cat "$tmp/nfpm.yaml" >&2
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
if [ "$(grep -cFx -- '-f' "$tmp/nfpm.args" || true)" != "2" ]; then
    echo "FAIL: nfpm was not invoked with -f exactly twice" >&2
    cat "$tmp/nfpm.args" >&2 || true
    exit 1
fi
awk -v f="$build/nfpm.yaml" '$0=="-f"{getline; if($0!=f) bad=1} END{exit bad}' "$tmp/nfpm.args" || {
    echo "FAIL: each nfpm invocation must pass -f with the rendered config" >&2
    cat "$tmp/nfpm.args" >&2
    exit 1
}
# The packages must render into a staging dir under DIST_DIR so the
# publish moves are same-filesystem renames; a bare system-temp target
# would turn them into cross-device copies.
if [ "$(grep -cFx -- '-t' "$tmp/nfpm.args" || true)" != "2" ]; then
    echo "FAIL: nfpm was not invoked with -t exactly twice" >&2
    cat "$tmp/nfpm.args" >&2 || true
    exit 1
fi
awk -v d="$dist/.nfpm." '$0=="-t"{getline; if(index($0,d)!=1) bad=1} END{exit bad}' "$tmp/nfpm.args" || {
    echo "FAIL: each nfpm -t target must be under DIST_DIR/.nfpm.*" >&2
    cat "$tmp/nfpm.args" >&2
    exit 1
}
yaml_path="$(printf '%s' "$build" | sed "s/'/''/g")"
for binary in torrent_builder torrent_builder_gui; do
    expected="src: '${yaml_path}/${binary}'"
    if ! grep -Fq -- "$expected" "$tmp/nfpm.yaml"; then
        echo "rendered config does not contain: $expected" >&2
        cat "$tmp/nfpm.yaml" >&2
        exit 1
    fi
    if ! grep -A1 -F -- "$expected" "$tmp/nfpm.yaml" | grep -Fxq -- "    dst: /usr/bin/${binary}"; then
        echo "rendered config pairs $expected with the wrong dst" >&2
        cat "$tmp/nfpm.yaml" >&2
        exit 1
    fi
    if ! grep -Fxq -- "  - src: '${yaml_path}/${binary}'" "$tmp/nfpm.yaml"; then
        echo "FAIL: rendered config does not contain the exact src list line for ${binary}" >&2
        cat "$tmp/nfpm.yaml" >&2
        exit 1
    fi
    if ! grep -A3 -F -- "$expected" "$tmp/nfpm.yaml" | grep -Fxq -- '      mode: 0755'; then
        echo "FAIL: rendered config does not pair ${binary} with mode 0755" >&2
        cat "$tmp/nfpm.yaml" >&2
        exit 1
    fi
done
for pair_src_dst in \
  './packaging/desktop/torrent-builder.desktop|/usr/share/applications/torrent-builder.desktop' \
  './packaging/icons/torrent-builder.svg|/usr/share/icons/hicolor/scalable/apps/torrent-builder.svg' \
  './packaging/icons/torrent-builder-256.png|/usr/share/icons/hicolor/256x256/apps/torrent-builder.png' \
  './README.md|/usr/share/doc/torrent-builder/README.md' \
  './LICENSE|/usr/share/doc/torrent-builder/copyright' \
; do
    pair_src="${pair_src_dst%%|*}"
    pair_dst="${pair_src_dst##*|}"
    if ! grep -A1 -F -- "src: $pair_src" "$tmp/nfpm.yaml" | grep -Fxq -- "    dst: $pair_dst"; then
        echo "FAIL: rendered config pairs $pair_src with the wrong dst" >&2
        cat "$tmp/nfpm.yaml" >&2
        exit 1
    fi
done
for pair_src_dst in \
  './packaging/desktop/torrent-builder.desktop|    dst: /usr/share/applications/torrent-builder.desktop' \
  './packaging/icons/torrent-builder.svg|    dst: /usr/share/icons/hicolor/scalable/apps/torrent-builder.svg' \
  './packaging/icons/torrent-builder-256.png|    dst: /usr/share/icons/hicolor/256x256/apps/torrent-builder.png' \
  './README.md|    dst: /usr/share/doc/torrent-builder/README.md' \
  './LICENSE|    dst: /usr/share/doc/torrent-builder/copyright' \
; do
    pair_src="${pair_src_dst%%|*}"
    pair_dst="${pair_src_dst#*|}"
    if ! grep -A1 -F -- "- src: ${pair_src}" "$tmp/nfpm.yaml" | grep -Fxq -- "$pair_dst"; then
        echo "FAIL: rendered config pairs ${pair_src} with the wrong dst" >&2
        cat "$tmp/nfpm.yaml" >&2
        exit 1
    fi
    if ! grep -A3 -F -- "- src: ${pair_src}" "$tmp/nfpm.yaml" | grep -Fxq -- '      mode: 0644'; then
        echo "FAIL: rendered config does not pair ${pair_src} with mode 0644" >&2
        cat "$tmp/nfpm.yaml" >&2
        exit 1
    fi
done
if ! cmp -s "$build/torrent_builder" "$dist/torrent_builder_${version}_linux_${arch}"; then
    echo "the raw published asset is not the CLI binary" >&2
    exit 1
fi
if ! grep -Fxq "version: ${version}" "$tmp/nfpm.yaml"; then
    echo "rendered config does not contain the exact package version line" >&2
    cat "$tmp/nfpm.yaml" >&2
    exit 1
fi
if ! grep -Fxq "arch: ${arch}" "$tmp/nfpm.yaml"; then
    echo "rendered config does not contain the exact target architecture line" >&2
    cat "$tmp/nfpm.yaml" >&2
    exit 1
fi
sed -n '/^depends:/,/^overrides:/p' "$tmp/nfpm.yaml" > "$tmp/nfpm-deb-depends"
for rendered_dep in 'curl' 'libxcb-cursor0t64 | libxcb-cursor0' 'libssl3t64 | libssl3' 'libc6 (>= 2.39)' 'libqt6dbus6t64 | libqt6dbus6'; do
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

# Guard variants: single-package nfpm output, missing nfpm, missing strip,
# and a fake-cmake build invocation (no --no-build).
mkdir -p "$tmp/bin-nonfpm" "$tmp/bin-nostrip" "$tmp/farm"
cp "$tmp/bin/strip" "$tmp/bin/file" "$tmp/bin/readelf" "$tmp/bin-nonfpm/"
cp "$tmp/bin/nfpm" "$tmp/bin/file" "$tmp/bin/readelf" "$tmp/bin-nostrip/"
for tool in bash sh cat chmod cp dirname basename mkdir mktemp rm sed tr grep env ls uname find mv; do
    target="$(type -P "$tool" 2>/dev/null || true)"
    if [ -n "$target" ]; then
        printf '#!/bin/sh\nexec %s "$@"\n' "$(printf '%q' "$target")" > "$tmp/farm/$tool"
        chmod +x "$tmp/farm/$tool"
    else
        echo "FAIL: no $tool on PATH to build the render farm" >&2
        exit 1
    fi
done

if TB_NFPM_SINGLE=1 PATH="$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm2.yaml" TB_STRIP_CAPTURE="$tmp/strip2.args" \
    TB_FAKE_ARCH="$arch" "$script" --version "$version" --arch "$arch" --no-build \
    --build-dir "$build" --dist-dir "$tmp/dist-single" >"$tmp/single.log" 2>&1; then
    echo "FAIL: single-package nfpm output was accepted" >&2
    exit 1
fi
grep -Fq "nfpm did not produce both packages" "$tmp/single.log" || {
    echo "FAIL: single-package run gave the wrong error" >&2
    cat "$tmp/single.log" >&2
    exit 1
}

if TB_NFPM_SINGLE=2 PATH="$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm2b.yaml" TB_STRIP_CAPTURE="$tmp/strip2b.args" \
    TB_FAKE_ARCH="$arch" "$script" --version "$version" --arch "$arch" --no-build \
    --build-dir "$build" --dist-dir "$tmp/dist-single-deb" >"$tmp/single-deb.log" 2>&1; then
    echo "FAIL: deb-omitting nfpm output was accepted" >&2
    exit 1
fi
grep -Fq "nfpm did not produce both packages" "$tmp/single-deb.log" || {
    echo "FAIL: deb-omitting run gave the wrong error" >&2
    cat "$tmp/single-deb.log" >&2
    exit 1
}

if PATH="$tmp/bin-nonfpm:$tmp/farm" TB_CAPTURE="$tmp/nfpm3.yaml" TB_STRIP_CAPTURE="$tmp/strip-nonfpm.args" \
    TB_FAKE_ARCH="$arch" "$script" --version "$version" --arch "$arch" --no-build \
    --build-dir "$build" --dist-dir "$tmp/dist-nonfpm" >"$tmp/nonfpm.log" 2>&1; then
    echo "FAIL: missing-nfpm run was accepted" >&2
    exit 1
fi
grep -Fq "nfpm not found in PATH" "$tmp/nonfpm.log" || {
    echo "FAIL: missing-nfpm run gave the wrong error" >&2
    cat "$tmp/nonfpm.log" >&2
    exit 1
}
if [ -s "$tmp/strip-nonfpm.args" ]; then
    echo "FAIL: strip ran even though nfpm is missing" >&2
    exit 1
fi

PATH="$tmp/bin-nostrip:$tmp/farm" TB_CAPTURE="$tmp/nfpm4.yaml" TB_STRIP_CAPTURE="$tmp/strip-nostrip.args" \
    TB_FAKE_ARCH="$arch" "$script" --version "$version" --arch "$arch" --no-build \
    --build-dir "$build" --dist-dir "$tmp/dist-nostrip" >"$tmp/nostrip.log" 2>&1 || {
    echo "FAIL: strip-missing run failed" >&2
    cat "$tmp/nostrip.log" >&2
    exit 1
}
if [ ! -f "$tmp/dist-nostrip/torrent_builder_${version}_linux_${arch}.deb" ]; then
    echo "FAIL: strip-missing run produced no deb" >&2
    exit 1
fi

mkdir -p "$tmp/bin-stripfail"
cp "$tmp/bin/nfpm" "$tmp/bin/file" "$tmp/bin/readelf" "$tmp/bin-stripfail/"
cat > "$tmp/bin-stripfail/strip" <<'STUB'
#!/bin/sh
echo "fake strip: failing" >&2
exit 1
STUB
chmod +x "$tmp/bin-stripfail/strip"
if PATH="$tmp/bin-stripfail:$tmp/farm" TB_CAPTURE="$tmp/nfpm-stripfail.yaml" TB_STRIP_CAPTURE="$tmp/strip-fail.args" \
    TB_FAKE_ARCH="$arch" "$script" --version "$version" --arch "$arch" --no-build \
    --build-dir "$build" --dist-dir "$tmp/dist-stripfail" >"$tmp/stripfail.log" 2>&1; then
    echo "FAIL: failing-strip run was accepted" >&2
    cat "$tmp/stripfail.log" >&2
    exit 1
fi
grep -Fq "fake strip: failing" "$tmp/stripfail.log" || {
    echo "FAIL: failing-strip run gave the wrong error" >&2
    cat "$tmp/stripfail.log" >&2
    exit 1
}
if [ -s "$tmp/nfpm-stripfail.yaml" ]; then
    echo "FAIL: nfpm ran even though strip failed" >&2
    exit 1
fi
if ls "$tmp/dist-stripfail"/.nfpm.* >/dev/null 2>&1; then
    echo "FAIL: failing-strip run left a .nfpm.* staging dir behind in the dist dir" >&2
    ls -la "$tmp/dist-stripfail" >&2 || true
    exit 1
fi

if TB_NFPM_FAIL=1 PATH="$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm-fail.yaml" TB_STRIP_CAPTURE="$tmp/strip-nfpmfail.args" \
    TB_FAKE_ARCH="$arch" "$script" --version "$version" --arch "$arch" --no-build \
    --build-dir "$build" --dist-dir "$tmp/dist-nfpmfail" >"$tmp/nfpmfail.log" 2>&1; then
    echo "FAIL: nfpm-failure run was accepted" >&2
    cat "$tmp/nfpmfail.log" >&2
    exit 1
fi
grep -Fq "stub nfpm: failing" "$tmp/nfpmfail.log" || {
    echo "FAIL: nfpm-failure run gave the wrong error" >&2
    cat "$tmp/nfpmfail.log" >&2
    exit 1
}
if [ -e "$tmp/dist-nfpmfail/torrent_builder_${version}_linux_${arch}.deb" ] || [ -e "$tmp/dist-nfpmfail/torrent_builder_${version}_linux_${arch}.rpm" ] || [ -e "$tmp/dist-nfpmfail/torrent_builder_${version}_linux_${arch}" ]; then
    echo "FAIL: packages were published despite the nfpm failure" >&2
    ls -la "$tmp/dist-nfpmfail" >&2 || true
    exit 1
fi

for fail_fmt in deb rpm; do
    if TB_NFPM_FAIL=1 TB_NFPM_FAIL_FMT="$fail_fmt" PATH="$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm-fail-${fail_fmt}.yaml" TB_STRIP_CAPTURE="$tmp/strip-nfpmfail-${fail_fmt}.args" \
        TB_FAKE_ARCH="$arch" "$script" --version "$version" --arch "$arch" --no-build \
        --build-dir "$build" --dist-dir "$tmp/dist-nfpmfail-${fail_fmt}" >"$tmp/nfpmfail-${fail_fmt}.log" 2>&1; then
        echo "FAIL: ${fail_fmt}-only nfpm failure was accepted" >&2
        cat "$tmp/nfpmfail-${fail_fmt}.log" >&2
        exit 1
    fi
    if [ -e "$tmp/dist-nfpmfail-${fail_fmt}/torrent_builder_${version}_linux_${arch}.deb" ] || [ -e "$tmp/dist-nfpmfail-${fail_fmt}/torrent_builder_${version}_linux_${arch}.rpm" ] || [ -e "$tmp/dist-nfpmfail-${fail_fmt}/torrent_builder_${version}_linux_${arch}" ]; then
        echo "FAIL: packages were published despite the ${fail_fmt}-only nfpm failure" >&2
        ls -la "$tmp/dist-nfpmfail-${fail_fmt}" >&2 || true
        exit 1
    fi
done

if TB_FAKE_READELF_LIBYAML=1 PATH="$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm-yaml.yaml" TB_STRIP_CAPTURE="$tmp/strip-yaml.args" \
    TB_FAKE_ARCH="$arch" "$script" --version "$version" --arch "$arch" --no-build \
    --build-dir "$build" --dist-dir "$tmp/dist-yaml" >"$tmp/yaml.log" 2>&1; then
    echo "FAIL: dynamically linked libyaml-cpp binary tree was accepted" >&2
    cat "$tmp/yaml.log" >&2
    exit 1
fi
grep -Fq "links libyaml-cpp dynamically" "$tmp/yaml.log" || {
    echo "FAIL: libyaml-cpp rejection gave the wrong error" >&2
    cat "$tmp/yaml.log" >&2
    exit 1
}
if [ -e "$tmp/dist-yaml/torrent_builder_${version}_linux_${arch}.deb" ] || [ -e "$tmp/dist-yaml/torrent_builder_${version}_linux_${arch}.rpm" ] || [ -e "$tmp/dist-yaml/torrent_builder_${version}_linux_${arch}" ]; then
    echo "FAIL: packages were published despite the dynamic libyaml-cpp link" >&2
    ls -la "$tmp/dist-yaml" >&2 || true
    exit 1
fi

if TB_FAKE_READELF_LIBYAML=gui PATH="$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm-yaml-gui.yaml" TB_STRIP_CAPTURE="$tmp/strip-yaml-gui.args" \
    TB_FAKE_ARCH="$arch" "$script" --version "$version" --arch "$arch" --no-build \
    --build-dir "$build" --dist-dir "$tmp/dist-yaml-gui" >"$tmp/yaml-gui.log" 2>&1; then
    echo "FAIL: GUI-only dynamic libyaml-cpp link was accepted" >&2
    cat "$tmp/yaml-gui.log" >&2
    exit 1
fi
grep -Fq "torrent_builder_gui links libyaml-cpp dynamically" "$tmp/yaml-gui.log" || {
    echo "FAIL: GUI-only libyaml-cpp rejection named the wrong binary" >&2
    cat "$tmp/yaml-gui.log" >&2
    exit 1
}

mkdir -p "$tmp/bin-noreadelf"
cp "$tmp/bin/strip" "$tmp/bin/file" "$tmp/bin/nfpm" "$tmp/bin-noreadelf/"
if PATH="$tmp/bin-noreadelf:$tmp/farm" TB_CAPTURE="$tmp/nfpm-noreadelf.yaml" TB_STRIP_CAPTURE="$tmp/strip-noreadelf.args" \
    TB_FAKE_ARCH="$arch" "$script" --version "$version" --arch "$arch" --no-build \
    --build-dir "$build" --dist-dir "$tmp/dist-noreadelf" >"$tmp/noreadelf.log" 2>&1; then
    echo "FAIL: run without readelf was accepted" >&2
    cat "$tmp/noreadelf.log" >&2
    exit 1
fi
grep -Fq "readelf is required" "$tmp/noreadelf.log" || {
    echo "FAIL: missing-readelf run gave the wrong error" >&2
    cat "$tmp/noreadelf.log" >&2
    exit 1
}

if TB_FAKE_READELF_LIBYAML=fail PATH="$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm-readelffail.yaml" TB_STRIP_CAPTURE="$tmp/strip-readelffail.args" \
    TB_FAKE_ARCH="$arch" "$script" --version "$version" --arch "$arch" --no-build \
    --build-dir "$build" --dist-dir "$tmp/dist-readelffail" >"$tmp/readelffail.log" 2>&1; then
    echo "FAIL: failing-readelf run was accepted" >&2
    cat "$tmp/readelffail.log" >&2
    exit 1
fi
grep -Fq "failed to inspect" "$tmp/readelffail.log" || {
    echo "FAIL: failing-readelf run gave the wrong error" >&2
    cat "$tmp/readelffail.log" >&2
    exit 1
}
if [ -e "$tmp/dist-readelffail/torrent_builder_${version}_linux_${arch}.deb" ] || [ -e "$tmp/dist-readelffail/torrent_builder_${version}_linux_${arch}.rpm" ] || [ -e "$tmp/dist-readelffail/torrent_builder_${version}_linux_${arch}" ]; then
    echo "FAIL: packages were published despite the readelf inspection failure" >&2
    ls -la "$tmp/dist-readelffail" >&2 || true
    exit 1
fi

# Staging failure: the rpm nfpm call deletes the build binary, so the
# staged raw copy must fail before anything is published.
if TB_NFPM_DELETE_BUILD=1 PATH="$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm-delbuild.yaml" TB_STRIP_CAPTURE="$tmp/strip-delbuild.args" \
    TB_FAKE_ARCH="$arch" "$script" --version "$version" --arch "$arch" --no-build \
    --build-dir "$build" --dist-dir "$tmp/dist-delbuild" >"$tmp/delbuild.log" 2>&1; then
    echo "FAIL: staging-failure run was accepted" >&2
    cat "$tmp/delbuild.log" >&2
    exit 1
fi
if [ -e "$tmp/dist-delbuild/torrent_builder_${version}_linux_${arch}.deb" ] || [ -e "$tmp/dist-delbuild/torrent_builder_${version}_linux_${arch}.rpm" ] || [ -e "$tmp/dist-delbuild/torrent_builder_${version}_linux_${arch}" ]; then
    echo "FAIL: packages were published despite the staging failure" >&2
    ls -la "$tmp/dist-delbuild" >&2 || true
    exit 1
fi
cat > "$build/torrent_builder" <<STUB
#!/bin/sh
case "\${1:-}" in
    --version) printf 'torrent_builder ${cli_version}\r\n' ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$build/torrent_builder"

mkdir -p "$tmp/bin-cmake"
cat > "$tmp/bin-cmake/cmake" <<'STUB'
#!/bin/sh
printf '== invocation ==\n' >> "$TB_CMAKE_CAPTURE"
printf '%s\n' "$@" >> "$TB_CMAKE_CAPTURE"
prev=""
saw_build=0
for arg in "$@"; do
    if [ "$prev" = "-B" ]; then
        mkdir -p "$arg"
    fi
    if [ "$arg" = "--build" ]; then
        saw_build=1
        if [ "${TB_CMAKE_FAIL:-0}" = 1 ]; then
            echo "fake cmake: failing the build step" >&2
            exit 1
        fi
    fi
    prev="$arg"
done
if [ "${TB_CMAKE_FAIL:-0}" = 2 ] && [ "$saw_build" = 0 ]; then
    echo "fake cmake: failing the configure step" >&2
    exit 1
fi
exit 0
STUB
chmod +x "$tmp/bin-cmake/cmake"
PATH="$tmp/bin-cmake:$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm5.yaml" TB_STRIP_CAPTURE="$tmp/strip5.args" \
    TB_CMAKE_CAPTURE="$tmp/cmake.args" TB_FAKE_ARCH="$arch" \
    "$script" --version "$version" --arch "$arch" \
    --build-dir "$build" --dist-dir "$tmp/dist-build" >"$tmp/build.log" 2>&1 || {
    echo "FAIL: fake-cmake build run failed" >&2
    cat "$tmp/build.log" >&2
    exit 1
}
grep -Fxq -- '-DCMAKE_BUILD_TYPE=Release' "$tmp/cmake.args" || {
    echo "FAIL: fake-cmake run did not configure Release" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
}
grep -Fxq -- "-DTORRENT_BUILDER_VERSION=${version}" "$tmp/cmake.args" || {
    echo "FAIL: fake-cmake run did not forward the version" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
}
grep -Fxq -- '-DTB_ENABLE_GUI=ON' "$tmp/cmake.args" || {
    echo "FAIL: fake-cmake run did not enable the GUI" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
}
grep -Fxq -- '-DTB_REQUIRE_GUI=ON' "$tmp/cmake.args" || {
    echo "FAIL: fake-cmake run did not require the GUI" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
}
grep -Fxq -- '-DCMAKE_DISABLE_FIND_PACKAGE_yaml-cpp=ON' "$tmp/cmake.args" || {
    echo "FAIL: fake-cmake run did not force the static FetchContent yaml-cpp build" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
}
grep -Fxq -- '--target' "$tmp/cmake.args" && grep -Fxq -- 'torrent_builder' "$tmp/cmake.args" && grep -Fxq -- 'torrent_builder_gui' "$tmp/cmake.args" || {
    echo "FAIL: fake-cmake run did not build both targets" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
}
if [ "$(grep -cFx -- '== invocation ==' "$tmp/cmake.args" || true)" != "2" ]; then
    echo "FAIL: fake-cmake was not invoked exactly twice" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
fi
awk '
  /^== invocation ==/ { inv++ }
  inv==1 && $0=="-S"{ s=1 }
  inv==1 && $0=="-DTB_ENABLE_GUI=ON"{ g=1 }
  inv==1 && $0=="-DTB_REQUIRE_GUI=ON"{ r=1 }
  inv==1 && $0=="-DCMAKE_DISABLE_FIND_PACKAGE_yaml-cpp=ON"{ y=1 }
  inv==2 && $0=="--build"{ b=1 }
  inv==2 && $0=="--parallel"{ p=1 }
  inv==2 && $0=="--target"{ t=1 }
  END { exit !(inv==2 && s && g && r && y && b && p && t) }' "$tmp/cmake.args" || {
    echo "FAIL: fake-cmake required configure/build flags missing or misplaced" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
}
awk -v b="$build" '/^== invocation ==/{inv++} inv==1 && $0=="-B"{getline; if($0==b) ok=1} END{exit !ok}' "$tmp/cmake.args" || {
    echo "FAIL: fake-cmake run did not forward the build dir to configure" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
}
awk -v b="$build" '$0=="--build"{getline; if($0==b) ok=1} END{exit !ok}' "$tmp/cmake.args" || {
    echo "FAIL: fake-cmake run did not build in the build dir" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
}
expected_root="$(CDPATH= cd "$(dirname "$script")/../.." && pwd)"
awk -v r="$expected_root" '$0=="-S"{getline; if($0==r) ok=1} END{exit !ok}' "$tmp/cmake.args" || {
    echo "FAIL: fake-cmake run did not configure from the source root" >&2
    cat "$tmp/cmake.args" >&2
    exit 1
}
if TB_CMAKE_FAIL=1 PATH="$tmp/bin-cmake:$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm6.yaml" TB_STRIP_CAPTURE="$tmp/strip6.args" \
    TB_CMAKE_CAPTURE="$tmp/cmake-fail.args" TB_FAKE_ARCH="$arch" \
    "$script" --version "$version" --arch "$arch" \
    --build-dir "$build" --dist-dir "$tmp/dist-build-fail" >"$tmp/build-fail.log" 2>&1; then
    echo "FAIL: a failing cmake build was accepted (stale binaries would package)" >&2
    cat "$tmp/build-fail.log" >&2
    exit 1
fi
if TB_CMAKE_FAIL=2 PATH="$tmp/bin-cmake:$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm7.yaml" TB_STRIP_CAPTURE="$tmp/strip7.args" \
    TB_CMAKE_CAPTURE="$tmp/cmake-fail2.args" TB_FAKE_ARCH="$arch" \
    "$script" --version "$version" --arch "$arch" \
    --build-dir "$build" --dist-dir "$tmp/dist-build-fail2" >"$tmp/build-fail2.log" 2>&1; then
    echo "FAIL: a failing cmake configure was accepted (stale cache would build)" >&2
    cat "$tmp/build-fail2.log" >&2
    exit 1
fi

# Defaults case: omitting --build-dir/--dist-dir uses build/ and dist/
# under the packager root (common.sh cd). Runs against a copied packaging
# tree under $tmp so it always executes (a real checkout that was just
# configured always has build/, which would otherwise skip it).
copy_root="$tmp/defaults-root"
mkdir -p "$copy_root"
cp -R "$(dirname "$script")/.." "$copy_root/packaging"
mkdir -p "$copy_root/build"
cp "$build/torrent_builder" "$build/torrent_builder_gui" "$copy_root/build/"
PATH="$tmp/bin-cmake:$tmp/bin:$PATH" TB_CAPTURE="$tmp/nfpm-defaults.yaml" TB_STRIP_CAPTURE="$tmp/strip-defaults.args" \
    TB_CMAKE_CAPTURE="$tmp/cmake-defaults.args" TB_FAKE_ARCH="$arch" \
    "$copy_root/packaging/linux/package.sh" --version "$version" --arch "$arch" >"$tmp/defaults.log" 2>&1 || {
    echo "FAIL: defaults run failed" >&2
    cat "$tmp/defaults.log" >&2
    exit 1
}
for asset in \
    "$copy_root/dist/torrent_builder_${version}_linux_${arch}" \
    "$copy_root/dist/torrent_builder_${version}_linux_${arch}.deb" \
    "$copy_root/dist/torrent_builder_${version}_linux_${arch}.rpm"
do
    if [ ! -f "$asset" ]; then
        echo "FAIL: defaults run did not publish $asset" >&2
        exit 1
    fi
done
awk -v b="build" '$0=="-B"{getline; if($0==b) ok=1} END{exit !ok}' "$tmp/cmake-defaults.args" || {
    echo "FAIL: defaults run did not configure with -B build" >&2
    cat "$tmp/cmake-defaults.args" >&2
    exit 1
}

]=])
# Passed via bash -c, the setup string breaks on Windows process quoting
# (embedded double quotes); run it from a file instead.
set(render_setup_file "${CMAKE_CURRENT_BINARY_DIR}/tb-render-setup.sh")
file(WRITE "${render_setup_file}" "${render_setup}")
function(run_render_case version)
    execute_process(
        COMMAND "${TEST_BASH}" "${render_setup_file}" "${TEST_PACKAGING_SCRIPT}"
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
    file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/tb-render-setup.sh" "${render_setup}")
    execute_process(
        COMMAND "${TEST_BASH}" "${render_setup_file}" "${TEST_PACKAGING_SCRIPT}"
            "${host_arch}" "${version}" "${cli_version}"
        WORKING_DIRECTORY "${workdir}"
        RESULT_VARIABLE render_rc
        OUTPUT_VARIABLE render_out
        ERROR_VARIABLE render_err)
    if(render_rc EQUAL 0)
        message(FATAL_ERROR "FAIL: render mismatch ${version}/${cli_version} unexpectedly succeeded")
    endif()
    string(REGEX REPLACE "\\." "\\\\." escaped_version "${version}")
    string(REGEX REPLACE "\\+" "\\\\+" escaped_version "${escaped_version}")
    string(REGEX REPLACE "\\." "\\\\." escaped_cli_version "${cli_version}")
    string(REGEX REPLACE "\\+" "\\\\+" escaped_cli_version "${escaped_cli_version}")
    if(NOT render_err MATCHES "reports 'torrent_builder ${escaped_cli_version}', expected version ${escaped_version}")
        message(FATAL_ERROR
            "FAIL: render mismatch ${version}/${cli_version}: unexpected stderr\n${render_out}\n${render_err}")
    endif()
    message(STATUS "PASS: render mismatch ${version}/${cli_version}")
endfunction()

run_render_mismatch(1.0.0-rc1 1.0.0)
run_render_mismatch(1.0.0 1.0.0-rc1)
run_render_mismatch(1.0.0 11.0.0)
run_render_mismatch(1.0.0 x1.0.0)
run_render_mismatch(1.0.0+build 1.0.0)
run_render_mismatch(1.0.0 1.0.0+build)

if(DEFINED TEST_VERIFY_SCRIPT)
    expect_exit_for("${TEST_VERIFY_SCRIPT}" 0 "verify help exits 0" --help)
    expect_usage("${TEST_VERIFY_SCRIPT}" "verify --help prints usage" --help)
    expect_usage("${TEST_VERIFY_SCRIPT}" "verify -h prints usage" -h)
    expect_usage_contains("${TEST_VERIFY_SCRIPT}" "verify usage documents --deb" "--deb <path>")
    expect_usage_contains("${TEST_VERIFY_SCRIPT}" "verify usage documents [--rpm <path>]" "[--rpm <path>]")
    expect_usage_contains("${TEST_VERIFY_SCRIPT}" "verify usage documents [--version <x.y.z>]" "[--version <x.y.z>]")
    expect_usage_contains("${TEST_VERIFY_SCRIPT}" "verify usage documents --skip-containers" "--skip-containers")
    expect_parser_error("${TEST_VERIFY_SCRIPT}" 2 "--deb is required" "verify requires --deb")
    expect_parser_error("${TEST_VERIFY_SCRIPT}" 2 "requires a value"
        "verify rejects --deb without a value" --deb)
    expect_parser_error("${TEST_VERIFY_SCRIPT}" 2 "requires a value"
        "verify rejects --rpm without a value" --deb /tmp/torrent-builder.deb --rpm)
    expect_parser_error("${TEST_VERIFY_SCRIPT}" 2 "requires a value"
        "verify rejects --version without a value" --deb /tmp/torrent-builder.deb --version)
    expect_parser_error("${TEST_VERIFY_SCRIPT}" 2 "requires a value"
        "verify rejects an option as the --deb value" --deb --skip-containers)
    expect_parser_error("${TEST_VERIFY_SCRIPT}" 2 "unknown argument"
        "verify rejects an unknown argument" --bogus)
    expect_parser_error("${TEST_VERIFY_SCRIPT}" 2 "unknown argument"
        "verify rejects a positional argument" --deb /tmp/torrent-builder.deb extra)
    expect_parser_error("${TEST_VERIFY_SCRIPT}" 2 "unknown argument"
        "verify rejects a single-dash argument" --deb /tmp/torrent-builder.deb -x)
    expect_exit_message("${TEST_VERIFY_SCRIPT}" 2 "invalid version"
        "verify rejects glob characters in --version" --deb /tmp/torrent-builder.deb --version "1.0.0+*")
    expect_exit_message("${TEST_VERIFY_SCRIPT}" 2 "invalid version"
        "verify rejects a version with a slash" --deb /tmp/torrent-builder.deb --version "1.0/0")
endif()
