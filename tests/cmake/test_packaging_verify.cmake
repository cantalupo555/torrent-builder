# Exercises packaging/linux/verify.sh with stubbed dpkg-deb, rpm and docker
# binaries. The real verifier runs manually/locally (the release workflow does
# not invoke it yet); these cases prove that its contents, dependency and
# version checks fail when a package entry is broken and that
# --skip-containers is parsed.

if(NOT DEFINED TEST_BASH OR NOT DEFINED TEST_VERIFY_SCRIPT)
    message(FATAL_ERROR "TEST_BASH and TEST_VERIFY_SCRIPT are required")
endif()

set(verify_test [=[
set -euo pipefail
script="$1"
tmp="$(CDPATH= cd "$(mktemp -d "${TMPDIR:-/tmp}/tb-verify.XXXXXXXX")" && pwd)"
trap 'rm -rf "$tmp"' EXIT

bin="$tmp/bin"
docker_bin="$tmp/docker-bin"
mkdir -p "$bin" "$docker_bin"
: > "$tmp/order.args"
: > "$tmp/docker-argv.args"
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
libc6 (>= 2.39), libstdc++6 (>= 13), libqt6widgets6t64 | libqt6widgets6, libqt6gui6t64 | libqt6gui6, libqt6core6t64 | libqt6core6, libqt6dbus6t64 | libqt6dbus6, libtorrent-rasterbar2.0t64 (>= 2.0.10) | libtorrent-rasterbar2.0 (>= 2.0.10), libssl3t64 | libssl3, libxcb-cursor0t64 | libxcb-cursor0, curl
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
-rwxr-xr-x 1 root root 123 2026-01-01 00:00 /usr/bin/torrent_builder
-rwxr-xr-x 1 root root 123 2026-01-01 00:00 /usr/bin/torrent_builder_gui
-rw-r--r-- 1 root root 123 2026-01-01 00:00 /usr/share/applications/torrent-builder.desktop
-rw-r--r-- 1 root root 123 2026-01-01 00:00 /usr/share/icons/hicolor/scalable/apps/torrent-builder.svg
-rw-r--r-- 1 root root 123 2026-01-01 00:00 /usr/share/icons/hicolor/256x256/apps/torrent-builder.png
-rw-r--r-- 1 root root 123 2026-01-01 00:00 /usr/share/doc/torrent-builder/README.md
-rw-r--r-- 1 root root 123 2026-01-01 00:00 /usr/share/doc/torrent-builder/copyright
EOF

script_dir="$(dirname "$script")"
desktop_file="$script_dir/../desktop/torrent-builder.desktop"
for desktop_expected in 'Exec=torrent_builder_gui' 'Icon=torrent-builder' 'StartupWMClass=torrent-builder-gui'; do
    if ! grep -qxF -- "$desktop_expected" "$desktop_file"; then
        echo "FAIL: desktop entry is missing: $desktop_expected" >&2
        exit 1
    fi
done
echo "PASS: desktop entry Exec/Icon/StartupWMClass match the installed names"

# The scalable icon must keep the inverted-U magnet path that matches the
# shipped PNG (void opening downward, legs descending from the shoulders):
# reverting to the upright-U path was the divergence the PNG exposes.
svg_file="$script_dir/../icons/torrent-builder.svg"
if ! grep -qF -- 'M64 86V135A14 14 0 0 0 78 149H92V136A36 36 0 0 1 164 136V149H178A14 14 0 0 0 192 135V86A153 153 0 0 0 64 86Z' "$svg_file" || ! grep -qF -- 'fill="#3b82f6"' "$svg_file"; then
    echo "FAIL: scalable icon does not carry the inverted-U magnet path matching the PNG" >&2
    exit 1
fi
echo "PASS: scalable icon magnet path matches the PNG orientation"

cat > "$bin/dpkg-deb" <<'STUB'
#!/bin/sh
if [ "$(basename "${2:-missing}")" != "${TB_DEB_BASENAME:-torrent-builder.deb}" ]; then
    echo "stub dpkg-deb: unexpected package argument: ${2:-}" >&2
    exit 1
fi
case "$1" in
    -c) cat "${TB_CONTENTS:?}" ;;
    -f)
        case "${3:-}" in
            Depends) cat "${TB_DEPS:?}" ;;
            Architecture) printf '%s\n' "${TB_DEB_ARCH:-amd64}" ;;
            Version) printf '%s\n' "${TB_DEB_VERSION-1.0.0}" ;;
            Package) printf '%s\n' "${TB_DEB_NAME:-torrent-builder}" ;;
            *) exit 1 ;;
        esac
        ;;
    *) exit 1 ;;
esac
STUB

cat > "$bin/rpm" <<'STUB'
#!/bin/sh
case "$1" in
    -qpR)
        [ "$(basename "${2:-missing}")" = "${TB_RPM_BASENAME:-torrent-builder.rpm}" ] || exit 1
        cat "${TB_RPM_DEPS:?}" ;;
    -qlpv)
        [ "$(basename "${2:-missing}")" = "${TB_RPM_BASENAME:-torrent-builder.rpm}" ] || exit 1
        cat "${TB_RPM_FILES:?}" ;;
    -qlp)
        echo "stub rpm: expected -qlpv for verbose contents" >&2
        exit 1 ;;
    -qp)
        [ "$(basename "${4:-missing}")" = "${TB_RPM_BASENAME:-torrent-builder.rpm}" ] || exit 1
        rpm_out=""
        for tok in ${3:-}; do
            case "$tok" in
                *%{NAME}*) rpm_out="$rpm_out${TB_RPM_NAME:-torrent-builder} " ;;
                *%{ARCH}*) rpm_out="$rpm_out${TB_RPM_ARCH:-x86_64} " ;;
                *%{VERSION}*) rpm_out="$rpm_out${TB_RPM_VERSION:-1.0.0} " ;;
            esac
        done
        printf '%s\n' "${rpm_out% }"
        ;;
    *) exit 1 ;;
esac
STUB

cat > "$bin/docker" <<'STUB'
#!/bin/bash
set -euo pipefail
printf '%s\n' "$*" >> "$TB_DOCKER_CAPTURE"
printf '%q\n' "$@" >> "${TB_DOCKER_ARGV_CAPTURE:-/dev/null}"
if [ "${1:-}" != "run" ]; then
    echo "stub docker: expected run subcommand, got: $*" >&2
    exit 1
fi
envs=()
container_script=""
image=""
while [ $# -gt 0 ]; do
    case "$1" in
        '--platform '*) echo "stub docker: combined --platform argument" >&2; exit 1 ;;
        -e) envs+=("$2"); shift 2 ;;
        bash) shift; if [ "${1:-}" != "-c" ]; then echo "stub docker: expected bash -c, got: $*" >&2; exit 1; fi; shift; container_script="${1:-}"; shift ;;
        *) image="$1"; shift ;;
    esac
done
case "$image" in
    fedora*) case "$container_script" in *dnf*) ;; *) echo "stub docker: fedora image without a dnf script" >&2; exit 1 ;; esac ;;
    ubuntu*) case "$container_script" in *apt-get*) ;; *) echo "stub docker: ubuntu image without an apt-get script" >&2; exit 1 ;; esac ;;
esac
case "$image" in
    fedora*) version="${TB_FEDORA_CLI_VERSION:-${TB_FAKE_CLI_VERSION:-1.0.0}}" ;;
    *) version="${TB_FAKE_CLI_VERSION:-1.0.0}" ;;
esac
case "$image" in
    fedora*) gui_version="${TB_FEDORA_GUI_VERSION:-${TB_FAKE_GUI_VERSION:-$version}}" ;;
    *) gui_version="${TB_FAKE_GUI_VERSION:-$version}" ;;
esac
mkdir -p "$TB_DOCKER_BIN"
cat > "$TB_DOCKER_BIN/apt-get" <<'X'
#!/bin/sh
printf '%s\n' "$@" >> "${TB_APT_CAPTURE:-/dev/null}"
printf 'apt-get %s\n' "$*" >> "${TB_ORDER_CAPTURE:-/dev/null}"
exit 0
X
cat > "$TB_DOCKER_BIN/dnf" <<'X'
#!/bin/sh
printf '%s\n' "$@" >> "${TB_DNF_CAPTURE:-/dev/null}"
printf 'dnf %s\n' "$*" >> "${TB_ORDER_CAPTURE:-/dev/null}"
exit 0
X
cat > "$TB_DOCKER_BIN/rpm" <<'X'
#!/bin/sh
case "$1" in
    -qpR)
        [ "$(basename "${2:-missing}")" = "torrent-builder.rpm" ] || exit 1
        cat "${TB_CONTAINER_RPM_DEPS:?}" ;;
    -qlpv)
        [ "$(basename "${2:-missing}")" = "torrent-builder.rpm" ] || exit 1
        cat "${TB_CONTAINER_RPM_FILES:?}" ;;
    -qlp)
        echo "stub rpm: expected -qlpv for verbose contents" >&2
        exit 1 ;;
    -qp)
        [ "$(basename "${4:-missing}")" = "torrent-builder.rpm" ] || exit 1
        out=""
        for tok in ${3:-}; do
            case "$tok" in
                *%{NAME}*) out="$out${TB_CONTAINER_RPM_NAME:-${TB_RPM_NAME:-torrent-builder}} " ;;
                *%{ARCH}*) out="$out${TB_CONTAINER_RPM_ARCH:-${TB_RPM_ARCH:-x86_64}} " ;;
                *%{VERSION}*) out="$out${TB_CONTAINER_RPM_VERSION:-${TB_RPM_VERSION:-1.0.0}} " ;;
            esac
        done
        printf '%s\n' "${out% }"
        ;;
    *) exit 1 ;;
esac
X
cat > "$TB_DOCKER_BIN/xvfb-run" <<'X'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_XVFB_CAPTURE:-/dev/null}"
[ "${1:-}" = "-a" ] && shift
exec "$@"
X
cat > "$TB_DOCKER_BIN/torrent_builder_gui" <<'X'
#!/bin/sh
printf '%s\n' "$*" >> "${TB_SMOKE_CAPTURE:-/dev/null}"
case "${1:-}" in
    --version)
        printf 'gui-version\n' >> "${TB_ORDER_CAPTURE:-/dev/null}"
        printf 'torrent-builder-gui %s\r\n' "${TB_GUI_VERSION:-1.0.0}"
        ;;
    *)
        printf 'gui %s\n' "$*" >> "${TB_ORDER_CAPTURE:-/dev/null}"
        if [ "${TB_GUI_FAIL:-0}" = 1 ]; then
            exit 1
        fi
        ;;
esac
exit 0
X
cat > "$TB_DOCKER_BIN/torrent_builder" <<'X'
#!/bin/sh
[ "${1:-}" = "--version" ] || { echo "stub torrent_builder: expected --version, got: $*" >&2; exit 1; }
printf 'cli-version\n' >> "${TB_ORDER_CAPTURE:-/dev/null}"
printf 'torrent_builder %s\r\n' "${TB_FAKE_CLI_VERSION:-1.0.0}"
X
chmod +x "$TB_DOCKER_BIN"/*
case "$image" in
    fedora*) if [ -n "${TB_FEDORA_GUI_FAIL:-}" ]; then envs+=("TB_GUI_FAIL=${TB_FEDORA_GUI_FAIL}"); fi ;;
esac
env PATH="$TB_DOCKER_BIN:$PATH" TB_FAKE_CLI_VERSION="$version" TB_GUI_VERSION="$gui_version" "${envs[@]}" bash -c "$container_script"
STUB

chmod +x "$bin/dpkg-deb" "$bin/rpm" "$bin/docker"
no_rpm_bin="$tmp/bin-no-rpm"
mkdir -p "$no_rpm_bin"
cp "$bin/dpkg-deb" "$bin/docker" "$no_rpm_bin/"
for tool in bash sh cat chmod cp dirname basename mkdir mktemp rm sed tr grep env ls uname awk; do
    target="$(type -P "$tool" 2>/dev/null || true)"
    if [ -n "$target" ]; then
        # Exec wrappers instead of symlinks: on MSYS a symlink farm entry can
        # point at an extensionless or .exe target the exec chain cannot run,
        # which made verify.sh exit 127 before producing any output. The
        # target is %q-escaped so paths with spaces or shell metacharacters
        # exec the resolved tool itself instead of expanding or injecting.
        printf '#!/bin/sh\nexec %s "$@"\n' "$(printf '%q' "$target")" > "$no_rpm_bin/$tool"
        chmod +x "$no_rpm_bin/$tool"
    else
        echo "FAIL: no $tool on PATH to build the no-rpm farm" >&2
        exit 1
    fi
done

no_dpkg_bin="$tmp/bin-no-dpkg"
no_docker_bin="$tmp/bin-no-docker"
mkdir -p "$no_dpkg_bin" "$no_docker_bin"
cp "$bin/rpm" "$bin/docker" "$no_dpkg_bin/"
cp "$bin/dpkg-deb" "$bin/rpm" "$no_docker_bin/"
for farm in "$no_dpkg_bin" "$no_docker_bin"; do
    for tool in bash sh cat chmod cp dirname basename mkdir mktemp rm sed tr grep env ls uname awk; do
        target="$(type -P "$tool" 2>/dev/null || true)"
        printf '#!/bin/sh\nexec %s "$@"\n' "$(printf '%q' "$target")" > "$farm/$tool"
        chmod +x "$farm/$tool"
    done
done

run_verify() {
    local expected="$1" description="$2"
    shift 2
    local out rc run_path
    run_path="${TB_BIN_DIR:-$bin}:$PATH"
    if [ "${TB_MINIMAL_PATH:-0}" = 1 ]; then
        run_path="${TB_BIN_DIR:-$bin}"
    fi
    local prev_arg="" deb_token="" rpm_token=""
    for arg in "$@"; do
        case "$prev_arg" in
            --deb) deb_token="$arg" ;;
            --rpm) rpm_token="$arg" ;;
        esac
        prev_arg="$arg"
    done
    local deb_basename="torrent-builder.deb" rpm_basename="torrent-builder.rpm"
    [ -n "$deb_token" ] && deb_basename="$(basename "$deb_token")"
    [ -n "$rpm_token" ] && rpm_basename="$(basename "$rpm_token")"
    set +e
    out="$(
        cd "${TB_TEST_CWD:-$PWD}" || exit 99
        PATH="$run_path" \
        TB_CONTENTS="${TB_CONTENTS:-$contents}" \
        TB_DEPS="${TB_DEPS:-$deps}" \
        TB_RPM_DEPS="${TB_RPM_DEPS:-$rpm_deps}" \
        TB_RPM_FILES="${TB_RPM_FILES:-$rpm_files}" \
        TB_CONTAINER_RPM_DEPS="${TB_CONTAINER_RPM_DEPS:-$rpm_deps}" \
        TB_CONTAINER_RPM_FILES="${TB_CONTAINER_RPM_FILES:-$rpm_files}" \
        TB_DEB_ARCH="${TB_DEB_ARCH:-amd64}" \
        TB_DEB_BASENAME="$deb_basename" \
        TB_RPM_BASENAME="$rpm_basename" \
        TB_DEB_VERSION="${TB_DEB_VERSION-1.0.0}" \
        TB_RPM_ARCH="${TB_RPM_ARCH:-x86_64}" \
        TB_RPM_VERSION="${TB_RPM_VERSION:-1.0.0}" \
        TB_CONTAINER_RPM_ARCH="${TB_CONTAINER_RPM_ARCH:-}" \
        TB_CONTAINER_RPM_VERSION="${TB_CONTAINER_RPM_VERSION:-}" \
        TB_APT_CAPTURE="$tmp/apt.args" \
        TB_DNF_CAPTURE="$tmp/dnf.args" \
        TB_SMOKE_CAPTURE="$tmp/smoke.args" \
        TB_XVFB_CAPTURE="$tmp/xvfb.args" \
        TB_DOCKER_CAPTURE="$tmp/docker.args" \
        TB_DOCKER_BIN="$docker_bin" \
        TB_FAKE_CLI_VERSION="${TB_FAKE_CLI_VERSION:-1.0.0}" \
        TB_FEDORA_CLI_VERSION="${TB_FEDORA_CLI_VERSION:-}" \
        TB_FAKE_GUI_VERSION="${TB_FAKE_GUI_VERSION:-}" \
        TB_FEDORA_GUI_VERSION="${TB_FEDORA_GUI_VERSION:-}" \
        TB_ORDER_CAPTURE="$tmp/order.args" \
        TB_DOCKER_ARGV_CAPTURE="$tmp/docker-argv.args" \
        TB_GUI_FAIL="${TB_GUI_FAIL:-0}" \
        TB_FEDORA_GUI_FAIL="${TB_FEDORA_GUI_FAIL:-}" \
        TB_DEB_NAME="${TB_DEB_NAME:-torrent-builder}" \
        TB_RPM_NAME="${TB_RPM_NAME:-torrent-builder}" \
        TB_CONTAINER_RPM_NAME="${TB_CONTAINER_RPM_NAME:-}" \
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

rm -f "$tmp/docker.args"
run_verify 0 "accepts a complete package with --skip-containers" --deb "$deb" --skip-containers
run_verify 0 "accepts a complete RPM" --deb "$deb" --rpm "$rpm" --skip-containers
if [ -s "$tmp/docker.args" ]; then
    echo "FAIL: --skip-containers still invoked docker" >&2
    cat "$tmp/docker.args" >&2
    exit 1
fi
echo "PASS: --skip-containers never invokes docker"

grep -v 'torrent_builder_gui' "$contents" > "$tmp/contents-missing"
TB_CONTENTS="$tmp/contents-missing" EXPECT_MSG="missing from" \
    run_verify 1 "rejects a missing package path" --deb "$deb" --skip-containers

grep -v 'usr/share/doc/torrent-builder/README.md' "$contents" > "$tmp/contents-missing-readme"
TB_CONTENTS="$tmp/contents-missing-readme" EXPECT_MSG="missing from" \
    run_verify 1 "rejects a missing README path" --deb "$deb" --skip-containers

grep -v 'torrent-builder.desktop' "$contents" > "$tmp/contents-missing-desktop"
TB_CONTENTS="$tmp/contents-missing-desktop" EXPECT_MSG="missing from" \
    run_verify 1 "rejects a missing desktop entry in the deb" --deb "$deb" --skip-containers

grep -v '256x256/apps/torrent-builder.png' "$contents" > "$tmp/contents-missing-icon"
TB_CONTENTS="$tmp/contents-missing-icon" EXPECT_MSG="missing from" \
    run_verify 1 "rejects a missing icon in the deb" --deb "$deb" --skip-containers

sed 's/torrent-builder\.desktop/torrent-builder-desktop/' "$contents" > "$tmp/contents-dot-desktop"
TB_CONTENTS="$tmp/contents-dot-desktop" EXPECT_MSG="missing from" \
    run_verify 1 "rejects a wrongly named desktop entry in the deb" --deb "$deb" --skip-containers

sed 's/, curl$//' "$deps" > "$tmp/deps-missing"
TB_DEPS="$tmp/deps-missing" EXPECT_MSG="dependency 'curl' missing from" \
    run_verify 1 "rejects a missing dependency" --deb "$deb" --skip-containers

sed 's/, curl$/, libcurl4t64/' "$deps" > "$tmp/deps-substring"
TB_DEPS="$tmp/deps-substring" EXPECT_MSG="dependency 'curl' missing from" \
    run_verify 1 "does not accept libcurl as curl" --deb "$deb" --skip-containers

sed 's/libqt6widgets6t64 | libqt6widgets6, //' "$deps" > "$tmp/deps-missing-qtwidgets"
TB_DEPS="$tmp/deps-missing-qtwidgets" EXPECT_MSG="dependency 'libqt6widgets6t64 | libqt6widgets6' missing from" \
    run_verify 1 "rejects a deb without the QtWidgets dependency" --deb "$deb" --skip-containers

sed 's/libqt6core6t64 | libqt6core6, //' "$deps" > "$tmp/deps-missing-qtcore"
TB_DEPS="$tmp/deps-missing-qtcore" EXPECT_MSG="dependency 'libqt6core6t64 | libqt6core6' missing from" \
    run_verify 1 "rejects a deb without the QtCore dependency" --deb "$deb" --skip-containers

sed 's/libqt6dbus6t64 | libqt6dbus6, //' "$deps" > "$tmp/deps-missing-qtdbus"
TB_DEPS="$tmp/deps-missing-qtdbus" EXPECT_MSG="dependency 'libqt6dbus6t64 | libqt6dbus6' missing from" \
    run_verify 1 "rejects a deb without the QtDBus dependency" --deb "$deb" --skip-containers

sed 's/libssl3t64 | libssl3, //' "$deps" > "$tmp/deps-missing-ssl"
TB_DEPS="$tmp/deps-missing-ssl" EXPECT_MSG="dependency 'libssl3t64 | libssl3' missing from" \
    run_verify 1 "rejects a deb without the libssl dependency" --deb "$deb" --skip-containers

grep -v 'usr/share/doc/torrent-builder/copyright' "$contents" > "$tmp/contents-missing-copyright"
TB_CONTENTS="$tmp/contents-missing-copyright" EXPECT_MSG="missing from" \
    run_verify 1 "rejects a missing copyright file in the deb" --deb "$deb" --skip-containers

grep -v 'libcrypto.so.3' "$rpm_deps" > "$tmp/rpm-deps-missing"
TB_RPM_DEPS="$tmp/rpm-deps-missing" EXPECT_MSG="dependency 'libcrypto.so.3()(64bit)' missing from" \
    run_verify 1 "rejects a missing RPM dependency" --deb "$deb" --rpm "$rpm" --skip-containers

grep -v 'torrent-builder.desktop' "$rpm_files" > "$tmp/rpm-files-missing-desktop"
TB_RPM_FILES="$tmp/rpm-files-missing-desktop" EXPECT_MSG="/usr/share/applications/torrent-builder.desktop missing from" \
    run_verify 1 "rejects a missing desktop entry in the RPM" --deb "$deb" --rpm "$rpm" --skip-containers

grep -vxF 'libQt6Widgets.so.6()(64bit)' "$rpm_deps" > "$tmp/rpm-deps-missing-qtwidgets"
TB_RPM_DEPS="$tmp/rpm-deps-missing-qtwidgets" EXPECT_MSG="dependency 'libQt6Widgets.so.6()(64bit)' missing from" \
    run_verify 1 "rejects an RPM without the QtWidgets SONAME" --deb "$deb" --rpm "$rpm" --skip-containers

grep -vxF 'libtorrent-rasterbar.so.2.0()(64bit)' "$rpm_deps" > "$tmp/rpm-deps-missing-torrrent-soname"
TB_RPM_DEPS="$tmp/rpm-deps-missing-torrrent-soname" EXPECT_MSG="dependency 'libtorrent-rasterbar.so.2.0()(64bit)' missing from" \
    run_verify 1 "rejects an RPM without the libtorrent SONAME" --deb "$deb" --rpm "$rpm" --skip-containers

grep -v 'torrent-builder.svg' "$rpm_files" > "$tmp/rpm-files-missing-svg"
TB_RPM_FILES="$tmp/rpm-files-missing-svg" EXPECT_MSG="/usr/share/icons/hicolor/scalable/apps/torrent-builder.svg missing from" \
    run_verify 1 "rejects a missing scalable icon in the RPM" --deb "$deb" --rpm "$rpm" --skip-containers

grep -v '256x256/apps/torrent-builder.png' "$rpm_files" > "$tmp/rpm-files-missing-png"
TB_RPM_FILES="$tmp/rpm-files-missing-png" EXPECT_MSG="/usr/share/icons/hicolor/256x256/apps/torrent-builder.png missing from" \
    run_verify 1 "rejects a missing 256x256 icon in the RPM" --deb "$deb" --rpm "$rpm" --skip-containers

grep -v 'README.md' "$rpm_files" > "$tmp/rpm-files-missing-readme"
TB_RPM_FILES="$tmp/rpm-files-missing-readme" EXPECT_MSG="/usr/share/doc/torrent-builder/README.md missing from" \
    run_verify 1 "rejects a missing README in the RPM" --deb "$deb" --rpm "$rpm" --skip-containers

grep -v 'torrent-builder.svg' "$contents" > "$tmp/contents-missing-svg"
TB_CONTENTS="$tmp/contents-missing-svg" EXPECT_MSG="missing from" \
    run_verify 1 "rejects a missing scalable icon in the deb" --deb "$deb" --skip-containers

sed 's/^rb_libtorrent >= 2.0.10$/rb_libtorrent/' "$rpm_deps" > "$tmp/rpm-deps-unversioned"
TB_RPM_DEPS="$tmp/rpm-deps-unversioned" EXPECT_MSG="dependency 'rb_libtorrent >= 2.0.10' missing from" \
    run_verify 1 "rejects an unversioned libtorrent requirement" --deb "$deb" --rpm "$rpm" --skip-containers

sed 's/^curl$/libcurl.so.4()(64bit)/' "$rpm_deps" > "$tmp/rpm-deps-substring"
TB_RPM_DEPS="$tmp/rpm-deps-substring" EXPECT_MSG="dependency 'curl' missing from" \
    run_verify 1 "does not accept libcurl.so as curl in RPM" --deb "$deb" --rpm "$rpm" --skip-containers

grep -v '/usr/share/doc/torrent-builder/copyright' "$rpm_files" > "$tmp/rpm-files-missing"
TB_RPM_FILES="$tmp/rpm-files-missing" EXPECT_MSG="/usr/share/doc/torrent-builder/copyright missing from" \
    run_verify 1 "rejects a missing RPM path" --deb "$deb" --rpm "$rpm" --skip-containers

sed '\|\./usr/bin/torrent_builder$|d' "$contents" > "$tmp/contents-missing-cli"
TB_CONTENTS="$tmp/contents-missing-cli" EXPECT_MSG="./usr/bin/torrent_builder missing from" run_verify 1 "rejects a missing CLI path" --deb "$deb" --skip-containers

grep -v '/usr/bin/torrent_builder$' "$rpm_files" > "$tmp/rpm-files-missing-cli"
TB_RPM_FILES="$tmp/rpm-files-missing-cli" EXPECT_MSG="/usr/bin/torrent_builder missing from" run_verify 1 "rejects a missing RPM CLI path" --deb "$deb" --rpm "$rpm" --skip-containers

sed 's/libtorrent-rasterbar2\.0t64 (>= 2\.0\.10) | libtorrent-rasterbar2\.0 (>= 2\.0\.10)/libtorrent-rasterbar2.0t64 | libtorrent-rasterbar2.0/' "$deps" > "$tmp/deps-unversioned"
TB_DEPS="$tmp/deps-unversioned" EXPECT_MSG="dependency 'libtorrent-rasterbar2.0t64 (>= 2.0.10) | libtorrent-rasterbar2.0 (>= 2.0.10)' missing from" run_verify 1 "rejects an unversioned deb libtorrent requirement" --deb "$deb" --skip-containers

sed 's/, libxcb-cursor0t64 | libxcb-cursor0//' "$deps" > "$tmp/deps-missing-xcb"
TB_DEPS="$tmp/deps-missing-xcb" EXPECT_MSG="dependency 'libxcb-cursor0t64 | libxcb-cursor0' missing from" run_verify 1 "rejects a missing libxcb-cursor0 dependency" --deb "$deb" --skip-containers

sed 's/^curl$/libcurl/' "$rpm_deps" > "$tmp/rpm-deps-superstring"
grep -v '/usr/bin/torrent_builder$' "$rpm_files" > "$tmp/rpm-files-nocli"

sed 's/libstdc++6 (>= 13), //' "$deps" > "$tmp/deps-missing-libstdcxx"
TB_DEPS="$tmp/deps-missing-libstdcxx" EXPECT_MSG="dependency 'libstdc++6 (>= 13)' missing from" run_verify 1 "rejects a deb without the libstdc++6 floor" --deb "$deb" --skip-containers

sed 's/libqt6gui6t64 | libqt6gui6, //' "$deps" > "$tmp/deps-missing-qtgui"
TB_DEPS="$tmp/deps-missing-qtgui" EXPECT_MSG="dependency 'libqt6gui6t64 | libqt6gui6' missing from" run_verify 1 "rejects a deb without the QtGui dependency" --deb "$deb" --skip-containers

grep -vxF 'libQt6Gui.so.6()(64bit)' "$rpm_deps" > "$tmp/rpm-deps-missing-qtgui"
TB_RPM_DEPS="$tmp/rpm-deps-missing-qtgui" EXPECT_MSG="dependency 'libQt6Gui.so.6()(64bit)' missing from" run_verify 1 "rejects an RPM without the QtGui SONAME" --deb "$deb" --rpm "$rpm" --skip-containers

grep -vxF 'libQt6Core.so.6()(64bit)' "$rpm_deps" > "$tmp/rpm-deps-missing-qtcore"
TB_RPM_DEPS="$tmp/rpm-deps-missing-qtcore" EXPECT_MSG="dependency 'libQt6Core.so.6()(64bit)' missing from" \
    run_verify 1 "rejects an RPM without the QtCore SONAME" --deb "$deb" --rpm "$rpm" --skip-containers

grep -vxF 'libssl.so.3()(64bit)' "$rpm_deps" > "$tmp/rpm-deps-missing-ssl"
TB_RPM_DEPS="$tmp/rpm-deps-missing-ssl" EXPECT_MSG="dependency 'libssl.so.3()(64bit)' missing from" \
    run_verify 1 "rejects an RPM without the libssl SONAME" --deb "$deb" --rpm "$rpm" --skip-containers

grep -vxF 'libQt6DBus.so.6()(64bit)' "$rpm_deps" > "$tmp/rpm-deps-missing-qtdbus"
TB_RPM_DEPS="$tmp/rpm-deps-missing-qtdbus" EXPECT_MSG="dependency 'libQt6DBus.so.6()(64bit)' missing from" \
    run_verify 1 "rejects an RPM without the QtDBus SONAME" --deb "$deb" --rpm "$rpm" --skip-containers

grep -vxF 'libxcb-cursor.so.0()(64bit)' "$rpm_deps" > "$tmp/rpm-deps-missing-xcb"
TB_RPM_DEPS="$tmp/rpm-deps-missing-xcb" EXPECT_MSG="dependency 'libxcb-cursor.so.0()(64bit)' missing from" \
    run_verify 1 "rejects an RPM without the libxcb-cursor SONAME" --deb "$deb" --rpm "$rpm" --skip-containers

grep -v '/usr/bin/torrent_builder_gui$' "$rpm_files" > "$tmp/rpm-files-missing-gui"
TB_RPM_FILES="$tmp/rpm-files-missing-gui" EXPECT_MSG="/usr/bin/torrent_builder_gui missing from" \
    run_verify 1 "rejects a missing GUI path in the RPM" --deb "$deb" --rpm "$rpm" --skip-containers

sed 's/libc6 (>= 2\.39), //' "$deps" > "$tmp/deps-nofloor"
TB_DEPS="$tmp/deps-nofloor" EXPECT_MSG="dependency 'libc6 (>= 2.39)' missing from" run_verify 1 "rejects a deb without the libc6 floor" --deb "$deb" --skip-containers

grep -vxF 'glibc >= 2.39' "$rpm_deps" > "$tmp/rpm-deps-nofloor-glibc"
TB_RPM_DEPS="$tmp/rpm-deps-nofloor-glibc" EXPECT_MSG="dependency 'glibc >= 2.39' missing from" run_verify 1 "rejects an RPM without the glibc floor" --deb "$deb" --rpm "$rpm" --skip-containers

grep -vxF 'libstdc++ >= 13' "$rpm_deps" > "$tmp/rpm-deps-nofloor-libstdcxx"
TB_RPM_DEPS="$tmp/rpm-deps-nofloor-libstdcxx" EXPECT_MSG="dependency 'libstdc++ >= 13' missing from" run_verify 1 "rejects an RPM without the libstdc++ floor" --deb "$deb" --rpm "$rpm" --skip-containers

sed 's|^-rwxr-xr-x \(.*\./usr/bin/torrent_builder$\)|-rw-r--r-- \1|' "$contents" > "$tmp/contents-nonexec"
TB_CONTENTS="$tmp/contents-nonexec" EXPECT_MSG="not owner-executable" run_verify 1 "rejects a non-executable CLI in the deb" --deb "$deb" --skip-containers

sed 's|^-rwxr-xr-x \(.*\./usr/bin/torrent_builder_gui$\)|-rw-r--r-- \1|' "$contents" > "$tmp/contents-nonexec-gui"
TB_CONTENTS="$tmp/contents-nonexec-gui" EXPECT_MSG="not owner-executable" run_verify 1 "rejects a non-executable GUI in the deb" --deb "$deb" --skip-containers

sed 's|^-rwxr-xr-x \(.*\./usr/bin/torrent_builder$\)|-rwx------ \1|' "$contents" > "$tmp/contents-ownerx"
TB_CONTENTS="$tmp/contents-ownerx" run_verify 0 "accepts an owner-only executable CLI in the deb" --deb "$deb" --skip-containers

sed 's|^-rwxr-xr-x \(.*\./usr/bin/torrent_builder$\)|-rw---x--- \1|' "$contents" > "$tmp/contents-groupx"
TB_CONTENTS="$tmp/contents-groupx" EXPECT_MSG="not owner-executable" run_verify 1 "rejects a group-only executable CLI in the deb" --deb "$deb" --skip-containers

sed 's|^-rwxr-xr-x \(.*\./usr/bin/torrent_builder$\)|-rw-r--r-x \1|' "$contents" > "$tmp/contents-otherx"
TB_CONTENTS="$tmp/contents-otherx" EXPECT_MSG="not owner-executable" run_verify 1 "rejects an other-only executable CLI in the deb" --deb "$deb" --skip-containers

sed 's|^-rwxr-xr-x \(.* /usr/bin/torrent_builder$\)|-rw-r--r-- \1|' "$rpm_files" > "$tmp/rpm-files-nonexec"
TB_RPM_FILES="$tmp/rpm-files-nonexec" EXPECT_MSG="not owner-executable" run_verify 1 "rejects a non-executable CLI in the RPM" --deb "$deb" --rpm "$rpm" --skip-containers

sed 's|^-rwxr-xr-x \(.* /usr/bin/torrent_builder_gui$\)|-rw-r--r-- \1|' "$rpm_files" > "$tmp/rpm-files-nonexec-gui"
TB_RPM_FILES="$tmp/rpm-files-nonexec-gui" EXPECT_MSG="not owner-executable" run_verify 1 "rejects a non-executable GUI in the RPM" --deb "$deb" --rpm "$rpm" --skip-containers

sed 's|^-rwxr-xr-x \(.* /usr/bin/torrent_builder$\)|-rwx------ \1|' "$rpm_files" > "$tmp/rpm-files-ownerx"
TB_RPM_FILES="$tmp/rpm-files-ownerx" run_verify 0 "accepts an owner-only executable CLI in the RPM" --deb "$deb" --rpm "$rpm" --skip-containers

sed 's|^-rwxr-xr-x \(.* /usr/bin/torrent_builder$\)|-rw---x--- \1|' "$rpm_files" > "$tmp/rpm-files-groupx"
TB_RPM_FILES="$tmp/rpm-files-groupx" EXPECT_MSG="not owner-executable" run_verify 1 "rejects a group-only executable CLI in the RPM" --deb "$deb" --rpm "$rpm" --skip-containers

sed 's|^-rwxr-xr-x \(.* /usr/bin/torrent_builder$\)|-rw-r--r-x \1|' "$rpm_files" > "$tmp/rpm-files-otherx"
TB_RPM_FILES="$tmp/rpm-files-otherx" EXPECT_MSG="not owner-executable" run_verify 1 "rejects an other-only executable CLI in the RPM" --deb "$deb" --rpm "$rpm" --skip-containers

sed 's|^-rwxr-xr-x \(.*\./usr/bin/torrent_builder$\)|lrwxrwxrwx \1|' "$contents" > "$tmp/contents-symlink-cli"
TB_CONTENTS="$tmp/contents-symlink-cli" EXPECT_MSG="not owner-executable" run_verify 1 "rejects a symlink CLI in the deb" --deb "$deb" --skip-containers

sed 's|^-rwxr-xr-x \(.* /usr/bin/torrent_builder$\)|lrwxrwxrwx \1|' "$rpm_files" > "$tmp/rpm-files-symlink-cli"
TB_RPM_FILES="$tmp/rpm-files-symlink-cli" EXPECT_MSG="not owner-executable" run_verify 1 "rejects a symlink CLI in the RPM" --deb "$deb" --rpm "$rpm" --skip-containers

cp "$deb" "$tmp/torrent_builder_1.0.0_linux_amd64.deb"
cp "$rpm" "$tmp/torrent_builder_2.0.0_linux_amd64.rpm"
TB_DEB_VERSION=1.0.0 TB_RPM_VERSION=2.0.0 EXPECT_MSG="disagree on version" \
    run_verify 1 "rejects deb/rpm file names that disagree on version" \
    --deb "$tmp/torrent_builder_1.0.0_linux_amd64.deb" --rpm "$tmp/torrent_builder_2.0.0_linux_amd64.rpm" --skip-containers

cp "$rpm" "$tmp/torrent_builder_1.0.0_linux_arm64.rpm"
TB_RPM_ARCH=aarch64 TB_RPM_VERSION=1.0.0 EXPECT_MSG="disagree on architecture" \
    run_verify 1 "rejects deb/rpm file names that disagree on architecture" \
    --deb "$tmp/torrent_builder_1.0.0_linux_amd64.deb" --rpm "$tmp/torrent_builder_1.0.0_linux_arm64.rpm" --skip-containers

cp "$deb" "$tmp/torrent_builder_1.0.0_linux_riscv64.deb"
EXPECT_MSG="unsupported architecture 'riscv64'" \
    run_verify 1 "rejects a deb with an unsupported arch token" \
    --deb "$tmp/torrent_builder_1.0.0_linux_riscv64.deb" --skip-containers

cp "$rpm" "$tmp/torrent_builder_1.0.0_linux_riscv64.rpm"
EXPECT_MSG="unsupported architecture 'riscv64'" \
    run_verify 1 "rejects an rpm with an unsupported arch token" \
    --deb "$deb" --rpm "$tmp/torrent_builder_1.0.0_linux_riscv64.rpm" --skip-containers

cp "$deb" "$tmp/torrent_builder_1.0.0_linux_.deb"
EXPECT_MSG="unsupported architecture" \
    run_verify 1 "rejects a deb with an empty arch token" \
    --deb "$tmp/torrent_builder_1.0.0_linux_.deb" --skip-containers

cp "$rpm" "$tmp/torrent_builder_1.0.0_linux_.rpm"
EXPECT_MSG="unsupported architecture" \
    run_verify 1 "rejects an rpm with an empty arch token" \
    --deb "$deb" --rpm "$tmp/torrent_builder_1.0.0_linux_.rpm" --skip-containers

cp "$deb" "$tmp/torrent_builder_+build_linux_amd64.deb"
TB_DEB_VERSION= EXPECT_MSG="from its file name" run_verify 1 "rejects a deb with an empty version and a build-metadata-only name" --deb "$tmp/torrent_builder_+build_linux_amd64.deb" --skip-containers

cp "$deb" "$tmp/torrent_builder__linux_amd64.deb"
EXPECT_MSG="empty version" run_verify 1 "rejects a deb with an empty version token in its file name" --deb "$tmp/torrent_builder__linux_amd64.deb" --skip-containers

cp "$rpm" "$tmp/torrent_builder__linux_amd64.rpm"
EXPECT_MSG="empty version" run_verify 1 "rejects an rpm with an empty version token in its file name" --deb "$deb" --rpm "$tmp/torrent_builder__linux_amd64.rpm" --skip-containers

cp "$rpm" "$tmp/torrent_builder_1.0.0_linux_amd64.rpm"
TB_DEB_VERSION=1.0.0 TB_RPM_VERSION=1.0.0 \
    run_verify 0 "accepts matching amd64 deb/rpm file names" \
    --deb "$tmp/torrent_builder_1.0.0_linux_amd64.deb" --rpm "$tmp/torrent_builder_1.0.0_linux_amd64.rpm" --skip-containers

cp "$deb" "$tmp/torrent_builder_1.0.0+adb_linux_amd64.deb"
cp "$rpm" "$tmp/torrent_builder_1.0.0+rpm_linux_amd64.rpm"
run_verify 0 "accepts build-metadata file names with matching bases" \
    --deb "$tmp/torrent_builder_1.0.0+adb_linux_amd64.deb" --rpm "$tmp/torrent_builder_1.0.0+rpm_linux_amd64.rpm" --skip-containers

cp "$deb" "$tmp/torrent_builder_2.0.0+build_linux_amd64.deb"
cp "$rpm" "$tmp/torrent_builder_1.0.0+build_linux_amd64.rpm"
TB_DEB_VERSION=2.0.0 TB_RPM_VERSION=1.0.0 EXPECT_MSG="disagree on version" \
    run_verify 1 "rejects build-metadata file names that disagree on base version" \
    --deb "$tmp/torrent_builder_2.0.0+build_linux_amd64.deb" --rpm "$tmp/torrent_builder_1.0.0+build_linux_amd64.rpm" --skip-containers

EXPECT_MSG="deb not found" \
    run_verify 1 "rejects a missing deb" --deb "$tmp/not-there.deb" --skip-containers

EXPECT_MSG="rpm not found" run_verify 1 "rejects a missing rpm" --deb "$deb" --rpm "$tmp/not-there.rpm" --skip-containers

TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 EXPECT_MSG="rpm is not installed" run_verify 1 "requires the rpm tool when skipping containers" --deb "$deb" --rpm "$rpm" --skip-containers
: > "$tmp/docker.args"
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 run_verify 0 "validates the rpm inside the container on an rpm-less host" --deb "$deb" --rpm "$rpm"
if grep -q -- '--platform' "$tmp/docker.args"; then
    echo "FAIL: unnamed packages passed a --platform token to docker" >&2
    cat "$tmp/docker.args" >&2
    exit 1
fi
if [ "$(grep -c '^run --rm -v ' "$tmp/docker.args" || true)" != "2" ]; then
    echo "FAIL: unnamed-package docker runs must pass -v immediately after --rm (no platform token or empty quoted flag)" >&2
    cat "$tmp/docker.args" >&2
    exit 1
fi
TB_BIN_DIR="$no_dpkg_bin" TB_MINIMAL_PATH=1 EXPECT_MSG="dpkg-deb is required to inspect the package" run_verify 1 "requires dpkg-deb" --deb "$deb" --skip-containers
TB_BIN_DIR="$no_docker_bin" TB_MINIMAL_PATH=1 EXPECT_MSG="docker is required for the install smoke tests" run_verify 1 "requires docker when containers run" --deb "$deb" --rpm "$rpm" --version 1.0.0
TB_BIN_DIR="$no_docker_bin" TB_MINIMAL_PATH=1 run_verify 0 "does not require docker when containers are skipped" --deb "$deb" --rpm "$rpm" --skip-containers

EXPECT_MSG="requires a value" run_verify 2 "rejects --deb without a value" --deb
EXPECT_MSG="requires a value" run_verify 2 "rejects an option as the --version value" --deb "$deb" --version --skip-containers
EXPECT_MSG="invalid version" run_verify 2 "rejects invalid version characters" --deb "$deb" --version "1.0/0" --skip-containers
EXPECT_MSG="unknown argument" run_verify 2 "rejects an unknown argument" --deb "$deb" --bogus
if ! grep -qxF -- 'install' "$tmp/dnf.args"; then
    echo "FAIL: the rpm-less host case did not validate via dnf install inside the container" >&2
    cat "$tmp/dnf.args" >&2
    exit 1
fi

named_deb="$tmp/torrent_builder_1.0.0-rc1_linux_amd64.deb"
named_rpm="$tmp/torrent_builder_1.0.0-rc1_linux_amd64.rpm"
cp "$deb" "$named_deb"
cp "$rpm" "$named_rpm"

TB_DEB_ARCH=amd64 TB_DEB_VERSION=1.0.0~rc1 run_verify 0 "accepts matching deb metadata" --deb "$named_deb" --version 1.0.0-rc1 --skip-containers

TB_DEB_VERSION=9.9.9 EXPECT_MSG="declares version '9.9.9', expected 1.0.0" run_verify 1 "rejects an unmolded deb version without arch in the name" --deb "$deb" --version 1.0.0 --skip-containers

TB_DEB_NAME=wrong_pkg EXPECT_MSG="declares package 'wrong_pkg', expected torrent-builder" run_verify 1 "rejects a misnamed deb package" --deb "$deb" --skip-containers

cp "$deb" "$tmp/torrent_builder_9.9.9_linux_amd64.deb"
EXPECT_MSG="declares version '1.0.0', expected 9.9.9 from its file name" run_verify 1 "rejects a deb whose file name lies about its version" --deb "$tmp/torrent_builder_9.9.9_linux_amd64.deb" --skip-containers

cp "$deb" "$tmp/torrent_builder_1.0.0+build_linux_amd64.deb"
TB_DEB_VERSION=9.9.9 EXPECT_MSG="declares version '9.9.9', expected 1.0.0+build" run_verify 1 "rejects a deb whose file name base lies about its version" --deb "$tmp/torrent_builder_1.0.0+build_linux_amd64.deb" --skip-containers
TB_DEB_VERSION=1.0.0 run_verify 0 "accepts a deb whose file name carries build metadata by its base" --deb "$tmp/torrent_builder_1.0.0+build_linux_amd64.deb" --skip-containers
TB_DEB_VERSION=1.0.0+build run_verify 0 "accepts a deb whose file name carries build metadata by its full version" --deb "$tmp/torrent_builder_1.0.0+build_linux_amd64.deb" --skip-containers

cp "$deb" "$tmp/torrent_builder_1.0.0-rc1+build_linux_amd64.deb"
TB_DEB_VERSION=1.0.0~rc1 run_verify 0 "accepts a deb prerelease build-metadata name by its molded base" --deb "$tmp/torrent_builder_1.0.0-rc1+build_linux_amd64.deb" --skip-containers
TB_DEB_VERSION=1.0.0~rc1+build run_verify 0 "accepts a deb prerelease build-metadata name by its molded full version" --deb "$tmp/torrent_builder_1.0.0-rc1+build_linux_amd64.deb" --skip-containers
TB_DEB_VERSION=9.9.9 EXPECT_MSG="from its file name" run_verify 1 "rejects a deb prerelease build-metadata name with a lying base" --deb "$tmp/torrent_builder_1.0.0-rc1+build_linux_amd64.deb" --skip-containers

TB_DEB_ARCH=arm64 TB_DEB_VERSION=1.0.0~rc1 EXPECT_MSG="declares architecture 'arm64', expected amd64" run_verify 1 "rejects a mislabeled deb architecture" --deb "$named_deb" --version 1.0.0-rc1 --skip-containers

TB_DEB_ARCH=amd64 TB_DEB_VERSION=1.0.0 EXPECT_MSG="declares version '1.0.0', expected 1.0.0~rc1" run_verify 1 "rejects an unmolded deb version" --deb "$named_deb" --version 1.0.0-rc1 --skip-containers

TB_DEB_VERSION=1.0.0~rc1 TB_RPM_ARCH=x86_64 TB_RPM_VERSION=1.0.0~rc1 run_verify 0 "accepts matching rpm metadata" --deb "$deb" --rpm "$named_rpm" --version 1.0.0-rc1 --skip-containers

TB_DEB_VERSION=1.0.0~rc1 TB_RPM_ARCH=aarch64 TB_RPM_VERSION=1.0.0~rc1 EXPECT_MSG="declares architecture 'aarch64', expected x86_64" run_verify 1 "rejects a mislabeled rpm architecture" --deb "$deb" --rpm "$named_rpm" --version 1.0.0-rc1 --skip-containers

TB_RPM_NAME=wrong_pkg EXPECT_MSG="declares package 'wrong_pkg', expected torrent-builder" run_verify 1 "rejects a misnamed rpm package" --deb "$deb" --rpm "$rpm" --skip-containers

cp "$rpm" "$tmp/torrent_builder_9.9.9_linux_amd64.rpm"
EXPECT_MSG="declares version '1.0.0', expected 9.9.9 from its file name" run_verify 1 "rejects an rpm whose file name lies about its version" --deb "$deb" --rpm "$tmp/torrent_builder_9.9.9_linux_amd64.rpm" --skip-containers

cp "$rpm" "$tmp/torrent_builder_1.0.0+build_linux_amd64.rpm"
TB_RPM_VERSION=9.9.9 EXPECT_MSG="declares version '9.9.9', expected 1.0.0+build" run_verify 1 "rejects an rpm whose file name base lies about its version" --deb "$deb" --rpm "$tmp/torrent_builder_1.0.0+build_linux_amd64.rpm" --skip-containers
TB_RPM_VERSION=1.0.0+build run_verify 0 "accepts an rpm whose file name carries build metadata by its full version" --deb "$deb" --rpm "$tmp/torrent_builder_1.0.0+build_linux_amd64.rpm" --skip-containers

TB_DEB_VERSION=1.0.0~rc1 TB_RPM_ARCH=aarch64 EXPECT_MSG="declares architecture 'aarch64', expected x86_64" run_verify 1 "rejects a mislabeled rpm architecture without a version" --deb "$deb" --rpm "$named_rpm" --skip-containers

TB_RPM_VERSION=9.9.9 EXPECT_MSG="declares version '9.9.9', expected 1.0.0" run_verify 1 "rejects an unmolded rpm version without arch in the name" --deb "$deb" --rpm "$rpm" --version 1.0.0 --skip-containers

TB_DEB_VERSION=1.0.0~rc1 TB_RPM_ARCH=x86_64 TB_RPM_VERSION=1.0.0 EXPECT_MSG="declares version '1.0.0', expected 1.0.0~rc1" run_verify 1 "rejects an unmolded rpm version" --deb "$deb" --rpm "$named_rpm" --version 1.0.0-rc1 --skip-containers

run_verify 0 "accepts a build-metadata --version by its molded base" --deb "$deb" --rpm "$rpm" --version 1.0.0+build --skip-containers
TB_DEB_VERSION=9.9.9 EXPECT_MSG="declares version '9.9.9', expected 1.0.0+build or 1.0.0" run_verify 1 "rejects a deb whose metadata base lies about the build-metadata --version" --deb "$deb" --version 1.0.0+build --skip-containers
TB_RPM_VERSION=9.9.9 EXPECT_MSG="declares version '9.9.9', expected 1.0.0+build" run_verify 1 "rejects an rpm whose metadata base lies about the build-metadata --version" --deb "$deb" --rpm "$rpm" --version 1.0.0+build --skip-containers

arm_deb="$tmp/torrent_builder_1.0.0-rc1_linux_arm64.deb"
arm_rpm="$tmp/torrent_builder_1.0.0-rc1_linux_arm64.rpm"
cp "$deb" "$arm_deb"
cp "$rpm" "$arm_rpm"

TB_DEB_ARCH=arm64 TB_DEB_VERSION=1.0.0~rc1 run_verify 0 "accepts matching arm64 deb metadata" --deb "$arm_deb" --version 1.0.0-rc1 --skip-containers

TB_DEB_ARCH=amd64 TB_DEB_VERSION=1.0.0~rc1 EXPECT_MSG="declares architecture 'amd64', expected arm64" run_verify 1 "rejects a mislabeled arm64 deb" --deb "$arm_deb" --version 1.0.0-rc1 --skip-containers

TB_DEB_VERSION=1.0.0~rc1 TB_DEB_ARCH=arm64 TB_RPM_ARCH=aarch64 TB_RPM_VERSION=1.0.0~rc1 run_verify 0 "accepts matching arm64 rpm metadata" --deb "$deb" --rpm "$arm_rpm" --version 1.0.0-rc1 --skip-containers

TB_DEB_VERSION=1.0.0~rc1 TB_DEB_ARCH=arm64 TB_RPM_ARCH=x86_64 TB_RPM_VERSION=1.0.0~rc1 EXPECT_MSG="declares architecture 'x86_64', expected aarch64" run_verify 1 "rejects a mislabeled arm64 rpm" --deb "$deb" --rpm "$arm_rpm" --version 1.0.0-rc1 --skip-containers

TB_FAKE_CLI_VERSION=1.0.0-rc1 TB_DEB_VERSION=1.0.0~rc1 TB_RPM_VERSION=1.0.0~rc1 TB_CONTAINER_RPM_VERSION=1.0.0 EXPECT_MSG="RPM declares version '1.0.0', expected 1.0.0~rc1" run_verify 1 "rejects an unmolded rpm version inside the Fedora container" --deb "$deb" --rpm "$rpm" --version 1.0.0-rc1

TB_FAKE_CLI_VERSION=1.0.0-rc1 TB_DEB_VERSION=1.0.0~rc1 TB_RPM_ARCH=x86_64 TB_RPM_VERSION=1.0.0~rc1 TB_CONTAINER_RPM_ARCH=aarch64 EXPECT_MSG="RPM declares architecture 'aarch64', expected x86_64" run_verify 1 "rejects a mislabeled rpm architecture inside the Fedora container" --deb "$deb" --rpm "$named_rpm" --version 1.0.0-rc1
platform_runs="$(grep -cF -- '--platform linux/amd64' "$tmp/docker.args" || true)"
if [ "$platform_runs" -ne 2 ]; then
    echo "FAIL: expected --platform linux/amd64 on both container runs, saw $platform_runs" >&2
    cat "$tmp/docker.args" >&2 || true
    exit 1
fi

TB_CONTAINER_RPM_NAME=wrong_pkg EXPECT_MSG="declares package 'wrong_pkg'" run_verify 1 "rejects a misnamed rpm inside the Fedora container" --deb "$deb" --rpm "$rpm"

TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_DEB_VERSION=1.0.0~rc1 TB_CONTAINER_RPM_VERSION=9.9.9 EXPECT_MSG="declares version '9.9.9', expected 1.0.0~rc1" run_verify 1 "rejects a container rpm whose version disagrees with its file name" --deb "$deb" --rpm "$named_rpm"

cp "$rpm" "$tmp/torrent_builder_2.0.0_linux_amd64.rpm"
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=1.0.0 EXPECT_MSG="from its file name" run_verify 1 "rejects an rpm whose file name lies on an rpm-less host" --deb "$deb" --rpm "$tmp/torrent_builder_2.0.0_linux_amd64.rpm" --version 1.0.0

cp "$rpm" "$tmp/torrent_builder_1.0.0+build_linux_amd64.rpm"
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=1.0.0 run_verify 0 "accepts a build-metadata rpm file name in the containers" --deb "$deb" --rpm "$tmp/torrent_builder_1.0.0+build_linux_amd64.rpm" --version 1.0.0
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=1.0.0+build TB_FAKE_CLI_VERSION=1.0.0+build run_verify 0 "accepts a build-metadata rpm file name by its full version in the containers" --deb "$deb" --rpm "$tmp/torrent_builder_1.0.0+build_linux_amd64.rpm" --version 1.0.0+build
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=9.9.9 EXPECT_MSG="RPM declares version '9.9.9', expected 1.0.0" run_verify 1 "rejects lying RPM metadata for a build-metadata file name in the Fedora container" --deb "$deb" --rpm "$tmp/torrent_builder_1.0.0+build_linux_amd64.rpm" --version 1.0.0
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=1.0.0 TB_FAKE_CLI_VERSION=1.0.0+build run_verify 0 "accepts base-form RPM metadata for a build-metadata --version in the containers" --deb "$deb" --rpm "$rpm" --version 1.0.0+build
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=9.9.9 TB_FAKE_CLI_VERSION=1.0.0+build EXPECT_MSG="expected 1.0.0+build or 1.0.0" run_verify 1 "rejects lying RPM metadata for a build-metadata --version in the Fedora container" --deb "$deb" --rpm "$rpm" --version 1.0.0+build

cp "$rpm" "$tmp/torrent_builder_2.0.0+build_linux_amd64.rpm"
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=1.0.0 EXPECT_MSG="from its file name" run_verify 1 "rejects a build-metadata rpm file name lying despite a matching --version on an rpm-less host" --deb "$deb" --rpm "$tmp/torrent_builder_2.0.0+build_linux_amd64.rpm" --version 1.0.0

TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=2.0.0 EXPECT_MSG="declares version '2.0.0', expected 1.0.0" run_verify 1 "rejects container RPM metadata disagreeing with the deb file name" --deb "$tmp/torrent_builder_1.0.0_linux_amd64.deb" --rpm "$rpm"
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=1.0.0 run_verify 0 "accepts container RPM metadata matching the deb file name" --deb "$tmp/torrent_builder_1.0.0_linux_amd64.deb" --rpm "$rpm"

cp "$deb" "$tmp/torrent_builder_1.0.0+build_linux_amd64.deb"
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=1.0.0 run_verify 0 "accepts base-form RPM metadata for a build-metadata deb file name in the containers" --deb "$tmp/torrent_builder_1.0.0+build_linux_amd64.deb" --rpm "$rpm"
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=9.9.9 EXPECT_MSG="expected 1.0.0" run_verify 1 "rejects lying container RPM metadata for a build-metadata deb file name" --deb "$tmp/torrent_builder_1.0.0+build_linux_amd64.deb" --rpm "$rpm"

cp "$deb" "$tmp/torrent_builder_1.0.0+deb_linux_amd64.deb"
cp "$rpm" "$tmp/torrent_builder_1.0.0+rpm_linux_amd64.rpm"
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=1.0.0+rpm run_verify 0 "prefers the RPM file name over the deb file name in the containers" --deb "$tmp/torrent_builder_1.0.0+deb_linux_amd64.deb" --rpm "$tmp/torrent_builder_1.0.0+rpm_linux_amd64.rpm"
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_DEB_VERSION=1.0.0+build TB_FAKE_CLI_VERSION=1.0.0+build TB_CONTAINER_RPM_VERSION=1.0.0+build EXPECT_MSG="from its file name" run_verify 1 "rejects container metadata matching --version but not the RPM file name" --deb "$tmp/torrent_builder_1.0.0+build_linux_amd64.deb" --rpm "$tmp/torrent_builder_1.0.0+rpm_linux_amd64.rpm" --version 1.0.0+build
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=1.0.0+rpm run_verify 0 "accepts differing-suffix RPM metadata against a deb-only name in the containers" --deb "$tmp/torrent_builder_1.0.0+deb_linux_amd64.deb" --rpm "$rpm"
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=2.0.0 EXPECT_MSG="RPM declares version '2.0.0', expected 1.0.0" run_verify 1 "rejects container RPM metadata disagreeing with unnamed-package deb metadata" --deb "$deb" --rpm "$rpm"
TB_DEB_VERSION=1.0.0+adb run_verify 0 "accepts full-form deb metadata with a differing build suffix on the host" --deb "$deb" --rpm "$tmp/torrent_builder_1.0.0+rpm_linux_amd64.rpm" --skip-containers
TB_DEB_ARCH=arm64 EXPECT_MSG="expected amd64" run_verify 1 "rejects deb metadata disagreeing with the RPM name arch (amd64) on the host" --deb "$deb" --rpm "$tmp/torrent_builder_1.0.0_linux_amd64.rpm" --skip-containers
TB_RPM_ARCH=aarch64 EXPECT_MSG="expected x86_64" run_verify 1 "rejects RPM metadata disagreeing with the deb name arch (amd64) on the host" --deb "$tmp/torrent_builder_1.0.0_linux_amd64.deb" --rpm "$rpm" --skip-containers
TB_DEB_VERSION=1.0.0+adb TB_RPM_VERSION=1.0.0+rpm run_verify 0 "accepts differing build suffixes for unnamed packages on the host" --deb "$deb" --rpm "$rpm" --skip-containers
TB_DEB_VERSION=1.0.0-rc1 EXPECT_MSG="from its file name" run_verify 1 "rejects unmolded deb metadata against an RPM name on the host" --deb "$deb" --rpm "$named_rpm" --skip-containers
TB_RPM_VERSION=1.0.0-rc1 EXPECT_MSG="from its file name" run_verify 1 "rejects unmolded RPM metadata against a deb name on the host" --deb "$named_deb" --rpm "$rpm" --skip-containers
TB_DEB_VERSION=1.0.0-rc1 TB_RPM_VERSION=1.0.0~rc1 EXPECT_MSG="from its file name" run_verify 1 "rejects unmolded deb metadata against a molded RPM name and metadata" --deb "$deb" --rpm "$named_rpm" --skip-containers
TB_DEB_VERSION=1.0.0~rc1 TB_RPM_VERSION=1.0.0-rc1 EXPECT_MSG="from its file name" run_verify 1 "rejects unmolded RPM metadata against a molded deb name and metadata" --deb "$named_deb" --rpm "$rpm" --skip-containers
TB_DEB_VERSION="+build" TB_RPM_VERSION="+build" run_verify 0 "accepts build-only metadata for unnamed packages with --version" --deb "$deb" --rpm "$rpm" --version +build --skip-containers
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_DEB_ARCH=arm64 TB_CONTAINER_RPM_ARCH=x86_64 EXPECT_MSG="expected aarch64" run_verify 1 "rejects container RPM architecture disagreeing with unnamed arm64 deb metadata" --deb "$deb" --rpm "$rpm"
TB_DEB_VERSION="+build" EXPECT_MSG="empty molded base" run_verify 1 "rejects build-metadata-only deb metadata deriving an empty base" --deb "$deb" --rpm "$rpm" --skip-containers
TB_DEB_VERSION="+build" EXPECT_MSG="empty molded base" run_verify 1 "rejects a build-metadata-only deb name deriving an empty base" --deb "$tmp/torrent_builder_+build_linux_amd64.deb" --rpm "$rpm" --skip-containers
cp "$rpm" "$tmp/torrent_builder_+build_linux_amd64.rpm"
TB_DEB_VERSION="+build" TB_RPM_VERSION="+build" EXPECT_MSG="from its file name" run_verify 1 "rejects build-metadata-only RPM name and metadata on the host" --deb "$deb" --rpm "$tmp/torrent_builder_+build_linux_amd64.rpm" --skip-containers
TB_DEB_VERSION=1.0.0 TB_RPM_VERSION=1.0.0 TB_DEB_ARCH=amd64 TB_RPM_ARCH=aarch64 EXPECT_MSG="architectures disagree" run_verify 1 "rejects mismatched metadata architectures for unnamed packages with --version" --deb "$deb" --rpm "$rpm" --version 1.0.0 --skip-containers
TB_DEB_VERSION=1.0.0~rc1 TB_RPM_VERSION=1.0.0-rc1 EXPECT_MSG="unmolded version" run_verify 1 "rejects unmolded RPM metadata for unnamed packages on the host" --deb "$deb" --rpm "$rpm" --skip-containers
TB_DEB_ARCH=riscv64 EXPECT_MSG="unsupported architecture" run_verify 1 "rejects an unsupported deb architecture for generic names" --deb "$deb" --skip-containers
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_DEB_VERSION=1.0.0-rc1 TB_CONTAINER_RPM_VERSION=1.0.0~rc1 EXPECT_MSG="unmolded version" run_verify 1 "rejects unmolded deb metadata deriving the container expectation" --deb "$deb" --rpm "$rpm"
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_DEB_ARCH=amd64 TB_CONTAINER_RPM_ARCH=aarch64 EXPECT_MSG="expected x86_64" run_verify 1 "rejects container RPM architecture disagreeing with unnamed deb metadata" --deb "$deb" --rpm "$rpm"
TB_DEB_ARCH=arm64 TB_RPM_ARCH=aarch64 run_verify 0 "accepts matching arm64 metadata for unnamed packages" --deb "$deb" --rpm "$rpm" --skip-containers
TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_DEB_VERSION=1.0.0+adb TB_CONTAINER_RPM_VERSION=1.0.0+rpm run_verify 0 "accepts differing build suffixes for unnamed packages in the containers" --deb "$deb" --rpm "$rpm"
TB_DEB_VERSION="+build" EXPECT_MSG="empty molded base" run_verify 1 "rejects build-metadata-only deb metadata deriving an empty base" --deb "$deb" --rpm "$rpm" --skip-containers
TB_DEB_VERSION="+build" EXPECT_MSG="empty molded base" run_verify 1 "rejects a build-metadata-only deb name deriving an empty base" --deb "$tmp/torrent_builder_+build_linux_amd64.deb" --rpm "$rpm" --skip-containers
TB_DEB_VERSION=1.0.0~rc1 TB_RPM_ARCH=aarch64 EXPECT_MSG="expected arm64" run_verify 1 "rejects deb metadata disagreeing with the RPM name arch on the host" --deb "$deb" --rpm "$arm_rpm" --skip-containers
TB_DEB_VERSION=1.0.0~rc1 TB_DEB_ARCH=arm64 TB_RPM_ARCH=x86_64 EXPECT_MSG="expected aarch64" run_verify 1 "rejects RPM metadata disagreeing with the deb name arch on the host" --deb "$arm_deb" --rpm "$rpm" --skip-containers
TB_DEB_VERSION=1.0.0 TB_RPM_VERSION=2.0.0 EXPECT_MSG="versions disagree" run_verify 1 "rejects mismatched metadata versions for unnamed packages" --deb "$deb" --rpm "$rpm" --skip-containers
TB_DEB_ARCH=amd64 TB_RPM_ARCH=aarch64 EXPECT_MSG="architectures disagree" run_verify 1 "rejects mismatched metadata architectures for unnamed packages" --deb "$deb" --rpm "$rpm" --skip-containers
cp "$deb" "$tmp/torrent_builder_1.0.0+adb_linux_amd64.deb"
TB_RPM_VERSION=1.0.0+rpm run_verify 0 "accepts full-form RPM metadata with a differing build suffix on the host" --deb "$tmp/torrent_builder_1.0.0+adb_linux_amd64.deb" --rpm "$rpm" --skip-containers
cp "$deb" "$tmp/torrent_builder_1.0.0+build_linux_amd64.deb"
run_verify 0 "accepts base-form RPM metadata for a build-metadata deb name on the host" --deb "$tmp/torrent_builder_1.0.0+build_linux_amd64.deb" --rpm "$rpm" --skip-containers

TB_RPM_VERSION=9.9.9 EXPECT_MSG="declares version '9.9.9', expected 1.0.0" run_verify 1 "rejects RPM metadata disagreeing with the deb name on the host" --deb "$tmp/torrent_builder_1.0.0_linux_amd64.deb" --rpm "$rpm" --skip-containers
TB_DEB_VERSION=9.9.9 EXPECT_MSG="declares version '9.9.9', expected 1.0.0" run_verify 1 "rejects deb metadata disagreeing with the RPM name on the host" --deb "$deb" --rpm "$tmp/torrent_builder_1.0.0_linux_amd64.rpm" --skip-containers
run_verify 0 "accepts deb metadata matching the RPM name base on the host" --deb "$deb" --rpm "$tmp/torrent_builder_1.0.0+build_linux_amd64.rpm" --skip-containers

cp "$deb" "$tmp/torrent_builder_1.0.0+build_linux_amd64.deb"
cp "$rpm" "$tmp/torrent_builder_1.0.0_linux_amd64.rpm"
run_verify 0 "accepts a build-metadata deb file name with a plain rpm name" --deb "$tmp/torrent_builder_1.0.0+build_linux_amd64.deb" --rpm "$tmp/torrent_builder_1.0.0_linux_amd64.rpm" --version 1.0.0 --skip-containers
cp "$deb" "$tmp/torrent_builder_1.0.0_linux_amd64.deb"
run_verify 0 "accepts a plain deb file name with a build-metadata rpm name" --deb "$tmp/torrent_builder_1.0.0_linux_amd64.deb" --rpm "$tmp/torrent_builder_1.0.0+build_linux_amd64.rpm" --version 1.0.0 --skip-containers
TB_CONTAINER_RPM_VERSION=1.0.0 run_verify 0 "accepts a build-metadata rpm file name in the containers without --version" --deb "$deb" --rpm "$tmp/torrent_builder_1.0.0+build_linux_amd64.rpm"

TB_DEB_ARCH=arm64 TB_DEB_VERSION=1.0.0~rc1 TB_RPM_ARCH=aarch64 TB_RPM_VERSION=1.0.0~rc1 TB_CONTAINER_RPM_ARCH=aarch64 TB_CONTAINER_RPM_VERSION=1.0.0~rc1 run_verify 0 "accepts matching arm64 packages in the containers" --deb "$arm_deb" --rpm "$arm_rpm"
if ! grep -qF -- '--platform linux/arm64' "$tmp/docker.args"; then
    echo "FAIL: the arm64 container runs did not pass --platform linux/arm64" >&2
    cat "$tmp/docker.args" >&2 || true
    exit 1
fi

: > "$tmp/docker.args"
TB_DEB_VERSION=1.0.0~rc1 TB_DEB_VERSION=1.0.0~rc1 TB_DEB_ARCH=arm64 TB_RPM_ARCH=aarch64 TB_RPM_VERSION=1.0.0~rc1 TB_CONTAINER_RPM_ARCH=aarch64 TB_CONTAINER_RPM_VERSION=1.0.0~rc1 run_verify 0 "accepts an unnamed deb with an arm64 rpm in the containers" --deb "$deb" --rpm "$arm_rpm"
platform_runs="$(grep -cF -- '--platform linux/arm64' "$tmp/docker.args" || true)"
if [ "$platform_runs" != "2" ]; then
    echo "FAIL: expected --platform linux/arm64 on both container runs via the rpm fallback, saw $platform_runs" >&2
    cat "$tmp/docker.args" >&2 || true
    exit 1
fi
rm_runs="$(grep -c '^run --rm ' "$tmp/docker.args" || true)"
if [ "$rm_runs" != "2" ]; then
    echo "FAIL: expected both docker invocations to start with 'run --rm ', saw $rm_runs matching lines" >&2
    cat "$tmp/docker.args" >&2 || true
    exit 1
fi

: > "$tmp/docker.args"
CDPATH=":$tmp" TB_TEST_CWD="$tmp" run_verify 0 "accepts relative package paths in the containers" --deb torrent-builder.deb --rpm torrent-builder.rpm --version 1.0.0
if grep -q "^$tmp/torrent-builder" "$tmp/docker.args"; then
    echo "FAIL: mount argument contains an embedded newline before the absolutized path" >&2
    cat "$tmp/docker.args" >&2 || true
    exit 1
fi
if ! grep -qF -- "$tmp/torrent-builder.deb:/tmp/torrent-builder.deb:ro" "$tmp/docker.args"; then
    echo "FAIL: relative deb path was not absolutized in the docker mount" >&2
    cat "$tmp/docker.args" >&2 || true
    exit 1
fi
if ! grep -qF -- "$tmp/torrent-builder.rpm:/tmp/torrent-builder.rpm:ro" "$tmp/docker.args"; then
    echo "FAIL: relative rpm path was not absolutized in the docker mount" >&2
    cat "$tmp/docker.args" >&2 || true
    exit 1
fi

mkdir -p "$tmp/work/sub" "$tmp/relparent/sub"
cp "$deb" "$tmp/work/sub/torrent-builder.deb"
cp "$rpm" "$tmp/work/sub/torrent-builder.rpm"
cp "$deb" "$tmp/relparent/sub/torrent-builder.deb"
cp "$rpm" "$tmp/relparent/sub/torrent-builder.rpm"
: > "$tmp/docker.args"
CDPATH="$tmp/relparent" TB_TEST_CWD="$tmp/work" run_verify 0 "accepts relative subdir package paths found via CDPATH" --deb sub/torrent-builder.deb --rpm sub/torrent-builder.rpm --version 1.0.0
if ! grep -qF -- "$tmp/work/sub/torrent-builder.deb:/tmp/torrent-builder.deb:ro" "$tmp/docker.args"; then
    echo "FAIL: CDPATH-relative deb path was not absolutized cleanly in the docker mount" >&2
    cat "$tmp/docker.args" >&2 || true
    exit 1
fi
if ! grep -qF -- "$tmp/work/sub/torrent-builder.rpm:/tmp/torrent-builder.rpm:ro" "$tmp/docker.args"; then
    echo "FAIL: CDPATH-relative rpm path was not absolutized cleanly in the docker mount" >&2
    cat "$tmp/docker.args" >&2 || true
    exit 1
fi

mkdir -p "$tmp/my dir"
cp "$deb" "$tmp/my dir/torrent-builder.deb"
cp "$rpm" "$tmp/my dir/torrent-builder.rpm"
: > "$tmp/docker-argv.args"
run_verify 0 "accepts package paths with spaces in the containers" --deb "$tmp/my dir/torrent-builder.deb" --rpm "$tmp/my dir/torrent-builder.rpm" --version 1.0.0
expected_mount="$(printf '%q' "$tmp/my dir/torrent-builder.deb:/tmp/torrent-builder.deb:ro")"
if ! grep -Fxq -- "$expected_mount" "$tmp/docker-argv.args"; then
    echo "FAIL: deb mount with a space in the path was split before docker" >&2
    cat "$tmp/docker-argv.args" >&2 || true
    exit 1
fi
expected_mount="$(printf '%q' "$tmp/my dir/torrent-builder.rpm:/tmp/torrent-builder.rpm:ro")"
if ! grep -Fxq -- "$expected_mount" "$tmp/docker-argv.args"; then
    echo "FAIL: rpm mount with a space in the path was split before docker" >&2
    cat "$tmp/docker-argv.args" >&2 || true
    exit 1
fi

: > "$tmp/docker.args"
run_verify 0 "accepts a named deb in the containers without an rpm" --deb "$tmp/torrent_builder_1.0.0_linux_amd64.deb"
platform_runs="$(grep -cF -- '--platform linux/amd64' "$tmp/docker.args" || true)"
if [ "$platform_runs" != "1" ]; then
    echo "FAIL: expected exactly one --platform linux/amd64 for the deb-only container run, saw $platform_runs" >&2
    cat "$tmp/docker.args" >&2 || true
    exit 1
fi

: > "$tmp/docker.args"
TB_DEB_ARCH=arm64 TB_DEB_VERSION=1.0.0~rc1 run_verify 0 "accepts a named arm64 deb in the containers without an rpm" --deb "$arm_deb"
platform_runs="$(grep -cF -- '--platform linux/arm64' "$tmp/docker.args" || true)"
if [ "$platform_runs" != "1" ]; then
    echo "FAIL: expected exactly one --platform linux/arm64 for the deb-only arm64 container run, saw $platform_runs" >&2
    cat "$tmp/docker.args" >&2 || true
    exit 1
fi

: > "$tmp/apt.args"
: > "$tmp/dnf.args"
: > "$tmp/smoke.args"
: > "$tmp/xvfb.args"
: > "$tmp/docker.args"
: > "$tmp/order.args"
TB_FAKE_CLI_VERSION=1.0.0-rc1 TB_DEB_VERSION=1.0.0~rc1 TB_RPM_VERSION=1.0.0~rc1 run_verify 0 "accepts both packages in the containers" --deb "$deb" --rpm "$rpm" --version 1.0.0-rc1
if ! grep -qxF -- 'install' "$tmp/apt.args"; then
    echo "FAIL: the deb container did not run apt-get install" >&2
    cat "$tmp/apt.args" >&2
    exit 1
fi
if ! grep -qxF -- 'install' "$tmp/dnf.args"; then
    echo "FAIL: the Fedora container did not run dnf install" >&2
    cat "$tmp/dnf.args" >&2
    exit 1
fi
if ! grep -qxF -- 'update' "$tmp/apt.args"; then
    echo "FAIL: the deb container did not run apt-get update" >&2
    cat "$tmp/apt.args" >&2
    exit 1
fi
if ! grep -qxF -- '-y' "$tmp/apt.args"; then
    echo "FAIL: the deb container install did not assume yes with -y" >&2
    cat "$tmp/apt.args" >&2
    exit 1
fi
if ! grep -qxF -- '-y' "$tmp/dnf.args"; then
    echo "FAIL: the Fedora container install did not assume yes with -y" >&2
    cat "$tmp/dnf.args" >&2
    exit 1
fi
if ! grep -qF -- '--no-install-recommends' "$tmp/apt.args"; then
    echo "FAIL: the deb container install did not use --no-install-recommends" >&2
    cat "$tmp/apt.args" >&2
    exit 1
fi
if ! grep -qF -- '/tmp/torrent-builder.deb' "$tmp/apt.args"; then
    echo "FAIL: the deb container install did not receive the package path" >&2
    cat "$tmp/apt.args" >&2
    exit 1
fi
if ! grep -qF -- '--setopt=install_weak_deps=False' "$tmp/dnf.args"; then
    echo "FAIL: the Fedora install did not disable weak dependencies" >&2
    cat "$tmp/dnf.args" >&2
    exit 1
fi
if ! grep -qF -- '/tmp/torrent-builder.rpm' "$tmp/dnf.args"; then
    echo "FAIL: the Fedora install did not receive the package path" >&2
    cat "$tmp/dnf.args" >&2
    exit 1
fi
if ! grep -qF -- 'xauth' "$tmp/apt.args"; then
    echo "FAIL: the deb container install did not include xauth" >&2
    cat "$tmp/apt.args" >&2
    exit 1
fi
if ! grep -qF -- 'xorg-x11-xauth' "$tmp/dnf.args"; then
    echo "FAIL: the Fedora container install did not include xorg-x11-xauth" >&2
    cat "$tmp/dnf.args" >&2
    exit 1
fi
if ! grep -qxF -- 'xvfb' "$tmp/apt.args"; then
    echo "FAIL: the deb container install did not include xvfb" >&2
    cat "$tmp/apt.args" >&2
    exit 1
fi
if ! grep -qxF -- 'xorg-x11-server-Xvfb' "$tmp/dnf.args"; then
    echo "FAIL: the Fedora container install did not include xorg-x11-server-Xvfb" >&2
    cat "$tmp/dnf.args" >&2
    exit 1
fi
smoke_runs="$(grep -cF -- '--smoke-test' "$tmp/smoke.args" || true)"
if [ "$smoke_runs" -ne 2 ]; then
    echo "FAIL: expected two GUI smoke-test runs, saw $smoke_runs" >&2
    cat "$tmp/smoke.args" >&2
    exit 1
fi
xvfb_runs="$(grep -cF -- '-a torrent_builder_gui --smoke-test' "$tmp/xvfb.args" || true)"
if [ "$xvfb_runs" -ne 2 ]; then
    echo "FAIL: expected two xvfb-run smoke-test runs, saw $xvfb_runs" >&2
    cat "$tmp/xvfb.args" >&2 || true
    exit 1
fi
awk '
  /^apt-get update/ && !upd { upd=NR }
  /^apt-get install/ && !inst { inst=NR }
  /^dnf / && !dnf { dnf=NR }
  /^gui --smoke-test$/ { if (!smoke1) smoke1=NR; else if (!smoke2) smoke2=NR }
  /^gui-version$/ { if (!gv1) gv1=NR; else if (!gv2) gv2=NR }
  /^cli-version$/ { if (!cli1) cli1=NR; else if (!cli2) cli2=NR }
  END { exit !(upd && inst && smoke1 && gv1 && cli1 && dnf && smoke2 && gv2 && cli2 && upd<inst && inst<smoke1 && smoke1<cli1 && cli1<gv1 && cli1<dnf && dnf<smoke2 && smoke2<cli2 && cli2<gv2) }' "$tmp/order.args" || {
    echo "FAIL: container install/smoke/version order is wrong" >&2
    cat "$tmp/order.args" >&2
    exit 1
}
deb_mount="$(cd "$(dirname "$deb")" && pwd)/$(basename "$deb")"
rpm_mount="$(cd "$(dirname "$rpm")" && pwd)/$(basename "$rpm")"
for docker_expected in 'ubuntu:24.04' 'fedora:44' '-e DEBIAN_FRONTEND=noninteractive' "-v $deb_mount:/tmp/torrent-builder.deb:ro" "-v $rpm_mount:/tmp/torrent-builder.rpm:ro"; do
    if ! grep -qF -- "$docker_expected" "$tmp/docker.args"; then
        echo "FAIL: docker.args is missing: $docker_expected" >&2
        cat "$tmp/docker.args" >&2
        exit 1
    fi
done
echo "PASS: both container installs use the expected commands and run the GUI smoke test"

TB_CONTAINER_RPM_DEPS="$tmp/rpm-deps-missing" EXPECT_MSG="missing from RPM" \
    run_verify 1 "rejects a missing RPM dependency inside the Fedora container" \
    --deb "$deb" --rpm "$rpm" --version 1.0.0

TB_CONTAINER_RPM_FILES="$tmp/rpm-files-missing" EXPECT_MSG="/usr/share/doc/torrent-builder/copyright missing from RPM" \
    run_verify 1 "rejects a missing RPM path inside the Fedora container" \
    --deb "$deb" --rpm "$rpm" --version 1.0.0

TB_CONTAINER_RPM_DEPS="$tmp/rpm-deps-superstring" EXPECT_MSG="dependency 'curl' missing from RPM" run_verify 1 "rejects a superstring RPM dependency inside the Fedora container" --deb "$deb" --rpm "$rpm" --version 1.0.0
TB_CONTAINER_RPM_FILES="$tmp/rpm-files-nocli" EXPECT_MSG="/usr/bin/torrent_builder missing from RPM" run_verify 1 "rejects a missing CLI path inside the Fedora container" --deb "$deb" --rpm "$rpm" --version 1.0.0

sed 's|^-rwxr-xr-x \(.* /usr/bin/torrent_builder$\)|-rw-r--r-- \1|' "$rpm_files" > "$tmp/rpm-files-nonexec-cli"
TB_CONTAINER_RPM_FILES="$tmp/rpm-files-nonexec-cli" EXPECT_MSG="not owner-executable" run_verify 1 "rejects a non-executable CLI in the RPM inside the Fedora container" --deb "$deb" --rpm "$rpm" --version 1.0.0

sed 's|^-rwxr-xr-x \(.* /usr/bin/torrent_builder_gui$\)|-rw-r--r-- \1|' "$rpm_files" > "$tmp/rpm-files-nonexec-gui-cli"
TB_CONTAINER_RPM_FILES="$tmp/rpm-files-nonexec-gui-cli" EXPECT_MSG="not owner-executable" run_verify 1 "rejects a non-executable GUI in the RPM inside the Fedora container" --deb "$deb" --rpm "$rpm" --version 1.0.0

sed 's|^-rwxr-xr-x \(.* /usr/bin/torrent_builder$\)|-rw---x--- \1|' "$rpm_files" > "$tmp/rpm-files-groupx-cli"
TB_CONTAINER_RPM_FILES="$tmp/rpm-files-groupx-cli" EXPECT_MSG="not owner-executable" run_verify 1 "rejects a group-only executable CLI in the RPM inside the Fedora container" --deb "$deb" --rpm "$rpm" --version 1.0.0

sed -e 's|^-rwxr-xr-x \(.* /usr/bin/torrent_builder$\)|-rwx------ \1|' -e 's|^-rwxr-xr-x \(.* /usr/bin/torrent_builder_gui$\)|-rwx------ \1|' "$rpm_files" > "$tmp/rpm-files-ownerx-both"
TB_CONTAINER_RPM_FILES="$tmp/rpm-files-ownerx-both" run_verify 0 "accepts owner-only executable binaries in the RPM inside the Fedora container" --deb "$deb" --rpm "$rpm" --version 1.0.0

sed 's|^-rwxr-xr-x \(.* /usr/bin/torrent_builder$\)|-rw-r--r-x \1|' "$rpm_files" > "$tmp/rpm-files-otherx-cli"
TB_CONTAINER_RPM_FILES="$tmp/rpm-files-otherx-cli" EXPECT_MSG="not owner-executable" run_verify 1 "rejects an other-only executable CLI in the RPM inside the Fedora container" --deb "$deb" --rpm "$rpm" --version 1.0.0

sed 's|^-rwxr-xr-x \(.* /usr/bin/torrent_builder$\)|lrwxrwxrwx \1|' "$rpm_files" > "$tmp/rpm-files-symlink-cli"
TB_CONTAINER_RPM_FILES="$tmp/rpm-files-symlink-cli" EXPECT_MSG="not owner-executable" run_verify 1 "rejects a symlink CLI in the RPM inside the Fedora container" --deb "$deb" --rpm "$rpm" --version 1.0.0

TB_CONTAINER_RPM_DEPS="$tmp/rpm-deps-missing-qtdbus" EXPECT_MSG="dependency 'libQt6DBus.so.6()(64bit)' missing from RPM" \
    run_verify 1 "rejects an RPM without the QtDBus SONAME inside the Fedora container" \
    --deb "$deb" --rpm "$rpm" --version 1.0.0

TB_FAKE_CLI_VERSION=9.9.9 TB_FAKE_GUI_VERSION=1.0.0 EXPECT_MSG="expected 1.0.0" run_verify 1 \
    "rejects a version mismatch inside the Ubuntu container" --deb "$deb" --version 1.0.0

TB_FAKE_CLI_VERSION=1.0.0 TB_FEDORA_CLI_VERSION=9.9.9 TB_FEDORA_GUI_VERSION=1.0.0 EXPECT_MSG="expected 1.0.0" run_verify 1 \
    "rejects a version mismatch inside the Fedora container" --deb "$deb" --rpm "$rpm" --version 1.0.0

TB_FAKE_CLI_VERSION=11.0.0 TB_FAKE_GUI_VERSION=1.0.0 EXPECT_MSG="expected 1.0.0" run_verify 1 "rejects a container CLI version sharing the expected suffix" --deb "$deb" --version 1.0.0
TB_FEDORA_CLI_VERSION=11.0.0 TB_FEDORA_GUI_VERSION=1.0.0 EXPECT_MSG="expected 1.0.0" run_verify 1 "rejects a Fedora container CLI version sharing the expected suffix" --deb "$deb" --rpm "$rpm" --version 1.0.0

TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=1.0.0+build-1 EXPECT_MSG="expected 1.0.0" run_verify 1 "rejects unmolded Fedora RPM metadata on an rpm-less host" --deb "$deb" --rpm "$rpm"
HOME= TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=1.0.0 run_verify 0 "accepts molded Fedora RPM metadata with an empty HOME" --deb "$deb" --rpm "$rpm"
HOME=-x TB_BIN_DIR="$no_rpm_bin" TB_MINIMAL_PATH=1 TB_CONTAINER_RPM_VERSION=1.0.0+build-1 EXPECT_MSG="expected 1.0.0" run_verify 1 "rejects unmolded Fedora RPM metadata with a dash-led HOME" --deb "$deb" --rpm "$rpm"

TB_FAKE_GUI_VERSION=9.9.9 EXPECT_MSG="installed GUI reports 'torrent-builder-gui 9.9.9', expected 1.0.0" run_verify 1 "rejects a stale GUI version inside the Ubuntu container" --deb "$deb" --version 1.0.0
TB_FEDORA_GUI_VERSION=9.9.9 EXPECT_MSG="installed GUI reports 'torrent-builder-gui 9.9.9', expected 1.0.0" run_verify 1 "rejects a stale GUI version inside the Fedora container" --deb "$deb" --rpm "$rpm" --version 1.0.0
TB_FAKE_GUI_VERSION=11.0.0 EXPECT_MSG="installed GUI reports 'torrent-builder-gui 11.0.0', expected 1.0.0" run_verify 1 "rejects a container GUI version sharing the expected suffix" --deb "$deb" --version 1.0.0
TB_FEDORA_GUI_VERSION=11.0.0 EXPECT_MSG="installed GUI reports 'torrent-builder-gui 11.0.0', expected 1.0.0" run_verify 1 "rejects a Fedora container GUI version sharing the expected suffix" --deb "$deb" --rpm "$rpm" --version 1.0.0
TB_FAKE_CLI_VERSION=9.9.9 run_verify 0 "skips the container version checks without --version" --deb "$deb"
TB_FEDORA_CLI_VERSION=9.9.9 run_verify 0 "skips the Fedora container version checks without --version" --deb "$deb" --rpm "$rpm"

TB_GUI_FAIL=1 run_verify 1 "rejects a failing GUI smoke test in the Ubuntu container" --deb "$deb" --version 1.0.0
TB_FEDORA_GUI_FAIL=1 run_verify 1 "rejects a failing GUI smoke test in the Fedora container" --deb "$deb" --rpm "$rpm" --version 1.0.0
]=])

# Feed the harness through stdin instead of a -c argument: the Windows
# command-line conversion truncates/mangles a multi-kilobyte -c string.
file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/tb-packaging-verify.sh" "${verify_test}")
execute_process(
    COMMAND "${TEST_BASH}" -s -- "${TEST_VERIFY_SCRIPT}"
    INPUT_FILE "${CMAKE_CURRENT_BINARY_DIR}/tb-packaging-verify.sh"
    RESULT_VARIABLE verify_rc
    OUTPUT_VARIABLE verify_out
    ERROR_VARIABLE verify_err)
if(NOT verify_rc EQUAL 0)
    message(FATAL_ERROR
        "FAIL: verify.sh stub checks failed\n${verify_out}\n${verify_err}")
endif()
message(STATUS "PASS: verify.sh checks contents, exact dependencies, container commands and versions")
