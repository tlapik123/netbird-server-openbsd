# netbird-server-openbsd

A build recipe for the [NetBird](https://github.com/netbirdio/netbird) combined
server (management, signal, relay and STUN in one binary) on OpenBSD amd64.
Upstream ships the server only as Linux container images.

Not affiliated with NetBird. No binaries are published here and there is no
support.

## Status

- Builds from **unpatched** upstream source, NetBird 0.84.0, for OpenBSD 8.0.
- The binary loads and prints `--help` on OpenBSD 8.0.
- **Nothing else is tested.** It has never been run as a server: database,
  built-in login provider, relay, STUN and the dashboard are all unknown.

## Build

On Linux, cross-compiling (needs `go`, `clang`, `ld.lld`, `curl`):

    ./build.sh        # -> out/netbird-server-openbsd-amd64

On OpenBSD, natively:

    pkg_add go
    ftp -o src.tar.gz https://github.com/netbirdio/netbird/archive/refs/tags/v0.84.0.tar.gz
    tar xzf src.tar.gz && cd netbird-0.84.0
    CGO_ENABLED=1 go build -trimpath -o netbird-server ./combined

A 1 GB machine is likely too small for the native build (not tried), which
is what the cross-build is for. CI runs both on every push.

## What the cross-build does

`build.sh` downloads the source and OpenBSD's `base` and `comp` sets, checks
them against the checksums in `versions.sh`, unpacks headers and libraries as
a sysroot, and runs `go build` with clang targeting OpenBSD. Two things are
not obvious:

- **A compiler wrapper.** Go passes the linker flag `-nopie`, which only
  OpenBSD's own lld knows. The wrapper turns it into `--no-pie`.
- **Unversioned library links.** OpenBSD ships `libc.so.104.0` but no
  `libc.so`. Without the link, upstream lld quietly picks `libc.a` and the
  result is not a normal OpenBSD binary. Check with `readelf -d`: it must
  list `libc.so.*` and `libpthread.so.*` as `NEEDED`.

## Things to know

- **cgo is required.** With `CGO_ENABLED=0` the management server does not
  compile (it uses go-sqlite3), on any platform.
- **One binary, one OpenBSD release.** The binary is linked against that
  release's libc (`libc.so.104.0` on 8.0), and OpenBSD has changed the libc
  major version in each recent release. After an upgrade, rebuild with the
  new release's sets (`OBSD` and the two checksums in `versions.sh`).
- **`--help` proves little.** OpenBSD kills a process that makes a system
  call from outside libc, at the moment of the call. Go and the cgo parts go
  through libc, so it should hold, but only a real run shows it.
- **Upstream moves fast** and does not backport fixes: a new release every
  few days. To follow it, change `TAG` and `SRC_SHA256` in `versions.sh`.
- The server parts of NetBird are AGPLv3. This repository contains none of
  NetBird's code; the scripts here are under the ISC licence.
