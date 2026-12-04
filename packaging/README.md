# Packaging

Packaging scripts for the release assets. They can also be run locally to
reproduce a package.

| Script | Platform | Output |
| --- | --- | --- |
| `linux/package.sh` + `linux/verify.sh` | Linux | `.deb` and `.rpm` with CLI + GUI |
| `windows/package.sh` | Windows (MSYS2 shell) | portable `.zip` with CLI + GUI + DLLs |
| `macos/package.sh` | macOS | `.dmg` with the `.app` bundle and the CLI |

Each packager also emits the CLI asset that `torrent_builder update` installs
(`_linux_<arch>`, `_windows_<arch>.exe`, `_macos_<arch>.zip`); the updater
selects the asset by that exact suffix, so do not rename those files. The Linux
and Windows assets are not self-contained: the packagers ship the CLI as built,
so it only runs where the system libraries declared in `nfpm.yaml.in` (Linux)
or the MinGW, libtorrent and OpenSSL DLLs from the `.zip` (Windows) are already
available. The macOS zip is self-contained: it carries its dylibs under
`.torrent_builder/lib`, and the updater installs that folder next to the
binary.

The three `package.sh` scripts share argument parsing and validation through
`common.sh`; each one keeps only its platform-specific build and packaging
steps. They build natively: `--arch` must match the host, so an arm64 machine
cannot label its output as amd64 (or the reverse) and mislead the self-updater.

## Linux

Requirements: CMake, a C++23 compiler, Qt6 development files
(`qt6-base-dev`), libtorrent-rasterbar, Boost, OpenSSL, pkg-config, `file`
(used to reject a reused build tree from another architecture),
[nfpm](https://nfpm.goreleaser.com) v2.49.0 and, for `verify.sh`, `dpkg-deb`
and Docker.

```bash
./packaging/linux/package.sh --version 0.7.0 --arch amd64
./packaging/linux/verify.sh --deb dist/*.deb --rpm dist/*.rpm --version 0.7.0
```

`package.sh` configures `build/` in Release mode with `TB_REQUIRE_GUI=ON`, so a
missing Qt fails the build instead of silently producing a CLI-only package.
`verify.sh` inspects the packages with `dpkg-deb` and, when the host has it,
with `rpm`. With Docker available it installs the `.deb` in `ubuntu:24.04` and,
when `--rpm` is passed, the `.rpm` in `fedora:latest`, running the GUI smoke
test in each container. Use `--skip-containers` when Docker is unavailable.
That mode relies on the host checks, so passing `--rpm` requires the `rpm` tool
(not installed by default on Debian or Ubuntu): install it or omit `--rpm`.

Qt6 is a runtime dependency, not bundled. The `.deb` depends on
`libqt6widgets6t64 | libqt6widgets6` (and friends) to cover the `t64`
transition on Ubuntu 24.04/Debian 13 while staying installable on older naming,
and on `libtorrent-rasterbar2.0 >= 2.0.10` so the version enforced by the build
is enforced at install time. The `.rpm` depends on Qt/libtorrent/OpenSSL
SONAMEs because nfpm writes the RPM header directly and rpmbuild never runs its
automatic dependency generator; it also requires Fedora's
`rb_libtorrent >= 2.0.10` for the same version floor. Both formats also require
glibc >= 2.39 and libstdc++ >= 13, the Ubuntu 24.04 build baseline, so older
distributions refuse the package instead of installing a binary that cannot
start.

## Windows

Run from an MSYS2 MinGW shell (`UCRT64` or `CLANGARM64`) with these packages:
`git`, `base-devel`, `<prefix>-toolchain`,
`<prefix>-cmake`, `<prefix>-libtorrent-rasterbar`, `<prefix>-pkg-config`,
`<prefix>-openssl`, `<prefix>-qt6-base` and `unzip` (used to validate the
generated archive):

```bash
./packaging/windows/package.sh --version 0.7.0 --arch amd64
```

`windeployqt` only deploys Qt, so the script also resolves every non-system DLL
with `ldd` and copies it from the MinGW prefix. The packaged bundle is
smoke-tested with `QT_QPA_PLATFORM=offscreen`, then the generated archive is
extracted and smoke-tested again. There is no installer: the archive is
portable.

## macOS

Requirements: `brew install cmake boost libtorrent-rasterbar openssl@3
pkg-config qt dylibbundler`.

```bash
./packaging/macos/package.sh --version 0.7.0 --arch arm64
```

`macdeployqt` deploys the Qt frameworks; `dylibbundler` then embeds the Homebrew
dylibs (`libtorrent-rasterbar`, `libssl`, `libcrypto`) that `macdeployqt` does
not handle. The script fails if any binary still references the prefix reported
by `brew --prefix` (in addition to the `/opt/homebrew` and `/usr/local`
defaults), signs everything ad-hoc (`codesign --force --deep --sign -`), and
runs the packaged smoke test from the mounted image.

The `.app` and the `CLI` folder are self-contained: the CLI links to the
bundled `CLI/lib`. The self-update zip is self-contained too: it carries
`torrent_builder` plus `.torrent_builder/lib`, and the updater installs the
dylibs next to the binary, so `torrent_builder update` works without Homebrew.

The disk image is **not notarized**: without an Apple Developer ID, Gatekeeper
requires right-click → Open (or System Settings → Privacy & Security → Open
Anyway) on the first launch.

## Validating a package

The Windows and macOS packagers smoke-test the artifact they produce. On
Linux, `verify.sh` checks the metadata and contents and, unless
`--skip-containers` is passed, installs the `.deb` in `ubuntu:24.04` and, when
`--rpm` is given, the `.rpm` in `fedora:latest`, running the GUI smoke test in
each container:

```bash
./packaging/linux/verify.sh --deb dist/*.deb --rpm dist/*.rpm --version 0.7.0
```

With `--skip-containers` only the host metadata checks run.

## Known limitations

- Linux packages are built on Ubuntu 24.04 and need glibc 2.39 or newer
  (Ubuntu 24.04+, Debian 13+, Fedora 40+). Older distributions need a different
  build baseline.
- RPM packages are validated on Fedora only. The versioned libtorrent
  requirement uses Fedora's `rb_libtorrent` package; RHEL and openSUSE are not
  covered by CI.
- macOS builds are ad-hoc signed, not notarized.
