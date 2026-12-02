# netbird-server-openbsd

A build recipe for the [NetBird](https://github.com/netbirdio/netbird) combined
server (management, signal, relay and STUN in one binary) on OpenBSD amd64.
Upstream ships the server only as Linux container images.

Not affiliated with NetBird. There are no releases and there is no support.
Each CI run keeps its cross-built binary as a workflow artifact (GitHub
deletes it after 90 days); it is built from the unpatched NetBird source
archive pinned in `versions.sh`, which is AGPLv3.

## Status

- Builds from **unpatched** upstream source, NetBird 0.84.0, for OpenBSD 8.0.
- The binary loads and prints `--help` on OpenBSD 8.0.
- **Nothing else is tested.** It has never been run as a server: database,
  built-in login provider, relay, STUN and the dashboard are all unknown.

## Build

On Linux, cross-compiling, with [devenv](https://devenv.sh) providing the
tools (Go, clang, lld and the rest, at the versions pinned in `devenv.lock`):

    devenv shell build        # -> out/netbird-server-openbsd-amd64

Without Nix, with your own tools (needs `go` 1.26 or newer, `clang`,
`ld.lld`, `curl`, `tar`, `sha256sum`, `readelf`):

    ./build.sh        # -> out/netbird-server-openbsd-amd64

`devenv shell build` only runs `build.sh` with the pinned tools on `PATH`.

On OpenBSD, natively, from a checkout of this repository:

    pkg_add go
    (set -eu
     . ./versions.sh
     ftp -o src.tar.gz https://github.com/netbirdio/netbird/archive/refs/tags/v$TAG.tar.gz
     [ "$(sha256 -q src.tar.gz)" = "$SRC_SHA256" ]
     tar xzf src.tar.gz
     cd netbird-$TAG
     CGO_ENABLED=1 go build -trimpath \
       -ldflags "-X github.com/netbirdio/netbird/version.version=$TAG" \
       -o ../netbird-server ./combined)

The subshell stops at the first failure, a wrong checksum included.

Go's caches need a few GB; point `GOPATH`, `GOCACHE` and `GOTMPDIR` at a
partition with room. A 1 GB machine is likely too small for the native build
(not tried), which is what the cross-build is for.

CI runs both on every push. Its actions are pinned to commits.

What is pinned for the cross-build: the source archive and the OpenBSD sets
by checksum in `versions.sh`, Go modules by upstream's `go.sum`, and the
tools by `devenv.lock`, which fixes the nixpkgs revision they come from
(now Go 1.27.4, clang and lld 21.1.8). `devenv update` moves that revision.
Not pinned: the `devenv` program itself in CI, the tools when you run
`./build.sh` without Nix, and the Go that `pkg_add go` installs for the
native build.

The cross-build through devenv gives the same bytes at two paths: each CI run
builds the same commit twice, in two checkouts at different paths on one
runner, and fails unless both binaries have the same SHA-256. That is all the
check shows; builds on different machines are not compared by CI.

## What the cross-build does

`build.sh` downloads the source and OpenBSD's `base` and `comp` sets, checks
them against the checksums in `versions.sh`, unpacks headers and libraries as
a sysroot, and runs `go build` with clang targeting OpenBSD. Two things are
not obvious:

- **A compiler wrapper** (`obsd-cc`). Go passes the linker flag `-nopie`,
  which only OpenBSD's own lld knows. The wrapper turns it into `--no-pie`.
  It also maps the sysroot's path out of the debug info of the C parts
  (`-trimpath` covers only Go), so the binary does not depend on where the
  checkout is.
- **Unversioned library links.** OpenBSD ships `libc.so.104.0` but no
  `libc.so`. Without the link, upstream lld quietly picks `libc.a` and the
  result is not a normal OpenBSD binary. `build.sh` fails unless
  `readelf -d` lists both `libc.so.*` and `libpthread.so.*` as `NEEDED`.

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
