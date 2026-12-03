# netbird-server-openbsd

A build recipe for the [NetBird](https://github.com/netbirdio/netbird) combined
server (management, signal, relay and STUN in one binary) on OpenBSD amd64.
Upstream ships the server only as Linux container images.

Not affiliated with NetBird. There are no releases and there is no support.
Each CI run keeps its cross-built binary as a workflow artifact (GitHub
deletes it after 90 days); it is built from the NetBird source archive pinned
in `versions.sh`, which is AGPLv3, with one patch applied (see "The patch").
Without the environment variable `NB_ADMIN_ALLOW` the patched server behaves
as upstream's.

## Status

- Builds from upstream source, NetBird 0.84.0, plus `patches/admin-allow.patch`,
  for OpenBSD 8.0.
- The binary loads and prints `--help` on OpenBSD 8.0, and CI starts it there,
  inside the CI job's own VM, and asks it over loopback for what the patch
  promises (`test/live.sh`).
- **Nothing else is tested here.** Database, relay, STUN and the dashboard
  under real use are not covered by this repository's checks.

## Build

On Linux, cross-compiling, with [devenv](https://devenv.sh) providing the
tools (Go, clang, lld and the rest, at the versions pinned in `devenv.lock`):

    devenv shell build        # -> out/netbird-server-openbsd-amd64

Without Nix, with your own tools (needs `go` 1.26 or newer, `clang`,
`ld.lld`, `curl`, `tar`, `patch`, `sha256sum`, `readelf`):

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
     for p in ../patches/*.patch; do patch -p1 -F0 < "$p"; done
     CGO_ENABLED=0 go test ./util/adminallow/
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

## The patch

`patches/admin-allow.patch` is the only change to upstream's source. It exists
because the combined server puts everything on one TCP port: what peers need,
and also the built-in login page (which has no rate limit and no lockout), the
HTTP API and the other admin surfaces. A packet filter cannot tell these apart
on one TLS port, and upstream's answer is a reverse proxy in front. The patch
does the same sorting inside the server.

Set `NB_ADMIN_ALLOW` to a list of IP addresses or CIDR prefixes, separated by
commas or white space. Then, on the main listener:

- **Served to everyone:** the gRPC services `management.ManagementService` and
  `signalexchange.SignalExchange`, and the relay's WebSocket at `/relay`. That
  is all a peer that joined with a setup key uses.
- **Served only to the listed addresses, 403 for the rest:** the login provider
  (`/oauth2`), the HTTP API (`/api`), the WebSocket proxy (`/ws-proxy`), every
  other gRPC service (`management.ProxyService` among them) and any other path.
  The address is the TCP connection's; no header is consulted.
- **The legacy gRPC listener on TCP 33073 is not started.** Upstream starts
  it whenever the main port is another one, without TLS and with every gRPC
  service on it.
- **`/relay` ignores `X-Real-Ip` and `X-Real-Port`.** Upstream's combined
  server believes them from anyone.
- **The main listener gets a 15 second limit** for the TLS handshake and for
  the headers of an HTTP/1 request, and closes connections with nothing open
  on them after 3 minutes. Upstream sets neither. The headers of a request on
  an established HTTP/2 connection have no such limit. All of this applies
  only when the server ends TLS itself, not when it listens in plain HTTP
  behind something else.
- **`OPTIONS *` is refused like any other request**, with TLS and without. Go
  would otherwise answer it by itself, before the check.

How the variable is read:

- **Not set:** none of the above; the server behaves as upstream's. It logs
  `NB_ADMIN_ALLOW is not set` at start.
- **Set and valid:** it logs `NB_ADMIN_ALLOW is set` and the list at start.
- **Set but empty, not parsable, or with a prefix of length 0** (`0.0.0.0/0`,
  `::/0`): the server refuses to start. Prefixes that only together cover
  every address (`0.0.0.0/1` with `128.0.0.0/1`) are not noticed.

Both start-up lines are warnings: with `logLevel` set to `error` or higher
neither appears.

Things that follow from it:

- **It fails open if the variable is lost**: a typo in its name, a start by
  hand without it. Check from outside after every start that
  `https://<server>/oauth2/.well-known/openid-configuration` answers 403, or
  look for the start-up line in the log.
- **Login with SSO from outside stops working**, the dashboard included,
  except from the listed addresses. Peers must join with setup keys.
- **Do not set it behind a reverse proxy.** Every request would then come from
  the proxy's address.
- **OpenBSD `login.conf`:** `setenv` is itself a comma-separated list of
  variables, and a colon ends a capability. So do not separate the addresses
  with commas there, and check the start-up line: it shows the list the
  server received.
- Metrics (`metricsPort`, all addresses, no authentication) and the health
  port are separate listeners and are not touched; keep them closed in the
  packet filter.
- What stays open to everyone is upstream's own: the TLS handshake, the
  management and signal gRPC methods a peer calls before it is known
  (`GetServerKey`, `Login`), `/relay` before its handshake, and STUN. A
  connection that holds one HTTP/2 stream open or sends a request body slowly
  is not cut off either: a limit there would end the peers' own long streams.
- The version the binary reports is upstream's, unchanged.

When `TAG` moves: the build stops if the patch no longer applies exactly. When
it still applies, read `createCombinedHandler` in `combined/cmd/root.go` and
the `Register...Server` calls again all the same: a new path or service that
peers need would be refused to them without any error in the build.

The tests: `go test ./util/adminallow/` (run by `build.sh` and by CI) covers
the list and the sorting of requests; `test/live.sh` (run by CI on OpenBSD)
starts the built server and checks the answers over TLS. It shows that
requests are sorted as promised; it enrols no peer and holds no connection
open, so it does not show that a real client works. It also starts the server
once without the variable, listening on every address of the machine, so run
it only where nothing else can reach that machine: a CI VM, or an empty
network namespace.

## What the cross-build does

`build.sh` downloads the source and OpenBSD's `base` and `comp` sets, checks
them against the checksums in `versions.sh`, unpacks the source and, as a
sysroot, headers and libraries, applies the patch, and runs `go build` with
clang targeting OpenBSD. Two things are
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
- The server parts of NetBird are AGPLv3. `patches/` changes those files and
  quotes lines of them, so it is under the AGPLv3 as well; everything else
  here is under the ISC licence. Section 13 of the AGPL asks whoever runs a
  modified server for others over a network to offer them its source: this
  repository at the commit that built the binary is that source.
