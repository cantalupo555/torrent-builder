#!/usr/bin/env bash
# Validate the Linux packages produced by packaging/linux/package.sh.
#
# The strongest check is installing each package in a clean container of the
# distro it targets and running the GUI smoke test under Xvfb, which loads the
# xcb platform plugin the declared dependencies exist for. Metadata and
# contents are checked first with dpkg-deb and, when rpm is available on the
# host, with rpm, so --skip-containers validates both packages or fails when
# the rpm tool is missing.
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: packaging/linux/verify.sh --deb <path> [--rpm <path>] [--version <x.y.z>]
                                 [--skip-containers]

Checks package contents and dependencies with dpkg-deb and, when rpm is
available on the host, with rpm. Unless --skip-containers is passed, installs
the packages in ubuntu:24.04 and fedora:44 containers, runs
torrent_builder_gui --smoke-test under Xvfb and, when --version is passed,
fails if the installed CLI or GUI reports anything else.
EOF
}

DEB=""
RPM=""
VERSION=""
SKIP_CONTAINERS=0

require_value() {
    case "${2:-}" in
        ''|-*)
            echo "error: $1 requires a value" >&2
            usage >&2
            exit 2
            ;;
    esac
}

while [ $# -gt 0 ]; do
    case "$1" in
        --deb) require_value "$1" "${2:-}"; DEB="$2"; shift 2 ;;
        --rpm) require_value "$1" "${2:-}"; RPM="$2"; shift 2 ;;
        --version) require_value "$1" "${2:-}"; VERSION="$2"; shift 2 ;;
        --skip-containers) SKIP_CONTAINERS=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "error: unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

if [ -z "$DEB" ]; then
    echo "error: --deb is required" >&2
    usage >&2
    exit 2
fi

# The container version probes match the expected version as a case-pattern
# suffix, so keep glob metacharacters out of it (the packager already
# restricts versions to semver characters in packaging/common.sh).
if [ -n "$VERSION" ]; then
    case "$VERSION" in
        *[!0-9A-Za-z.+-]*)
            echo "error: invalid version '$VERSION' (use semver characters only)" >&2
            exit 2
            ;;
    esac
fi

if [ ! -f "$DEB" ]; then
    echo "error: deb not found: $DEB" >&2
    exit 1
fi

abs_path() {
    printf '%s/%s\n' "$(CDPATH= cd "$(dirname "$1")" && pwd)" "$(basename "$1")"
}

# nfpm molds a prerelease '-' to '~' in deb/rpm package versions. Build
# metadata ('+...') is format-specific in nfpm, so a package version may
# carry the molded full version or only its molded base; accept either, but
# never skip the comparison, so a lying base fails instead of passing.
molded_version() {
    printf '%s' "$1" | tr '-' '~'
}

version_base() {
    printf '%s' "${1%%+*}"
}

molded_base_version() {
    molded_version "$(version_base "$1")"
}

version_matches() {
    local base
    base="$(molded_base_version "$2")"
    [ "$1" = "$(molded_version "$2")" ] || { [ -n "$base" ] && [ "$1" = "$base" ]; }
}

# Sibling channels compare molded bases only, mirroring the filename
# cross-check contract: build metadata may differ between formats, so a
# full-form metadata version with a different suffix still agrees.
version_bases_match() {
    local base
    [ "$1" = "$(molded_version "$1")" ] || return 1
    base="$(molded_base_version "$1")"
    [ -n "$base" ] && [ "$base" = "$(molded_base_version "$2")" ]
}

# Expected form for error messages: the molded full version, plus the molded
# base when build metadata makes them differ.
expected_version_desc() {
    local full base
    full="$(molded_version "$1")"
    base="$(molded_base_version "$1")"
    if [ "$full" = "$base" ]; then
        printf '%s' "$full"
    else
        printf '%s or %s' "$full" "$base"
    fi
}

DEB="$(abs_path "$DEB")"
if [ -n "$RPM" ]; then
    if [ ! -f "$RPM" ]; then
        echo "error: rpm not found: $RPM" >&2
        exit 1
    fi
    RPM="$(abs_path "$RPM")"
fi

DEB_PATHS=(
    ./usr/bin/torrent_builder
    ./usr/bin/torrent_builder_gui
    ./usr/share/applications/torrent-builder.desktop
    ./usr/share/icons/hicolor/scalable/apps/torrent-builder.svg
    ./usr/share/icons/hicolor/256x256/apps/torrent-builder.png
    ./usr/share/doc/torrent-builder/README.md
    ./usr/share/doc/torrent-builder/copyright
)
DEB_DEPS=(
    'libc6 (>= 2.39)'
    'libstdc++6 (>= 13)'
    'libqt6widgets6t64 | libqt6widgets6'
    'libqt6gui6t64 | libqt6gui6'
    'libqt6core6t64 | libqt6core6'
    'libqt6dbus6t64 | libqt6dbus6'
    'libtorrent-rasterbar2.0t64 (>= 2.0.10) | libtorrent-rasterbar2.0 (>= 2.0.10)'
    'libssl3t64 | libssl3'
    'libxcb-cursor0t64 | libxcb-cursor0'
    'libyaml-cpp0.8'
    'curl'
)
RPM_PATHS=(
    /usr/bin/torrent_builder
    /usr/bin/torrent_builder_gui
    /usr/share/applications/torrent-builder.desktop
    /usr/share/icons/hicolor/scalable/apps/torrent-builder.svg
    /usr/share/icons/hicolor/256x256/apps/torrent-builder.png
    /usr/share/doc/torrent-builder/README.md
    /usr/share/doc/torrent-builder/copyright
)
RPM_DEPS=(
    'glibc >= 2.39'
    'libstdc++ >= 13'
    'libQt6Widgets.so.6()(64bit)'
    'libQt6Gui.so.6()(64bit)'
    'libQt6Core.so.6()(64bit)'
    'libQt6DBus.so.6()(64bit)'
    'libtorrent-rasterbar.so.2.0()(64bit)'
    'rb_libtorrent >= 2.0.10'
    'libssl.so.3()(64bit)'
    'libcrypto.so.3()(64bit)'
    'libxcb-cursor.so.0()(64bit)'
    'libyaml-cpp.so.0.8()(64bit)'
    'curl'
)

echo "==> Checking .deb contents and metadata"
if ! command -v dpkg-deb >/dev/null 2>&1; then
    echo "error: dpkg-deb is required to inspect the package" >&2
    exit 1
fi

# The asset filename carries the tag and target architecture; assert the
# package metadata agrees so a version-molding or arch-mapping regression
# cannot publish a package whose name lies about its contents.
deb_base="$(basename "$DEB")"
DEB_ARCH_EXPECTED=""
case "$deb_base" in
    *_linux_*.deb)
        deb_arch_token="${deb_base%.deb}"
        deb_arch_token="${deb_arch_token##*_linux_}"
        case "$deb_arch_token" in
            amd64) DEB_ARCH_EXPECTED=amd64 ;;
            arm64) DEB_ARCH_EXPECTED=arm64 ;;
            *)
                echo "error: unsupported architecture '$deb_arch_token' in $deb_base (expected amd64 or arm64)" >&2
                exit 1
                ;;
        esac
        ;;
esac
DEB_VERSION_IN_NAME=""
case "$deb_base" in
    torrent_builder_*_linux_*.deb)
        DEB_VERSION_IN_NAME="${deb_base#torrent_builder_}"
        DEB_VERSION_IN_NAME="${DEB_VERSION_IN_NAME%_linux_*}"
        if [ -z "$DEB_VERSION_IN_NAME" ]; then
            echo "error: $deb_base carries an empty version in its file name" >&2
            exit 1
        fi
        ;;
esac
RPM_ARCH_EXPECTED=""
RPM_VERSION_IN_NAME=""
if [ -n "$RPM" ]; then
    rpm_base="$(basename "$RPM")"
    case "$rpm_base" in
        *_linux_*.rpm)
            rpm_arch_token="${rpm_base%.rpm}"
            rpm_arch_token="${rpm_arch_token##*_linux_}"
            case "$rpm_arch_token" in
                amd64) RPM_ARCH_EXPECTED=x86_64 ;;
                arm64) RPM_ARCH_EXPECTED=aarch64 ;;
                *)
                    echo "error: unsupported architecture '$rpm_arch_token' in $rpm_base (expected amd64 or arm64)" >&2
                    exit 1
                    ;;
            esac
            ;;
    esac
    case "$rpm_base" in
        torrent_builder_*_linux_*.rpm)
            RPM_VERSION_IN_NAME="${rpm_base#torrent_builder_}"
            RPM_VERSION_IN_NAME="${RPM_VERSION_IN_NAME%_linux_*}"
            if [ -z "$RPM_VERSION_IN_NAME" ]; then
                echo "error: $rpm_base carries an empty version in its file name" >&2
                exit 1
            fi
            ;;
    esac
fi

# Sibling arch derivation: a generic file name still gets its expected
# architecture from the other package's file name.
if [ -z "$DEB_ARCH_EXPECTED" ] && [ -n "$RPM_ARCH_EXPECTED" ]; then
    case "$RPM_ARCH_EXPECTED" in
        x86_64) DEB_ARCH_EXPECTED=amd64 ;;
        aarch64) DEB_ARCH_EXPECTED=arm64 ;;
    esac
fi
if [ -z "$RPM_ARCH_EXPECTED" ] && [ -n "$DEB_ARCH_EXPECTED" ]; then
    case "$DEB_ARCH_EXPECTED" in
        amd64) RPM_ARCH_EXPECTED=x86_64 ;;
        arm64) RPM_ARCH_EXPECTED=aarch64 ;;
    esac
fi
if [ -n "$DEB_ARCH_EXPECTED" ]; then
    DEB_ARCH="$(dpkg-deb -f "$DEB" Architecture)"
    if [ "$DEB_ARCH" != "$DEB_ARCH_EXPECTED" ]; then
        echo "error: $DEB declares architecture '$DEB_ARCH', expected $DEB_ARCH_EXPECTED" >&2
        exit 1
    fi
fi
DEB_NAME="$(dpkg-deb -f "$DEB" Package)"
if [ "$DEB_NAME" != "torrent-builder" ]; then
    echo "error: $DEB declares package '$DEB_NAME', expected torrent-builder" >&2
    exit 1
fi
DEB_VERSION=""
EXPECTED_PACKAGE_VERSION=""
EXPECTED_PACKAGE_BASE_VERSION=""
if [ -n "$VERSION" ]; then
    EXPECTED_PACKAGE_VERSION="$(molded_version "$VERSION")"
    EXPECTED_PACKAGE_BASE_VERSION="$(molded_base_version "$VERSION")"
    DEB_VERSION="$(dpkg-deb -f "$DEB" Version)"
    if ! version_matches "$DEB_VERSION" "$VERSION"; then
        echo "error: $DEB declares version '$DEB_VERSION', expected $(expected_version_desc "$VERSION")" >&2
        exit 1
    fi
fi
if [ -n "$DEB_VERSION_IN_NAME" ]; then
    if [ -z "$DEB_VERSION" ]; then
        DEB_VERSION="$(dpkg-deb -f "$DEB" Version)"
    fi
    if ! version_matches "$DEB_VERSION" "$DEB_VERSION_IN_NAME"; then
        echo "error: $DEB declares version '$DEB_VERSION', expected $(expected_version_desc "$DEB_VERSION_IN_NAME") from its file name" >&2
        exit 1
    fi
fi
# Sibling channel: an unnamed deb still has to agree with the RPM name.
if [ -z "$DEB_VERSION_IN_NAME" ] && [ -n "$RPM_VERSION_IN_NAME" ]; then
    if [ -z "$DEB_VERSION" ]; then
        DEB_VERSION="$(dpkg-deb -f "$DEB" Version)"
    fi
    if ! version_bases_match "$DEB_VERSION" "$RPM_VERSION_IN_NAME"; then
        echo "error: $DEB declares version '$DEB_VERSION', expected $(molded_base_version "$RPM_VERSION_IN_NAME") from its file name" >&2
        exit 1
    fi
fi

if [ -z "${EXPECTED_PACKAGE_VERSION:-}" ] && [ -n "$RPM_VERSION_IN_NAME" ]; then
    EXPECTED_PACKAGE_VERSION="$(molded_version "$RPM_VERSION_IN_NAME")"
    EXPECTED_PACKAGE_BASE_VERSION="$(molded_base_version "$RPM_VERSION_IN_NAME")"
fi
# Mirror the arch fallback: when neither --version nor an RPM file name
# carries a version, derive the Fedora container expectation from the deb
# name. This is a sibling channel, so it carries the molded base only
# (build suffixes may differ between formats, as on the host siblings).
if [ -z "${EXPECTED_PACKAGE_VERSION:-}" ] && [ -n "$DEB_VERSION_IN_NAME" ]; then
    EXPECTED_PACKAGE_BASE_VERSION="$(molded_base_version "$DEB_VERSION_IN_NAME")"
    if [ -z "$EXPECTED_PACKAGE_BASE_VERSION" ]; then
        echo "error: $deb_base carries a version with an empty molded base" >&2
        exit 1
    fi
fi
# Both file names generic and no --version: derive the container
# expectation (bases only) and the expected RPM architecture from the deb
# metadata itself, so the Fedora check still compares against the deb.
if [ -z "${EXPECTED_PACKAGE_VERSION:-}" ] && [ -z "${EXPECTED_PACKAGE_BASE_VERSION:-}" ] && [ -n "$RPM" ]; then
    if [ -z "$DEB_VERSION" ]; then
        DEB_VERSION="$(dpkg-deb -f "$DEB" Version)"
    fi
    if [ "$DEB_VERSION" != "$(molded_version "$DEB_VERSION")" ]; then
        echo "error: $DEB declares unmolded version '$DEB_VERSION'" >&2
        exit 1
    fi
    EXPECTED_PACKAGE_BASE_VERSION="$(molded_base_version "$DEB_VERSION")"
    if [ -z "$EXPECTED_PACKAGE_BASE_VERSION" ]; then
        echo "error: $DEB declares version '$DEB_VERSION' with an empty molded base" >&2
        exit 1
    fi
fi

# The container check compares the RPM metadata version against
# EXPECTED_PACKAGE_VERSION, which retains molded --version when one is
# passed; the filename-derived version needs its own channel so a lying RPM
# filename (metadata matching --version) fails even on rpm-less hosts. Each
# channel carries the molded full and base forms so build-metadata names are
# checked against either form instead of skipped.
EXPECTED_RPM_NAME_VERSION=""
EXPECTED_RPM_NAME_BASE_VERSION=""
if [ -n "$RPM_VERSION_IN_NAME" ]; then
    EXPECTED_RPM_NAME_VERSION="$(molded_version "$RPM_VERSION_IN_NAME")"
    EXPECTED_RPM_NAME_BASE_VERSION="$(molded_base_version "$RPM_VERSION_IN_NAME")"
fi
# A deb/rpm pair built from different runs would pass each package's own
# checks with mismatched names. Cross-check the two file names on molded
# base versions (build metadata may differ between formats; the molded
# bases must agree) and architectures when both names carry one.
if [ -n "$DEB_VERSION_IN_NAME" ] && [ -n "$RPM_VERSION_IN_NAME" ]; then
    DEB_NAME_VERSION_MOLDED="$(molded_base_version "$DEB_VERSION_IN_NAME")"
    RPM_NAME_VERSION_MOLDED="$(molded_base_version "$RPM_VERSION_IN_NAME")"
    if [ "$DEB_NAME_VERSION_MOLDED" != "$RPM_NAME_VERSION_MOLDED" ]; then
        echo "error: package file names disagree on version: deb '$DEB_VERSION_IN_NAME' vs rpm '$RPM_VERSION_IN_NAME'" >&2
        exit 1
    fi
fi
if [ -n "$DEB_ARCH_EXPECTED" ] && [ -n "$RPM_ARCH_EXPECTED" ]; then
    case "$DEB_ARCH_EXPECTED/$RPM_ARCH_EXPECTED" in
        amd64/x86_64|arm64/aarch64) ;;
        *)
            echo "error: package file names disagree on architecture: deb '$DEB_ARCH_EXPECTED' vs rpm '$RPM_ARCH_EXPECTED'" >&2
            exit 1
            ;;
    esac
fi
EXPECTED_ASSET_ARCH="$DEB_ARCH_EXPECTED"
if [ -z "$EXPECTED_ASSET_ARCH" ]; then
    case "$RPM_ARCH_EXPECTED" in
        x86_64) EXPECTED_ASSET_ARCH=amd64 ;;
        aarch64) EXPECTED_ASSET_ARCH=arm64 ;;
    esac
fi
DOCKER_PLATFORM_FLAG=""
if [ -n "$EXPECTED_ASSET_ARCH" ]; then
    DOCKER_PLATFORM_FLAG="--platform linux/$EXPECTED_ASSET_ARCH"
fi

# When neither file name carries an architecture, the deb metadata is the
# only arch reference: validate it against the supported set and derive
# the RPM architecture expectation the Fedora container compares against,
# so an rpm-less host does not pass an empty TB_EXPECTED_ARCH that skips
# the compare. --platform stays filename-driven (computed above), so
# generic names still pass no platform token to docker.
RPM_ARCH_CONTAINER_EXPECTED="$RPM_ARCH_EXPECTED"
if [ -z "$DEB_ARCH_EXPECTED" ] && [ -z "$RPM_ARCH_EXPECTED" ]; then
    if [ -z "${DEB_ARCH:-}" ]; then
        DEB_ARCH="$(dpkg-deb -f "$DEB" Architecture)"
    fi
    case "$DEB_ARCH" in
        amd64) RPM_ARCH_CONTAINER_EXPECTED=x86_64 ;;
        arm64) RPM_ARCH_CONTAINER_EXPECTED=aarch64 ;;
        *)
            echo "error: $DEB declares unsupported architecture '$DEB_ARCH' (expected amd64 or arm64)" >&2
            exit 1
            ;;
    esac
fi

CONTENTS="$(dpkg-deb -c "$DEB")"
# Match whole path fields literally (awk $NF): interpolating the paths into
# grep -E would let '.' match any character (torrent-builder-desktop would
# satisfy torrent-builder.desktop).
for path in "${DEB_PATHS[@]}"; do
    if ! printf '%s\n' "$CONTENTS" | awk -v p="$path" '$NF == p { found=1 } END { exit !found }'; then
        echo "error: $path missing from $DEB" >&2
        exit 1
    fi
done

for path in ./usr/bin/torrent_builder ./usr/bin/torrent_builder_gui; do
    if ! printf '%s\n' "$CONTENTS" | awk -v p="$path" '$NF == p && $1 ~ /^-..x/ { found=1 } END { exit !found }'; then
        echo "error: $path is not owner-executable in $DEB" >&2
        exit 1
    fi
done

# Compare whole Depends entries: grepping the entire control file would let a
# Recommends entry, a Description word, or a package such as libcurl4 satisfy
# the expected "curl".
DEB_DEPENDS="$(dpkg-deb -f "$DEB" Depends)"
for dep in "${DEB_DEPS[@]}"; do
    if ! printf '%s\n' "$DEB_DEPENDS" |
        tr ',' '\n' |
        sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' |
        grep -qxF "$dep"
    then
        echo "error: dependency '$dep' missing from $DEB" >&2
        exit 1
    fi
done

if [ -n "$RPM" ]; then
    if command -v rpm >/dev/null 2>&1; then
        echo "==> Checking .rpm metadata and contents"
        RPM_META="$(rpm -qp --qf '%{NAME} %{ARCH} %{VERSION}' "$RPM")"
        RPM_NAME="${RPM_META%% *}"
        RPM_REST="${RPM_META#* }"
        RPM_ARCH="${RPM_REST%% *}"
        RPM_VERSION="${RPM_REST#* }"
        if [ "$RPM_NAME" != "torrent-builder" ]; then
            echo "error: $RPM declares package '$RPM_NAME', expected torrent-builder" >&2
            exit 1
        fi
        if [ -n "$RPM_ARCH_EXPECTED" ] && [ "$RPM_ARCH" != "$RPM_ARCH_EXPECTED" ]; then
            echo "error: $RPM declares architecture '$RPM_ARCH', expected $RPM_ARCH_EXPECTED" >&2
            exit 1
        fi
        if [ -n "$VERSION" ]; then
            EXPECTED_PACKAGE_VERSION="$(molded_version "$VERSION")"
            EXPECTED_PACKAGE_BASE_VERSION="$(molded_base_version "$VERSION")"
            if ! version_matches "$RPM_VERSION" "$VERSION"; then
                echo "error: $RPM declares version '$RPM_VERSION', expected $(expected_version_desc "$VERSION")" >&2
                exit 1
            fi
        fi
        if [ -n "$RPM_VERSION_IN_NAME" ]; then
            if ! version_matches "$RPM_VERSION" "$RPM_VERSION_IN_NAME"; then
                echo "error: $RPM declares version '$RPM_VERSION', expected $(expected_version_desc "$RPM_VERSION_IN_NAME") from its file name" >&2
                exit 1
            fi
        fi
        # Sibling channel: an unnamed RPM still has to agree with the deb name.
        if [ -z "$RPM_VERSION_IN_NAME" ] && [ -n "$DEB_VERSION_IN_NAME" ]; then
            if ! version_bases_match "$RPM_VERSION" "$DEB_VERSION_IN_NAME"; then
                echo "error: $RPM declares version '$RPM_VERSION', expected $(molded_base_version "$DEB_VERSION_IN_NAME") from its file name" >&2
                exit 1
            fi
        fi
        # Both names generic: the metadata of the two packages must still
        # agree with each other (versions only when no --version reference
        # exists; architectures always, since no filename supplies one).
        if [ -z "$DEB_VERSION_IN_NAME" ] && [ -z "$RPM_VERSION_IN_NAME" ]; then
            if [ -z "${DEB_ARCH:-}" ]; then
                DEB_ARCH="$(dpkg-deb -f "$DEB" Architecture)"
            fi
            if [ -z "$VERSION" ]; then
                if [ "$RPM_VERSION" != "$(molded_version "$RPM_VERSION")" ]; then
                    echo "error: $RPM declares unmolded version '$RPM_VERSION'" >&2
                    exit 1
                fi
                if ! version_bases_match "$DEB_VERSION" "$RPM_VERSION"; then
                    echo "error: deb and rpm metadata versions disagree: deb '$DEB_VERSION' vs rpm '$RPM_VERSION'" >&2
                    exit 1
                fi
            fi
            case "${DEB_ARCH:-}/$RPM_ARCH" in
                amd64/x86_64|arm64/aarch64) ;;
                *) echo "error: deb and rpm metadata architectures disagree: deb '${DEB_ARCH:-}' vs rpm '$RPM_ARCH'" >&2; exit 1 ;;
            esac
        fi
        RPM_DEPENDS="$(rpm -qpR "$RPM")"
        for dep in "${RPM_DEPS[@]}"; do
            if ! printf '%s\n' "$RPM_DEPENDS" | grep -qxF "$dep"; then
                echo "error: dependency '$dep' missing from $RPM" >&2
                exit 1
            fi
        done
        RPM_FILES="$(rpm -qlpv "$RPM")"
        for path in "${RPM_PATHS[@]}"; do
            if ! printf '%s\n' "$RPM_FILES" | awk -v p="$path" '$NF == p { found=1 } END { exit !found }'; then
                echo "error: $path missing from $RPM" >&2
                exit 1
            fi
        done
        for path in /usr/bin/torrent_builder /usr/bin/torrent_builder_gui; do
            if ! printf '%s\n' "$RPM_FILES" | awk -v p="$path" '$NF == p && $1 ~ /^-..x/ { found=1 } END { exit !found }'; then
                echo "error: $path is not owner-executable in $RPM" >&2
                exit 1
            fi
        done
    elif [ "$SKIP_CONTAINERS" -eq 1 ]; then
        echo "error: rpm is not installed, so $(basename "$RPM") cannot be validated; install rpm or omit --rpm" >&2
        exit 1
    fi
fi

if [ "$SKIP_CONTAINERS" -eq 1 ]; then
    echo "==> Skipping container checks (--skip-containers)"
    exit 0
fi

if ! command -v docker >/dev/null 2>&1; then
    echo "error: docker is required for the install smoke tests" >&2
    exit 1
fi

echo "==> Installing $DEB in ubuntu:24.04 and running the GUI smoke test"
docker run --rm ${DOCKER_PLATFORM_FLAG} \
    -v "$DEB:/tmp/torrent-builder.deb:ro" \
    -e DEBIAN_FRONTEND=noninteractive \
    -e TB_EXPECTED_VERSION="${VERSION}" \
    ubuntu:24.04 bash -c '
        set -euo pipefail
        apt-get update -qq
        # Recommends could mask a missing runtime dependency; install only
        # Depends to prove the declared package metadata is sufficient.
        apt-get install -y -qq --no-install-recommends /tmp/torrent-builder.deb xvfb xauth
        xvfb-run -a torrent_builder_gui --smoke-test
        reported="$(torrent_builder --version)"
        echo "$reported"
        if [ -n "${TB_EXPECTED_VERSION:-}" ]; then
            reported="${reported%$'\''\r'\''}"
            case "$reported" in
                *" $TB_EXPECTED_VERSION") ;;
                *) echo "error: installed CLI reports '"'"'$reported'"'"', expected $TB_EXPECTED_VERSION" >&2; exit 1 ;;
            esac
            gui_reported="$(torrent_builder_gui --version)"
            echo "$gui_reported"
            gui_reported="${gui_reported%$'\''\r'\''}"
            case "$gui_reported" in
                *" $TB_EXPECTED_VERSION") ;;
                *) echo "error: installed GUI reports '"'"'$gui_reported'"'"', expected $TB_EXPECTED_VERSION" >&2; exit 1 ;;
            esac
        fi
    '

if [ -n "$RPM" ]; then
    # Pass the same dependency and content lists the host checks use, so the
    # container cannot pass after a Requires entry is dropped.
    RPM_DEP_LIST="$(printf '%s\n' "${RPM_DEPS[@]}")"
    RPM_PATH_LIST="$(printf '%s\n' "${RPM_PATHS[@]}")"
    echo "==> Installing $(basename "$RPM") in fedora:44 and running the GUI smoke test"
    docker run --rm ${DOCKER_PLATFORM_FLAG} \
        -v "$RPM:/tmp/torrent-builder.rpm:ro" \
        -e TB_EXPECTED_VERSION="${VERSION}" \
        -e TB_EXPECTED_PACKAGE_VERSION="${EXPECTED_PACKAGE_VERSION:-}" \
        -e TB_EXPECTED_PACKAGE_BASE_VERSION="${EXPECTED_PACKAGE_BASE_VERSION:-}" \
        -e TB_EXPECTED_RPM_NAME_VERSION="${EXPECTED_RPM_NAME_VERSION:-}" \
        -e TB_EXPECTED_RPM_NAME_BASE_VERSION="${EXPECTED_RPM_NAME_BASE_VERSION:-}" \
        -e TB_EXPECTED_ARCH="$RPM_ARCH_CONTAINER_EXPECTED" \
        -e TB_RPM_DEPS="$RPM_DEP_LIST" \
        -e TB_RPM_PATHS="$RPM_PATH_LIST" \
        fedora:44 bash -c '
            set -euo pipefail
            version_matches() {
                [ "$1" = "$2" ] || { [ -n "${3:-}" ] && [ "$1" = "$3" ]; }
            }
            version_bases_match() {
                [ -n "$1" ] && [ -n "$2" ] && [ "${1%%+*}" = "$2" ]
            }
            expected_desc() {
                if [ -z "$1" ]; then
                    printf '"'"'%s'"'"' "$2"
                elif [ -n "${2:-}" ] && [ "$2" != "$1" ]; then
                    printf '"'"'%s or %s'"'"' "$1" "$2"
                else
                    printf '"'"'%s'"'"' "$1"
                fi
            }
            # dnf enables weak dependencies by default, which could mask a
            # missing Requires; install only the declared dependencies plus the
            # Xvfb tools the smoke test needs.
            dnf -y -q --setopt=install_weak_deps=False install \
                /tmp/torrent-builder.rpm xorg-x11-server-Xvfb xorg-x11-xauth
            xvfb-run -a torrent_builder_gui --smoke-test
            reported="$(torrent_builder --version)"
            echo "$reported"
            if [ -n "${TB_EXPECTED_VERSION:-}" ]; then
                reported="${reported%$'\''\r'\''}"
                case "$reported" in
                    *" $TB_EXPECTED_VERSION") ;;
                    *) echo "error: installed CLI reports '"'"'$reported'"'"', expected $TB_EXPECTED_VERSION" >&2; exit 1 ;;
                esac
                gui_reported="$(torrent_builder_gui --version)"
                echo "$gui_reported"
                gui_reported="${gui_reported%$'\''\r'\''}"
                case "$gui_reported" in
                    *" $TB_EXPECTED_VERSION") ;;
                    *) echo "error: installed GUI reports '"'"'$gui_reported'"'"', expected $TB_EXPECTED_VERSION" >&2; exit 1 ;;
                esac
            fi

            meta="$(rpm -qp --qf "%{NAME} %{ARCH} %{VERSION}" /tmp/torrent-builder.rpm)"
            pkg_name="${meta%% *}"
            meta_rest="${meta#* }"
            arch="${meta_rest%% *}"
            version="${meta_rest#* }"
            if [ "$pkg_name" != "torrent-builder" ]; then
                echo "error: RPM declares package '"'"'$pkg_name'"'"', expected torrent-builder" >&2
                exit 1
            fi
            if [ -n "${TB_EXPECTED_ARCH:-}" ] && [ "$arch" != "$TB_EXPECTED_ARCH" ]; then
                echo "error: RPM declares architecture '"'"'$arch'"'"', expected $TB_EXPECTED_ARCH" >&2
                exit 1
            fi
            if [ -z "${TB_EXPECTED_PACKAGE_VERSION:-}" ] && [ -n "${TB_EXPECTED_PACKAGE_BASE_VERSION:-}" ]; then
                if ! version_bases_match "$version" "$TB_EXPECTED_PACKAGE_BASE_VERSION"; then
                    echo "error: RPM declares version '"'"'$version'"'"', expected $(expected_desc "$TB_EXPECTED_PACKAGE_VERSION" "${TB_EXPECTED_PACKAGE_BASE_VERSION:-}")" >&2
                    exit 1
                fi
            elif [ -n "${TB_EXPECTED_PACKAGE_VERSION:-}" ] && ! version_matches "$version" "$TB_EXPECTED_PACKAGE_VERSION" "${TB_EXPECTED_PACKAGE_BASE_VERSION:-}"; then
                echo "error: RPM declares version '"'"'$version'"'"', expected $(expected_desc "$TB_EXPECTED_PACKAGE_VERSION" "${TB_EXPECTED_PACKAGE_BASE_VERSION:-}")" >&2
                exit 1
            fi
            if [ -n "${TB_EXPECTED_RPM_NAME_VERSION:-}" ] && ! version_matches "$version" "$TB_EXPECTED_RPM_NAME_VERSION" "${TB_EXPECTED_RPM_NAME_BASE_VERSION:-}"; then
                echo "error: RPM declares version '"'"'$version'"'"', expected $(expected_desc "$TB_EXPECTED_RPM_NAME_VERSION" "${TB_EXPECTED_RPM_NAME_BASE_VERSION:-}") from its file name" >&2
                exit 1
            fi

            rpm -qpR /tmp/torrent-builder.rpm > /tmp/rpm-deps
            while IFS= read -r dep; do
                [ -z "$dep" ] && continue
                if ! grep -qxF "$dep" /tmp/rpm-deps; then
                    echo "error: dependency '"'"'$dep'"'"' missing from RPM" >&2
                    exit 1
                fi
            done <<< "$TB_RPM_DEPS"

            rpm -qlpv /tmp/torrent-builder.rpm > /tmp/rpm-files
            while IFS= read -r path; do
                [ -z "$path" ] && continue
                if ! awk -v p="$path" '"'"'$NF == p { found=1 } END { exit !found }'"'"' /tmp/rpm-files; then
                    echo "error: $path missing from RPM" >&2
                    exit 1
                fi
            done <<< "$TB_RPM_PATHS"
            for path in /usr/bin/torrent_builder /usr/bin/torrent_builder_gui; do
                if ! awk -v p="$path" '"'"'$NF == p && $1 ~ /^-..x/ { found=1 } END { exit !found }'"'"' /tmp/rpm-files; then
                    echo "error: $path is not owner-executable in RPM" >&2
                    exit 1
                fi
            done
        '
fi

echo "==> Linux package verification passed"
