# Exercises packaging/linux/verify.sh with stubbed dpkg-deb, rpm and docker
# binaries. The real verifier only runs on the release workflow; these cases
# prove that its contents, dependency and version checks fail when a package
# entry is broken and that --skip-containers is parsed.

if(NOT DEFINED TEST_BASH OR NOT DEFINED TEST_VERIFY_SCRIPT)
    message(FATAL_ERROR "TEST_BASH and TEST_VERIFY_SCRIPT are required")
endif()

set(verify_test [=[
set -euo pipefail
script="$1"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/tb-verify.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT

bin="$tmp/bin"
docker_bin="$tmp/docker-bin"
mkdir -p "$bin" "$docker_bin"
deb="$tmp/torrent-builder.deb"
rpm="$tmp/torrent-builder.rpm"
: > "$deb"
: > "$rpm"

contents="$tmp/contents"
deps="$tmp/deps"
rpm_deps="$tmp/rpm-deps"
rpm_files="$tmp/rpm-files"

cat > "$contents" <<'EOF'
-rwxr-xr-x root/root 123 2026-01-01 00:00 ./usr/bin/torrent_builder
-rwxr-xr-x root/root 123 2026-01-01 00:00 ./usr/bin/torrent_builder_gui
-rw-r--r-- root/root 123 2026-01-01 00:00 ./usr/share/applications/torrent-builder.desktop
-rw-r--r-- root/root 123 2026-01-01 00:00 ./usr/share/icons/hicolor/scalable/apps/torrent-builder.svg
-rw-r--r-- root/root 123 2026-01-01 00:00 ./usr/share/icons/hicolor/256x256/apps/torrent-builder.png
-rw-r--r-- root/root 123 2026-01-01 00:00 ./usr/share/doc/torrent-builder/README.md
-rw-r--r-- root/root 123 2026-01-01 00:00 ./usr/share/doc/torrent-builder/copyright
EOF

cat > "$deps" <<'EOF'
libc6 (>= 2.39), libstdc++6 (>= 13), libqt6widgets6t64 | libqt6widgets6, libqt6gui6t64 | libqt6gui6, libqt6core6t64 | libqt6core6, libqt6dbus6t64 | libqt6dbus6, libtorrent-rasterbar2.0t64 (>= 2.0.10) | libtorrent-rasterbar2.0 (>= 2.0.10), libssl3t64 | libssl3, libxcb-cursor0, curl
EOF

cat > "$rpm_deps" <<'EOF'
glibc >= 2.39
libstdc++ >= 13
libQt6Widgets.so.6()(64bit)
libQt6Gui.so.6()(64bit)
libQt6Core.so.6()(64bit)
libQt6DBus.so.6()(64bit)
libtorrent-rasterbar.so.2.0()(64bit)
rb_libtorrent >= 2.0.10
libssl.so.3()(64bit)
libcrypto.so.3()(64bit)
libxcb-cursor.so.0()(64bit)
curl
EOF

cat > "$rpm_files" <<'EOF'
/usr/bin/torrent_builder
/usr/bin/torrent_builder_gui
/usr/share/applications/torrent-builder.desktop
/usr/share/icons/hicolor/scalable/apps/torrent-builder.svg
/usr/share/icons/hicolor/256x256/apps/torrent-builder.png
/usr/share/doc/torrent-builder/README.md
/usr/share/doc/torrent-builder/copyright
EOF

cat > "$bin/dpkg-deb" <<'STUB'
#!/bin/sh
case "$1" in
    -c) cat "${TB_CONTENTS:?}" ;;
    -f)
        if [ "${3:-}" = "Depends" ]; then
            cat "${TB_DEPS:?}"
        else
            exit 1
        fi
        ;;
    *) exit 1 ;;
esac
STUB

cat > "$bin/rpm" <<'STUB'
#!/bin/sh
case "$1" in
    -qpR) cat "${TB_RPM_DEPS:?}" ;;
    -qlp) cat "${TB_RPM_FILES:?}" ;;
    *) exit 1 ;;
esac
STUB

cat > "$bin/docker" <<'STUB'
#!/bin/bash
set -euo pipefail
envs=()
container_script=""
while [ $# -gt 0 ]; do
    case "$1" in
        -e) envs+=("$2"); shift 2 ;;
        bash) shift; [ "${1:-}" = "-c" ] && shift; container_script="${1:-}"; shift ;;
        *) shift ;;
    esac
done
mkdir -p "$TB_DOCKER_BIN"
cat > "$TB_DOCKER_BIN/apt-get" <<'X'
#!/bin/sh
printf '%s\n' "$@" >> "${TB_APT_CAPTURE:-/dev/null}"
exit 0
X
cat > "$TB_DOCKER_BIN/dnf" <<'X'
#!/bin/sh
exit 0
X
cat > "$TB_DOCKER_BIN/rpm" <<'X'
#!/bin/sh
case "$1" in
    -qpR) cat "${TB_CONTAINER_RPM_DEPS:?}" ;;
    -qlp) cat "${TB_CONTAINER_RPM_FILES:?}" ;;
    *) exit 1 ;;
esac
X
cat > "$TB_DOCKER_BIN/xvfb-run" <<'X'
#!/bin/sh
[ "${1:-}" = "-a" ] && shift
exec "$@"
X
cat > "$TB_DOCKER_BIN/torrent_builder_gui" <<'X'
#!/bin/sh
exit 0
X
cat > "$TB_DOCKER_BIN/torrent_builder" <<'X'
#!/bin/sh
printf 'torrent_builder %s\n' "${TB_FAKE_CLI_VERSION:-1.0.0}"
X
chmod +x "$TB_DOCKER_BIN"/*
env PATH="$TB_DOCKER_BIN:$PATH" "${envs[@]}" bash -c "$container_script"
STUB

chmod +x "$bin/dpkg-deb" "$bin/rpm" "$bin/docker"

run_verify() {
    local expected="$1" description="$2"
    shift 2
    local out rc
    set +e
    out="$(PATH="$bin:$PATH" \
        TB_CONTENTS="${TB_CONTENTS:-$contents}" \
        TB_DEPS="${TB_DEPS:-$deps}" \
        TB_RPM_DEPS="${TB_RPM_DEPS:-$rpm_deps}" \
        TB_RPM_FILES="${TB_RPM_FILES:-$rpm_files}" \
        TB_CONTAINER_RPM_DEPS="${TB_CONTAINER_RPM_DEPS:-$rpm_deps}" \
        TB_CONTAINER_RPM_FILES="${TB_CONTAINER_RPM_FILES:-$rpm_files}" \
        TB_APT_CAPTURE="$tmp/apt.args" \
        TB_DOCKER_BIN="$docker_bin" \
        TB_FAKE_CLI_VERSION="${TB_FAKE_CLI_VERSION:-1.0.0}" \
        "$script" "$@" 2>&1)"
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

run_verify 0 "accepts a complete package with --skip-containers" --deb "$deb" --skip-containers
run_verify 0 "accepts a complete RPM" --deb "$deb" --rpm "$rpm" --skip-containers

grep -v 'torrent_builder_gui' "$contents" > "$tmp/contents-missing"
TB_CONTENTS="$tmp/contents-missing" EXPECT_MSG="missing from" \
    run_verify 1 "rejects a missing package path" --deb "$deb" --skip-containers

sed 's/, curl$//' "$deps" > "$tmp/deps-missing"
TB_DEPS="$tmp/deps-missing" EXPECT_MSG="dependency 'curl' missing from" \
    run_verify 1 "rejects a missing dependency" --deb "$deb" --skip-containers

sed 's/, curl$/, libcurl4t64/' "$deps" > "$tmp/deps-substring"
TB_DEPS="$tmp/deps-substring" EXPECT_MSG="dependency 'curl' missing from" \
    run_verify 1 "does not accept libcurl as curl" --deb "$deb" --skip-containers

grep -v 'libcrypto.so.3' "$rpm_deps" > "$tmp/rpm-deps-missing"
TB_RPM_DEPS="$tmp/rpm-deps-missing" EXPECT_MSG="dependency 'libcrypto.so.3()(64bit)' missing from" \
    run_verify 1 "rejects a missing RPM dependency" --deb "$deb" --rpm "$rpm" --skip-containers

grep -v '^rb_libtorrent >= 2.0.10$' "$rpm_deps" > "$tmp/rpm-deps-old-libtorrent"
TB_RPM_DEPS="$tmp/rpm-deps-old-libtorrent" EXPECT_MSG="dependency 'rb_libtorrent >= 2.0.10' missing from" \
    run_verify 1 "rejects an unversioned libtorrent requirement" --deb "$deb" --rpm "$rpm" --skip-containers

sed 's/^curl$/libcurl.so.4()(64bit)/' "$rpm_deps" > "$tmp/rpm-deps-substring"
TB_RPM_DEPS="$tmp/rpm-deps-substring" EXPECT_MSG="dependency 'curl' missing from" \
    run_verify 1 "does not accept libcurl.so as curl in RPM" --deb "$deb" --rpm "$rpm" --skip-containers

EXPECT_MSG="deb not found" \
    run_verify 1 "rejects a missing deb" --deb "$tmp/not-there.deb" --skip-containers

: > "$tmp/apt.args"
TB_FAKE_CLI_VERSION=1.0.0 run_verify 0 \
    "accepts both packages in the containers" --deb "$deb" --rpm "$rpm" --version 1.0.0
if ! grep -qF -- '--no-install-recommends' "$tmp/apt.args"; then
    echo "FAIL: the deb container install did not use --no-install-recommends" >&2
    cat "$tmp/apt.args" >&2
    exit 1
fi
echo "PASS: the deb container install only uses Depends"

TB_CONTAINER_RPM_DEPS="$tmp/rpm-deps-missing" EXPECT_MSG="missing from RPM" \
    run_verify 1 "rejects a missing RPM dependency inside the Fedora container" \
    --deb "$deb" --rpm "$rpm" --version 1.0.0

TB_FAKE_CLI_VERSION=9.9.9 EXPECT_MSG="expected 1.0.0" run_verify 1 \
    "rejects a version mismatch inside the container" --deb "$deb" --version 1.0.0
]=])

execute_process(
    COMMAND "${TEST_BASH}" -c "${verify_test}" _ "${TEST_VERIFY_SCRIPT}"
    RESULT_VARIABLE verify_rc
    OUTPUT_VARIABLE verify_out
    ERROR_VARIABLE verify_err)
if(NOT verify_rc EQUAL 0)
    message(FATAL_ERROR
        "FAIL: verify.sh stub checks failed\n${verify_out}\n${verify_err}")
endif()
message(STATUS "PASS: verify.sh checks contents, exact dependencies and the container version")
